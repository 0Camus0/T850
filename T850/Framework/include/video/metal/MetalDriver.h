/*********************************************************
* T850 Engine — Metal Backend
*
* MetalDriver.h: native Metal backend driver (macOS / Apple Silicon).
* Umbrella header: driver + device/context/buffer/texture/RT/shader classes.
*
* Headers are plain C++: Metal object handles are opaque `void*` (id<...>).
* In .mm files cast them with __bridge, e.g.
*   id<MTLDevice> dev = (__bridge id<MTLDevice>)driver->GetMTLDevice();
* Handles owned by engine objects are retained (+1) until their release path.
*********************************************************/

#ifndef T800_METAL_DRIVER_H
#define T800_METAL_DRIVER_H

#include <Config.h>

#if defined(OS_MAC)

#include <video/BaseDriver.h>
#include <video/metal/MetalCompute.h>
#include <video/metal/MetalShaderTranslator.h>

#include <array>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace t850 {

class MetalDriver;

// One slice of a per-frame shared MTLBuffer ring (constant ring / argument ring).
// `offset` is a byte offset into the ring MTLBuffer returned by
// MetalDriver::GetConstantRingBuffer() / GetArgRingBuffer().
struct MetalRingAlloc {
  uint32_t offset = 0;
  uint32_t size = 0;
  bool valid = false;
};

// ══════════════════════════════════════════════════════
//  Metal Device Context
// ══════════════════════════════════════════════════════
class MetalDeviceContext : public DeviceContext {
public:
  void* GetAPIObject() const override;
  void** GetAPIObjectReference() const override;
  void release() override;
  void SetPrimitiveTopology(Topology::E topology) override;
  void DrawIndexed(unsigned vertexCount, unsigned startIndex, unsigned startVertex) override;
};

// ══════════════════════════════════════════════════════
//  Metal Buffers
// ══════════════════════════════════════════════════════
class MetalVertexBuffer : public VertexBuffer {
public:
  void* GetAPIObject() const override;
  void** GetAPIObjectReference() const override;
  void Set(const DeviceContext& deviceContext, const unsigned stride, const unsigned offset) override;
  void UpdateFromSystemCopy(const DeviceContext& deviceContext) override;
  void UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) override;
  void release() override;

  void* m_buffer = nullptr;      // id<MTLBuffer>, retained
  void* m_ringBuffer = nullptr;  // transient id<MTLBuffer> for dynamic updates, retained
  uint32_t m_ringSize = 0;
  // Offset recorded by the last Set(); the transient ring copy mirrors the
  // whole buffer from byte 0, so the same offset applies to it.
  uint32_t m_lastSetOffset = 0;
private:
  friend class MetalDevice;
  void Create(const Device& device, BufferDesc desc, void* initialData = nullptr) override;
};

class MetalIndexBuffer : public IndexBuffer {
public:
  void* GetAPIObject() const override;
  void** GetAPIObjectReference() const override;
  void Set(const DeviceContext& deviceContext, const unsigned offset, IndexBufferFormat::E format = IndexBufferFormat::R32) override;
  void UpdateFromSystemCopy(const DeviceContext& deviceContext) override;
  void UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) override;
  void release() override;

  void* m_buffer = nullptr;  // id<MTLBuffer>, retained
  void* m_ringBuffer = nullptr;  // transient id<MTLBuffer> for dynamic updates, retained
  // Offset recorded by the last Set(); the transient ring copy mirrors the
  // whole buffer from byte 0, so the same offset applies to it.
  uint32_t m_lastSetOffset = 0;
private:
  friend class MetalDevice;
  void Create(const Device& device, BufferDesc desc, void* initialData = nullptr) override;
};

class MetalConstantBuffer : public ConstantBuffer {
public:
  void* GetAPIObject() const override;
  void** GetAPIObjectReference() const override;
  void Set(const DeviceContext& deviceContext, unsigned int slot = 0) override;
  void UpdateFromSystemCopy(const DeviceContext& deviceContext) override;
  void UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) override;
  void release() override;

  void* m_buffer = nullptr;  // id<MTLBuffer>, retained
  uint32_t m_alignedSize = 0;
  // Ring copy of the current contents; valid while m_ringEpoch equals the driver's binding epoch.
  uint64_t m_ringEpoch = 0;
  uint32_t m_ringOffset = 0;
  uint32_t m_ringSize = 0;
private:
  friend class MetalDevice;
  void Create(const Device& device, BufferDesc desc, void* initialData = nullptr) override;
};

// ══════════════════════════════════════════════════════
//  Metal Texture
// ══════════════════════════════════════════════════════
class MetalTexture : public Texture {
public:
  MetalTexture() = default;
  ~MetalTexture() override;

  void LoadAPITexture(DeviceContext* context, unsigned char* buffer) override;
  void LoadAPITextureCompressed(unsigned char* buffer) override;
  void DestroyAPITexture() override;
  void DestroySamplers();
  void SetTextureParams() override;
  void GetFormatBpp(unsigned int& props, unsigned int& format, unsigned int& bpp) override;
  void Set(const DeviceContext& deviceContext, unsigned int slot, std::string shaderTextureName) override;
  void SetVS(const DeviceContext& deviceContext, unsigned int slot, std::string shaderTextureName) override;
  void SetSampler(const DeviceContext& deviceContext, unsigned int slot = 0) override;
  void UpdateFloatData(const DeviceContext& deviceContext, int w, int h, const float* data) override;

  void* m_texture = nullptr;  // id<MTLTexture>, retained
  void* m_sampler = nullptr;  // id<MTLSamplerState>, retained
  int m_width = 0;
  int m_height = 0;
  int m_mipLevels = 1;
  int m_arrayLength = 1;
  uint32_t m_pixelFormat = 0;         // MTLPixelFormat
  bool m_isFloatTex = false;          // CreateFloatTexture / CreateFloatCubeMap
  bool m_isCube = false;
  bool m_isDepth = false;
  bool m_storageUsage = false;
  bool m_isHalfFloat = false;
  float m_samplerMaxAnisotropy = 1.0f;
  // Sampler variants keyed by (params<<32 | cil_props); value = retained id<MTLSamplerState>.
  std::vector<std::pair<uint64_t, void*>> m_samplerVariants;
};

// ══════════════════════════════════════════════════════
//  Metal Render Target
// ══════════════════════════════════════════════════════
class MetalRT : public BaseRT {
public:
  ~MetalRT() override;
  bool LoadAPIRT() override;
  void DestroyAPIRT() override;
  void Set(const DeviceContext& context) override;
  void SetLoad(const DeviceContext& context) override;
  void ChangeCubeDepthTexture(int i) override;

  std::vector<void*> vColorTexturesMTL;  // retained id<MTLTexture> per color attachment
  void* m_depthTexture = nullptr;        // retained id<MTLTexture> (Depth32Float)
  std::array<uint32_t, 8> m_colorPixelFormats{};  // MTLPixelFormat per attachment
  uint32_t m_depthPixelFormat = 0;                // MTLPixelFormat (0 = none)

private:
  void SetInternal(const DeviceContext& context, bool preserve);
};

// ══════════════════════════════════════════════════════
//  Metal Shader
// ══════════════════════════════════════════════════════
class MetalShader : public ShaderBase {
public:
  static constexpr int kMaxTextureSlots = 32;
  static constexpr int kMaxCBufferSlots = 8;

  bool CreateShaderAPI(std::string src_vs, std::string src_fs,
                       const std::string& vs_name = "", const std::string& fs_name = "") override;
  void Set(const DeviceContext& deviceContext) override;
  void DestroyAPIShader() override;

  // Reflection + MSL metadata from MetalShaderTranslator.
  metal::StageResult m_vs;
  metal::StageResult m_fs;
  // Stage names from CreateShaderAPI (used in pipeline-failure logs; "<inline>" when unnamed).
  std::string m_vsName;
  std::string m_fsName;

  void* m_vsLibrary = nullptr;       // id<MTLLibrary>, retained
  void* m_fsLibrary = nullptr;       // id<MTLLibrary>, retained
  void* m_vsFunction = nullptr;      // id<MTLFunction>, retained
  void* m_fsFunction = nullptr;      // id<MTLFunction>, retained
  void* m_vsArgEncoder = nullptr;    // id<MTLArgumentEncoder>, retained
  void* m_fsArgEncoder = nullptr;    // id<MTLArgumentEncoder>, retained
  uint32_t m_vsArgEncodedLength = 0;
  uint32_t m_fsArgEncodedLength = 0;
  void* m_vertexDescriptor = nullptr;  // id<MTLVertexDescriptor>, retained (shader-default stride)

  int vertexStride = 0;
  bool usesStageIn = false;

  // Compact view of a stage's argument members for the draw path.
  struct PreparedArg {
    metal::ArgKind kind = metal::ArgKind::Unknown;
    bool isCube = false;
    bool writeAccess = false;
    bool depthCompare = false;
    bool hlslSamplerRegister = false;
    int slot = -1;        // uniform: engine slot; texture/sampler: binding
    int pairedSlot = -1;  // sampler: slot of the texture it samples
    uint32_t id = 0;
  };
  // The last argument block encoded for a stage. It is bound again while every member resolves
  // to the same value and the driver's binding epoch is unchanged.
  struct StageArgCache {
    std::vector<PreparedArg> args;
    std::vector<uint64_t> values;
    std::vector<uint64_t> next;
    uint64_t epoch = 0;
    uint32_t offset = 0;
    bool prepared = false;
  };
  enum SamplerFallback { PairedTextureSampler = 0, NearestSampler = 1, SamplerFallbackCount = 2 };
  StageArgCache m_argCache[2];                                // [0] vertex, [1] fragment
  // Per shader instance and stage: bit N records that the fallback warning for sampler register N
  // was logged. Registers are < 32 (the legal sampler register range; kMaxTextureSlots == 32).
  uint32_t m_samplerFallbackLogged[2][SamplerFallbackCount] = {};
  // Logical engine slot -> index into m_vs.args / m_fs.args (-1 if absent).
  // Encoder index is args[i].id; engine slot is args[i].binding. srvBindings holds the
  // Texture arg index; samplerBindings the paired Sampler arg index (same slot).
  int cbvBindings[kMaxCBufferSlots];
  int srvBindings[kMaxTextureSlots];
  int samplerBindings[kMaxTextureSlots];
  bool srvIsCubemap[kMaxTextureSlots];
};

// ══════════════════════════════════════════════════════
//  Metal Device
// ══════════════════════════════════════════════════════
class MetalDevice : public Device {
public:
  void* GetAPIObject() const override;
  void** GetAPIObjectReference() const override;
  void release() override;

  Buffer* CreateBuffer(BufferType::E bufferType, BufferDesc desc, void* initialData = nullptr) override;
  ShaderBase* CreateShader(std::string src_vs, std::string src_fs, ShaderKey key = ShaderKey(),
                           const std::string& vs_name = "", const std::string& fs_name = "") override;
  Texture* CreateTexture(std::string path) override;
  Texture* CreateTextureFromMemory(const unsigned char* buff, int w, int h, int channels, std::string name) override;
  Texture* CreateCubeMap(const unsigned char* buff, int w, int h) override;
  Texture* CreateFloatTexture(int w, int h, const float* data = nullptr) override;
  Texture* CreateFloatCubeMap(int size, int mipCount, const float* data = nullptr) override;
  BaseRT* CreateRT(int nrt, int cf, int df, int w, int h,
                   bool genMips = false, bool allowStorage = false) override;
};

// ══════════════════════════════════════════════════════
//  Metal Driver
// ══════════════════════════════════════════════════════
class MetalDriver : public BaseDriver {
public:
  MetalDriver();
  ~MetalDriver() override;

  // ── Capabilities ──
  const char* ApiTag() const override { return "metal"; }
  uint32_t FramesInFlight() const override;
  int SurfaceColorFormat() const override { return BaseRT::BGRA8; }
  bool SupportsComputeShaders() const override { return true; }
  bool SupportsComputeTextures() const override { return true; }
  bool SupportsComputeTextures3D() const override { return true; }
  bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                      uint32_t storageTextures) const override {
    // The lowest Metal GPU family T850 targets allows 31 buffers and 31 textures per stage;
    // the constant buffer uses one of the buffer slots.
    return readOnlyBuffers + readWriteBuffers <= 30u && storageTextures <= 31u;
  }
  bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const override {
    // Apple GPUs allow at least 512 threads per threadgroup and 1024 per dimension.
    const uint64_t threads = static_cast<uint64_t>(x) * y * z;
    return x > 0u && y > 0u && z > 0u && x <= 1024u && y <= 1024u && z <= 1024u && threads <= 512u;
  }
  bool SupportsRenderTargetMipGeneration() const override { return true; }
  bool SupportsCubeRenderTargets() const override { return false; }
  bool SupportsComparisonSamplers() const override { return true; }
  unsigned MaxRenderTargetColorAttachments() const override { return 8; }
  uint64_t ProfilingAdapterId() const override;
  uint32_t GetShaderProgramTargetId() const override;
  bool GetDeviceFailure(std::string& diagnostic) const override;
  // Records a GPU/device failure so GetDeviceFailure() reports it (first reason retained),
  // logging only the first failure.
  void RecordDeviceFailure(const std::string& reason);

  // ── BaseDriver lifecycle ──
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
  void WaitForFrameSlot() override;
  void BeginFrame(FrameTargetMode target = FrameTargetMode::Swapchain) override;
  void EndFrame() override;
  void WaitForGPU() override;
  void FlushGPUResources() override;
  void RetireBuffer(Buffer* buffer) override;
  void BeginResourceUploadBatch() override;
  void EndResourceUploadBatch() override;
  bool IsResourceUploadBatchActive() const override;
  void BuildPipelineObjects() override;
  void SetBlendState(BlendStates state) override;
  void SetDepthStencilState(DepthStencilStates state) override;
  void SetCullFace(FaceCulling state) override;
  void SetViewport(float x, float y, float w, float h) override;
  void SetScissorRect(int x, int y, int w, int h) override;
  void PopRT() override;
  void SaveScreenshot(std::string path) override;
  void SaveRTToFile(int rtID, int attachment, std::string path) override;
  bool ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) override;
  bool ResizeSwapchain(int newW, int newH) override;
  void ClearPendingTextureBinding(int slot) override;
  void SetPrePresentOverlayCallback(std::function<void()> callback) override;
  void SetLatePresentSource(int rtID, int attachment) override;
  bool SuspendWindowSurface() override;
  bool ResumeWindowSurface(void* nativeWindow, int newW, int newH) override;
#ifdef T850_RENDER_TRACE
  void RefreshTracePendingRenderState() override;
#endif

  // ── Compute overrides (defined in MetalCompute.mm, owned by compute) ──
  std::unique_ptr<ComputePipeline> CreateComputePipeline(const ComputePipelineDesc& desc) override;
  std::unique_ptr<ComputeBuffer> CreateComputeBuffer(const ComputeBufferDesc& desc,
                                                     const void* initialData = nullptr) override;
  std::unique_ptr<ComputeTexture3D> CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                                                           const void* initialData = nullptr) override;
  bool DispatchCompute(ComputePipeline& pipeline, const std::vector<ComputeBindingDesc>& bindings,
                       uint32_t groupCountX, uint32_t groupCountY, uint32_t groupCountZ) override;
  bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) override;
  int RequestComputeReadback(ComputeBuffer& buffer, size_t byteCount) override;
  bool ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) override;

  // ══════════════════════════════════════════════════════
  //  Native Metal helpers (compute + ImGui). void* == id<...> (__bridge).
  // ══════════════════════════════════════════════════════

  // id<MTLDevice>, id<MTLCommandQueue>. Valid for driver lifetime.
  void* GetMTLDevice() const;
  void* GetMTLQueue() const;

  // Current frame's id<MTLCommandBuffer>. Creates it on demand when a frame is open
  // (call BeginFrame first); returns nullptr if no frame is active. BeginFrame(Offscreen)
  // works headless with no window/drawable.
  void* CurrentCommandBuffer() const;
  void* GetCurrentCommandBufferObj() const { return CurrentCommandBuffer(); }

  // Monotonic serial of the current recording MTLCommandBuffer (bumped by BeginFrame,
  // CommitCurrentCommandBufferAndWait, FlushCurrentFrameAndWait and readback flushes) and
  // the highest serial whose command buffer has been waited to completion (including mid-frame
  // flushes). Compute keys per-CB state to CommandBufferSerial(); asynchronous readback tickets
  // use CurrentFrameSlotIndex()/FrameSlotWaitSerial() so they are delivered only when their
  // frame slot is reused, never by an unrelated waited command buffer.
  uint64_t CommandBufferSerial() const;
  uint64_t CompletedCommandBufferSerial() const;
  // Frame slot of the frame currently being recorded (valid while IsFrameStarted()).
  uint32_t CurrentFrameSlotIndex() const;
  // Monotonic wait/reuse generation of `slot`, incremented only when WaitSlotCompletion retires
  // that slot after waiting its submitted command buffer (BeginFrame, WaitAllSlots,
  // EnsureRingSlotWritable), not by mid-frame CommitCurrentCommandBufferAndWait.
  uint64_t FrameSlotWaitSerial(uint32_t slot) const;

  // Ends the active encoder, commits + waits the current frame command buffer, starts a
  // fresh one and reopens the current target pass with loadAction=Load (stored
  // viewport/scissor re-applied). Returns false when no frame is open. Does not reset the
  // per-frame rings (they reset only at BeginFrame).
  bool FlushCurrentFrameAndWait();

  // GPU timestamp profiling hooks (no-ops unless --profileGpu is active). The compute
  // hook is called from MetalCompute.mm before creating a compute command encoder.
  void ConfigureMetalRenderPassForTimestamps(void* mtlRenderPassDescriptor);
  void ConfigureMetalComputePassForTimestamps(void* mtlComputePassDescriptor);

  // Lazily begins the encoder for the current target (backbuffer Load pass or the
  // CurrentRT pass with Load) and returns the active id<MTLRenderCommandEncoder>.
  void* CurrentRenderEncoder();
  void* GetCurrentRenderEncoder() { return CurrentRenderEncoder(); }
  // MTLRenderPassDescriptor* describing the active (or lazily started) pass.
  void* CurrentRenderPassDescriptor();
  // Ends the active id<MTLRenderCommandEncoder> (if any). Safe to call when none is active.
  void EndCurrentEncoder();
  // Must be called before a GPU resource or sampler that a draw may have bound is released:
  // its address can be reused, and cached bindings compare addresses.
  void InvalidateCachedBindings();
  bool HasActiveEncoder() const;

  // Ensures the backbuffer LOAD pass is active (ImGui overlay + late draws). Returns early
  // only when the active encoder already is the backbuffer pass; an active RT/offscreen
  // encoder is ended and replaced by the backbuffer pass (preserving backbuffer content if
  // any was drawn this frame).
  void EnsureBackbufferRenderPass();
  // Acquires this frame's CAMetalDrawable if not yet acquired. Returns false if unavailable.
  bool EnsureBackbufferDrawable();
  // Sets up the frame command buffer if none exists (called by BeginFrame).
  bool EnsureCommandBuffer();
  bool IsFrameStarted() const;

  // Authoritative Metal objects of an engine texture (id<MTLTexture> / id<MTLSamplerState>,
  // non-owning; nullptr for non-MetalTexture). For compute Sampler bindings use
  // GetMTLSamplerState(texture) — it is the sampler selected by SetTextureParams().
  void* GetMTLTexture(const Texture* texture) const;
  void* GetMTLSamplerState(const Texture* texture) const;

  // Ends the active encoder, commits the current frame command buffer, waits for GPU
  // completion, starts a fresh command buffer, and (when reopenPass) reopens the current
  // target pass with loadActionLoad. Used by readbacks and compute readback.
  void CommitCurrentCommandBufferAndWait(bool reopenPass);

  // ── Per-frame ring allocators (shared MTLBuffer; reset at BeginFrame) ──
  // Copy `size` bytes into the 256-byte-aligned constant ring; `data` may be null to
  // reserve an uninitialized region. `outCpu` (optional) receives the CPU destination.
  MetalRingAlloc AllocateConstantRing(const void* data, uint32_t size, void** outCpu = nullptr);
  // Reserve `size` bytes (256-aligned) in the argument-buffer ring for MTLArgumentEncoder.
  // `outCpu` receives the CPU pointer to encode into.
  MetalRingAlloc AllocateArgRing(uint32_t size, void** outCpu);
  void* GetConstantRingBuffer() const;   // id<MTLBuffer>
  void* GetArgRingBuffer() const;        // id<MTLBuffer>
  uint32_t ConstantRingUsed() const;
  uint32_t ConstantRingCapacity() const;
  uint32_t ArgRingUsed() const;
  uint32_t ArgRingCapacity() const;

  // Creates a shared MTLBuffer holding a copy of `data` (retained until this frame's GPU
  // work completes). Returns id<MTLBuffer> (valid as long as the frame it was made in).
  void* CreateTransientBuffer(const void* data, uint32_t size);

  // ── State accessors ──
  DepthStencilStates GetCurrentDepthState() const;
  BlendStates GetCurrentBlendState() const;
  FaceCulling GetCurrentCullFace() const;
  // Default sampler states (id<MTLSamplerState>): linear-clamp and nearest-clamp.
  void* GetDefaultSampler() const;
  void* GetDummyTexture() const;      // 1x1 white RGBA8Unorm
  void* GetDummyCubeTexture() const;  // 1x1x6 black RGBA8Unorm cube

  // Called by the buffer/shader/texture classes (engine-internal).
  void SetPendingVertexBuffer(void* mtlBuffer, uint32_t stride, uint32_t offset);
  void SetPendingIndexBuffer(void* mtlBuffer, uint32_t offset, bool use16Bit);
  void NoteTextureParamsDirty(int slot);
  void ClearPipelineCache();

  // Opaque internal state (defined in MetalDriver.mm).
  struct Impl;
  Impl* GetImpl() const { return m_impl.get(); }

private:
  void OnShaderDestroying(ShaderBase& shader) override;
  friend class MetalDevice;
  friend class MetalDeviceContext;
  friend class MetalShader;
  friend class MetalTexture;
  friend class MetalRT;
  friend class MetalVertexBuffer;
  friend class MetalIndexBuffer;
  friend class MetalConstantBuffer;

  std::unique_ptr<Impl> m_impl;
};

} // namespace t850

#endif // OS_MAC

#endif // T800_METAL_DRIVER_H
