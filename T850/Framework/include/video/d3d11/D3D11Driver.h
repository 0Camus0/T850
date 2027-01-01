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

#ifndef T800_D3D11DRIVER_H
#define T800_D3D11DRIVER_H

#include <Config.h>

#include <video\BaseDriver.h>
#include <video/MutableGraphicsStateCache.h>
#include <video/d3d11/D3D11DeviceContext.h>
#include <video/d3d11/D3D11Device.h>
#include <video/d3d11/D3D11VertexBuffer.h>
#include <video/d3d11/D3D11IndexBuffer.h>
#include <video/d3d11/D3D11ConstantBuffer.h>
#include <video/d3d11/D3D11Compute.h>

#include <d3d11.h>
#include <dxgi.h>
#include <D3Dcompiler.h>

#include <wrl.h>
#include <wrl/client.h>
using namespace Microsoft::WRL;


namespace t850 {
  class D3DXDriver : public BaseDriver {
  public:
    D3DXDriver() { m_currentAPI = GraphicsApi::D3D11; }
    const char* ApiTag() const override { return "d3d11"; }
    bool SupportsRenderTargetMipGeneration() const override { return true; }
    bool SupportsCubeRenderTargets() const override { return true; }
    bool SupportsRenderTargetDepthFormat(int format) const override {
      return format == BaseRT::FD16 || BaseDriver::SupportsRenderTargetDepthFormat(format);
    }
    bool SupportsComputeShaders() const override { return m_featureLevel >= D3D_FEATURE_LEVEL_11_0; }
    // Feature level 11.0 guarantees only 8 compute UAV registers (32 needs
    // 11.1), so the sorted PBF kernels (widest: sorted whitewater, 4 UAVs)
    // are checked against this and the 8 storage-buffer floor.
    uint32_t MaxComputeUAVs() const override { return 8; }
    bool SupportsComputeTextures() const override { return m_supportsComputeTextures; }
    bool SupportsComputeTextures3D() const override { return m_supportsComputeTextures; }
    bool SupportsComputeStorageBindings(uint32_t readOnlyBuffers, uint32_t readWriteBuffers,
                                        uint32_t storageTextures) const override {
      // Feature level 11_0 gives a compute stage 8 UAV slots (structured UAV buffers and
      // typed UAV storage textures share them) and 128 SRV slots (structured read buffers).
      return readOnlyBuffers <= 128u && readWriteBuffers + storageTextures <= 8u;
    }
    bool SupportsComputeThreadGroup(uint32_t x, uint32_t y, uint32_t z) const override {
      // Compute Shader 5.0: up to 1024 threads per group, X/Y <= 1024, Z <= 64.
      return x > 0u && y > 0u && z > 0u && x <= 1024u && y <= 1024u && z <= 64u &&
             static_cast<uint64_t>(x) * y * z <= 1024u;
    }
    void	InitDriver();
    void	CreateSurfaces();
    void	DestroySurfaces();
    void	Update();
    void	DestroyDriver();
    void	SetWindow(void *window);
    void  SetWindowHandle(const WindowHandle& handle) override;
    void	SetDimensions(int, int);
    void SetBlendState(BlendStates state) override;
    void SetDepthStencilState(DepthStencilStates state) override;
	  void SetCullFace(FaceCulling state) override;

    void SaveScreenshot(std::string path) override;
    void SaveRTToFile(int rtID, int attachment, std::string path) override;
    bool ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) override;

    bool ResizeSwapchain(int newW, int newH) override;
    void SetViewport(float x, float y, float w, float h) override;
    void SetScissorRect(int x, int y, int w, int h) override;
#ifdef T850_RENDER_TRACE
    void RefreshTracePendingRenderState() override;
#endif

    void	 PopRT();

    void	Clear();
    void	ClearWithColor(float r, float g, float b, float a) override;
    void  ClearBackbufferWithColor(float r, float g, float b, float a) override;
    void	SwapBuffers();
    void  CompleteFrame(FrameCompletionMode mode = FrameCompletionMode::Present) override;
    std::unique_ptr<ComputePipeline> CreateComputePipeline(const ComputePipelineDesc& desc) override;
    std::unique_ptr<ComputeBuffer> CreateComputeBuffer(const ComputeBufferDesc& desc,
                              const void* initialData = nullptr) override;
    std::unique_ptr<ComputeTexture3D> CreateComputeTexture3D(const ComputeTexture3DDesc& desc,
                              const void* initialData = nullptr) override;
    bool DispatchCompute(ComputePipeline& pipeline,
               const std::vector<ComputeBindingDesc>& bindings,
               uint32_t groupCountX, uint32_t groupCountY, uint32_t groupCountZ) override;
    bool ReadComputeBuffer(ComputeBuffer& buffer, void* destination, size_t byteCount) override;

    HWND	hwnd;

    D3D11_VIEWPORT viewport;
    D3D_FEATURE_LEVEL m_featureLevel = D3D_FEATURE_LEVEL_9_1;
    bool m_supportsComputeTextures = false;
    //D3D11_VIEWPORT viewport_RT;

    /*STATES*/
    ComPtr<ID3D11BlendState> m_BlendStateAdditive;
    ComPtr<ID3D11BlendState> m_BlendStateOpaque;
    ComPtr<ID3D11BlendState> m_BlendStateAlphaBlend;
    ComPtr<ID3D11BlendState> m_BlendStateNonPremultiplied;

    ComPtr<ID3D11DepthStencilState> m_depthStateReadWrite;
    ComPtr<ID3D11DepthStencilState> m_depthStateNone;
    ComPtr<ID3D11DepthStencilState> m_depthStateRead;

    ComPtr<ID3D11RasterizerState> m_RasterStateWireframe;
    ComPtr<ID3D11RasterizerState> m_RasterStateCullNone;
    ComPtr<ID3D11RasterizerState> m_RasterStateCullClockWise;
    ComPtr<ID3D11RasterizerState> m_RasterStateCullCounterClockwise;
    MutableGraphicsStateCache m_stateCache;
  };
}

#endif
