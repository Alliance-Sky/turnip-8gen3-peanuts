# Turnip for Peanuts Native

Automated Adrenotools Turnip Vulkan driver builds tuned specifically for **Peanuts Native** on Qualcomm Adreno GPUs (`DriverZip` / `GpuDriver` / `libadrenotools`).

## Peanuts Native Tunings
- **Default Mesa ref:** `2648b2059f` (`Turnip 27.0.0-R2`, verified clean on Adreno 7xx in Peanuts Native `KnownDrivers.java`) + 25 audited upstream Turnip/ir3 stability, perf & occlusion-query cherry-picks
- **Adreno 7xx GPU clock floor fix:** Adds `KGSL_CONTEXT_PWR_CONSTRAINT` (with fallback) in `kgsl_submitqueue_new()` so Peanuts Native's `DM_VK_GPU_FLOOR` (`KGSL_PROP_PWR_CONSTRAINT`) actually raises GPU clocks on Gen 7 hwsched kernels (Snapdragon 8 Gen 2 / 8 Gen 3 / 8s Gen 3 / 7 Gen 3) without root
- **CPU & LTO flags:** `-O3 -march=armv8.2-a+fp16+dotprod -mtune=cortex-x4 -fno-plt -fno-semantic-interposition -fomit-frame-pointer -flto=full -Wl,-O3,--lto-O3,--icf=safe,--gc-sections,--as-needed` (crash-free across Snapdragon 865/888/7/7s/8s/8 Gen 1–3/8 Elite; strict IEEE FP preserved)
- **Meson:** Vulkan-only KGSL (`-Dbuildtype=release -Db_ndebug=true -Dstrip=true -Dvulkan-drivers=freedreno -Dfreedreno-kmds=kgsl`, with GL/GLES/EGL/GLX/GBM/LLVM/Perfetto/gpuvis/libunwind/valgrind/tests disabled; `SDK_VER=33` / `minApi: 33`)
- **Verification & Packaging:** Checks `HMI` (Android Vulkan HAL) export, `DT_NEEDED` deps, and `meta.json` before creating flat Adrenotools ZIPs
- **Release Variants:**
  - `Turnip-8Gen3-Peanuts-*.zip`: Standard build for Adreno 6xx / 7xx & 830 (`-march=armv8.2-a+fp16+dotprod -mtune=cortex-x4`, API 33)
  - `Turnip-A810-825-Peanuts-*.zip`: Exclusively tuned for Adreno 810/812/825 — SD 7s Gen 3, 7s Gen 4, 6 Gen 4, 8s Gen 4 (`-march=armv8.6-a+fp16+dotprod -mtune=cortex-a720`, API 34, KGSL chip IDs + Mesa `main` VPC buffer sizes)

## Usage
1. Go to **Actions → Build Turnip 8 Gen 3 (Peanuts Native) → Run workflow**.
2. Download the `.zip` from the GitHub Release (or workflow artifact).
3. In **Peanuts Native**: **Settings → GPU driver → Install… → Pick a zip…** and select the downloaded `.zip`.
