/*********************************************************
* T850 Engine — Vulkan Backend
*
* VulkanDriver.h: Umbrella header — includes all Vulkan classes
*********************************************************/

#ifndef T800_VULKANDRIVER_H
#define T800_VULKANDRIVER_H

#include <Config.h>

#if defined(OS_WINDOWS) || defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)

// Include all per-class headers
#include <video/vulkan/VulkanVertexBuffer.h>
#include <video/vulkan/VulkanIndexBuffer.h>
#include <video/vulkan/VulkanConstantBuffer.h>
#include <video/vulkan/VulkanTexture.h>
#include <video/vulkan/VulkanRT.h>
#include <video/vulkan/VulkanShader.h>
#include <video/vulkan/VulkanDeviceContext.h>
#include <video/vulkan/VulkanDevice.h>
#include <video/vulkan/VulkanPipelineKey.h>
#include <video/vulkan/VulkanUtils.h>

#if defined(OS_WINDOWS)
#define VK_USE_PLATFORM_WIN32_KHR
#elif defined(OS_ANDROID)
#define VK_USE_PLATFORM_ANDROID_KHR
#endif
#include <vulkan/vulkan.h>
#if __has_include(<vma/vk_mem_alloc.h>)
#include <vma/vk_mem_alloc.h>
#else
#include <vk_mem_alloc.h>
#endif
#include <video/vulkan/VulkanCompute.h>

#include <unordered_map>
#include <string>
#include <vector>
#include <cstdint>
#include <functional>
#include <utility>

namespace t850 {

  // ══════════════════════════════════════════════════════
  //  Vulkan Driver — the main backend
  // ══════════════════════════════════════════════════════
  class VulkanDriver : public BaseDriver {
  public:
    static constexpr uint32_t kBackBufferCount = 3;  // swapchain images / max frame slots
    static constexpr uint32_t kFramesInFlight = 2;

    VulkanDriver() { m_currentAPI = GraphicsApi::VULKAN; }
    const char* ApiTag() const override { return "vulkan"; }
    uint32_t FramesInFlight() const override { return m_framesInFlight; }
    bool SupportsComputeShaders() const override { return m_supportsComputeShaders; }
    // Physical device's maxPerStageDescriptorStorageBuffers (spec minimum
    // 4); queried lazily, BaseDriver floor until a device is selected.
    uint32_t MaxComputeStorageBuffersPerStage() const override;
    bool SupportsComputeTextures() const override { return m_supportsComputeTextures; }
    bool SupportsComputeTextures3D() const override { return m_supportsComputeTextures; }
    bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                        uint32_t storageTextures) const override {
      if (m_physicalDevice == VK_NULL_HANDLE) return false;
      VkPhysicalDeviceProperties properties{};
      vkGetPhysicalDeviceProperties(m_physicalDevice, &properties);
      return readOnlyBuffers + readWriteBuffers <= properties.limits.maxPerStageDescriptorStorageBuffers &&
             storageTextures <= properties.limits.maxPerStageDescriptorStorageImages;
    }
    bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const override {
      if (m_physicalDevice == VK_NULL_HANDLE) return false;
      VkPhysicalDeviceProperties properties{};
      vkGetPhysicalDeviceProperties(m_physicalDevice, &properties);
      const uint64_t threads = static_cast<uint64_t>(x) * y * z;
      return x > 0u && y > 0u && z > 0u &&
             threads <= properties.limits.maxComputeWorkGroupInvocations &&
             x <= properties.limits.maxComputeWorkGroupSize[0] &&
             y <= properties.limits.maxComputeWorkGroupSize[1] &&
             z <= properties.limits.maxComputeWorkGroupSize[2];
    }
    int SurfaceColorFormat() const override {
      if (m_swapChainFormat == VK_FORMAT_R8G8B8A8_UNORM) return BaseRT::RGBA8;
      if (m_swapChainFormat == VK_FORMAT_B8G8R8A8_UNORM) return BaseRT::BGRA8;
      return BaseRT::NOTHING;
    }

    // ── BaseDriver pure virtuals ──
    void InitDriver() override;
    void CreateSurfaces() override;
    void DestroySurfaces() override;
    void Update() override;
    void DestroyDriver() override;
    void SetWindow(void* window) override;
    void SetDimensions(int w, int h) override;
    void Clear() override;
    void ClearWithColor(float r, float g, float b, float a) override;
    void ClearBackbufferWithColor(float r, float g, float b, float a) override;
    void SwapBuffers() override;
    void CompleteFrame(FrameCompletionMode mode = FrameCompletionMode::Present) override;
    void SetBlendState(BlendStates state) override;
    void SetDepthStencilState(DepthStencilStates state) override;
    void SetCullFace(FaceCulling state) override;
    void PopRT() override;
    void SaveScreenshot(std::string path) override;
    void SaveRTToFile(int rtID, int attachment, std::string path) override;
    bool ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) override;
    bool ResizeSwapchain(int newW, int newH) override;
#ifdef T850_RENDER_TRACE
    void RefreshTracePendingRenderState() override;
#endif

    // ── Vulkan-specific overrides ──
    void WaitForFrameSlot() override;
    void BeginFrame(FrameTargetMode target = FrameTargetMode::Swapchain) override;
    void EndFrame() override;
    void WaitForGPU() override;
    void FlushGPUResources() override;
    void RetireComputeResource(std::function<void()> release);
    void BeginResourceUploadBatch() override;
    void EndResourceUploadBatch() override;
    bool IsResourceUploadBatchActive() const override { return m_uploadBatchDepth > 0; }
    void RetireBuffer(Buffer* buffer) override;
    void BuildPipelineObjects() override;
    void SetViewport(float x, float y, float w, float h) override;
    void SetScissorRect(int x, int y, int w, int h) override;
    std::unique_ptr<ComputePipeline> CreateComputePipeline(const ComputePipelineDesc& desc) override;
    std::unique_ptr<ComputeBuffer> CreateComputeBuffer(const ComputeBufferDesc& desc,
                              const void* initialData = nullptr) override;
    std::unique_ptr<ComputeTexture3D> CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                              const void* initialData = nullptr) override;
    bool DispatchCompute(ComputePipeline& pipeline, const std::vector<ComputeBindingDesc>& bindings,
               uint32_t groupCountX, uint32_t groupCountY, uint32_t groupCountZ) override;
    bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) override;
    // W-04 step 5: copy into a host-visible staging slot recorded in the current frame and
    // deliver it only once that frame slot is waited for again (strict slot-waited rule).
    int RequestComputeReadback(ComputeBuffer& buffer, size_t byteCount) override;
    bool ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) override;

    // Closes a compute-owned offscreen frame when its descriptor pool is nearly
    // exhausted or it holds too many dispatches for one submit, waits for the GPU, and
    // lets the next BeginFrame() start a clean
    // pool generation. A headless dispatch loop never reaches CompleteFrame, so
    // BeginFrame() early-outs after the first dispatch and the pool is reset exactly
    // once - which exhausted it at step 109 of the 400-frame fluid self-test with
    // VK_ERROR_OUT_OF_POOL_MEMORY. Returns true when a recycle happened.
    bool RecycleOverflowingComputeFrame();

    // ── Accessors ──
    VkCommandBuffer    GetCmdBuffer() const { return m_commandBuffers[m_currentFrame]; }
    VkDevice           GetDevice() const { return m_device; }
    VmaAllocator       GetAllocator() const { return m_allocator; }
    VkPhysicalDevice   GetPhysicalDevice() const { return m_physicalDevice; }
    VkInstance          GetInstance() const { return m_instance; }
    // True when the device was created with VK_KHR_portability_subset (MoltenVK).
    // Shader module creation renames SPIR-V type names on such devices; all other
    // Vulkan drivers keep the original module words.
    bool                HasPortabilitySubset() const { return m_hasPortabilitySubset; }
    VkQueue            GetGraphicsQueue() const { return m_graphicsQueue; }
    uint32_t           GetGraphicsQueueFamily() const { return m_graphicsQueueFamily; }
    VkRenderPass       GetBackbufferRenderPass() const { return m_backbufferRenderPass; }
    VkCommandPool      GetTransientCommandPool() const { return m_transientCommandPool; }
    uint64_t GetCompletedGpuSubmissionSerial() const { return m_gpuCompletedSubmissionSerial; }

    // Transient command buffer helpers for one-shot GPU operations
    VkCommandBuffer GetTransientCommandBuffer();
    void SubmitTransientCommandBuffer(VkCommandBuffer cmd);
    VkCommandBuffer GetCurrentCommandBuffer() const { return m_commandBuffers[m_currentFrame]; }
    VkCommandBuffer GetResourceUploadCommandBuffer();
    void KeepResourceUploadBuffer(VkBuffer buffer, VmaAllocation alloc);

    // Defer cleanup of staging resources until frame completes
    void DeferCleanup(VkBuffer buffer, VmaAllocation alloc);

    DepthStencilStates GetCurrentDepthState() const { return m_currentDepth; }

    // PSO cache — lazy creation
    VkPipeline GetOrCreatePipeline(VulkanShader* shader, uint8_t numColorAttachments = 1,
                                   VkFormat colorFormat = VK_FORMAT_R8G8B8A8_UNORM,
                                   VkFormat depthFormat = VK_FORMAT_D32_SFLOAT);

    // Upload helper: stages data to GPU via a transient command buffer
    void UploadBufferData(VkBuffer dest, const void* data, VkDeviceSize dataSize);

    // Per-frame CB ring allocator: returns offset within the ring buffer with data copied
    VkDescriptorBufferInfo AllocateCBData(const void* data, uint32_t dataSize);

    // Rebind back buffer without depth (for GUI/overlay draws)
    void BindBackBufferNoDepth();

    // Descriptor set allocation from the per-frame pool
    VkDescriptorSet AllocateDescriptorSet(VkDescriptorSetLayout layout);

    // P4: per-frame cache of fully-written compute descriptor sets. The solver
    // re-dispatches the same pipeline with the same resources many times per frame (the
    // pressure solve alone 120 times), so recording the set once and rebinding it saves
    // the allocation and the vkUpdateDescriptorSets each time. Cleared with the pool,
    // because a reset invalidates every set allocated from it.
    VkDescriptorSet FindCachedComputeDescriptorSet(uint64_t key) const {
      const auto found = m_descriptorSetCache.find(key);
      return found == m_descriptorSetCache.end() ? VK_NULL_HANDLE : found->second;
    }
    void CacheComputeDescriptorSet(uint64_t key, VkDescriptorSet set) {
      m_descriptorSetCache[key] = set;
    }

    // Write pending CB + textures into a descriptor set and bind it
    void BindPendingDescriptors(VkCommandBuffer cmd, VulkanShader* shader);
    void ClearPendingTextureBinding(int slot) override {
      if (slot >= 0 && slot < VulkanShader::kMaxTextureSlots) {
        m_pendingTextures[slot] = PendingTextureBinding{};
      }
    }

    // Currently active render pass (backbuffer or RT)
    VkRenderPass GetCurrentRenderPass() const { return m_activeRenderPass; }
    void SetActiveRenderPass(VkRenderPass rp) { m_activeRenderPass = rp; }

    // Ensure the backbuffer render pass is active (for ImGui overlay rendering)
    void EnsureBackbufferRenderPass();
    // Acquires this frame's swap chain image if a compute dispatch opened the frame first.
    bool EnsureFrameSwapchainImage();
    void SetPrePresentOverlayCallback(std::function<void()> callback) override {
      if (!callback) {
        m_prePresentOverlayCallback = nullptr;
        return;
      }
      if (!m_prePresentOverlayCallback) {
        m_prePresentOverlayCallback = std::move(callback);
        return;
      }
      auto previous = std::move(m_prePresentOverlayCallback);
      m_prePresentOverlayCallback = [previous = std::move(previous), callback = std::move(callback)]() mutable {
        previous();
        callback();
      };
    }

    // Copy a rendered RT to the swapchain immediately before present. Used on
    // Android to avoid compositor-visible issues with the normal final quad.
    void SetLatePresentSource(int rtID, int attachment) override;
    bool SuspendWindowSurface() override;
    bool ResumeWindowSurface(void* nativeWindow, int newW, int newH) override;

    // End the currently active render pass (if any) — safe to call even when none is active
    bool EndRenderPassIfActive(VkCommandBuffer cmd) {
      if (m_renderPassActive) {
        vkCmdEndRenderPass(cmd);
        m_renderPassActive = false;
        m_activeRenderPass = VK_NULL_HANDLE;
        return true;
      }
      return false;
    }
    void SetRenderPassActive(bool active) { m_renderPassActive = active; }

    // Pending texture/CB bindings set by Texture::Set / CB::Set
    struct PendingTextureBinding {
      VkImageView imageView = VK_NULL_HANDLE;
      VkSampler   sampler   = VK_NULL_HANDLE;
      // Tracer-only: cached texture id + display name resolved at request time
      // so BindPendingDescriptors can emit a commit event correlating slot ->
      // texture id without a costly reverse lookup.
      int         tracerTexId = -1;
      char        tracerName[64] = {};
      char        tracerStage[4] = {};
      // Tracer-only: logical sampler signature id (built from TextBasicParams
      // by VulkanTexture::Set so cross-API trace diffs are meaningful).
      int         tracerSamplerId = -1;
    };
    PendingTextureBinding m_pendingTextures[VulkanShader::kMaxTextureSlots] = {};
    struct PendingConstantBufferBinding {
      VkDescriptorBufferInfo bufferInfo = {};
      int tracerId = -1;
    };
    PendingConstantBufferBinding m_pendingCBs[VulkanShader::kMaxCBufferSlots] = {};
    bool m_cbDirty = false;

    // Allocate vertex data from the per-frame ring buffer for dynamic VBs.
    struct VBRingAlloc { VkBuffer buffer; VkDeviceSize offset; bool valid; };
    VBRingAlloc AllocateVBRing(const void* data, uint32_t size);

  private:
    void OnShaderDestroying(ShaderBase& shader) override;
    void ClearPipelineCache();
    friend class VulkanShader;
    friend class VulkanDeviceContext;

    void CreateInstance();
    void CreateDevice();
    void CreateSwapChain();
    void CreateRenderPass();
    void CreateBackBufferViews();
    void CreateDepthBuffer();
    void CreateFramebuffers();
    void CreateCommandInfrastructure();
    void CreateSyncObjects();
    void CreateSwapchainImageSemaphores(uint32_t imageCount);
    void DestroySwapchainImageSemaphores();
    void CreateDescriptorPool();
    void CreateAllocator();
    void SubmitCurrentFrameAndWait(VkCommandBuffer cmd);
    void WaitForFence(uint32_t frameIndex);
    bool CreatePlatformSurface();
    void DestroyWindowSurfaceResources(bool destroySurface);
    bool CopyLatePresentSourceToSwapchain(VkCommandBuffer cmd);

    void* m_nativeWindow = nullptr;

    // Core Vulkan objects
    VkInstance          m_instance = VK_NULL_HANDLE;
    VkPhysicalDevice    m_physicalDevice = VK_NULL_HANDLE;
    VkDevice            m_device = VK_NULL_HANDLE;
    VkQueue             m_graphicsQueue = VK_NULL_HANDLE;
    VkQueue             m_presentQueue = VK_NULL_HANDLE;
    uint32_t            m_graphicsQueueFamily = 0;
    uint32_t            m_presentQueueFamily = 0;
    bool                m_supportsComputeShaders = false;
    bool                m_supportsComputeTextures = false;
    bool                m_hasPortabilitySubset = false;

    // Surface & swap chain
    VkSurfaceKHR        m_surface = VK_NULL_HANDLE;
    VkSwapchainKHR      m_swapChain = VK_NULL_HANDLE;
    VkFormat            m_swapChainFormat = VK_FORMAT_B8G8R8A8_UNORM;
    VkExtent2D          m_swapChainExtent = {};
    bool                m_swapChainSupportsTransferDst = false;

    // Back buffer images (owned by swap chain)
    std::vector<VkImage>     m_swapChainImages;
    std::vector<VkImageView> m_swapChainImageViews;
    uint32_t                 m_imageIndex = 0;  // acquired swap chain image index

    // Depth buffer
    VkImage         m_depthImage = VK_NULL_HANDLE;
    VmaAllocation   m_depthAllocation = VK_NULL_HANDLE;
    VkImageView     m_depthImageView = VK_NULL_HANDLE;

    // Default backbuffer render pass & framebuffers
    VkRenderPass    m_backbufferRenderPass = VK_NULL_HANDLE;
    VkRenderPass    m_backbufferRenderPassLoad = VK_NULL_HANDLE;  // LOAD_OP_LOAD variant for restarts
    std::vector<VkFramebuffer> m_backbufferFramebuffers;

    // Command infrastructure — one buffer + allocator per frame in flight
    VkCommandPool       m_commandPool = VK_NULL_HANDLE;
    VkCommandBuffer     m_commandBuffers[kBackBufferCount] = {};
    VkCommandPool       m_transientCommandPool = VK_NULL_HANDLE;  // for upload helpers

    // Synchronization — per frame in flight
    VkSemaphore     m_imageAvailableSemaphores[kBackBufferCount] = {};
    VkSemaphore     m_renderFinishedSemaphores[kBackBufferCount] = {};
    std::vector<VkSemaphore> m_imageRenderFinishedSemaphores;
    VkFence         m_inFlightFences[kBackBufferCount] = {};

    // W-04 step 5: host-visible staging slots, one frame in flight each. W-31: FOUR per frame, not
    // one - two queries asked in the same frame (the body water level and the max velocity) shared
    // the single slot, and a request with a different byte count destroyed the staging buffer and
    // dropped the pending ticket, so the first query never delivered and its consumer logged a
    // readback stuck after 60 frames. A pending slot is now never touched.
    struct PendingReadback {
      VkBuffer buffer = VK_NULL_HANDLE;
      VmaAllocation allocation = nullptr;
      void* mapped = nullptr;
      size_t byteCount = 0;
      uint32_t frame = 0;
      int ticket = 0;
      bool pending = false;
      // m_frameSlotWaits[frame] when the copy was recorded; Consume delivers only after that
      // count advances (the slot was waited for again). It never polls the fence and never
      // waits; a waited slot is accepted even while it is the current frame's slot.
      uint64_t slotWaitsAtRequest = 0;
    };
    static constexpr uint32_t kReadbackSlotsPerFrame = 4;
    PendingReadback m_pendingReadbacks[kBackBufferCount][kReadbackSlotsPerFrame];
    int m_readbackTicketCounter = 0;
    // Monotonic per-slot count of frame-slot fence waits (WaitForFrameSlot/BeginFrame and the
    // swapchain recreation wait there). The only readback delivery gate; see ConsumeComputeReadback.
    uint64_t        m_frameSlotWaits[kBackBufferCount] = {};
    uint32_t        m_framesInFlight = kFramesInFlight;  // 1..kBackBufferCount (T850_VULKAN_FRAMES)
    bool            m_frameSlotWaited = false;
    uint32_t        m_currentFrame = 0;
    uint64_t        m_gpuSubmissionSerial = 0;
    uint64_t        m_gpuCompletedSubmissionSerial = 0;
    uint64_t        m_frameGpuSubmissionSerial[kBackBufferCount] = {};
    bool            m_renderPassActive = false;

    // Descriptors — one pool per frame in flight to avoid resetting in-use pools
    VkDescriptorPool        m_descriptorPools[kBackBufferCount] = {};
    VkDescriptorSetLayout   m_globalDescriptorSetLayout = VK_NULL_HANDLE;

    // VMA allocator
    VmaAllocator    m_allocator = VK_NULL_HANDLE;

    // Viewport / scissor
    VkViewport      m_viewport = {};
    VkRect2D        m_scissorRect = {};

    // Per-frame constant buffer ring allocator
    static const uint32_t kCBRingBufferSize = 64 * 1024 * 1024; // 64 MB per frame for large draw-count scenes
    VkBuffer        m_cbRingBuffers[kBackBufferCount] = {};
    VmaAllocation   m_cbRingAllocations[kBackBufferCount] = {};
    void*           m_cbRingMapped[kBackBufferCount] = {};
    uint32_t        m_cbRingOffset = 0;
    uint32_t        m_cbRingPeakUsage = 0; // high-water mark across all frames so far

    // Descriptor set cache — keyed by (layout + texture fingerprint)
    // Cleared each frame when the descriptor pool is reset.
    std::unordered_map<uint64_t, VkDescriptorSet> m_descriptorSetCache;

    // Deferred staging buffer cleanup (destroyed after frame completes)
    struct DeferredBuffer { VkBuffer buffer; VmaAllocation alloc; };
    std::vector<DeferredBuffer> m_deferredCleanup[kBackBufferCount];
    struct RetiredEngineBuffer {
      Buffer* buffer = nullptr;
      uint32_t framesRemaining = kBackBufferCount;
    };
    std::vector<RetiredEngineBuffer> m_retiredBuffers;
    std::vector<std::function<void()>> m_retiredCompute[kBackBufferCount];

    int m_uploadBatchDepth = 0;
    VkCommandBuffer m_uploadBatchCmd = VK_NULL_HANDLE;
    std::vector<DeferredBuffer> m_uploadBatchBuffers;
    uint32_t m_uploadBatchCommandCount = 0;
    struct PendingUploadBatch {
      VkCommandBuffer commandBuffer = VK_NULL_HANDLE;
      VkFence fence = VK_NULL_HANDLE;
      std::vector<DeferredBuffer> buffers;
    };
    std::vector<PendingUploadBatch> m_pendingUploadBatches;

    // Cached pipeline state for deferred pipeline lookup
    BlendStates           m_currentBlend = BLEND_DEFAULT;
    DepthStencilStates   m_currentDepth = DEPTH_DEFAULT;
    FaceCulling           m_currentCull  = FRONT_FACES;
    bool                   m_frameStarted = false;
    bool                   m_frameUsesSwapchain = true;
    // Set when the frame currently open was opened by DispatchCompute rather than by
    // the renderer. Only such a frame may be recycled from the compute path (see
    // RecycleOffscreenComputeFrame); recycling a renderer-owned frame would
    // invalidate descriptor sets already recorded for its draws.
    bool                   m_frameOpenedByCompute = false;
    // Descriptor sets allocated from m_descriptorPools[m_currentFrame] since the last
    // ResetDescriptorPool. Used to detect a headless dispatch loop that never reaches
    // CompleteFrame.
    uint32_t               m_descriptorSetsThisGeneration = 0;
    uint32_t               m_computeDispatchesThisFrame = 0;
    bool                   m_screenshotConsumedSemaphore = false;
    bool                   m_swapchainNeedsRecreate = false;
    // True when this frame actually acquired a swap chain image; only such a frame may
    // present or wait on the image-available semaphore.
    bool                   m_frameAcquiredSwapchainImage = false;
    // Logs the "surface extent not available" deferral once per stalled stretch.
    bool                   m_swapchainSurfaceWaitLogged = false;
    // Frames handed to vkQueuePresentKHR. A still screen with a rising simulation clock
    // means this counter stopped moving, which separates a presenter stall from a calm scene.
    uint64_t               m_presentedFrameCount = 0;

    // Last-bound state for redundancy elimination
    VkPipeline      m_lastPipeline = VK_NULL_HANDLE;
    VkPipelineLayout m_lastPipelineLayout = VK_NULL_HANDLE;

    // Active render pass (set when beginning backbuffer or RT render passes)
    VkRenderPass    m_activeRenderPass = VK_NULL_HANDLE;
    int             m_latePresentRT = -1;
    int             m_latePresentAttachment = 0;

    // Dummy 1x1 texture for unbound descriptor slots
    VkImage         m_dummyImage = VK_NULL_HANDLE;
    VmaAllocation   m_dummyAllocation = VK_NULL_HANDLE;
    VkImageView     m_dummyImageView = VK_NULL_HANDLE;
    VkSampler       m_dummySampler = VK_NULL_HANDLE;
    VkImage         m_dummyCubeImage = VK_NULL_HANDLE;
    VmaAllocation   m_dummyCubeAllocation = VK_NULL_HANDLE;
    VkImageView     m_dummyCubeImageView = VK_NULL_HANDLE;
    void            CreateDummyTexture();

    // Pipeline cache: lazy-created per (shader × blend × depth × cull × attachment config)
    std::unordered_map<VulkanPipelineKey, VkPipeline, VulkanPipelineKeyHash> m_pipelineCache;
    uint64_t m_pipelineCacheHits = 0;
    uint64_t m_pipelineCacheMisses = 0;
    uint64_t m_pipelineCacheEvictions = 0;
    VkPipelineCache m_vkPipelineCache = VK_NULL_HANDLE;  // Vulkan driver-level cache
    std::function<void()> m_prePresentOverlayCallback;

    // Debug
    VkDebugUtilsMessengerEXT m_debugMessenger = VK_NULL_HANDLE;
  };

} // namespace t850

#endif // OS_WINDOWS
#endif // T800_VULKANDRIVER_H
