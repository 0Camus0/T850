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

#ifndef T800_GLDRIVER_H
#define T800_GLDRIVER_H

#include <Config.h>
#include <video/BaseDriver.h>
#include <video/MutableGraphicsStateCache.h>
#ifdef T850_HEADLESS
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl31.h>
#include <assert.h>
#include <fcntl.h>
#include <gbm.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#else
#ifdef OS_WINDOWS
#if defined(USING_OPENGL_ES20)
#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#elif defined(USING_OPENGL_ES30)
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#elif defined(USING_OPENGL_ES31)
#include <EGL/egl.h>
#include <GLES3/gl31.h>
#elif defined(USING_OPENGL)
#include <GL/glew.h>
#include <SDL3/SDL.h>
#else
#include <GL/glew.h>
#include <SDL3/SDL.h>
#endif
#elif defined(OS_LINUX)
#if defined(USING_OPENGL_ES20)
#include <EGL/egl.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#elif defined(USING_OPENGL_ES30)
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#elif defined(USING_OPENGL_ES31)
#include <EGL/egl.h>
#include <GLES3/gl31.h>
#elif defined(USING_OPENGL)
#include <GL/glew.h>
#else
#include <GL/glew.h>
#endif
#endif
#endif

#include <unordered_map>
#include <vector>

// Include all GL component headers
#include <video/gl/GLDeviceContext.h>
#include <video/gl/GLDevice.h>
#include <video/gl/GLVertexBuffer.h>
#include <video/gl/GLIndexBuffer.h>
#include <video/gl/GLConstantBuffer.h>

namespace t850 {

  class GLDriver : public BaseDriver {
  public:
    GLDriver() { m_currentAPI = GraphicsApi::OPENGL; }
    const char* ApiTag() const override { return "gl"; }
        bool SupportsComputeShaders() const override { return m_computeShadersSupported; }
        bool SupportsComputeTextures() const override { return m_computeTexturesSupported; }
        // GL 4.3 image units cover GL_TEXTURE_3D; a volume is not an array texture, so
        // glBindImageTexture binds the whole level and `layered` does not apply.
        bool SupportsComputeTextures3D() const override { return m_computeTexturesSupported; }
        bool UsesGLSL() const override { return true; }
        bool NeedsVFlip() const override { return true; }
        bool SupportsRenderTargetMipGeneration() const override { return true; }
        bool SupportsCubeRenderTargets() const override { return true; }
        bool SupportsComparisonSamplers() const override { return true; }
        bool SupportsDeferredRendering() const override { return false; }
    void	InitDriver();
    void	CreateSurfaces();
    void	DestroySurfaces();
    void	Update();
    void	DestroyDriver();
    void	SetWindow(void *window);
    void  SetWindowHandle(const WindowHandle& handle) override;
    void	SetDimensions(int, int);
    bool  ResizeSwapchain(int newW, int newH) override;
    void SetViewport(float x, float y, float w, float h) override;
    void SetScissorRect(int x, int y, int w, int h) override;
    void SetBlendState(BlendStates state) override;
    void SetDepthStencilState(DepthStencilStates state) override;
    void SaveScreenshot(std::string path) override;
    void SaveRTToFile(int rtID, int attachment, std::string path) override;
    bool ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) override;
#if defined(USING_OPENGL)
    std::unique_ptr<ComputePipeline> CreateComputePipeline(const ComputePipelineDesc& desc) override;
    std::unique_ptr<ComputeBuffer> CreateComputeBuffer(const ComputeBufferDesc& desc,
                                                       const void* initialData = nullptr) override;
    std::unique_ptr<ComputeTexture3D> CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                                                             const void* initialData = nullptr) override;
    bool DispatchCompute(ComputePipeline& pipeline,
                         const std::vector<ComputeBindingDesc>& bindings,
                         uint32_t groupCountX, uint32_t groupCountY, uint32_t groupCountZ) override;
    bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) override;
    bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                        uint32_t storageTextures) const override;
    bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const override;
    // One persistent, grow-only SSBO that carries the inline buffer bindings (body lists and
    // velocities) the fluid solver passes without a ComputeBuffer object.
    GLuint EnsureInlineStorageBuffer(uint32_t byteCount, const void* data);
    // Transient `std140` uniform blocks are bump-allocated from one persistent buffer: a
    // glGenBuffers/glBufferData/glDeleteBuffers per dispatch dominates the solver's frame
    // time at ~2000 dispatches (W-28 step 6).
    uint32_t AllocateDispatchConstants(const uint32_t* data, uint32_t byteCount);
    void ResetDispatchConstants();
    // GL limit queries force a round trip, and the fluid solver dispatches ~2000 times a
    // frame, so they are read once and reused.
    struct ComputeLimits {
      uint32_t maxWorkGroups[3] = {65535u, 65535u, 65535u};
      uint32_t maxWorkGroupSize[3] = {1024u, 1024u, 64u};
      uint32_t maxWorkGroupInvocations = 1024u;
      uint32_t maxTextureUnits = 16u;
      uint32_t maxImageUnits = 8u;
      uint32_t maxStorageBlocks = 8u;
      uint32_t maxStorageBindings = 8u;
      uint32_t uniformBufferAlignment = 256u;
      bool initialized = false;
    };
    const ComputeLimits& ComputeLimitsCached() const;
    // GL_MAX_COMPUTE_SHADER_STORAGE_BLOCKS (cached above); GLES 3.1's
    // minimum is 4, so this is not floored at the BaseDriver default of 8.
    uint32_t MaxComputeStorageBuffersPerStage() const override {
      return ComputeLimitsCached().maxStorageBlocks;
    }
    // GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS (cached above): the valid SSBO binding
    // points are 0 .. count-1; a kernel binding index must be below this, independent
    // of how many SSBO blocks the stage declares.
    uint32_t MaxComputeStorageBufferBindings() const override {
      return ComputeLimitsCached().maxStorageBindings;
    }
#endif
	void SetCullFace(FaceCulling state) override;
#ifdef T850_RENDER_TRACE
    void RefreshTracePendingRenderState() override;
#endif

    void	PopRT();

    void	Clear();
    void	ClearWithColor(float r, float g, float b, float a) override;
    void  ClearBackbufferWithColor(float r, float g, float b, float a) override;
    void	SwapBuffers();
    void  CompleteFrame(FrameCompletionMode mode = FrameCompletionMode::Present) override;
    bool	CheckExtension(std::string s);
#if defined(USING_OPENGL_ES20) || defined(USING_OPENGL_ES30) || defined(USING_OPENGL_ES31)
    EGLDisplay			eglDisplay;
    EGLConfig			eglConfig;
    EGLSurface			eglSurface;
    EGLContext			eglContext;

    EGLNativeWindowType	eglWindow;
#endif
    GLint				CurrentFBO;
#if defined(USING_OPENGL) || defined(USING_OPENGL_ES30) || defined(USING_OPENGL_ES31)
    static GLenum		DrawBuffers[16];
#endif
    void*               m_sdlWindow = nullptr;
    std::vector<std::string>	ExtensionsTok;
    std::string					Extensions;

    private:
    MutableGraphicsStateCache m_stateCache;
#if defined(T850_HEADLESS) || defined(USING_OPENGL) || defined(USING_OPENGL_ES30) || defined(USING_OPENGL_ES31)
        void FenceOffscreenTarget(int rt);
        void WaitForOffscreenTargetFence(int rt);
        void DestroyOffscreenFences();
        std::unordered_map<int, GLsync> m_offscreenFences;
#endif
        bool m_computeShadersSupported = false;
        bool m_computeTexturesSupported = false;
        GLuint m_inlineStorageBuffer = 0;
        uint32_t m_inlineStorageBytes = 0;
        mutable ComputeLimits m_computeLimits;
        GLuint m_dispatchConstantsBuffer = 0;
        uint32_t m_dispatchConstantsCapacity = 0;
        uint32_t m_dispatchConstantsOffset = 0;
  };
}
#endif
