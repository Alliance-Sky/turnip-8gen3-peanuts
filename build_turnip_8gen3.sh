#!/usr/bin/env bash
set -euo pipefail

MESA_REF="${MESA_REF:-2648b2059f}" # Turnip 27.0.0-R2 (known clean on Adreno 7xx in Peanuts KnownDrivers.java)
NDK_VER="${NDK_VER:-android-ndk-r29}"
SDK_VER="${SDK_VER:-34}"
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

# 2. Mesa source (blobless clone resolves short SHAs, full SHAs, tags, or branches cleanly)
if [ ! -d "${SRC_DIR}/.git" ]; then
  echo "Cloning Mesa (blobless)..."
  git clone --filter=blob:none --no-checkout "${MESA_REPO}" "${SRC_DIR}"
fi
git -C "${SRC_DIR}" fetch origin
git -C "${SRC_DIR}" checkout -f "${MESA_REF}"
git -C "${SRC_DIR}" clean -fdx

cd "${SRC_DIR}"

# 3. Safety check: verify upstream KGSL syncobj merge fix (MR 44838) is present
grep -q "kgsl_syncobj_merge(struct tu_device \*device" src/freedreno/vulkan/tu_knl_kgsl.cc \
  || { echo "ERROR: Mesa ref ${MESA_REF} lacks upstream kgsl_syncobj_merge fix (MR 44838)"; exit 1; }

# 3b. Cherry-pick verified upstream perf & occlusion-query commits onto 2648b2059f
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
  )
  for sha in "${CHERRY_PICKS[@]}"; do
    echo "Cherry-picking ${sha}..."
    git cherry-pick --no-commit "${sha}"
  done
fi

# 4. NDK r29 compatibility fixes
sed -i 's/typedef const native_handle_t\* buffer_handle_t;/typedef void\* buffer_handle_t;/g' include/android_stub/cutils/native_handle.h || true
sed -i 's/, hnd->handle/, (void \*)hnd->handle/g' src/util/u_gralloc/u_gralloc_fallback.c || true
sed -i -E 's/([a-z_]+)->handle->/((const native_handle_t *)\1->handle)->/g' src/vulkan/runtime/vk_android.c || true

# 5. Toolchain & Snapdragon 8 Gen 3 flags
#    8 Gen 3 cluster = 1x Cortex-X4 + 5x Cortex-A720 + 2x Cortex-A520 (all ARMv9.2-A).
#    -march=armv8.6-a+fp16 is valid on all 8 cores; -mtune=cortex-x4 tunes scheduling for the prime core.
#    Strict IEEE FP preserved (no -ffast-math) for Peanuts Native shader/depth accuracy.
mkdir -p "${WORKDIR}/bin"
ln -sf "${NDK_BIN}/clang" "${WORKDIR}/bin/cc"
ln -sf "${NDK_BIN}/clang++" "${WORKDIR}/bin/c++"
export PATH="${WORKDIR}/bin:${NDK_BIN}:${PATH}"

COMMON_FLAGS="-D__ANDROID__ -O3 -march=armv8.6-a+fp16 -mtune=cortex-x4 -fno-plt -fno-semantic-interposition -fomit-frame-pointer -ffunction-sections -fdata-sections -flto=full -Wno-error -Wno-deprecated-declarations -Wno-incompatible-pointer-types-discards-qualifiers -Wno-incompatible-pointer-types"
export CFLAGS="${COMMON_FLAGS}"
export CXXFLAGS="${COMMON_FLAGS}"
export LDFLAGS="-fuse-ld=lld -flto=full -Wl,-O3,--icf=safe,--gc-sections"

cat <<CROSS > android-aarch64.txt
[binaries]
ar = '${NDK_BIN}/llvm-ar'
c = ['ccache', '${NDK_BIN}/aarch64-linux-android${SDK_VER}-clang']
cpp = ['ccache', '${NDK_BIN}/aarch64-linux-android${SDK_VER}-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments']
c_ld = '${NDK_BIN}/ld.lld'
cpp_ld = '${NDK_BIN}/ld.lld'
strip = '${NDK_BIN}/llvm-strip'
pkg-config = ['env', 'PKG_CONFIG_LIBDIR=${NDK_BIN}/pkg-config', '/usr/bin/pkg-config']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
CROSS

cat <<NATIVE > native.txt
[build_machine]
c = ['ccache', 'clang']
cpp = ['ccache', 'clang++']
ar = 'llvm-ar'
strip = 'llvm-strip'
c_ld = 'ld.lld'
cpp_ld = 'ld.lld'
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
  -Degl=disabled

ninja -C build-android-aarch64 install

SO_PATH="${STAGE_DIR}/lib/libvulkan_freedreno.so"
[ -f "${SO_PATH}" ] || { echo "ERROR: libvulkan_freedreno.so not built"; exit 1; }

# 6. Package flat Adrenotools ZIP verified against Peanuts DriverZip.java + GpuDriver.java
MESA_VER="$(tr -d '[:space:]' < VERSION)"
GITHASH="$(git rev-parse --short=10 HEAD)"
GITHASH_FULL="$(git rev-parse HEAD)"
VK_PATCH="$(grep -E '^#define VK_HEADER_VERSION ' include/vulkan/vulkan_core.h | awk '{print $3}' || true)"
DRIVER_VER="Vulkan 1.4.${VK_PATCH:-367}"
ZIP_NAME="Turnip-8Gen3-Peanuts-${MESA_VER}-${GITHASH}.zip"

OUT_STAGE="${WORKDIR}/pkg"
rm -rf "${OUT_STAGE}"
mkdir -p "${OUT_STAGE}"
cp "${SO_PATH}" "${OUT_STAGE}/libvulkan_freedreno.so"

cat <<META > "${OUT_STAGE}/meta.json"
{
  "schemaVersion": 1,
  "name": "Turnip-8Gen3-Peanuts-${GITHASH}",
  "description": "Mesa ${MESA_VER} (${GITHASH_FULL}). Snapdragon 8 Gen 3 (ARMv9.2-A, tune=cortex-x4, O3, FullLTO, KGSL-only, ndebug).",
  "author": "Alliance-Sky",
  "packageVersion": "1",
  "vendor": "Mesa",
  "driverVersion": "${DRIVER_VER}",
  "minApi": 33,
  "libraryName": "libvulkan_freedreno.so"
}
META

# Validate meta.json is well-formed UTF-8 JSON and matches Peanuts DriverZip checks
python3 - <<PY
import json, os, re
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

(cd "${OUT_STAGE}" && zip -q -j "${WORKDIR}/${ZIP_NAME}" libvulkan_freedreno.so meta.json)
echo "Built: ${WORKDIR}/${ZIP_NAME}"
