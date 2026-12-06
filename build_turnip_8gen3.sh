#!/usr/bin/env bash
set -euo pipefail

MESA_REF="${MESA_REF:-2648b2059f}" # Turnip 27.0.0-R2 (known clean on Adreno 7xx in Peanuts KnownDrivers.java)
NDK_VER="${NDK_VER:-android-ndk-r29}"
VARIANT="${VARIANT:-standard}" # standard (Adreno 6xx/7xx/830) | a810_825 (exclusively tuned for Adreno 810/812/825)
if [ "${VARIANT}" = "a810_825" ]; then
  SDK_VER="${SDK_VER:-34}"
  TARGET_MARCH="armv8.6-a+fp16+dotprod"
  TARGET_MTUNE="cortex-a720"
  ARCH_DESC="ARMv8.6-A+fp16+dotprod (no-SVE), tune=cortex-a720"
  PKG_PREFIX="Turnip-A810-825-Peanuts"
else
  SDK_VER="${SDK_VER:-33}"
  TARGET_MARCH="armv8.2-a+fp16+dotprod"
  TARGET_MTUNE="cortex-x4"
  ARCH_DESC="ARMv8.2-A+fp16+dotprod, tune=cortex-x4"
  PKG_PREFIX="Turnip-8Gen3-Peanuts"
fi
WORKDIR="${WORKDIR:-$(pwd)/turnip_workdir}"
MESA_REPO="https://gitlab.freedesktop.org/mesa/mesa.git"
SRC_DIR="${WORKDIR}/mesa"
NDK_BIN="${WORKDIR}/${NDK_VER}/toolchains/llvm/prebuilt/linux-x86_64/bin"

mkdir -p "${WORKDIR}"
cd "${WORKDIR}"

# 1. Android NDK r29
if [ ! -d "${WORKDIR}/${NDK_VER}" ]; then
  echo "Downloading ${NDK_VER}..."
  curl -sSL "https://dl.google.com/android/repository/${NDK_VER}-linux.zip" -o "${NDK_VER}-linux.zip"
  unzip -q "${NDK_VER}-linux.zip"
  rm -f "${NDK_VER}-linux.zip"
fi

# 2. Mesa source (shallow clone with full blobs avoids GitLab promisor fetch failures during cherry-picks)
if [ ! -d "${SRC_DIR}/.git" ]; then
  echo "Cloning Mesa (shallow since 2026-10-01, full blobs)..."
  git clone --shallow-since="2026-10-01" --single-branch --branch main --no-checkout "${MESA_REPO}" "${SRC_DIR}"
fi
git -C "${SRC_DIR}" cherry-pick --abort 2>/dev/null || true
if ! git -C "${SRC_DIR}" rev-parse --verify "${MESA_REF}^{commit}" >/dev/null 2>&1; then
  git -C "${SRC_DIR}" fetch --unshallow origin || git -C "${SRC_DIR}" fetch origin
fi
git -C "${SRC_DIR}" reset --hard
git -C "${SRC_DIR}" checkout -f "${MESA_REF}"
git -C "${SRC_DIR}" clean -fdx

cd "${SRC_DIR}"

# 3. Safety check: verify upstream KGSL syncobj merge fix (MR 44838) is present
grep -q "kgsl_syncobj_merge(struct tu_device \*device" src/freedreno/vulkan/tu_knl_kgsl.cc \
  || { echo "ERROR: Mesa ref ${MESA_REF} lacks upstream kgsl_syncobj_merge fix (MR 44838)"; exit 1; }

# 3b. Cherry-pick verified upstream perf & occlusion-query commits onto 2648b2059f
CHERRY_NOTE=""
if [ "$(git rev-parse --short=10 HEAD)" = "2648b2059f" ]; then
  CHERRY_PICKS=(
    88b01a7c  # tu: Dirty shader consts on set bind only if shaders use set base addrs
    5de9701e  # tu: Don't load dynamic descriptor offsets for the empty FS
    9f257897  # tu,freedreno: Move CS workgroup tile height to an ir3 helper
    38c71656  # tu,freedreno: Speed up 3D image writes in CS by disabling Z-first
    be1c9063  # tu,freedreno: Align compute workgroup tiles to UBWC macrotiles
    905c8390  # ir3: only fuse imad24 if the imul24 is only used by iadd
    35043582  # ir3: fuse umad24
    62c89fff  # tu: Write occlusion query availability after the accumulated result
    98d11362  # tu: Wait for pending occlusion query writes before resetting the query
    008ca930  # ir3: count half registers when deciding to double the thread size
    1c87c601  # tu: WFI before reading registers that were just written
    82faea4f  # tu/autotune: Order dropping an RP history reference before its reaping
    bda4a677  # tu/autotune: Remove latency tracking entries once their spikes are old
    7c9b2268  # tu/autotune: Take one RP history reference per RP decided
    9b0a38ca  # ir3: Renormalize 1-bit results of shfl, movs and read_cond.macro
    91a36b06  # tu: Don't emit scissors when scissor_count = 0.
    cc656a6c  # tu: Avoid 32B rollover only for BOs which may be submitted as IB1
    09a0d205  # tu: Fix tu_descriptor_set UAF in tu_descriptor_set_create
    2860cb49  # ir3: don't align preamble allocs to const_upload_unit
    baa85bd0  # tu/kgsl: Fix single-queue timestamp waits in wait_any
    a21787b3  # tu: Properly wait for mem writes to finish in emit_copy_query_pool_results
    df84ca3e  # ir3/array_to_ssa: don't resolve readers to deleted phis
    497c9e9e  # tu: Use the empty FS when linking without a fragment shader library
    7e40a350  # ir3/ra: compare reloaded defs when merging live-in predicates
    a4a7807c  # ir3/legalize: keep (ss)/(sy) of jumps removed by opt_jump
  )
  for sha in "${CHERRY_PICKS[@]}"; do
    echo "Cherry-picking ${sha}..."
    git cherry-pick --no-commit "${sha}"
  done
  CHERRY_NOTE=" +25 audited tu/ir3 cherry-picks +KGSL pwr-constraint."
else
  CHERRY_NOTE=" +KGSL pwr-constraint."
fi

# 3c. Peanuts Native Adreno 7xx GPU clock floor fix (docs/reference/frame-rate.md):
#     Gen7 hwsched kernels only apply Peanuts Native's KGSL_PROP_PWR_CONSTRAINT
#     (DM_VK_GPU_FLOOR) when the KGSL context is created with KGSL_CONTEXT_PWR_CONSTRAINT.
#     Falls back cleanly without the flag if any kernel rejects it.
python3 - <<'PY'
from pathlib import Path

p = Path("src/freedreno/vulkan/tu_knl_kgsl.cc")
src = p.read_text(encoding="utf-8")

old = """   struct kgsl_drawctxt_create req = {
      .flags = KGSL_CONTEXT_SAVE_GMEM |
              KGSL_CONTEXT_NO_GMEM_ALLOC |
              KGSL_CONTEXT_PREAMBLE,
   };

   int ret = safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_DRAWCTXT_CREATE, &req);"""

new = """   struct kgsl_drawctxt_create req = {
      .flags = KGSL_CONTEXT_SAVE_GMEM |
              KGSL_CONTEXT_NO_GMEM_ALLOC |
              KGSL_CONTEXT_PREAMBLE |
              KGSL_CONTEXT_PWR_CONSTRAINT,
   };

   int ret = safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_DRAWCTXT_CREATE, &req);
   if (ret) {
      req.flags &= ~KGSL_CONTEXT_PWR_CONSTRAINT;
      ret = safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_DRAWCTXT_CREATE, &req);
   }"""

assert old in src, "Failed to locate kgsl_submitqueue_new flags in tu_knl_kgsl.cc"
p.write_text(src.replace(old, new, 1), encoding="utf-8")
print("Patched kgsl_submitqueue_new with KGSL_CONTEXT_PWR_CONSTRAINT (+ fallback)")
PY

# 3d. Exclusive Adreno 810/812/825 KGSL support (VARIANT=a810_825):
#     Adds Android KGSL chip_ids and Mesa main VPC buffer sizes for Adreno 810/812
#     (SD 7s Gen 3/4, 6 Gen 4) and Adreno 825 (SD 8s Gen 4). Leaves standard untouched.
if [ "${VARIANT}" = "a810_825" ]; then
  python3 - <<'PY_A8XX'
from pathlib import Path

p = Path("src/freedreno/common/freedreno_devices.py")
s = p.read_text(encoding="utf-8")

old_810 = """add_gpus([
       GPUId(chip_id=0xffff44010000, name="Adreno (TM) 810"),
    ], A6xxGPUInfo(
        CHIP.A8XX,
        [a7xx_base, a7xx_gen3, a8xx_base, a8xx_gen1, GPUProps(
            gmem_vpc_attr_buf_size = 16384,
            gmem_vpc_pos_buf_size = 12288,
            gmem_vpc_bv_pos_buf_size = 20480,"""

new_810 = """add_gpus([
       GPUId(chip_id=0xffff44010000, name="Adreno (TM) 810"),
       GPUId(chip_id=0x44010000, name="Adreno (TM) 810"), # KGSL (SD 7s Gen 3 / 7s Gen 4 / 6 Gen 4)
       GPUId(chip_id=0x44010001, name="Adreno (TM) 810"), # KGSL rev1
       GPUId(chip_id=0x44010100, name="Adreno (TM) 810"), # KGSL rev100
       GPUId(chip_id=0xffff44010200, name="Adreno (TM) 812"),
       GPUId(chip_id=0x44010200, name="Adreno (TM) 812"), # KGSL
    ], A6xxGPUInfo(
        CHIP.A8XX,
        [a7xx_base, a7xx_gen3, a8xx_base, a8xx_gen1, GPUProps(
            sysmem_vpc_attr_buf_size = 32768,
            sysmem_vpc_pos_buf_size = 12288,
            sysmem_vpc_bv_pos_buf_size = 20480,
            gmem_vpc_attr_buf_size = 16384,
            gmem_vpc_pos_buf_size = 12288,
            gmem_vpc_bv_pos_buf_size = 20480,"""

assert old_810 in s, "Failed to locate Adreno 810 entry in freedreno_devices.py"
s = s.replace(old_810, new_810, 1)

old_830 = """add_gpus([
        GPUId(chip_id=0xffff44050000, name="Adreno (TM) 830"),"""

new_825_830 = """add_gpus([
        GPUId(chip_id=0xffff44030000, name="Adreno (TM) 825"),
        GPUId(chip_id=0x44030000, name="Adreno (TM) 825"), # KGSL (SD 8s Gen 4)
        GPUId(chip_id=0x44030001, name="Adreno (TM) 825"), # KGSL rev1
    ], A6xxGPUInfo(
        CHIP.A8XX,
        [a7xx_base, a7xx_gen3, a8xx_base, a8xx_gen1, GPUProps(
            sysmem_vpc_attr_buf_size = 131072,
            sysmem_vpc_pos_buf_size = 49152,
            sysmem_vpc_bv_pos_buf_size = 24576,
            gmem_vpc_attr_buf_size = 49152,
            gmem_vpc_pos_buf_size = 24576,
            gmem_vpc_bv_pos_buf_size = 24576,
        )],
        num_ccu = 4,
        num_slices = 2,
        tile_align_w = 64,
        tile_align_h = 32,
        tile_max_w = 16384,
        tile_max_h = 16384,
        num_vsc_pipes = 32,
        cs_shared_mem_size = 32 * 1024,
        wave_granularity = 2,
        fibers_per_sp = 128 * 2 * 16,
        raw_magic_regs = a8xx_base_raw_magic_regs,
    ))

add_gpus([
        GPUId(chip_id=0xffff44050000, name="Adreno (TM) 830"),"""

assert old_830 in s, "Failed to locate Adreno 830 entry in freedreno_devices.py"
s = s.replace(old_830, new_825_830, 1)

p.write_text(s, encoding="utf-8")
print("Patched freedreno_devices.py for Adreno 810/812/825 KGSL")
PY_A8XX
  CHERRY_NOTE="${CHERRY_NOTE} Exclusive Adreno 810/812/825 build."
fi

# 4. NDK r29 compatibility fixes
sed -i 's/typedef const native_handle_t\* buffer_handle_t;/typedef void\* buffer_handle_t;/g' include/android_stub/cutils/native_handle.h || true
sed -i 's/, hnd->handle/, (void \*)hnd->handle/g' src/util/u_gralloc/u_gralloc_fallback.c || true
sed -i -E 's/([a-z_]+)->handle->/((const native_handle_t *)\1->handle)->/g' src/vulkan/runtime/vk_android.c || true

# 5. Toolchain & Peanuts Native tuned flags
#    -march=armv8.2-a+fp16+dotprod is safe across all Snapdragon 865/888/7/7s/8s/8 Gen 1-3/8 Elite CPUs (no SVE/v9.2 SIGILL).
#    -mtune=cortex-x4 tunes scheduling for modern Qualcomm prime cores without breaking older CPUs.
#    Strict IEEE FP preserved (no -ffast-math) for Peanuts Native shader/depth accuracy.
cat <<CROSS > android-aarch64.txt
[binaries]
ar = '${NDK_BIN}/llvm-ar'
c = ['ccache', '${NDK_BIN}/aarch64-linux-android${SDK_VER}-clang']
cpp = ['ccache', '${NDK_BIN}/aarch64-linux-android${SDK_VER}-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments']
c_ld = '${NDK_BIN}/ld.lld'
cpp_ld = '${NDK_BIN}/ld.lld'
strip = '${NDK_BIN}/llvm-strip'
pkg-config = ['env', 'PKG_CONFIG_LIBDIR=${NDK_BIN}/pkg-config', '/usr/bin/pkg-config']

[built-in options]
c_args = ['-D__ANDROID__', '-O3', '-march=${TARGET_MARCH}', '-mtune=${TARGET_MTUNE}', '-fno-plt', '-fno-semantic-interposition', '-fomit-frame-pointer', '-ffunction-sections', '-fdata-sections', '-flto=full', '-Wno-error', '-Wno-deprecated-declarations', '-Wno-incompatible-pointer-types-discards-qualifiers', '-Wno-incompatible-pointer-types']
cpp_args = ['-D__ANDROID__', '-O3', '-march=${TARGET_MARCH}', '-mtune=${TARGET_MTUNE}', '-fno-plt', '-fno-semantic-interposition', '-fomit-frame-pointer', '-ffunction-sections', '-fdata-sections', '-flto=full', '-Wno-error', '-Wno-deprecated-declarations', '-Wno-incompatible-pointer-types-discards-qualifiers', '-Wno-incompatible-pointer-types']
c_link_args = ['-flto=full', '-Wl,-O3,--lto-O3,--icf=safe,--gc-sections,--as-needed']
cpp_link_args = ['-flto=full', '-Wl,-O3,--lto-O3,--icf=safe,--gc-sections,--as-needed']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
CROSS

cat <<NATIVE > native.txt
[binaries]
c = ['ccache', '/usr/bin/clang']
cpp = ['ccache', '/usr/bin/clang++']
ar = '/usr/bin/llvm-ar'
strip = '/usr/bin/llvm-strip'
c_ld = '/usr/bin/ld.lld'
cpp_ld = '/usr/bin/ld.lld'

[build_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
NATIVE

STAGE_DIR="/tmp/turnip-8gen3"
rm -rf "${STAGE_DIR}"

meson setup build-android-aarch64 \
  --cross-file android-aarch64.txt \
  --native-file native.txt \
  --prefix "${STAGE_DIR}" \
  -Dbuildtype=release \
  -Db_ndebug=true \
  -Dstrip=true \
  -Dplatforms=android \
  -Dplatform-sdk-version="${SDK_VER}" \
  -Dandroid-stub=true \
  -Dandroid-libbacktrace=disabled \
  -Dgallium-drivers= \
  -Dvulkan-drivers=freedreno \
  -Dvulkan-beta=true \
  -Dfreedreno-kmds=kgsl \
  -Dvideo-codecs= \
  -Dopengl=false \
  -Dgles1=disabled \
  -Dgles2=disabled \
  -Degl=disabled \
  -Dglx=disabled \
  -Dgbm=disabled \
  -Dllvm=disabled \
  -Dperfetto=false \
  -Dgpuvis=false \
  -Dvalgrind=disabled \
  -Dlibunwind=disabled \
  -Dbuild-tests=false

ninja -C build-android-aarch64 install

SO_PATH="${STAGE_DIR}/lib/libvulkan_freedreno.so"
[ -f "${SO_PATH}" ] || { echo "ERROR: libvulkan_freedreno.so not built"; exit 1; }

# 5b. Verify Android Vulkan HAL export (HMI) and clean NDK-only dynamic dependencies for libadrenotools
"${NDK_BIN}/llvm-readelf" --dyn-syms "${SO_PATH}" | grep -Eq "\b(HMI|vk_icdGetInstanceProcAddr)\b" \
  || { echo "ERROR: Android Vulkan HAL symbol (HMI) missing from ${SO_PATH}"; exit 1; }
echo "Dynamic dependencies (DT_NEEDED):"
"${NDK_BIN}/llvm-readelf" -d "${SO_PATH}" | grep NEEDED || true

# 6. Package flat Adrenotools ZIP verified against Peanuts DriverZip.java + GpuDriver.java
MESA_VER="$(tr -d '[:space:]' < VERSION)"
GITHASH="$(git rev-parse --short=10 HEAD)"
GITHASH_FULL="$(git rev-parse HEAD)"
VK_PATCH="$(grep -E '^#define VK_HEADER_VERSION ' include/vulkan/vulkan_core.h | awk '{print $3}' || true)"
DRIVER_VER="Vulkan 1.4.${VK_PATCH:-367}"
ZIP_NAME="${PKG_PREFIX}-${MESA_VER}-${GITHASH}.zip"

OUT_STAGE="${WORKDIR}/pkg"
rm -rf "${OUT_STAGE}"
mkdir -p "${OUT_STAGE}"
cp "${SO_PATH}" "${OUT_STAGE}/libvulkan_freedreno.so"

cat <<META > "${OUT_STAGE}/meta.json"
{
  "schemaVersion": 1,
  "name": "${PKG_PREFIX}-${GITHASH}",
  "description": "Mesa ${MESA_VER} (${GITHASH_FULL}). Peanuts Native tuned (${ARCH_DESC}, O3, FullLTO, KGSL-only, ndebug).${CHERRY_NOTE}",
  "author": "Alliance-Sky",
  "packageVersion": "1",
  "vendor": "Mesa",
  "driverVersion": "${DRIVER_VER}",
  "minApi": ${SDK_VER},
  "libraryName": "libvulkan_freedreno.so"
}
META

# Validate meta.json is well-formed UTF-8 JSON and matches Peanuts DriverZip checks
python3 - <<PY
import json, os
p = "${OUT_STAGE}/meta.json"
m = json.load(open(p, encoding="utf-8"))
assert isinstance(m, dict)
name = m.get("name", "")
lib = m.get("libraryName", "")
assert name and len(name) <= 64 and not name.startswith((".", "_"))
assert lib and "/" not in lib and "\\\\" not in lib
assert os.path.isfile(os.path.join("${OUT_STAGE}", lib))
print("Verified meta.json for Peanuts Native:", name, "->", lib)
PY

rm -f "${WORKDIR}/${ZIP_NAME}"
(cd "${OUT_STAGE}" && zip -q -j "${WORKDIR}/${ZIP_NAME}" libvulkan_freedreno.so meta.json)
echo "Built: ${WORKDIR}/${ZIP_NAME}"
