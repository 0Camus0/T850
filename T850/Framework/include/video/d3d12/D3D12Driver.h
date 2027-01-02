/*********************************************************
* T850 Engine — D3D12 Backend
*
* D3D12Driver.h: Umbrella header — includes all D3D12 types
*********************************************************/

#ifndef T800_D3D12DRIVER_H
#define T800_D3D12DRIVER_H

#include <Config.h>
#include <video/BaseDriver.h>

#ifdef OS_WINDOWS

#include <d3d12.h>
#include <dxgi1_4.h>
#include <dxgi1_5.h>
#include <D3Dcompiler.h>

#include <wrl.h>
#include <wrl/client.h>
using Microsoft::WRL::ComPtr;

#include <unordered_map>
#include <thread>
#include <atomic>
#include <fstream>
#include <mutex>

// Per-class headers
#include <video/d3d12/D3D12Heap.h>
#include <video/d3d12/D3D12VertexBuffer.h>
#include <video/d3d12/D3D12IndexBuffer.h>
#include <video/d3d12/D3D12ConstantBuffer.h>
#include <video/d3d12/D3D12DeviceContext.h>
#include <video/d3d12/D3D12Device.h>
#include <video/d3d12/D3D12PipelineKey.h>
#include <video/d3d12/D3D12Pipeline.h>
#include <video/d3d12/D3D12PipelineLibrary.h>
#include <video/d3d12/D3D12ShaderCacheSession.h>
#include <video/d3d12/D3D12Shader.h>
#include <video/d3d12/D3D12Compute.h>
#include <video/d3d12/D3D12Texture.h>
#include <video/d3d12/D3D12RT.h>

namespace t850 {

  // ══════════════════════════════════════════════════════
  //  D3D12 Driver — the main backend
  // ══════════════════════════════════════════════════════
  class D3D12Driver : public BaseDriver {
  public:
    static const UINT kBackBufferCount = 3;  // swapchain images; queued frames are m_framesInFlight
    static const UINT kFramesInFlight = 2;

    D3D12Driver() { m_currentAPI = GraphicsApi::D3D12; }
    const char* ApiTag() const override { return "d3d12"; }
    uint32_t FramesInFlight() const override { return m_framesInFlight; }
    bool SupportsComputeShaders() const override { return true; }
    bool SupportsComputeTextures() const override { return true; }
    bool SupportsComputeTextures3D() const override { return true; }
    bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                        uint32_t storageTextures) const override {
      // Shader Model 5.0 guarantees 128 SRV slots and 8 UAV slots (read-write buffers and
      // storage textures share the UAV slots); SM 5.1 descriptors give more.
      return readOnlyBuffers <= 128u && readWriteBuffers + storageTextures <= 8u;
    }
    bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const override {
      // Shader Model 5.0: up to 1024 threads per group, X/Y <= 1024, Z <= 64.
      return x > 0u && y > 0u && z > 0u && x <= 1024u && y <= 1024u && z <= 64u &&
             static_cast<uint64_t>(x) * y * z <= 1024u;
    }
    bool SupportsCubeRenderTargets() const override { return true; }
    uint64_t ProfilingAdapterId() const override;

    // ── BaseDriver pure virtuals ──
    void InitDriver() override;
    void CreateSurfaces() override;
    void DestroySurfaces() override;
    void Update() override;
    void DestroyDriver() override;
    void SetWindow(void* window) override;
    void SetWindowHandle(const WindowHandle& handle) override;
    void SetDimensions(int w, int h) override;
    bool ResizeSwapchain(int newW, int newH) override;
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
#ifdef T850_RENDER_TRACE
    void RefreshTracePendingRenderState() override;
#endif

    // ── D3D12-specific overrides ──
    void WaitForFrameSlot() override;
    void BeginFrame(FrameTargetMode target = FrameTargetMode::Swapchain) override;
    void EndFrame() override;
    void WaitForGPU() override;
    void FlushGPUResources() override;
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
    bool DispatchCompute(ComputePipeline& pipeline,
               const std::vector<ComputeBindingDesc>& bindings,
               uint32_t groupCountX,
               uint32_t groupCountY,
               uint32_t groupCountZ) override;
    bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) override;
    // W-04 step 5: queue a copy into a readback-heap slot owned by the current frame and
    // report readiness from the frame serial and frame-slot wait, so no call has to wait for the GPU.
    int RequestComputeReadback(ComputeBuffer& buffer, size_t byteCount) override;
    bool ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) override;

    // Call after binding a PSO, root signature, descriptor heaps or descriptor tables directly
    // on the command list (ImGui, a mid-frame list reset): dispatches and draws skip binds that
    // match the trackers.
    void InvalidatePipelineStateCache();
    // Set the two engine descriptor heaps only when the last recorded bind differs. A real
    // heap change also drops the cached graphics root descriptor-table handles. Reset with the
    // command list and by InvalidatePipelineStateCache().
    void BindDescriptorHeaps(ID3D12GraphicsCommandList* cmdList);
    // Set a graphics root descriptor table only when the recorded handle for that root parameter
    // differs. Reset with the graphics root signature, command list and InvalidatePipelineStateCache().
    void BindGraphicsRootDescriptorTable(ID3D12GraphicsCommandList* cmdList, UINT rootParameter,
                                         D3D12_GPU_DESCRIPTOR_HANDLE handle);
    void ResetGraphicsRootDescriptorTables() { m_graphicsRootTableMask = 0; }

    // ── Helpers for resource creation ──
    D3D12Heap& GetHeap(D3D12Heap::Type type) { return m_heaps[type]; }
    ID3D12GraphicsCommandList* GetCmdList() const { return m_commandLists[m_currentBackBuffer].Get(); }
    ID3D12CommandQueue*        GetCmdQueue() const { return m_commandQueue.Get(); }
    uint64_t GetCompletedFenceValue() const { return m_fence ? m_fence->GetCompletedValue() : 0; }

    // Upload helper: copies data to GPU using a temp command list
    void UploadBufferData(ID3D12Resource* dest, const void* data, size_t dataSize,
                          D3D12_RESOURCE_STATES afterState);
    void UploadTextureSubresources(ID3D12Resource* dest,
                     ID3D12Resource* upload,
                     const D3D12_PLACED_SUBRESOURCE_FOOTPRINT* footprints,
                     UINT subresourceCount,
                     D3D12_RESOURCE_STATES afterState);

    // PSO cache — lazy creation
    ID3D12PipelineState* GetOrCreatePSO(D3D12Shader* shader, uint8_t numRTVs = 1,
                                         const DXGI_FORMAT* rtvFormats = nullptr,
                                         DXGI_FORMAT dsvFormat = DXGI_FORMAT_D32_FLOAT);

    // Default sampler GPU handle
    D3D12_GPU_DESCRIPTOR_HANDLE GetDefaultSamplerGPU() const { return m_defaultSamplerGPU; }
    D3D12_GPU_DESCRIPTOR_HANDLE GetOrCreateSampler(const D3D12_SAMPLER_DESC& desc);

    // Rebind back buffer without DSV (for GUI/overlay draws with depth disabled)
    void BindBackBufferNoDSV();

    DepthStencilStates GetCurrentDepthState() const { return m_currentDepth; }

    // Per-frame CB ring allocator: returns GPU VA of a 256-aligned region with data copied
    D3D12_GPU_VIRTUAL_ADDRESS AllocateCBData(const void* data, UINT dataSize);

    // Per-frame ring allocator for vertex/index data (16-byte aligned)
    D3D12_GPU_VIRTUAL_ADDRESS AllocateRingData(const void* data, UINT dataSize);

    // Upload space in the per-frame ring for a copy recorded in this frame's command list.
    // Returns false when no frame is recording or the ring is full (callers fall back).
    bool AllocateRingUpload(UINT64 size, UINT64 alignment, ID3D12Resource*& resource,
                            UINT64& offset, void*& mapped);

    // Per-frame dynamic CBV descriptor: copies data to ring buffer, creates CBV, returns GPU handle
    D3D12_GPU_DESCRIPTOR_HANDLE AllocateDynamicCBV(const void* data, UINT dataSize);

  private:
    void OnShaderDestroying(ShaderBase& shader) override;
    ShaderProgramFlow GetShaderProgramFlow() const override;
    friend class D3D12Shader;
    void CreateDevice();
    void CreateCommandInfrastructure();
    void CreateSwapChain();
    void CreateBackBufferViews();
    void CreateDepthBuffer();
    void CreateHeaps();
    void TransitionBackBuffer(D3D12_RESOURCE_STATES nextState);
    void CreateDefaultSampler();
    void WaitForFence();
    ID3D12GraphicsCommandList* GetResourceUploadCommandList();
    void FlushResourceUploadBatch();
    void WaitForQueuedUploadWork();
    void RecordUploadBufferData(ID3D12GraphicsCommandList* cmdList,
                  ID3D12Resource* dest,
                  ID3D12Resource* upload,
                  size_t dataSize,
                  D3D12_RESOURCE_STATES afterState);
    void RecordTextureSubresourceUpload(ID3D12GraphicsCommandList* cmdList,
                      ID3D12Resource* dest,
                      ID3D12Resource* upload,
                      const D3D12_PLACED_SUBRESOURCE_FOOTPRINT* footprints,
                      UINT subresourceCount,
                      D3D12_RESOURCE_STATES afterState);

    HWND m_hwnd = nullptr;

    // Core D3D12 objects
    ComPtr<IDXGIFactory4>       m_dxgiFactory;
    ComPtr<IDXGISwapChain3>     m_swapChain;

    // Command infrastructure — one list+allocator per back buffer for full overlap
    ComPtr<ID3D12CommandQueue>         m_commandQueue;
    ComPtr<ID3D12CommandAllocator>     m_commandAllocators[kBackBufferCount];
    ComPtr<ID3D12GraphicsCommandList>  m_commandLists[kBackBufferCount];

    // W-04 step 5: readback resources tracked by the recording frame's serial; Consume delivers
    // once m_framesInFlight frames have completed and WaitForFrameSlot has waited for that frame.
    // W-31: FOUR slots per frame, not one. Two queries asked in the same frame (the body water level
    // and the max velocity) shared the single slot; a request with a different byte count reset the
    // resource while the previous copy was still queued, which is a released resource still
    // referenced by in-flight work and removes the D3D12 device (DXGI_ERROR_DEVICE_HUNG). A pending
    // slot is now never touched.
    struct PendingReadback {
      Microsoft::WRL::ComPtr<ID3D12Resource> resource;
      size_t byteCount = 0;
      uint32_t frame = 0;
      uint64_t serial = 0;
      int ticket = 0;
      bool pending = false;
    };
    static constexpr uint32_t kReadbackSlotsPerFrame = 4;
    PendingReadback m_pendingReadbacks[kBackBufferCount][kReadbackSlotsPerFrame];
    int m_readbackTicketCounter = 0;
    // Completed-frame counter: a readback is ready once m_framesInFlight frames have completed
    // since the frame that recorded its copy and WaitForFrameSlot has waited for it. The
    // back-buffer index cannot serve that role because offscreen compute frames keep it pinned
    // to the swap chain's current buffer.
    uint64_t m_frameSerial = 0;

    // Synchronization — single monotonically increasing fence
    ComPtr<ID3D12Fence> m_fence;
    UINT64              m_nextFenceValue = 1;              // next value to signal
    UINT64              m_frameFenceValues[kBackBufferCount] = {}; // value each BB must reach before reuse
    UINT                m_framesInFlight = kFramesInFlight;  // 1..kBackBufferCount (T850_D3D12_FRAMES)
    UINT64              m_submittedFences[kBackBufferCount] = {};  // present-path fences, last m_framesInFlight frames
    UINT64              m_submittedFrames = 0;
    bool                m_frameSlotWaited = false;  // WaitForFrameSlot ran for this frame; reset by CompleteFrame
    HANDLE              m_fenceEvent = nullptr;

    // Tearing / waitable swap chain
    bool                m_tearingSupported = false;
    HANDLE              m_swapChainWaitableObject = nullptr;

    // Back buffers
    ComPtr<ID3D12Resource> m_backBuffers[kBackBufferCount];
    D3D12_RESOURCE_STATES  m_backBufferStates[kBackBufferCount] = {};
    ComPtr<ID3D12Resource> m_depthBuffer;
    UINT m_currentBackBuffer = 0;

    // Descriptor heaps
    D3D12Heap m_heaps[D3D12Heap::MAX];

    // Back buffer RTV/DSV handles
    D3D12_CPU_DESCRIPTOR_HANDLE m_backBufferRTVs[kBackBufferCount] = {};
    D3D12_CPU_DESCRIPTOR_HANDLE m_depthDSV = {};

    // Default sampler
    D3D12_CPU_DESCRIPTOR_HANDLE m_defaultSamplerCPU = {};
    D3D12_GPU_DESCRIPTOR_HANDLE m_defaultSamplerGPU = {};
    std::unordered_map<uint64_t, D3D12_GPU_DESCRIPTOR_HANDLE> m_samplerCache;

    // Viewport / scissor
    D3D12_VIEWPORT m_viewport = {};
    D3D12_RECT     m_scissorRect = {};

    // Per-frame constant buffer ring allocator
    static const UINT kCBRingBufferSize = 16 * 1024 * 1024; // 16 MB per frame
    ComPtr<ID3D12Resource> m_cbRingBuffers[kBackBufferCount];
    void*                  m_cbRingMapped[kBackBufferCount] = {};
    UINT                   m_cbRingOffset = 0;  // current offset within active ring buffer
    UINT                   m_cbRingPeakUsage = 0; // high-water mark across all frames so far

    // Per-frame dynamic descriptor region (within CBV_SRV_UAV_VISIBLE heap)
    uint64_t m_dynamicDescriptorBase = 512;  // safe initial offset (permanent descs < 512)
    uint64_t m_dynamicDescriptorOffset = 0; // current offset within dynamic region

    // Cached pipeline state for deferred PSO lookup
    BlendStates           m_currentBlend = BLEND_DEFAULT;
    DepthStencilStates   m_currentDepth = DEPTH_DEFAULT;
    FaceCulling           m_currentCull  = FRONT_FACES;
    bool                   m_frameStarted = false;  // tracks whether BeginFrame was called this frame

    // Last-bound state for redundancy elimination
    ID3D12PipelineState*   m_lastPSO = nullptr;
    ID3D12RootSignature*   m_lastRootSig = nullptr;
    ID3D12DescriptorHeap*  m_lastDescriptorHeaps[2] = { nullptr, nullptr };
    uint32_t               m_lastDescriptorHeapCount = 0;
    static constexpr uint32_t kTrackedGraphicsRootTables = 64;
    D3D12_GPU_DESCRIPTOR_HANDLE m_lastGraphicsRootTables[kTrackedGraphicsRootTables] = {};
    uint64_t               m_graphicsRootTableMask = 0;

    int m_uploadBatchDepth = 0;
    ComPtr<ID3D12CommandAllocator>    m_uploadBatchAllocator;
    ComPtr<ID3D12GraphicsCommandList> m_uploadBatchList;
    std::vector<ComPtr<ID3D12Resource>> m_uploadBatchKeepAlive;
    UINT m_uploadBatchCommandCount = 0;
    struct PendingUploadBatch {
      ComPtr<ID3D12CommandAllocator> allocator;
      ComPtr<ID3D12GraphicsCommandList> commandList;
      std::vector<ComPtr<ID3D12Resource>> resources;
      UINT64 fenceValue = 0;
    };
    std::vector<PendingUploadBatch> m_pendingUploadBatches;
    struct RetiredBuffer {
      Buffer* buffer = nullptr;
      UINT framesRemaining = kBackBufferCount;
    };
    std::vector<RetiredBuffer> m_retiredBuffers;
    std::unordered_map<IUnknown*, ComPtr<IUnknown>> m_computeKeepAlive[kBackBufferCount];

    // PSO cache: lazy-created per (shader × blend × depth × cull × RT config)
    std::unordered_map<D3D12PipelineKey, std::unique_ptr<D3D12Pipeline>, D3D12PipelineKeyHash> m_psoCache;
    D3D12ShaderCacheSession m_shaderCacheSession;
    D3D12PipelineLibrary m_pipelineLibrary;
    uint64_t m_psoCacheHits = 0;
    uint64_t m_psoCacheMisses = 0;
    uint64_t m_psoCacheEvictions = 0;

    // ── Debug layer InfoQueue polling thread ──
    void StartDebugMessageThread();
    void StopDebugMessageThread();
    void PollDebugMessages();   // called by thread

    ComPtr<ID3D12InfoQueue>  m_infoQueue;
    std::thread              m_debugThread;
    std::atomic<bool>        m_debugThreadRunning{false};
    std::ofstream            m_debugLogFile;
    std::mutex               m_debugLogMutex;
  };

} // namespace t850

#endif // OS_WINDOWS
#endif // T800_D3D12DRIVER_H
