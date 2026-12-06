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
      # Additional 6 audited A8xx-safe ir3/tu perf & stability cherry-picks
      3fb7bed41  # ir3: run late algebraic to a fixed point in ir3_context_init
      1887da10a  # tu: Fix inverted variable-descriptor check in can_speculate_descriptor_load
      8a494f248  # tu: Emit pending flushes when ending a command buffer in a s/r chain
      6d98187b1  # tu: Skip zero sized inline uniform blocks
      78fd465ce  # tu: Clear unused SP_xS_BASEs
      73334330d  # ir3: do not force the doubled threadsize for a variable workgroup size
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

    # Audited Gen8 community stability fixes (Banners-Turnip / StevenMXZ / WinNative):
    # 1) Keep a8xx_base supports_double_threadsize=False (fixes 660/660 A830 subgroup compute fails)
    # 2) Emit GRAS_LRZ_COLOR_COMP_MASK in A8xx blend state (LRZ color-mask correctness)
    # 3) Fetch A8xx IB command streams through a KGSL VBO alias (prevents random A8xx GPU hangs)
    python3 - <<'PY'
from pathlib import Path

# 1) a8xx_base supports_double_threadsize = False
p_dev = Path("src/freedreno/common/freedreno_devices.py")
s_dev = p_dev.read_text(encoding="utf-8")
a = s_dev.find("a8xx_base = GPUProps(")
b = s_dev.find("\na8xx_base_raw_magic_regs", a)
assert a >= 0 and b >= 0, "a8xx_base block not found"
blk = s_dev[a:b]
assert blk.count("supports_double_threadsize = True,") == 1, "supports_double_threadsize anchor mismatch"
s_dev = s_dev[:a] + blk.replace("supports_double_threadsize = True,", "supports_double_threadsize = False,", 1) + s_dev[b:]
compile(s_dev, str(p_dev), "exec")
p_dev.write_text(s_dev, encoding="utf-8")
print("Patched (Gen8): a8xx_base supports_double_threadsize = False")

# 2) A8XX GRAS_LRZ_COLOR_COMP_MASK in tu_pipeline.cc
p_pipe = Path("src/freedreno/vulkan/tu_pipeline.cc")
s_pipe = p_pipe.read_text(encoding="utf-8")
edits = [
    (
        "      MAX2(cb->attachment_count, 1) : cb->attachment_count;\n"
        "   return 8 + 5 * num_rts;\n",
        "      MAX2(cb->attachment_count, 1) : cb->attachment_count;\n"
        "   return 8 + (CHIP >= A8XX ? 2 : 0) + 5 * num_rts;\n",
    ),
    (
        "   unsigned num_remapped_rts = 0;\n"
        "   for (unsigned i = 0; i < num_rts; i++) {\n",
        "   unsigned num_remapped_rts = 0;\n"
        "   uint32_t lrz_color_comp_mask = 0;\n"
        "   for (unsigned i = 0; i < num_rts; i++) {\n",
    ),
    (
        "      if ((cb->color_write_enables & (1u << i)) && i < cb->attachment_count) {\n"
        "         const enum a3xx_rb_blend_opcode color_op",
        "      if ((cb->color_write_enables & (1u << i)) && i < cb->attachment_count) {\n"
        "         if (CHIP >= A8XX && remapped_idx < 8)\n"
        "            lrz_color_comp_mask |= (att->write_mask & 0xf) << (remapped_idx * 4);\n"
        "         const enum a3xx_rb_blend_opcode color_op",
    ),
    (
        "   tu_cs_emit_regs(cs, A6XX_RB_PS_MRT_CNTL(.mrt = num_remapped_rts));\n"
        "}\n",
        "   tu_cs_emit_regs(cs, A6XX_RB_PS_MRT_CNTL(.mrt = num_remapped_rts));\n"
        "   if (CHIP >= A8XX)\n"
        "      tu_cs_emit_regs(cs, GRAS_LRZ_COLOR_COMP_MASK(CHIP, .dword = lrz_color_comp_mask));\n"
        "}\n",
    ),
]
for old, new in edits:
    assert s_pipe.count(old) == 1, f"GRAS_LRZ_COLOR_COMP_MASK anchor not unique: {old[:50]}"
    s_pipe = s_pipe.replace(old, new, 1)
p_pipe.write_text(s_pipe, encoding="utf-8")
print("Patched (Gen8): A8XX GRAS_LRZ_COLOR_COMP_MASK in tu_pipeline.cc")
PY

    echo "Applying (Gen8) KGSL VBO alias for A8xx command streams (prevents IB-free GPU hangs)..."
    git apply <<'A8XX_VBO_PATCH'
diff --git a/src/freedreno/vulkan/tu_knl.h b/src/freedreno/vulkan/tu_knl.h
index 27f035ff..6e72ffab 100644
--- a/src/freedreno/vulkan/tu_knl.h
+++ b/src/freedreno/vulkan/tu_knl.h
@@ -57,6 +57,9 @@ struct tu_bo {
     * export file descriptor.
     */
    int shared_fd;
+
+   /* Virtual BO the GPU accesses this BO through, or 0 if none. */
+   uint32_t alias_handle;
 #endif
 
    bool implicit_sync : 1;
diff --git a/src/freedreno/vulkan/tu_knl_kgsl.cc b/src/freedreno/vulkan/tu_knl_kgsl.cc
index a9998073..d76a9f9d 100644
--- a/src/freedreno/vulkan/tu_knl_kgsl.cc
+++ b/src/freedreno/vulkan/tu_knl_kgsl.cc
@@ -295,6 +295,95 @@ kgsl_align_flag(uint64_t align)
    return 0;
 }
 
+/* On A8XX, freeing IB memory with a plain GPUMEM_FREE_ID leads to GPU hangs,
+ * even when the GPU is idle. Fetching IBs through a virtual BO alias whose
+ * range is unbound before the memory is freed avoids them.
+ */
+static bool
+kgsl_bo_needs_alias(struct tu_device *dev, enum tu_bo_alloc_flags flags)
+{
+   return (flags & TU_BO_ALLOC_NO_32B_ROLLOVER) &&
+          dev->physical_device->has_sparse &&
+          dev->physical_device->info->chip >= A8XX;
+}
+
+static VkResult
+kgsl_bo_create_alias(struct tu_device *dev, struct tu_bo *bo, uint64_t align)
+{
+   int fd = dev->physical_device->local_fd;
+
+   struct kgsl_gpuobj_alloc alloc = {
+      .size = bo->size,
+      .flags = KGSL_MEMFLAGS_VBO | KGSL_MEMFLAGS_VBO_NO_MAP_ZERO |
+               kgsl_align_flag(align),
+   };
+
+   if (safe_ioctl(fd, IOCTL_KGSL_GPUOBJ_ALLOC, &alloc)) {
+      return vk_errorf(dev, VK_ERROR_OUT_OF_DEVICE_MEMORY,
+                       "GPUOBJ_ALLOC failed (%s)", strerror(errno));
+   }
+
+   struct kgsl_gpumem_get_info info = {
+      .id = alloc.id,
+   };
+
+   struct kgsl_gpumem_bind_range range = {
+      .length = bo->size,
+      .child_id = bo->gem_handle,
+      .op = KGSL_GPUMEM_RANGE_OP_BIND,
+   };
+
+   struct kgsl_gpumem_bind_ranges bind = {
+      .ranges = (uint64_t)(uintptr_t)&range,
+      .ranges_nents = 1,
+      .ranges_size = sizeof(range),
+      .id = alloc.id,
+   };
+
+   if (safe_ioctl(fd, IOCTL_KGSL_GPUMEM_GET_INFO, &info) ||
+       safe_ioctl(fd, IOCTL_KGSL_GPUMEM_BIND_RANGES, &bind)) {
+      VkResult result =
+         vk_errorf(dev, VK_ERROR_OUT_OF_DEVICE_MEMORY,
+                   "binding IB alias failed (%s)", strerror(errno));
+
+      struct kgsl_gpumem_free_id req = {
+         .id = alloc.id,
+      };
+      safe_ioctl(fd, IOCTL_KGSL_GPUMEM_FREE_ID, &req);
+      return result;
+   }
+
+   bo->alias_handle = alloc.id;
+   bo->iova = info.gpuaddr;
+   return VK_SUCCESS;
+}
+
+static void
+kgsl_bo_destroy_alias(struct tu_device *dev, struct tu_bo *bo)
+{
+   int fd = dev->physical_device->local_fd;
+
+   struct kgsl_gpumem_bind_range range = {
+      .length = bo->size,
+      .child_id = bo->gem_handle,
+      .op = KGSL_GPUMEM_RANGE_OP_UNBIND,
+   };
+
+   struct kgsl_gpumem_bind_ranges unbind = {
+      .ranges = (uint64_t)(uintptr_t)&range,
+      .ranges_nents = 1,
+      .ranges_size = sizeof(range),
+      .id = bo->alias_handle,
+   };
+
+   safe_ioctl(fd, IOCTL_KGSL_GPUMEM_BIND_RANGES, &unbind);
+
+   struct kgsl_gpumem_free_id req = {
+      .id = bo->alias_handle,
+   };
+   safe_ioctl(fd, IOCTL_KGSL_GPUMEM_FREE_ID, &req);
+}
+
 static VkResult
 kgsl_bo_init(struct tu_device *dev,
              struct vk_object_base *base,
@@ -386,6 +475,10 @@ kgsl_bo_init(struct tu_device *dev,
       result = kgsl_sparse_vma_map(dev, lazy_vma, bo, 0);
    } else if (flags & TU_BO_ALLOC_REPLAYABLE) {
       result = kgsl_bo_user_map(dev, bo, client_iova);
+   } else if (kgsl_bo_needs_alias(dev, flags)) {
+      result = kgsl_bo_create_alias(dev, bo, align);
+      if (result != VK_SUCCESS)
+         kgsl_bo_finish(dev, bo);
    }
 
    if (result != VK_SUCCESS)
@@ -522,6 +615,9 @@ kgsl_bo_finish(struct tu_device *dev, struct tu_bo *bo)
 
    TU_RMV(bo_destroy, dev, bo);
 
+   if (bo->alias_handle)
+      kgsl_bo_destroy_alias(dev, bo);
+
    struct kgsl_gpumem_free_id req = {
       .id = bo->gem_handle
    };
A8XX_VBO_PATCH
    echo "Applying (Gen8) KGSL retired A8xx IB storage cache (StevenMXZ v39 0006)..."
    git apply <<'A8XX_IB_CACHE_PATCH'
--- a/src/freedreno/vulkan/tu_knl_kgsl.cc
+++ b/src/freedreno/vulkan/tu_knl_kgsl.cc
@@ -384,6 +384,89 @@
    safe_ioctl(fd, IOCTL_KGSL_GPUMEM_FREE_ID, &req);
 }
 
+/* Repeatedly unbinding/freeing A8XX IB storage can invalidate the GPU context
+ * during gameplay even with virtual aliases. Reuse retired storage instead.
+ * This does not extend command-buffer execution lifetimes: only BOs whose last
+ * reference has been dropped enter the cache, just like the suballocator cache.
+ *
+ * Limit idle storage to 256 MiB; live BOs remain outside this cache. Entries own
+ * raw kernel objects, not bo_map pointers, so device-init error cleanup is safe.
+ */
+#define KGSL_IB_CACHE_MAX_BYTES (256ull * 1024 * 1024)
+struct kgsl_ib_cache_entry {
+   struct kgsl_ib_cache_entry *next;
+   uint32_t handle, alias, flags;
+   uint64_t size, iova, requested_size;
+};
+
+struct kgsl_ib_cache {
+   mtx_t mutex;
+   struct kgsl_ib_cache_entry *head;
+   uint64_t bytes;
+   uint32_t hits;
+};
+
+static bool
+kgsl_ib_cache_take(struct tu_device *dev, uint64_t size, uint64_t align,
+                   uint32_t flags, struct kgsl_ib_cache_entry *out)
+{
+   struct kgsl_ib_cache *cache = dev->kgsl_ib_cache;
+   if (!cache)
+      return false;
+   mtx_lock(&cache->mutex);
+   struct kgsl_ib_cache_entry **link = &cache->head;
+   while (*link) {
+      struct kgsl_ib_cache_entry *entry = *link;
+      if (entry->requested_size == size && entry->flags == flags &&
+          (!align || entry->iova % align == 0)) {
+         *link = entry->next;
+         cache->bytes -= entry->size;
+         *out = *entry;
+         free(entry);
+         if ((cache->hits++ % 1024) == 0)
+            mesa_logd("KGSL IB cache: reuses=%u idle_KiB=%llu",
+                      cache->hits, (unsigned long long)(cache->bytes / 1024));
+         mtx_unlock(&cache->mutex);
+         return true;
+      }
+      link = &entry->next;
+   }
+   mtx_unlock(&cache->mutex);
+   return false;
+}
+
+static bool
+kgsl_ib_cache_put(struct tu_device *dev, struct tu_bo *bo)
+{
+   struct kgsl_ib_cache *cache = dev->kgsl_ib_cache;
+   if (!cache || !bo->alias_handle)
+      return false;
+   struct kgsl_ib_cache_entry *entry = (struct kgsl_ib_cache_entry *)malloc(sizeof(*entry));
+   if (!entry)
+      return false;
+   mtx_lock(&cache->mutex);
+   if (cache->bytes + bo->size > KGSL_IB_CACHE_MAX_BYTES) {
+      mtx_unlock(&cache->mutex);
+      free(entry);
+      return false;
+   }
+   *entry = (struct kgsl_ib_cache_entry) {
+      .next = cache->head,
+      .handle = bo->gem_handle,
+      .alias = bo->alias_handle,
+      .flags = bo->kgsl_alloc_flags,
+      .size = bo->size,
+      .iova = bo->iova,
+      .requested_size = bo->kgsl_alloc_size,
+   };
+   /* Clear the sparse-array slot before publishing it to another thread. */
+   memset(bo, 0, sizeof(*bo));
+   cache->head = entry;
+   cache->bytes += entry->size;
+   mtx_unlock(&cache->mutex);
+   return true;
+}
+
 static VkResult
 kgsl_bo_init(struct tu_device *dev,
              struct vk_object_base *base,
@@ -445,10 +528,21 @@
    if (flags & TU_BO_ALLOC_NO_32B_ROLLOVER)
       req.flags |= KGSL_MEMFLAGS_FORCE_32BIT;
 
-   int ret;
-
-   ret = safe_ioctl(dev->physical_device->local_fd,
-                    IOCTL_KGSL_GPUMEM_ALLOC_ID, &req);
+   /* KGSL may normalize returned flags; key by the original request. */
+   const uint32_t requested_flags = req.flags;
+   struct kgsl_ib_cache_entry cached = {};
+   bool reused = !lazy_vma && !(flags & TU_BO_ALLOC_REPLAYABLE) &&
+      kgsl_bo_needs_alias(dev, flags) &&
+      kgsl_ib_cache_take(dev, size, align, req.flags, &cached);
+   int ret = 0;
+   if (reused) {
+      req.id = cached.handle;
+      req.mmapsize = cached.size;
+      req.gpuaddr = cached.iova;
+   } else {
+      ret = safe_ioctl(dev->physical_device->local_fd,
+                       IOCTL_KGSL_GPUMEM_ALLOC_ID, &req);
+   }
    if (ret) {
       return vk_errorf(dev, VK_ERROR_OUT_OF_DEVICE_MEMORY,
                        "GPUMEM_ALLOC_ID failed (%s)", strerror(errno));
@@ -464,6 +558,9 @@
       .name = tu_debug_bos_add(dev, req.mmapsize, name),
       .refcnt = 1,
       .shared_fd = -1,
+      .alias_handle = cached.alias,
+      .kgsl_alloc_flags = requested_flags,
+      .kgsl_alloc_size = size,
       .base = base,
    };
 
@@ -475,7 +572,7 @@
       result = kgsl_sparse_vma_map(dev, lazy_vma, bo, 0);
    } else if (flags & TU_BO_ALLOC_REPLAYABLE) {
       result = kgsl_bo_user_map(dev, bo, client_iova);
-   } else if (kgsl_bo_needs_alias(dev, flags)) {
+   } else if (!reused && kgsl_bo_needs_alias(dev, flags)) {
       result = kgsl_bo_create_alias(dev, bo, align);
       if (result != VK_SUCCESS)
          kgsl_bo_finish(dev, bo);
@@ -614,6 +711,9 @@
       close(bo->shared_fd);
 
    TU_RMV(bo_destroy, dev, bo);
+
+   if (kgsl_ib_cache_put(dev, bo))
+      return;
 
    if (bo->alias_handle)
       kgsl_bo_destroy_alias(dev, bo);
@@ -1865,13 +1965,42 @@
 kgsl_device_init(struct tu_device *dev)
 {
    dev->fd = dev->physical_device->local_fd;
+   if (dev->physical_device->info->chip >= A8XX &&
+       dev->physical_device->has_sparse &&
+       debug_get_bool_option("TU_KGSL_IB_CACHE", true)) {
+      dev->kgsl_ib_cache = (struct kgsl_ib_cache *)calloc(1, sizeof(struct kgsl_ib_cache));
+      if (!dev->kgsl_ib_cache)
+         return vk_error(dev, VK_ERROR_OUT_OF_HOST_MEMORY);
+      if (mtx_init(&dev->kgsl_ib_cache->mutex, mtx_plain) != thrd_success) {
+         free(dev->kgsl_ib_cache);
+         dev->kgsl_ib_cache = NULL;
+         return vk_error(dev, VK_ERROR_OUT_OF_HOST_MEMORY);
+      }
+   }
    return VK_SUCCESS;
 }
 
 static void
 kgsl_device_finish(struct tu_device *dev)
 {
-   /* No-op */
+   struct kgsl_ib_cache *cache = dev->kgsl_ib_cache;
+   if (!cache)
+      return;
+   for (struct kgsl_ib_cache_entry *entry = cache->head; entry;) {
+      struct kgsl_ib_cache_entry *next = entry->next;
+      struct tu_bo bo = {};
+      bo.gem_handle = entry->handle;
+      bo.alias_handle = entry->alias;
+      bo.size = entry->size;
+      kgsl_bo_destroy_alias(dev, &bo);
+      struct kgsl_gpumem_free_id req = { .id = entry->handle };
+      safe_ioctl(dev->physical_device->local_fd, IOCTL_KGSL_GPUMEM_FREE_ID, &req);
+      free(entry);
+      entry = next;
+   }
+   mtx_destroy(&cache->mutex);
+   free(cache);
+   dev->kgsl_ib_cache = NULL;
 }
 
 static int
--- a/src/freedreno/vulkan/tu_knl.h
+++ b/src/freedreno/vulkan/tu_knl.h
@@ -60,6 +60,8 @@
 
    /* Virtual BO the GPU accesses this BO through, or 0 if none. */
    uint32_t alias_handle;
+   uint32_t kgsl_alloc_flags;
+   uint64_t kgsl_alloc_size;
 #endif
 
    bool implicit_sync : 1;
--- a/src/freedreno/vulkan/tu_device.h
+++ b/src/freedreno/vulkan/tu_device.h
@@ -360,6 +360,10 @@
     */
    struct tu_suballocator kgsl_profiling_suballoc;
    mtx_t kgsl_profiling_mutex;
+
+#ifdef TU_HAS_KGSL
+   struct kgsl_ib_cache *kgsl_ib_cache;
+#endif
 
    /* VkEvent BO suballocator.  Synchronized by event_mutex.
     */
A8XX_IB_CACHE_PATCH
    CHERRY_NOTE=" Gen8 (turnip/gen8: Adreno 810/812/825/829/830/840) +71 audited tu/kgsl/a8xx/ir3 perf/stability patches +KGSL pwr-constraint."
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

    # Audited A6xx/A7xx perf & stability fixes (Mesa MR 46926 / Banners-Turnip / StevenMXZ / WinNative):
    # 1) Mesa MR 46926: narrow A630/A650 D32S8 LATE_Z workaround to stencil_test_enable (recovers A6xx perf)
    # 2) Android FD740: enable_tp_ubwc_flag_hint=true (prevents UBWC UI/texture glitches on 8 Gen 2 / A740)
    # 3) A7xx gen1 (A720/A725/A730): disable has_early_preamble & has_scalar_predicates (prevents hangs/glitches)
    python3 - <<'PY'
import re
from pathlib import Path

# 1) Mesa MR 46926 (A6xx D32S8 LATE_Z narrowing)
p_cmd = Path("src/freedreno/vulkan/tu_cmd_buffer.cc")
s_cmd = p_cmd.read_text(encoding="utf-8")
old_z = (
    "   /* A630/A650 hangs with this combination of states. */\n"
    "   if (CHIP == A6XX && zmode == A6XX_EARLY_Z_LATE_Z && depth_format == VK_FORMAT_D32_SFLOAT_S8_UINT &&\n"
    "       fs_kill_fragments)\n"
    "      zmode = A6XX_LATE_Z;\n"
)
new_z = (
    "   /* A630/A650 hangs with this combination of states (Mesa MR 46926: only with stencil test on). */\n"
    "   if (CHIP == A6XX && zmode == A6XX_EARLY_Z_LATE_Z && depth_format == VK_FORMAT_D32_SFLOAT_S8_UINT &&\n"
    "       fs_kill_fragments && stencil_test_enable)\n"
    "      zmode = A6XX_LATE_Z;\n"
)
assert s_cmd.count(old_z) == 1, "MR 46926 anchor not found in tu_cmd_buffer.cc"
p_cmd.write_text(s_cmd.replace(old_z, new_z, 1), encoding="utf-8")
print("Patched (A6xx): Mesa MR 46926 D32S8 LATE_Z narrowing")

# 2) Android FD740 UBWC flag hint
p_tu = Path("src/freedreno/vulkan/tu_device.cc")
s_tu = p_tu.read_text(encoding="utf-8")
old_ubwc = (
    "      device->dev_info = info;\n"
    "      device->info = &device->dev_info;\n"
)
new_ubwc = (
    "      device->dev_info = info;\n"
    "      device->info = &device->dev_info;\n"
    "\n"
    "#if DETECT_OS_ANDROID\n"
    "      /* FD740v3 already enables the hint in the Mesa device table. */\n"
    "      if (strcmp(fd_name, \"FD740\") == 0)\n"
    "         device->dev_info.props.enable_tp_ubwc_flag_hint = true;\n"
    "#endif\n"
)
assert s_tu.count(old_ubwc) == 1, "FD740 UBWC hint anchor not found in tu_device.cc"
p_tu.write_text(s_tu.replace(old_ubwc, new_ubwc, 1), encoding="utf-8")
print("Patched (A740): Android FD740 enable_tp_ubwc_flag_hint")

# 3) A7xx gen1 (A720/A725/A730) quirks
p_devs = Path("src/freedreno/common/freedreno_devices.py")
s_devs = p_devs.read_text(encoding="utf-8")
m = re.search(r"^a7xx_gen1 = GPUProps\(\n((?:[ \t]+.*\n|\n)*?)^[ \t]*\)", s_devs, re.M)
assert m, "a7xx_gen1 block not found in freedreno_devices.py"
body = m.group(1)
for key in ("has_early_preamble", "has_scalar_predicates"):
    rx = re.compile(rf"^([ \t]*{key}[ \t]*=[ \t]*)\w+", re.M)
    if rx.search(body):
        body = rx.sub(r"\g<1>False", body, count=1)
    else:
        body += f"        {key} = False,\n"
s_devs = s_devs[:m.start(1)] + body + s_devs[m.end(1):]
compile(s_devs, str(p_devs), "exec")
p_devs.write_text(s_devs, encoding="utf-8")
print("Patched (A7xx gen1): disabled has_early_preamble & has_scalar_predicates")
PY
    CHERRY_NOTE=" +63 audited tu/ir3/a6xx/a7xx perf/stability patches +KGSL pwr-constraint."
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