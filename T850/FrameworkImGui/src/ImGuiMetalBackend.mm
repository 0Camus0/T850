/*********************************************************
* T850 Engine — Metal Backend
*
* ImGuiMetalBackend.mm: Dear ImGui renderer backend for the native Metal driver
* (imgui_impl_metal + imgui_impl_sdl3). Mirrors ImGuiVulkanBackend.
*
* Frame model:
*  - NewFrame(): validates the overlay target layout, makes sure the driver has a
*    backbuffer render pass / descriptor for this frame, and hands the render pass
*    descriptor to ImGui_ImplMetal_NewFrame (ImGui derives its pipeline state from
*    the color/depth attachment formats).
*  - RenderDrawData(): asks the driver to (re)open the backbuffer encoder if needed
*    and submits the ImGui draw data on the driver's current command buffer and
*    render encoder. The driver ends the encoder in CompleteFrame().
*  - Texture IDs are raw MTLTexture pointers (imgui_impl_metal's native identifier).
*********************************************************/

#include <pch.h>

#include <imgui/ImGuiRendererBackend.h>

#if defined(OS_MAC)

#include <imgui.h>
#include <imgui_impl_metal.h>
#include <imgui_impl_sdl3.h>
#include <SDL3/SDL.h>
#include <video/metal/MetalDriver.h>

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

namespace t850 {
namespace {

inline id<MTLDevice> ToMTLDevice(void* handle) {
  return handle ? (__bridge id<MTLDevice>)handle : nil;
}

inline id<MTLCommandBuffer> ToMTLCommandBuffer(void* handle) {
  return handle ? (__bridge id<MTLCommandBuffer>)handle : nil;
}

inline id<MTLRenderCommandEncoder> ToMTLRenderEncoder(void* handle) {
  return handle ? (__bridge id<MTLRenderCommandEncoder>)handle : nil;
}

inline MTLRenderPassDescriptor* ToMTLRenderPassDescriptor(void* handle) {
  return handle ? (__bridge MTLRenderPassDescriptor*)handle : nil;
}

class ImGuiMetalBackend final : public ImGuiRendererBackend {
public:
  ~ImGuiMetalBackend() override { Shutdown(); }

  bool Init(RootFramework* framework, void* nativeWindow) override {
    if (!framework || !framework->pVideoDriver ||
        framework->pVideoDriver->m_currentAPI != GraphicsApi::METAL ||
        !nativeWindow) return false;

    m_driver = static_cast<MetalDriver*>(framework->pVideoDriver);
    id<MTLDevice> device = ToMTLDevice(m_driver->GetMTLDevice());
    if (!device) {
      T8_LOG_ERROR("[ImGui] Metal backend init failed: driver has no MTLDevice");
      return false;
    }

    auto* window = static_cast<SDL_Window*>(nativeWindow);
    if (!ImGui_ImplSDL3_InitForMetal(window)) {
      T8_LOG_ERROR("[ImGui] ImGui_ImplSDL3_InitForMetal failed");
      m_driver = nullptr;
      return false;
    }
    m_platformInitialized = true;

    if (!ImGui_ImplMetal_Init(device)) {
      T8_LOG_ERROR("[ImGui] ImGui_ImplMetal_Init failed");
      Shutdown();
      return false;
    }
    m_rendererInitialized = true;
    m_targetLayout = m_driver->GetRenderTargetLayout();
    m_targetReady = false;
    m_warnedMissingPass = false;
    return true;
  }

  void Shutdown() override {
    ReleaseTextureIDs();
    if (m_rendererInitialized && m_driver) {
      // Make sure no in-flight command buffer still references ImGui's pipeline
      // state / font atlas textures when imgui_impl_metal releases them.
      m_driver->WaitForGPU();
      ImGui_ImplMetal_Shutdown();
    }
    m_rendererInitialized = false;
    if (m_platformInitialized) {
      ImGui_ImplSDL3_Shutdown();
      m_platformInitialized = false;
    }
    m_driver = nullptr;
    m_targetLayout = {};
    m_targetReady = false;
    m_warnedMissingPass = false;
  }

  void NewFrame() override {
    if (!m_driver) return;

    const RenderTargetLayout layout = m_driver->GetRenderTargetLayout();
    m_targetReady = ValidateOverlayLayout(*m_driver, layout);
    if (m_targetReady && layout != m_targetLayout) {
      // Overlay target format changed (e.g. swapchain recreation / HDR target):
      // wait for the GPU, drop device objects (clears the pipeline cache keyed by
      // FramebufferDescriptor) and rebuild them for the new attachment formats.
      m_driver->WaitForGPU();
      if (m_rendererInitialized) {
        ImGui_ImplMetal_DestroyDeviceObjects();
        id<MTLDevice> device = ToMTLDevice(m_driver->GetMTLDevice());
        if (device)
          ImGui_ImplMetal_CreateDeviceObjects(device);
      }
      m_targetLayout = layout;
    }

    if (m_targetReady && m_rendererInitialized) {
      // ImGui_ImplMetal_NewFrame reads sampleCount/pixelFormat from the colour
      // and depth attachment TEXTURES of the descriptor, so the drawable must be
      // acquired (backbuffer) before asking the driver for the pass descriptor.
      if (layout.surface && !m_driver->EnsureBackbufferDrawable()) {
        m_targetReady = false;
      } else {
        MTLRenderPassDescriptor* passDescriptor =
          ToMTLRenderPassDescriptor(m_driver->CurrentRenderPassDescriptor());
        if (passDescriptor) {
          ImGui_ImplMetal_NewFrame(passDescriptor);
        } else {
          // No valid descriptor: skip the whole overlay frame instead of letting
          // RenderDrawData use a nil/stale framebuffer descriptor.
          m_targetReady = false;
          if (!m_warnedMissingPass) {
            m_warnedMissingPass = true;
            T8_LOG_ERROR("[ImGui] Metal overlay has no render pass descriptor; skipping ImGui frame");
          }
        }
      }
    }
    ImGui_ImplSDL3_NewFrame();
  }

  void RenderDrawData(ImDrawData* drawData) override {
    if (!m_driver || !drawData || !m_rendererInitialized) return;
    if (!m_targetReady || !ValidateOverlayDraw(*m_driver, m_targetLayout)) return;

    // Preserve content: only opens a LOAD backbuffer pass if no encoder is active.
    if (m_targetLayout.surface) {
      if (!m_driver->EnsureBackbufferDrawable()) {
        m_targetReady = false;
        return;
      }
      m_driver->EnsureBackbufferRenderPass();
    }
    // Refresh ImGui's framebuffer descriptor from the pass we are about to draw
    // into (target may have been (re)opened between NewFrame and RenderDrawData;
    // the pipeline cache is keyed by these attachment formats).
    MTLRenderPassDescriptor* passDescriptor =
      ToMTLRenderPassDescriptor(m_driver->CurrentRenderPassDescriptor());
    if (!passDescriptor) {
      m_targetReady = false;
      return;
    }
    ImGui_ImplMetal_NewFrame(passDescriptor);
    id<MTLCommandBuffer> commandBuffer = ToMTLCommandBuffer(m_driver->CurrentCommandBuffer());
    id<MTLRenderCommandEncoder> renderEncoder = ToMTLRenderEncoder(m_driver->CurrentRenderEncoder());
    if (!commandBuffer || !renderEncoder) return;
    ImGui_ImplMetal_RenderDrawData(drawData, commandBuffer, renderEncoder);

    // Multi-viewport: imgui_impl_metal's RenderWindow() builds its platform-window
    // render passes with only a colour attachment, but shares the single
    // FramebufferDescriptor stored by ImGui_ImplMetal_NewFrame(). The driver's
    // backbuffer pass always carries a depth attachment, so reset the descriptor to
    // the colour-only shape for the platform windows that ImGuiSystem::Render()
    // draws right after RenderDrawData() (otherwise Metal validation fails with
    // "depth attachment pixelFormat must be Invalid, as no texture is set").
    if ((ImGui::GetIO().ConfigFlags & ImGuiConfigFlags_ViewportsEnable) != 0) {
      id<MTLTexture> colorTexture = passDescriptor.colorAttachments[0].texture;
      if (colorTexture) {
        MTLRenderPassDescriptor* platformDescriptor = [MTLRenderPassDescriptor renderPassDescriptor];
        platformDescriptor.colorAttachments[0].texture = colorTexture;
        ImGui_ImplMetal_NewFrame(platformDescriptor);
      }
    }
  }

  ImTextureID GetTextureID(Texture* texture, ImGuiTextureMode) override {
    if (!texture) return (ImTextureID)0;
    // imgui_impl_metal's native texture identifier is the MTLTexture pointer itself.
    auto* metalTexture = static_cast<MetalTexture*>(texture);
    if (!metalTexture->m_texture) return (ImTextureID)0;
    return (ImTextureID)(uintptr_t)metalTexture->m_texture;
  }

  void PruneTextureIDs(const std::unordered_set<Texture*>&) override {}
  void ReleaseTextureIDs() override {}

private:
  MetalDriver* m_driver = nullptr;
  bool m_platformInitialized = false;
  bool m_rendererInitialized = false;
  RenderTargetLayout m_targetLayout;
  bool m_targetReady = false;
  bool m_warnedMissingPass = false;
};

} // namespace

std::unique_ptr<ImGuiRendererBackend> CreateImGuiMetalBackend() {
  return std::make_unique<ImGuiMetalBackend>();
}

} // namespace t850

#endif // OS_MAC
