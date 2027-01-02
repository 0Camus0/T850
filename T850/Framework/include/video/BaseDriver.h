/*********************************************************
* Copyright (C) 2017 Daniel Enriquez (camus_mm@hotmail.com)
* All Rights Reserved
*
* You may use, distribute and modify this code under the
* following terms:
* ** Do not claim that you wrote this software
* ** A mention would be appreciated but not needed
* ** I do not and will not provide support, this software is "as is"
* ** Enjoy, learn and share.
*********************************************************/

#ifndef T800_BASEDRIVER_H
#define T800_BASEDRIVER_H

#include <utils/cil.h>
#include <Config.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <chrono>
#include <functional>
#include <memory>
#include <cstddef>
#include <cstdint>
#include <array>
#include <Descriptors.h>
#include <utils/Technique.h>
#include <video/ShaderProgramCache.h>
#include <video/WindowHandle.h>


namespace t850 {
  class Buffer;
  class VertexBuffer;
  class IndexBuffer;
  class ConstantBuffer;
  class Texture;
  class BaseRT;
  enum class ComputeBufferAccess {
    ReadOnly,
    ReadWrite
  };

  enum class ComputeBindingType {
    Constants32,
    ReadOnlyBuffer,
    ReadWriteBuffer,
    ReadOnlyTexture,
    ReadWriteTexture,
    Sampler
  };

  // Storage formats a compute binding can declare. R32Float exists because the fluid's
  // alpha, pressure and divergence fields only use .x: a 4-byte texel halves their
  // bandwidth and lets the pressure solve stay a plain float (W-02).
  enum class ComputeStorageFormat { Unspecified, Rgba8Unorm, Rgba16Float, R32Float };

  // Cube is read-only (a sampled environment map); it binds through the texture's own view.
  enum class ComputeTextureDimension { Tex2D, Tex3D, Cube };

  struct ComputeBindingLayoutDesc {
    ComputeBindingType type = ComputeBindingType::Constants32;
    uint32_t shaderRegister = 0;
    uint32_t bindingIndex = 0;
    uint32_t constantCount = 0;
    ComputeStorageFormat storageFormat = ComputeStorageFormat::Unspecified;
    ComputeTextureDimension dimension = ComputeTextureDimension::Tex2D;
    bool matchOutputExtent = false;
  };

  struct ComputePipelineDesc {
    std::string source;
    std::string entryPoint = "CS";
    std::string debugName;
    std::string permutationName = "base";
    std::vector<std::string> defines;
    std::vector<ComputeBindingLayoutDesc> bindings;
  };

  struct ComputeBufferDesc {
    uint32_t byteWidth = 0;
    uint32_t structureStride = 0;
    ComputeBufferAccess access = ComputeBufferAccess::ReadWrite;
    std::string debugName;
  };

  struct ComputeBindingDesc;

  // Volumetric storage texture used by 3D compute workloads (fluid volumes).
  // Backends that cannot expose a 3D UAV report no capability and return null.
  struct ComputeTexture3DDesc {
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t depth = 0;
    ComputeStorageFormat format = ComputeStorageFormat::Rgba16Float;
    ComputeBufferAccess access = ComputeBufferAccess::ReadWrite;
    std::string debugName;
  };

  class ComputeTexture3D {
  public:
    virtual ~ComputeTexture3D() = default;
    ComputeTexture3DDesc descriptor;
  };

  class ComputePipeline {
  public:
    virtual ~ComputePipeline() = default;
    bool SetValidatedLayout(const ComputePipelineDesc& desc,
      const std::vector<ComputeBindingLayoutDesc>& reflected, bool portableIndices);
    bool ValidateBindings(const std::vector<ComputeBindingDesc>& bindings) const;
    std::vector<ComputeBindingLayoutDesc> bindingLayout;
    std::array<uint32_t, 3> threadGroupSize = {0, 0, 0};
  };

  class ComputeBuffer {
  public:
    virtual ~ComputeBuffer() = default;
    ComputeBufferDesc descriptor;
  };

  struct ComputeBindingDesc {
    ComputeBindingType type = ComputeBindingType::Constants32;
    uint32_t shaderRegister = 0;
    ComputeBuffer* buffer = nullptr;
    const uint32_t* constants = nullptr;
    uint32_t constantCount = 0;
    Texture* texture = nullptr;
    ComputeTexture3D* texture3D = nullptr;
    // ReadOnlyBuffer with no `buffer`: the backend copies these bytes into per-frame
    // transient memory and binds them as a structured buffer for this dispatch only.
    const void* inlineData = nullptr;
    uint32_t inlineBytes = 0;
    uint32_t inlineStride = 0;
  };

  class DeviceContext {
  public:
    virtual ~DeviceContext() = default;
    virtual void* GetAPIObject() const = 0;
    virtual void** GetAPIObjectReference() const = 0;

    virtual void release() = 0;
    virtual void SetPrimitiveTopology(Topology::E topology) = 0;
    virtual void DrawIndexed(unsigned vertexCount, unsigned startIndex, unsigned startVertex) = 0;

    ConstantBuffer* actualConstantBuffer;
    IndexBuffer* actualIndexBuffer;
    VertexBuffer* actualVertexBuffer;
    ShaderBase* actualShaderSet;
  };
  class Device {
  public:
    virtual ~Device() = default;
    virtual void* GetAPIObject() const = 0;
    virtual void** GetAPIObjectReference() const = 0;

    virtual void release() = 0;
    virtual Buffer* CreateBuffer(BufferType::E bufferType, BufferDesc desc, void* initialData = nullptr) = 0;
    virtual ShaderBase* CreateShader(std::string src_vs, std::string src_fs, ShaderKey key = ShaderKey(), const std::string& vs_name = "", const std::string& fs_name = "") = 0;
    virtual Texture* CreateTexture(std::string path) = 0;
    virtual Texture* CreateTextureFromMemory(const unsigned char *buff, int w, int h, int channels, std::string name) = 0;
    virtual Texture* CreateCubeMap(const unsigned char * buff, int w, int h) = 0;
    // Create an RGBA32F texture for raw float data (e.g., bone matrices).
    // No mips, NEAREST filtering. Can be updated per-frame via Texture::UpdateFloatData.
    virtual Texture* CreateFloatTexture(int w, int h, const float* data = nullptr) = 0;
    // Create a float cubemap with explicit mip levels. Data is face-major:
    // face 0 mip 0..N, face 1 mip 0..N, etc.; each texel is four floats.
    // Backends may choose RGBA16F internally on mobile GPUs.
    virtual Texture* CreateFloatCubeMap(int size, int mipCount, const float* data = nullptr) = 0;
    virtual BaseRT* CreateRT(int nrt, int cf, int df, int w, int h,
                 bool genMips = false, bool allowStorage = false) = 0;
  };
  /* BUFFERS */
  class Buffer {
  public:
    virtual ~Buffer() = default;
    virtual void* GetAPIObject() const = 0;
    virtual void** GetAPIObjectReference() const = 0;

    virtual void UpdateFromSystemCopy(const DeviceContext& deviceContext) = 0;
    virtual void UpdateFromBuffer(const DeviceContext& deviceContext, const void* buffer) = 0;
    virtual void release() = 0;
    virtual void Create(const Device& device, BufferDesc desc, void* initialData = nullptr) = 0;

    BufferDesc descriptor;
    std::vector<char> sysMemCpy;
  protected:
  };
  class VertexBuffer : public Buffer {
  public:
    virtual void Set(const DeviceContext& deviceContext, const unsigned stride, const unsigned offset) = 0;
  };
  class IndexBuffer : public Buffer {
  public:
    virtual void Set(const DeviceContext& deviceContext, const unsigned offset, IndexBufferFormat::E format = IndexBufferFormat::R32) = 0;
  };
  class ConstantBuffer : public Buffer {
  public:
    virtual void Set(const DeviceContext& deviceContext, unsigned int slot = 0) = 0;
  };


  class Texture {
  public:
    Texture() :
      filepath(),
      optname{},
      size(0),
      props(0),
      params(0),
      cil_props(0),
      x(0),
      y(0),
      id(0),
      bounded(0),
      mipmaps(0),
      m_channels(0)
    {

    }

    virtual ~Texture() {}

    bool			LoadTexture(const char *fn);
    bool			LoadFromMemory(const unsigned char *buff, int w, int h, int channels, const char* debugName = nullptr);
    bool      CreateCubeMap(const unsigned char *buff, int w, int h);
    uint64_t UploadByteSize() const;
    void			release();

    virtual void	LoadAPITexture(DeviceContext* context, unsigned char* buffer) = 0;
    virtual void	LoadAPITextureCompressed(unsigned char* buffer) = 0;
    virtual void	DestroyAPITexture() = 0;

    virtual void	SetTextureParams() = 0;
    virtual void	GetFormatBpp(unsigned int &props, unsigned int &format, unsigned int &bpp) = 0;
    virtual void  Set(const DeviceContext& deviceContext, unsigned int slot, std::string shaderTextureName) = 0;
    virtual void  SetSampler(const DeviceContext& deviceContext, unsigned int slot = 0) = 0;
    // Bind this texture to a vertex shader slot (for bone textures).
    // Default implementation calls Set() — backends override to use VS binding.
    virtual void  SetVS(const DeviceContext& deviceContext, unsigned int slot, std::string name) {
      Set(deviceContext, slot, name);
    }
    // Update RGBA32F texture data in-place (for per-frame bone matrix upload).
    // Only valid for textures created via CreateFloatTexture.
    virtual void  UpdateFloatData(const DeviceContext& deviceContext, int w, int h, const float* data) {}


    std::string filepath;
    // Stable identity for driver-cached generated textures (IBL LUTs/cube maps).
    // Empty for ordinary file/memory/managed textures; never changes slot numbers.
    std::string resourceKey;
    char			optname[128];
    unsigned int	size;
    unsigned int	props;
    unsigned int	params;
    unsigned int	cil_props;
    unsigned int	x, y;
    unsigned int	id;
    unsigned int	bounded;
    unsigned int	mipmaps;
    unsigned int	m_channels;
    std::string m_shaderTextureName;
  };

  class BaseRT {
  public:
    virtual ~BaseRT() = default;
    enum ATTACHMENTS {
      COLOR0_ATTACHMENT = 1,
      COLOR1_ATTACHMENT = 2,
      COLOR2_ATTACHMENT = 4,
      COLOR3_ATTACHMENT = 8,
      DEPTH_ATTACHMENT = 16
    };

    enum FORMAT {
      FD16 = 0,
      F32,
      F16,
      RGB8,
      RGBA8,
      RGBA16F,
      RGBA32F,
      R8,
      BGR8,
      BGRA8,
      BGRA32,
      CUBE_F32,
      NOTHING
    };

    static bool IsColorFormat(int format);
    static bool IsDepthFormat(int format);
    static bool ValidateDescriptor(int count, int color, int depth, int width, int height,
                     const std::vector<int>& formats, std::string& diagnostic);
    bool			LoadRT(int nrt, int cf, int df, int w, int h, bool GenMips = false);
    // Per-attachment color formats (overrides single cf when non-empty)
    bool			LoadRT(int nrt, const std::vector<int>& perColorFormats, int df, int w, int h, bool GenMips = false);
    virtual bool	LoadAPIRT() = 0;

    void			release();
    virtual void	DestroyAPIRT() = 0;

    virtual void Set(const DeviceContext& context) = 0;
    virtual void SetLoad(const DeviceContext& context) { Set(context); }
    virtual void ChangeCubeDepthTexture(int i) = 0;

    int w;
    int h;
    int number_RT;
    int color_format;
    int depth_format;
    bool GenMips;
    bool AllowUnorderedAccess = false;
    std::vector<int> perColorFormats;  // per-attachment formats (empty = use color_format for all)

    std::vector<Texture*>							vColorTextures;
    Texture*										pDepthTexture = nullptr;
  };
  struct RenderTargetLayout {
    std::array<int, 8> colorFormats{};
    unsigned colorCount = 0;
    int depthFormat = BaseRT::NOTHING;
    unsigned sampleCount = 1;
    bool surface = false;
    bool operator==(const RenderTargetLayout&) const = default;
    bool HasCompatibleAttachments(const RenderTargetLayout& other) const {
      return colorFormats == other.colorFormats && colorCount == other.colorCount &&
             depthFormat == other.depthFormat && sampleCount == other.sampleCount;
    }
  };

  class ShaderBase {
  public:
    ShaderBase() {}
    virtual ~ShaderBase() = default;
    bool CreateShader(std::string src_vs, std::string src_fs, ShaderKey key = ShaderKey(), const std::string& vs_name = "", const std::string& fs_name = "");
    virtual bool    CreateShaderAPI(std::string src_vs, std::string src_fs, const std::string& vs_name = "", const std::string& fs_name = "") = 0;
    virtual void  Set(const t850::DeviceContext& deviceContext) = 0;
    virtual void DestroyAPIShader() = 0;
    void release();

    ShaderKey key;
    ShaderProgramKey programKey;
  protected:
    std::string m_sourceDefines;
  };

  struct ResourceTableStats {
    std::size_t liveTextures = 0;
    std::size_t textureSlots = 0;
    std::size_t liveShaders = 0;
    std::size_t shaderSlots = 0;
    std::size_t liveRenderTargets = 0;
    std::size_t renderTargetSlots = 0;
  };

  // Per-driver ownership bookkeeping for generated IBL cube maps. Claim tokens
  // live in EnvironmentMapSet; clearing DestroyTextures() resets the table so a
  // driver restart starts empty.
  struct GeneratedIBLCacheState {
    std::unordered_map<std::string, int> skyClaimCounts;
    std::unordered_map<uint64_t, std::string> claimSkies;
    uint64_t nextClaimId = 1;
  };

  class BaseDriver {
  public:
    // BaseDriver and its GPU resource registries are render-thread-affine.
    // Worker threads may prepare CPU data, but creation, lookup, mutation and
    // destruction of API objects must return to the thread that owns the driver.
    virtual ~BaseDriver() = default;
    enum {
      DEPTH_ATTACHMENT = -1,
      COLOR0_ATTACHMENT = 0,
      COLOR1_ATTACHMENT = 1,
      COLOR2_ATTACHMENT = 2,
      COLOR3_ATTACHMENT = 3,
      COLOR4_ATTACHMENT = 4,
      COLOR5_ATTACHMENT = 5,
      COLOR6_ATTACHMENT = 6,
      COLOR7_ATTACHMENT = 7,
    };
    enum BlendStates
    {
      BLEND_DEFAULT,
      BLEND_OPAQUE,
      ADDITIVE,
      ALPHA_BLEND,
      NON_PREMULTIPLIED
    };
    enum RasterizerStates
    {
      RASTER_DEFAULT,
      CULL_NONE,
      CULL_CLOCKWISE,
      CULL_COUNTERCLOCKWISE,
      WIREFRAME
    };
    enum DepthStencilStates
    {
      DEPTH_DEFAULT,
      READ_WRITE,
      NONE,
      READ
    };
	enum FaceCulling {
		FRONT_FACES,
		BACK_FACES,
		FRONT_AND_BACK
	};
	enum class FrameTargetMode {
	  Swapchain,
	  Offscreen
	};
	enum class FrameCompletionMode {
	  Present,
	  SubmitNoPresent
	};

    BaseDriver() : CurrentRT(-1) , m_FaceCulling(FRONT_FACES), width(0), height(0) {  }

    virtual bool UsesGLSL() const { return false; }
    virtual bool NeedsVFlip() const { return false; }
    virtual bool SupportsRenderTargetMipGeneration() const { return false; }
    virtual int SurfaceColorFormat() const { return BaseRT::RGBA8; }
    RenderTargetLayout GetRenderTargetLayout() const;
    virtual bool SupportsCubeRenderTargets() const { return false; }
    virtual bool SupportsComparisonSamplers() const { return false; }
    virtual bool SupportsRenderTargetColorFormat(int format) const { return BaseRT::IsColorFormat(format); }
    virtual bool SupportsRenderTargetDepthFormat(int format) const {
      return format == BaseRT::NOTHING || format == BaseRT::F32 ||
             (format == BaseRT::CUBE_F32 && SupportsCubeRenderTargets());
    }
    virtual unsigned MaxRenderTargetColorAttachments() const { return 8; }
    bool ValidateRenderTarget(int count, int color, int depth, int targetWidth, int targetHeight,
                              bool generateMips, const std::vector<int>& formats,
                              std::string& diagnostic) const;
    bool ValidateShaderComparisonSamplers(bool required, const std::string& shader,
                                          const char* stage, uint64_t keyBits,
                                          std::string& diagnostic) const;
    virtual bool SupportsDeferredRendering() const { return true; }
    virtual bool SupportsComputeShaders() const { return false; }
    virtual bool SupportsComputeTextures() const { return false; }
    virtual bool SupportsComputeTextures3D() const { return false; }
    // Self-imposed floors used for capability gating, not a claim about
    // every device: D3D11 feature level 11.0 guarantees 8 compute UAV
    // registers and WebGPU's spec floor for storage buffers per shader
    // stage is 8, but Vulkan's spec minimum is 4 and GLES 3.1's is 4, so
    // GL and Vulkan override the storage-buffer value from the device.
    // Callers that need more than the floor (for example the sorted PBF
    // path, whose sorted whitewater kernel binds 4 UAVs + 4 read-only
    // buffers = 8 storage buffers and whose sorted solve binds 5 read-only
    // dynamic buffers) must compare their binding counts against these
    // limits instead of assuming a platform name can take a wider dispatch.
    virtual uint32_t MaxComputeUAVs() const { return 8; }
    virtual uint32_t MaxComputeStorageBuffersPerStage() const { return 8; }
    // WebGPU binds read-only storage buffers with dynamic offsets and limits how many
    // can share one pipeline layout (webgpu::Limits::maxDynamicStorageBuffersPerPipelineLayout);
    // WebGPU overrides this from the device. Other backends have no separate limit, so
    // their per-stage storage-buffer limit above is the only restriction.
    virtual uint32_t MaxComputeDynamicStorageBuffersPerPipelineLayout() const { return 0xFFFFFFFFu; }
    // Number of SSBO binding points (valid binding indices are 0 .. count-1). Backends
    // whose compute bindings use the shader's binding point directly (OpenGL:
    // GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS) override this from the device; the default
    // leaves callers on the existing count-based checks for APIs without a binding-point cap.
    virtual uint32_t MaxComputeStorageBufferBindings() const { return 0xFFFFFFFFu; }
    // Whether one compute stage can bind this many storage resources at once: read-only
    // structured buffers, read-write structured buffers and read-write storage textures.
    // Backends with small per-stage limits (WebGPU defaults: 8 storage buffers, 4 storage
    // textures; D3D11: 8 UAV slots shared by read-write buffers and storage textures)
    // report them; the default leaves callers on their fallback path.
    virtual bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                                uint32_t storageTextures) const {
      (void)readOnlyBuffers; (void)readWriteBuffers; (void)storageTextures;
      return false;
    }
    // Whether a compute dispatch with this thread-group shape fits the device's per-group
    // invocations and dimension limits.
    virtual bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const {
      (void)x; (void)y; (void)z;
      return false;
    }
    virtual const char* ApiTag() const { return "unknown"; }
    virtual const char* ProviderTag() const { return "native"; }
    virtual const char* UnderlyingBackendTag() const { return ApiTag(); }
    virtual uint64_t ProfilingAdapterId() const { return 0; }
    virtual bool GetDeviceFailure(std::string& diagnostic) const { diagnostic.clear(); return false; }
    virtual	void	 InitDriver() = 0;
    virtual void	 CreateSurfaces() = 0;
    virtual void	 DestroySurfaces() = 0;
    virtual void	 Update() = 0;
    virtual void	 DestroyDriver() = 0;
    virtual void	 SetWindow(void *window) = 0;
    // Editor-friendly entry point: pass either an SDL_Window* or a native
    // HWND via a tagged WindowHandle. Default impl preserves the legacy
    // SDL path so existing callers (Win32Framework -> SetWindow(SDL_Window*))
    // keep working unchanged. Backends override to honor an explicit HWND
    // from an editor host instead of GetActiveWindow().
    virtual void   SetWindowHandle(const WindowHandle& handle) {
      if (handle.kind == WindowHandle::SDL_WINDOW) {
        SetWindow(handle.sdlWindow);
      } else if (handle.kind == WindowHandle::WIN32_HWND || handle.kind == WindowHandle::ANDROID_NATIVE_WINDOW) {
        SetWindow(handle.nativeHandle);
      } else {
        SetWindow(nullptr);
      }
    }
    virtual void	 SetDimensions(int, int) = 0;
    virtual void	 Clear() = 0;
    virtual void	 ClearWithColor(float r, float g, float b, float a) { Clear(); }
    virtual void   ClearBackbufferWithColor(float r, float g, float b, float a) { ClearWithColor(r, g, b, a); }
    virtual void	 SwapBuffers() = 0;
    virtual void SetBlendState(BlendStates state) = 0;
    virtual void SetDepthStencilState(DepthStencilStates state) = 0;

    virtual void SaveScreenshot(std::string path) = 0;
    virtual void SaveRTToFile(int rtID, int attachment, std::string path) {}
    virtual bool ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) { (void)rtID; (void)attachment; (void)outRGBA; return false; }
	virtual void SetCullFace(FaceCulling state) = 0;

    // Trace-only hook: each backend overrides to refresh the cached
    // RenderTracer pending render-state with the appropriate per-API
    // decoder (D3D12/D3D11/GL/Vulkan). Called from base PushRT/PushRTLoad
    // after the RT switch so per-attachment blend sizing stays correct.
    // Default no-op; safe when T850_RENDER_TRACE is undefined.
    virtual void RefreshTracePendingRenderState() {}

    // ── D3D12/Vulkan explicit API (no-ops for D3D11/GL) ──
    virtual void BuildPipelineObjects() {}
    // Blocks until the next frame may be recorded, before the platform framework reads input so the
    // CPU wait for the GPU is not added to input latency. Empty by default; D3D12, Vulkan and Metal
    // implement it. Does nothing when a frame is already started or its slot was already waited for;
    // BeginFrame uses the same wait when the platform did not call it earlier.
    virtual void WaitForFrameSlot() {}
    virtual void BeginFrame(FrameTargetMode target = FrameTargetMode::Swapchain) { (void)target; }
    virtual void EndFrame() {}
    virtual void CompleteFrame(FrameCompletionMode mode = FrameCompletionMode::Present) { (void)mode; SwapBuffers(); }
    virtual void WaitForGPU() {}
    virtual void FlushGPUResources() { WaitForGPU(); }  // flush GPU + release cmd buffer/descriptor references
    virtual void BeginResourceUploadBatch() {}
    virtual void EndResourceUploadBatch() {}
    virtual bool IsResourceUploadBatchActive() const { return false; }
    virtual void RetireBuffer(Buffer* buffer) { if (buffer) buffer->release(); }
    virtual void SetViewport(float x, float y, float w, float h) {}
    virtual void SetScissorRect(int x, int y, int w, int h) {}
    virtual void ClearPendingTextureBinding(int slot) { (void)slot; }
    virtual void SetPrePresentOverlayCallback(std::function<void()> callback) { (void)callback; }
    virtual void SetLatePresentSource(int rtID, int attachment) { (void)rtID; (void)attachment; }
    virtual bool SuspendWindowSurface() { return false; }
    virtual bool ResumeWindowSurface(void* nativeWindow, int newW, int newH) {
      (void)nativeWindow; (void)newW; (void)newH; return false;
    }

    // Initial compute contract: shader creation, structured buffers, dispatch,
    // and explicit diagnostic readback. Unsupported backends fail explicitly.
    virtual std::unique_ptr<ComputePipeline> CreateComputePipeline(const ComputePipelineDesc& desc) {
      (void)desc; return {};
    }
    virtual std::unique_ptr<ComputeBuffer> CreateComputeBuffer(const ComputeBufferDesc& desc,
                                                                const void* initialData = nullptr) {
      (void)desc; (void)initialData; return {};
    }
    virtual std::unique_ptr<ComputeTexture3D> CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                                                                     const void* initialData = nullptr) {
      (void)desc; (void)initialData; return {};
    }
    virtual bool DispatchCompute(ComputePipeline& pipeline,
                                 const std::vector<ComputeBindingDesc>& bindings,
                                 uint32_t groupCountX,
                                 uint32_t groupCountY,
                                 uint32_t groupCountZ) {
      (void)pipeline; (void)bindings; (void)groupCountX; (void)groupCountY; (void)groupCountZ;
      return false;
    }
    virtual bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) {
      (void)buffer; (void)destination; (void)byteCount; return false;
    }

    // Asynchronous compute readback (W-04 step 5). Request queues a copy of a compute
    // buffer into a driver-owned staging slot and returns a ticket; Consume returns true
    // once that copy has completed, filling `destination`. Both default to "unsupported",
    // and the caller then falls back to ReadComputeBuffer, which stalls the frame.
    virtual int RequestComputeReadback(ComputeBuffer& buffer, size_t byteCount) {
      (void)buffer; (void)byteCount; return -1;
    }
    virtual bool ConsumeComputeReadback(int ticket, void* destination, size_t byteCount) {
      (void)ticket; (void)destination; (void)byteCount; return false;
    }
    // True when a requested readback completes only at a frame boundary, so a run without frames
    // never sees it; false when it only waits for the GPU (WebGPU maps whenever the copy is done).
    virtual bool ComputeReadbackWaitsForFrames() const { return true; }
    // Number of frames that may be queued before a frame slot is reused. A frame-bound readback
    // can legitimately arrive this many frames later; callers add a margin before giving up on
    // the asynchronous path. Backends without queued frames or without the asynchronous path
    // report 1.
    virtual uint32_t FramesInFlight() const { return 1; }

    // Resize the swapchain, back-buffer RTVs, and depth buffer to the new
    // pixel dimensions. Returns true on success. Implementations must flush
    // the GPU before releasing/recreating resources.
    virtual bool ResizeSwapchain(int newW, int newH) { return false; }

    int 	 CreateTexture(std::string);
    int    CreateTextureFromMemory(const std::string& key, const unsigned char* data,
                     int width, int height, int channels);
    int    CreateCubeMap(const unsigned char * buff, int w, int h);
    int    CreateFloatTexture(int w, int h, const float* data = nullptr);
    int    CreateFloatCubeMap(int size, int mipCount, const float* data = nullptr);
    int	   CreateShader(std::string src_vs, std::string src_fs, ShaderKey key = ShaderKey(), const std::string& vs_name = "", const std::string& fs_name = "");
    int 	 CreateRT(int nrt, int cf, int df, int w, int h,
            bool genMips = false, bool allowStorage = false);
    int    CreateRT(int nrt, const std::vector<int>& perColorFormats, int df, int w, int h,
            bool genMips = false, bool allowStorage = false);
    void 	 ModifyRT(int RTID, int nrt, int cf, int df, int w, int h, bool genMips = false);
    int    CreateTechnique(std::string path);

    void	 PushRT(int id);
    void	 PushRTLoad(int id);
    virtual void	 PopRT() = 0;

    bool IsOffscreenEnabled() const;
    bool IsOffscreenDebugEnabled() const;
    bool EnsureOffscreenTargets();
    void DestroyOffscreenTargets();
    bool BindOffscreenTarget(bool clear);
    int GetActiveOffscreenRT() const;
    bool IsCurrentOffscreenTarget() const;
    void CompleteOffscreenFrame();


    Texture* GetRTTexture(int id, int index);
    static ShaderFamilyId IdentifyShaderFamily(const std::string& vertexSource,
                          const std::string& fragmentSource,
                          const std::string& vertexName = "",
                          const std::string& fragmentName = "");
    ShaderBase* GetShader(const ShaderProgramKey& key);
    ShaderBase* GetShader(ShaderKey key, ShaderFamilyId family);
    ShaderBase*	GetShaderIdx(int id);
    size_t GetShaderProgramCount() const { return m_shaderPrograms.Size() + m_unkeyedShaderPrograms.size(); }
    Texture* GetTexture(int id);
    int FindTextureByResourceKey(const std::string& key) const;
    ResourceTableStats GetResourceTableStats() const;
    Technique* GetTechnique(int id);

    void DestroyShaders();
    void DestroyShader(int id);

    void DestroyRTs();
    void DestroyRT(int id);

    void DestroyTextures();
    void	DestroyTexture(int id);

    void DestroyTechniques();
    void DestroyTechnique(int id);



    std::vector<Technique*> m_techniques;
    std::vector<ShaderBase*>	m_shaders;
    std::vector<BaseRT*>		RTs;
    std::vector<Texture*>		Textures;
    GeneratedIBLCacheState m_generatedIBLCache;
    int							CurrentRT;
    GraphicsApi::E m_currentAPI;
	FaceCulling	m_FaceCulling;
    int	width, height;

  protected:
    virtual void OnShaderDestroying(ShaderBase&) {}
    virtual ShaderProgramFlow GetShaderProgramFlow() const { return ShaderProgramFlow::Default; }
    // Stable id of the active pipeline target (0 = default/non-Metal). Qualifies
    // ShaderProgramKey so target-specific shader programs never alias each other.
    virtual uint32_t GetShaderProgramTargetId() const { return 0; }
    // Records WaitForFrameSlot's wait under its own telemetry scope. The early call before input
    // runs between telemetry frames, so its duration is buffered and published by BeginFrame.
    void RecordFrameSlotWaitTelemetry(double elapsedMs);
    void PublishPendingFrameSlotWaitTelemetry();

  private:
    struct UnkeyedShaderEntry {
      ShaderBase* shader = nullptr;
      int index = -1;
    };
    double m_pendingFrameSlotWaitMs = 0.0;
    bool m_hasPendingFrameSlotWaitTelemetry = false;
    ShaderProgramCache m_shaderPrograms;
    // Callers that pass an invalid ShaderKey (ShaderKey()) are cached by the
    // exact (vertex source, fragment source, vertex name, fragment name, flow,
    // target) tuple so different sources can never share an entry.
    std::unordered_map<std::string, UnkeyedShaderEntry> m_unkeyedShaderPrograms;
    std::string BuildOffscreenDebugDirectory();
    std::string BuildOffscreenDebugPath(unsigned long long frameNumber);

    std::vector<int> m_offscreenRTs;
    int m_offscreenWidth = 0;
    int m_offscreenHeight = 0;
    int m_offscreenFrameIndex = 0;
    unsigned long long m_offscreenFrameCounter = 0;
    std::string m_offscreenDebugDir;
    bool m_offscreenDebugTimerStarted = false;
    std::chrono::steady_clock::time_point m_lastOffscreenDebugDump;
  };



#ifndef GETDRIVERBASE
  extern BaseDriver *g_pBaseDriver;
#define GETDRIVERBASE() g_pBaseDriver
#endif

}

#endif
