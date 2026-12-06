#!/usr/bin/env bash
set -euo pipefail

MESA_REF="${MESA_REF:-2648b2059f}" # Turnip 27.0.0-R2 (known clean on Adreno 7xx in Peanuts KnownDrivers.java)
GEN8_REPO="${GEN8_REPO:-https://github.com/whitebelyash/mesa-unified.git}"
GEN8_BRANCH="${GEN8_BRANCH:-turnip/gen8}"
NDK_VER="${NDK_VER:-android-ndk-r29}"
VARIANT="${VARIANT:-standard}" # standard (Adreno 6xx/7xx) | gen8 (Adreno 810/812/825/829/830/840 via whitebelyash/mesa-unified turnip/gen8)
WORKDIR="${WORKDIR:-$(pwd)/turnip_workdir}"
MESA_REPO="https://gitlab.freedesktop.org/mesa/mesa.git"
NDK_BIN="${WORKDIR}/${NDK_VER}/toolchains/llvm/prebuilt/linux-x86_64/bin"

if [ "${VARIANT}" = "gen8" ]; then
  SDK_VER="${SDK_VER:-34}"
  TARGET_MARCH="armv8.6-a+fp16+dotprod"
  TARGET_MTUNE="cortex-x4"
  ARCH_DESC="ARMv8.6-A+fp16+dotprod (no-SVE), tune=cortex-x4"
  PKG_PREFIX="Turnip-Gen8-Peanuts"
  SRC_DIR="${WORKDIR}/mesa-gen8"
else
  SDK_VER="${SDK_VER:-33}"
  TARGET_MARCH="armv8.2-a+fp16+dotprod"
  TARGET_MTUNE="cortex-x4"
  ARCH_DESC="ARMv8.2-A+fp16+dotprod, tune=cortex-x4"
  PKG_PREFIX="Turnip-8Gen3-Peanuts"
  SRC_DIR="${WORKDIR}/mesa"
fi

mkdir -p "${WORKDIR}"
cd "${WORKDIR}"

# 1. Android NDK r29
if [ ! -d "${WORKDIR}/${NDK_VER}" ]; then
  echo "Downloading ${NDK_VER}..."
  curl -sSL "https://dl.google.com/android/repository/${NDK_VER}-linux.zip" -o "${NDK_VER}-linux.zip"
  unzip -q "${NDK_VER}-linux.zip"
  rm -f "${NDK_VER}-linux.zip"
fi

# 2. Mesa source
if [ "${VARIANT}" = "gen8" ]; then
  if [ ! -d "${SRC_DIR}/.git" ]; then
    echo "Cloning Gen8 Mesa (${GEN8_REPO} @ ${GEN8_BRANCH})..."
    git clone --depth=1 --single-branch --branch "${GEN8_BRANCH}" "${GEN8_REPO}" "${SRC_DIR}"
  else
    git -C "${SRC_DIR}" cherry-pick --abort 2>/dev/null || true
    git -C "${SRC_DIR}" fetch --depth=1 origin "${GEN8_BRANCH}"
    git -C "${SRC_DIR}" reset --hard FETCH_HEAD
  fi
  git -C "${SRC_DIR}" clean -fdx
else
  # Shallow clone with full blobs avoids GitLab promisor fetch failures during cherry-picks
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
fi

cd "${SRC_DIR}"

# 3. Variant-specific safety checks & cherry-picks
CHERRY_NOTE=""
if [ "${VARIANT}" = "gen8" ]; then
  # Cherry-pick 42 audited upstream Mesa tu/kgsl/a8xx/ir3 stability & perf commits onto turnip/gen8 (9c7e022677)
  if [ "$(git rev-parse --short=10 HEAD)" = "9c7e022677" ]; then
    if ! git remote get-url upstream >/dev/null 2>&1; then
      git remote add upstream "${MESA_REPO}"
    fi
    echo "Fetching upstream Mesa commits for Gen8 cherry-picks..."
    git fetch --shallow-since="2026-08-05" upstream main
    GEN8_CHERRY_PICKS=(
      # KGSL sync, zero-timeout fence & leak fixes (MR 44838 + follow-ups)
      b889ab52c  # tu/kgsl: Prevent overflow in kgsl_queue_wait_fence
      b7ad24ada  # tu/kgsl: Distinguish timestamp and sync wait errors
      e984ef294  # tu/kgsl: Prevent indefinite wait times for 0 timeout waits
      6cb65e613  # tu/kgsl: Always round up the wait timeout
      9a6269f65  # tu/kgsl: Prevent OOB array access in kgsl_syncobj_foreach_state
      59c291f64  # tu/kgsl: Select the earliest timestamp for wait-any
      9dea49d13  # tu/kgsl: Correctly interpret poll result in wait_any
      11b1a235a  # tu/kgsl: Propagate syncobj export failures
      7e0a2b88e  # tu/kgsl: Handle syncobj errors in queue_submit
      1da50a1b9  # tu/kgsl: Correctly merge timestamps and sync files
      2e30bbd3b  # tu/kgsl: Handle FD-only waits in wait_any
      baa85bd07  # tu/kgsl: Fix single-queue timestamp waits in wait_any
      d498e0830  # tu: Add missing munmap() in kgsl_bo_user_map()
      dc671cbf0  # tu/kgsl: Fix profile obj leak and check suballoc result
      # A8xx hardware & render-pass stability
      2ce86eedc  # tu/lrz: Fix partial LRZ fast-clear on A8XX
      14656cee8  # tu: Split large indirect draws on A8xx
      7638039f1  # tu: Split large indirect count draws on A8xx
      c88b6ebd3  # tu: Fix bindless descriptor invalidate sequence
      a995eaeda  # tu: Make CmdClearAttachments record TU_ACCESS_BLIT_WRITE_GMEM access
      # Draw-call CPU, GPL, occlusion query & autotune
      88b01a7c2  # tu: Dirty shader consts on set bind only if shaders use set base addrs
      5de9701e0  # tu: Don't load dynamic descriptor offsets for the empty FS
      91a36b060  # tu: Don't emit scissors when scissor_count = 0
      497c9e9ef  # tu: Use the empty FS when linking without a fragment shader library
      09a0d2051  # tu: Fix tu_descriptor_set UAF in tu_descriptor_set_create
      1c87c6018  # tu: WFI before reading registers that were just written
      98d113624  # tu: Wait for pending occlusion query writes before resetting the query
      a21787b3a  # tu: Properly wait for mem writes to finish in emit_copy_query_pool_results
      82faea4f5  # tu/autotune: Order dropping an RP history reference before its reaping
      bda4a6770  # tu/autotune: Remove latency tracking entries once their spikes are old
      7c9b2268a  # tu/autotune: Take one RP history reference per RP decided
      # ir3 shader throughput & hazard fixes
      008ca930c  # ir3: count half registers when deciding to double the thread size
      29db4909d  # ir3/ra: fix DOUBLE_ONLY register limit unit
      2860cb498  # ir3: don't align preamble allocs to const_upload_unit
      905c83903  # ir3: only fuse imad24 if the imul24 is only used by iadd
      35043582a  # ir3: fuse umad24
      9b0a38cab  # ir3: Renormalize 1-bit results of shfl, movs and read_cond.macro
      df84ca3e6  # ir3/array_to_ssa: don't resolve readers to deleted phis
      7e40a3505  # ir3/ra: compare reloaded defs when merging live-in predicates
      a4a7807c0  # ir3/legalize: keep (ss)/(sy) of jumps removed by opt_jump
      046f0aea5  # ir3: fix is_{ss,sy}_producer for local atomics
      923686d15  # ir3: fix is_ss_producer for resinfo/resbase
      5d9860985  # ir3: fix is_ss_producer for non-ALU instruction writing uGPR
      # Additional 12 audited perf cherry-picks (LRZ, GMEM, FDM, NIR, ir3/sched)
      74865282c  # tu: Don't write LRZ direction when not writing LRZ
      f6239b4be  # tu: Don't store attachments before dynamic custom resolve subpass
      99b98992c  # tu: Stop writing two copies of the FDM viewport/scissor state
      5c57ee483  # ir3: Start using nir_opt_phi_to_bool
      f71d93287  # ir3: Start using nir_opt_algebraic_distribute_src_mods
      8f491f606  # ir3: Only call nir_opt_shrink_vectors once
      d0a176967  # ir3/sched: remove references to predicate registers
      944d5eccf  # ir3/sched: move split_addr up in its file
      fb3835436  # ir3/sched: move some common code into split_addr
      9fe3d908e  # ir3/sched: fix check for ready addr users
      f8f832edd  # ir3/sched: add ir to ctx
      9e285a37f  # ir3/sched: allow a0.x/a1.x writes to be scheduled earlier
      # Additional 4 audited A8xx-safe ir3/tu perf & robustness cherry-picks
      d30ddc5d   # ir3: implement umul_32x16
      4381ad6f   # ir3: disable imul -> umul_16x16 optimization (enables umad24 fusion)
      6259aefc   # ir3: use the fp32 udiv correction path (A830-verified, 31->17 ops)
      c8135a28   # tu: Actually advertise VK_EXT_pipeline_robustness
    )
    for sha in "${GEN8_CHERRY_PICKS[@]}"; do
      echo "Cherry-picking (Gen8) ${sha}..."
      git cherry-pick --no-commit "${sha}"
    done
    echo "Applying scoped (Gen8) ce116a018 (tu: Drop CCU depth invalidation on occlusion query end)..."
    git diff ce116a018^ ce116a018 -- src/freedreno/vulkan/tu_query_pool.cc | git apply
    echo "Applying scoped (Gen8) 245fb9d0 (tu: mark dynamic descriptor sizes of empty shaders unknown)..."
    git diff 245fb9d0^ 245fb9d0 -- src/freedreno/vulkan/tu_shader.cc | git apply
    echo "Applying scoped (Gen8) 51b547df (tu: Avoid GMEM blit-event resolves for 4444 and 1555 formats)..."
    git diff 51b547df^ 51b547df -- src/freedreno/vulkan/tu_clear_blit.cc | git apply
    CHERRY_NOTE=" Gen8 (turnip/gen8: Adreno 810/812/825/829/830/840) +61 audited tu/kgsl/a8xx/ir3 perf/stability patches +KGSL pwr-constraint."
  else
    CHERRY_NOTE=" Gen8 (turnip/gen8: Adreno 810/812/825/829/830/840) +KGSL pwr-constraint."
  fi
else
  # Verify upstream KGSL syncobj merge fix (MR 44838) is present
  grep -q "kgsl_syncobj_merge(struct tu_device \*device" src/freedreno/vulkan/tu_knl_kgsl.cc \
    || { echo "ERROR: Mesa ref ${MESA_REF} lacks upstream kgsl_syncobj_merge fix (MR 44838)"; exit 1; }

  # Cherry-pick verified upstream perf & occlusion-query commits onto 2648b2059f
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
      # Additional 19 audited A6xx/A7xx shader perf, quirk & hazard fixes
      3fb7bed4  # ir3: run late algebraic to a fixed point in ir3_context_init
      15d4459e  # tu/a6xx: Add and handle QCTDD05884411_stencil_toggle quirk
      07f3b0b4  # tu/a6xx: Limit combined image sampler preload to 16 per stage
      34d4699a  # tu: Disable UBWC for d24s8+msaa on A640
      8a494f24  # tu: Emit pending flushes when ending a command buffer in a s/r chain
      cd38201d  # tu: Fix descriptor set alignment after descriptor pool reset
      6d98187b  # tu: Skip zero sized inline uniform blocks
      1fbff266  # tu: Skip reserved bindings when updating inline uniform blocks
      78fd465c  # tu: Clear unused SP_xS_BASEs
      73334330  # ir3: do not force the doubled threadsize for a variable workgroup size
      046f0aea  # ir3: fix is_{ss,sy}_producer for local atomics
      923686d1  # ir3: fix is_ss_producer for resinfo/resbase
      5d986098  # ir3: fix is_ss_producer for non-ALU instruction writing uGPR
      dad0b94d  # ir3/legalize: use is_{ss,sy}_producer instead of custom logic
      8511f446  # ir3: don't emit alias.rt for relative const movs
      79cb5065  # ir3: add has_valid_alias_flags helper
      2bbd85f5  # ir3: check src flags of aliased collects
      1446d7f9  # ir3: don't create aliases for array srcs
      175382d0  # ir3/cf: check each use against the original opcode
      # Additional 6 audited ir3/sched register-pressure perf cherry-picks
      d0a176967  # ir3/sched: remove references to predicate registers
      944d5eccf  # ir3/sched: move split_addr up in its file
      fb3835436  # ir3/sched: move some common code into split_addr
      9fe3d908e  # ir3/sched: fix check for ready addr users
      f8f832edd  # ir3/sched: add ir to ctx
      9e285a37f  # ir3/sched: allow a0.x/a1.x writes to be scheduled earlier
      # Additional 8 audited tu/ir3 perf, A740 quirk & robustness cherry-picks
      573625ed   # freedreno/common: Convert has_rt_workaround to quirk (prereq for 2cf3bd78/c6032750)
      2cf3bd78   # tu: Point to tu_program_state instead of copying it (~9 KB saved per pipeline bind)
      d30ddc5d   # ir3: implement umul_32x16
      dbb6d6d9   # ir3: fuse 8/16bit imad
      4381ad6f   # ir3: disable imul -> umul_16x16 optimization (enables umad24 fusion)
      6259aefc   # ir3: use the fp32 udiv correction path
      c6032750   # ir3/a7xx: Add and handle QCTDD11168486_ep_ldc_k_sync quirk (A740)
      c8135a28   # tu: Actually advertise VK_EXT_pipeline_robustness
    )
    for sha in "${CHERRY_PICKS[@]}"; do
      echo "Cherry-picking ${sha}..."
      git cherry-pick --no-commit "${sha}"
    done
    echo "Applying scoped 245fb9d0 (tu: mark dynamic descriptor sizes of empty shaders unknown)..."
    git diff 245fb9d0^ 245fb9d0 -- src/freedreno/vulkan/tu_shader.cc | git apply
    echo "Applying scoped 51b547df (tu: Avoid GMEM blit-event resolves for 4444 and 1555 formats)..."
    git diff 51b547df^ 51b547df -- src/freedreno/vulkan/tu_clear_blit.cc | git apply
    CHERRY_NOTE=" +60 audited tu/ir3 cherry-picks +KGSL pwr-constraint."
  else
    CHERRY_NOTE=" +KGSL pwr-constraint."
  fi
fi

# 3c. Peanuts Native GPU clock floor fix (docs/reference/frame-rate.md):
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

# 4. NDK r29 compatibility fixes
sed -i 's/typedef const native_handle_t\* buffer_handle_t;/typedef void\* buffer_handle_t;/g' include/android_stub/cutils/native_handle.h || true
sed -i 's/, hnd->handle/, (void \*)hnd->handle/g' src/util/u_gralloc/u_gralloc_fallback.c || true
sed -i -E 's/([a-z_]+)->handle->/((const native_handle_t *)\1->handle)->/g' src/vulkan/runtime/vk_android.c || true

# 4b. Keep exported guest memory alias active (avoid KGSL placed-map instability) when android-strict=false
sed -i 's/\.EXT_map_memory_placed = true,/.EXT_map_memory_placed = false,/g' src/freedreno/vulkan/tu_device.cc

# 5. Toolchain & Peanuts Native tuned flags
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

STAGE_DIR="/tmp/turnip-${VARIANT}"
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
  -Dandroid-strict=false \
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

OUT_STAGE="${WORKDIR}/pkg-${VARIANT}"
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