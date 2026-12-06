# Turnip 8 Gen 3 for Peanuts Native

Automated Adrenotools Turnip Vulkan driver builds tuned for **Snapdragon 8 Gen 3 (Adreno 750)** and verified compatible with **Peanuts Native**'s `DriverZip` / `GpuDriver` / `libadrenotools` loader.

## Build Details
- **Default Mesa ref:** `2648b2059f` (`Turnip 27.0.0-R2`, verified clean on Adreno 7xx in Peanuts Native `KnownDrivers.java`) + 9 upstream Turnip/ir3 perf & occlusion-query cherry-picks
- **CPU flags:** `-O3 -march=armv8.2-a+fp16+dotprod -mtune=cortex-x4 -fno-plt -fno-semantic-interposition -fomit-frame-pointer -flto=full` (safe across Snapdragon 865/888/7/7s/8s/8 Gen 1–3/8 Elite CPUs; strict IEEE FP preserved)
- **Meson:** `-Dbuildtype=release -Db_ndebug=true -Dstrip=true -Dvulkan-drivers=freedreno -Dfreedreno-kmds=kgsl` (`SDK_VER=33` / `minApi: 33`)
- **Packaging:** Flat Adrenotools ZIP (`meta.json` + `libvulkan_freedreno.so`)

## Usage
1. Go to **Actions → Build Turnip 8 Gen 3 (Peanuts Native) → Run workflow**.
2. Download the `.zip` from the GitHub Release (or workflow artifact).
3. In **Peanuts Native**: **Settings → GPU driver → Install… → Pick a zip…** and select the downloaded `.zip`.
