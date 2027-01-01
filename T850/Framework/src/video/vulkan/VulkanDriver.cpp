#include <pch.h>
/*********************************************************
 * T850 Engine — Vulkan Backend
 * VulkanDriver.cpp: Driver lifecycle, command infrastructure,
 *                   pipeline management, rendering operations.
 *********************************************************/

#include <utils/Log.h>
#include <cstdarg>
#include <cstdio>
// Anything still allocated when a VMA memory block is destroyed is reported through
// T8_LOG_ERROR in every build (Debug also keeps VMA's leak assert). The macro must be
// defined before the first vk_mem_alloc.h include (VulkanDriver.h includes it).
// VMA expands it inside vk_mem_alloc.h, so go through this helper: T8_LOG_ERROR's
// __FILE__ stays at VulkanDriver.cpp instead of embedding the third-party header path.
namespace t850 {
  namespace {
    void LogVmaLeak(const char* format, ...) {
      char message[2048];
      va_list args;
      va_start(args, format);
      std::vsnprintf(message, sizeof(message), format, args);
      va_end(args);
      T8_LOG_ERROR("%s", message);
    }
  }
}
#define VMA_LEAK_LOG_FORMAT(format, ...) t850::LogVmaLeak("[Vulkan][VMA] " format, __VA_ARGS__)

#include <video/vulkan/VulkanDriver.h>

#if defined(OS_WINDOWS) || defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)

#define VMA_IMPLEMENTATION
#if __has_include(<vma/vk_mem_alloc.h>)
#include <vma/vk_mem_alloc.h>
#else
#include <vk_mem_alloc.h>
#endif

#if defined(OS_WINDOWS)
#include <glslang/Include/glslang_c_interface.h>
#include <glslang/Public/resource_limits_c.h>
#endif

#if defined(OS_WINDOWS) || defined(OS_LINUX) || defined(OS_MAC)
#include <SDL3/SDL_vulkan.h>
#elif defined(OS_ANDROID)
#include <android/native_window.h>
#endif

#include <utils/Log.h>
#include <utils/RuntimeProfile.h>
#include <utils/ShaderDiskCache.h>
#include <utils/SPIRVReflection.h>
#include <debug/Profiler.h>
#include <debug/RenderTrace.h>
#include <debug/RuntimeTelemetry.h>
#include <debug/GpuTimestampProfiler.h>
#include <iostream>
#include <fstream>
#include <string>
#include <cassert>
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <algorithm>
#include <utility>

namespace t850 {

  namespace {
    uint32_t VulkanFramesInFlightEnv() {
      const char* value = std::getenv("T850_VULKAN_FRAMES");
      if (!value || !value[0]) return VulkanDriver::kFramesInFlight;
      char* end = nullptr;
      const long parsed = std::strtol(value, &end, 10);
      if (!end || end == value || *end != '\0') {
        T8_LOG_ERROR("[Vulkan] Invalid T850_VULKAN_FRAMES='%s'; expected 1|2|3, using %u",
                     value, VulkanDriver::kFramesInFlight);
        return VulkanDriver::kFramesInFlight;
      }
      const long clamped = (std::min)((std::max)(parsed, 1L),
                                      static_cast<long>(VulkanDriver::kBackBufferCount));
      if (clamped != parsed)
        T8_LOG_ERROR("[Vulkan] T850_VULKAN_FRAMES='%s' out of range; clamping to %ld", value, clamped);
      return static_cast<uint32_t>(clamped);
    }

    std::string GetVulkanDriverCacheSignature(VkPhysicalDevice physicalDevice) {
      std::ostringstream sig;
      sig << "vulkan;shaderCompiler=glslang-hlsl-spv1.0;pipelineCache=1";
      if (!physicalDevice)
        return sig.str();
      VkPhysicalDeviceProperties props = {};
      vkGetPhysicalDeviceProperties(physicalDevice, &props);
      sig << ";deviceName=" << props.deviceName
          << ";vendor=" << props.vendorID
          << ";device=" << props.deviceID
          << ";driver=" << props.driverVersion
          << ";api=" << props.apiVersion;
      return sig.str();
    }

    VkSurfaceTransformFlagBitsKHR ChooseSwapchainPreTransform(const VkSurfaceCapabilitiesKHR& caps) {
      if (caps.supportedTransforms & VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
        return VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR;
      return caps.currentTransform;
    }

    VkCompositeAlphaFlagBitsKHR ChooseSwapchainCompositeAlpha(const VkSurfaceCapabilitiesKHR& caps) {
      constexpr VkCompositeAlphaFlagBitsKHR kPreferred[] = {
        VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
        VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR,
        VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR,
      };
      for (const VkCompositeAlphaFlagBitsKHR alpha : kPreferred) {
        if (caps.supportedCompositeAlpha & alpha)
          return alpha;
      }
      return VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR;
    }

    // Resolves the swap chain extent from the surface caps. A freshly created or resized
    // Android surface reports currentExtent 0x0 until the window is laid out; taking that
    // verbatim builds a 0x0 swap chain that every vkQueuePresentKHR rejects as
    // OUT_OF_DATE and that the engine never recovers from. Returns false when the surface
    // has no usable extent yet, so callers can defer instead of destroying the good chain.
    bool ResolveSwapchainExtent(const VkSurfaceCapabilitiesKHR& caps, int requestedWidth,
                                int requestedHeight, VkExtent2D& extent) {
      if (caps.currentExtent.width != UINT32_MAX && caps.currentExtent.height != UINT32_MAX &&
          caps.currentExtent.width > 0 && caps.currentExtent.height > 0) {
        extent = caps.currentExtent;
        return true;
      }
      if (requestedWidth <= 0 || requestedHeight <= 0) return false;
      if (caps.maxImageExtent.width == 0 || caps.maxImageExtent.height == 0) return false;
      const uint32_t width = std::clamp(static_cast<uint32_t>(requestedWidth),
                                        caps.minImageExtent.width, caps.maxImageExtent.width);
      const uint32_t height = std::clamp(static_cast<uint32_t>(requestedHeight),
                                         caps.minImageExtent.height, caps.maxImageExtent.height);
      if (width == 0 || height == 0) return false;
      extent = { width, height };
      return true;
    }

    bool ShouldRecreateSwapchainAfterSuboptimal(VkPhysicalDevice physicalDevice,
                                                VkSurfaceKHR surface,
                                                VkExtent2D swapchainExtent) {
#if defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)
      if (!physicalDevice || !surface)
        return true;

      VkSurfaceCapabilitiesKHR caps = {};
      const VkResult res = vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physicalDevice, surface, &caps);
      if (res != VK_SUCCESS)
        return true;

      if (caps.currentExtent.width == UINT32_MAX || caps.currentExtent.height == UINT32_MAX)
        return false;

      return caps.currentExtent.width != swapchainExtent.width ||
             caps.currentExtent.height != swapchainExtent.height;
#else
      (void)physicalDevice;
      (void)surface;
      (void)swapchainExtent;
      return true;
#endif
    }

    void LogIgnoredStableSuboptimalSwapchainOnce() {
#if defined(OS_ANDROID) || defined(OS_LINUX) || defined(OS_MAC)
      static bool logged = false;
      if (!logged) {
        T8_LOG_INFO("[Vulkan] Swapchain is suboptimal but surface extent is unchanged; keeping it to avoid per-frame recreation");
        logged = true;
      }
#endif
    }
  }

  extern Device*        T8Device;
  extern DeviceContext*  T8DeviceContext;

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Pipeline Management & Rendering
  // ══════════════════════════════════════════════════════

  void VulkanDriver::OnShaderDestroying(ShaderBase& shader) {
    for (auto it = m_pipelineCache.begin(); it != m_pipelineCache.end();) {
      if (it->first.program == shader.programKey) {
        if (m_device && it->second)
          vkDestroyPipeline(m_device, it->second, nullptr);
        it = m_pipelineCache.erase(it);
        ++m_pipelineCacheEvictions;
      } else {
        ++it;
      }
    }
  }

  void VulkanDriver::ClearPipelineCache() {
    for (auto& entry : m_pipelineCache)
      if (m_device && entry.second) vkDestroyPipeline(m_device, entry.second, nullptr);
    m_pipelineCacheEvictions += m_pipelineCache.size();
    m_pipelineCache.clear();
  }

  VkPipeline VulkanDriver::GetOrCreatePipeline(VulkanShader* shader, uint8_t numColorAttachments,
                                                VkFormat colorFormat, VkFormat depthFormat) {
    VulkanPipelineKey key = {};
    key.program = shader->programKey;
    key.blend = (uint8_t)m_currentBlend;
    key.depth = (uint8_t)m_currentDepth;
    key.cull = (uint8_t)m_currentCull;
    key.numColorAttachments = numColorAttachments;
    auto* vkContext = static_cast<VulkanDeviceContext*>(T8DeviceContext);
    key.topology = (uint8_t)vkContext->GetTopology();
    if (!shader->m_vertexAttributes.empty()) {
      key.vertexStride = vkContext->GetVertexStride() ? vkContext->GetVertexStride() : shader->m_vertexBinding.stride;
    }
    key.colorFormat = colorFormat;
    key.depthFormat = depthFormat;
    VkRenderPass renderPass = (m_renderPassActive && m_activeRenderPass)
      ? m_activeRenderPass
      : m_backbufferRenderPass;
    if (CurrentRT >= 0 && CurrentRT < (int)RTs.size()) {
      VulkanRT* rt = static_cast<VulkanRT*>(RTs[CurrentRT]);
      renderPass = rt->m_renderPass;
    }
    key.renderPass = VulkanRenderPassKey(renderPass);

    auto it = m_pipelineCache.find(key);
    if (it != m_pipelineCache.end()) {
      ++m_pipelineCacheHits;
      T8_LOG_TRACE("[Vulkan] Pipeline cache hit: shader=%p topo=%d blend=%d depth=%d",
                   shader, key.topology, key.blend, key.depth);
      return it->second;
    }
    ++m_pipelineCacheMisses;

    // Shader stages
    VkPipelineShaderStageCreateInfo stages[2] = {};
    stages[0].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT;
    stages[0].module = shader->m_vertModule;
    stages[0].pName = "VS";
    stages[1].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT;
    stages[1].module = shader->m_fragModule;
    stages[1].pName = "FS";

    // Vertex input (use shader's reflection data or empty for now)
    VkPipelineVertexInputStateCreateInfo vertexInput = { VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO };
    VkVertexInputBindingDescription vertexBinding = shader->m_vertexBinding;
    vertexBinding.stride = key.vertexStride;
    if (!shader->m_vertexAttributes.empty()) {
      vertexInput.vertexBindingDescriptionCount = 1;
      vertexInput.pVertexBindingDescriptions = &vertexBinding;
      vertexInput.vertexAttributeDescriptionCount = (uint32_t)shader->m_vertexAttributes.size();
      vertexInput.pVertexAttributeDescriptions = shader->m_vertexAttributes.data();
    }

    VkPipelineInputAssemblyStateCreateInfo inputAssembly = { VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO };
    inputAssembly.topology = (VkPrimitiveTopology)key.topology;

    // Dynamic viewport/scissor
    VkPipelineViewportStateCreateInfo viewportState = { VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO };
    viewportState.viewportCount = 1;
    viewportState.scissorCount = 1;

    // Rasterizer
    VkPipelineRasterizationStateCreateInfo rasterizer = { VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO };
    rasterizer.polygonMode = VK_POLYGON_MODE_FILL;
    rasterizer.lineWidth = 1.0f;
    switch (m_currentCull) {
      case FRONT_FACES:    rasterizer.cullMode = VK_CULL_MODE_BACK_BIT;  break;
      case BACK_FACES:     rasterizer.cullMode = VK_CULL_MODE_FRONT_BIT; break;
      case FRONT_AND_BACK: rasterizer.cullMode = VK_CULL_MODE_NONE;      break;
      default:             rasterizer.cullMode = VK_CULL_MODE_BACK_BIT;  break;
    }
    // Negative viewport height flips winding, so use clockwise front face
    rasterizer.frontFace = VK_FRONT_FACE_CLOCKWISE;
    rasterizer.depthClampEnable = VK_FALSE;
    rasterizer.rasterizerDiscardEnable = VK_FALSE;
    rasterizer.depthBiasEnable = VK_FALSE;

    // Multisampling
    VkPipelineMultisampleStateCreateInfo multisampling = { VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO };
    multisampling.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;

    // Depth/stencil
    VkPipelineDepthStencilStateCreateInfo depthStencil = { VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO };
    switch (m_currentDepth) {
      case DEPTH_DEFAULT: case READ_WRITE:
        depthStencil.depthTestEnable = VK_TRUE;
        depthStencil.depthWriteEnable = VK_TRUE;
        depthStencil.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
        break;
      case READ:
        depthStencil.depthTestEnable = VK_TRUE;
        depthStencil.depthWriteEnable = VK_FALSE;
        depthStencil.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
        break;
      case NONE:
        depthStencil.depthTestEnable = VK_FALSE;
        depthStencil.depthWriteEnable = VK_FALSE;
        break;
    }

    // Color blend
    std::vector<VkPipelineColorBlendAttachmentState> blendAttachments(numColorAttachments);
    for (auto& att : blendAttachments) {
      att.colorWriteMask = VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT |
                           VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
      switch (m_currentBlend) {
        case BLEND_DEFAULT: case BLEND_OPAQUE:
          att.blendEnable = VK_FALSE;
          break;
        case ADDITIVE:
          att.blendEnable = VK_TRUE;
          att.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
          att.dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
          att.colorBlendOp = VK_BLEND_OP_ADD;
          att.srcAlphaBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
          att.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
          att.alphaBlendOp = VK_BLEND_OP_ADD;
          break;
        case ALPHA_BLEND:
          att.blendEnable = VK_TRUE;
          att.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
          att.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
          att.colorBlendOp = VK_BLEND_OP_ADD;
          att.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
          att.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
          att.alphaBlendOp = VK_BLEND_OP_ADD;
          break;
        case NON_PREMULTIPLIED:
          att.blendEnable = VK_TRUE;
          att.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
          att.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
          att.colorBlendOp = VK_BLEND_OP_ADD;
          att.srcAlphaBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
          att.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
          att.alphaBlendOp = VK_BLEND_OP_ADD;
          break;
      }
    }

    VkPipelineColorBlendStateCreateInfo colorBlend = { VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO };
    colorBlend.attachmentCount = numColorAttachments;
    colorBlend.pAttachments = blendAttachments.data();

    // Dynamic states
    VkDynamicState dynamicStates[] = { VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR };
    VkPipelineDynamicStateCreateInfo dynamicState = { VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO };
    dynamicState.dynamicStateCount = 2;
    dynamicState.pDynamicStates = dynamicStates;

    VkGraphicsPipelineCreateInfo pipelineCI = { VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO };
    pipelineCI.stageCount = 2;
    pipelineCI.pStages = stages;
    pipelineCI.pVertexInputState = &vertexInput;
    pipelineCI.pInputAssemblyState = &inputAssembly;
    pipelineCI.pViewportState = &viewportState;
    pipelineCI.pRasterizationState = &rasterizer;
    pipelineCI.pMultisampleState = &multisampling;
    pipelineCI.pDepthStencilState = &depthStencil;
    pipelineCI.pColorBlendState = &colorBlend;
    pipelineCI.pDynamicState = &dynamicState;
    pipelineCI.layout = shader->m_pipelineLayout;
    // Use canonical backbuffer pass for pipeline creation when on backbuffer;
    // the LOAD variant is render-pass-compatible, so pipelines work with both.
    pipelineCI.renderPass = renderPass;
    pipelineCI.subpass = 0;

    VkPipeline pipeline = VK_NULL_HANDLE;
    VkResult res = T8_TELEMETRY_CALL("pipeline.create.graphics", vkCreateGraphicsPipelines(m_device, m_vkPipelineCache, 1, &pipelineCI, nullptr, &pipeline));
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] CreateGraphicsPipelines failed res=%d shader=%p blend=%d depth=%d cull=%d",
                   res, shader, key.blend, key.depth, key.cull);
      return VK_NULL_HANDLE;
    }

    T8_LOG_DEBUG("[Vulkan] Pipeline created: shader=%p blend=%d depth=%d cull=%d topo=%d stride=%u colors=%d renderPass=0x%llx",
           shader, key.blend, key.depth, key.cull, key.topology, key.vertexStride, key.numColorAttachments, key.renderPass);
    m_pipelineCache[key] = pipeline;
#ifdef T850_RENDER_TRACE
    if (T8_TRACE_ACTIVE()) {
      TracePSORec rec;
      rec.backend                 = "vulkan";
      rec.shader_id               = g_renderTracer->LookupShaderId(shader);
      rec.shader_key_bits         = shader ? shader->key.bits : 0;
      rec.blend                   = key.blend;
      rec.depth                   = key.depth;
      rec.cull                    = key.cull;
      rec.topology                = key.topology;
      rec.num_color_attachments   = key.numColorAttachments;
      rec.color_formats.push_back((uint32_t)key.colorFormat);
      rec.depth_format            = (uint32_t)key.depthFormat;
      rec.vertex_stride           = key.vertexStride;
      rec.render_pass             = key.renderPass;
      g_renderTracer->EvCreatePSO(rec);
    }
#endif
    return pipeline;
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Core lifecycle
  // ══════════════════════════════════════════════════════

  void VulkanDriver::SetWindow(void* window) {
    m_nativeWindow = window;
#if defined(OS_WINDOWS)
    if (!m_nativeWindow) m_nativeWindow = GetActiveWindow();
#endif
    // Surface creation is deferred to InitDriver where the VkInstance is available.
    // The native window pointer is stored for use there.
  }

  void VulkanDriver::SetDimensions(int w, int h) { width = w; height = h; }

  void VulkanDriver::SetViewport(float x, float y, float w, float h) {
    if (w <= 0.0f || h <= 0.0f)
      return;

    m_viewport.x = x;
    m_viewport.y = y + h;
    m_viewport.width = w;
    m_viewport.height = -h;
    m_viewport.minDepth = 0.0f;
    m_viewport.maxDepth = 1.0f;
    m_scissorRect.offset = { int32_t(x), int32_t(y) };
    m_scissorRect.extent = { uint32_t(w), uint32_t(h) };
    if (m_frameStarted && m_currentFrame < kBackBufferCount && m_commandBuffers[m_currentFrame]) {
      vkCmdSetViewport(m_commandBuffers[m_currentFrame], 0, 1, &m_viewport);
      vkCmdSetScissor(m_commandBuffers[m_currentFrame], 0, 1, &m_scissorRect);
    }
  }

  void VulkanDriver::SetScissorRect(int x, int y, int w, int h) {
    if (w <= 0 || h <= 0)
      return;

    m_scissorRect.offset = { int32_t(x), int32_t(y) };
    m_scissorRect.extent = { uint32_t(w), uint32_t(h) };
    if (m_frameStarted && m_currentFrame < kBackBufferCount && m_commandBuffers[m_currentFrame])
      vkCmdSetScissor(m_commandBuffers[m_currentFrame], 0, 1, &m_scissorRect);
  }

  uint32_t VulkanDriver::MaxComputeStorageBuffersPerStage() const {
    if (!m_physicalDevice) return BaseDriver::MaxComputeStorageBuffersPerStage();
    VkPhysicalDeviceProperties props{};
    vkGetPhysicalDeviceProperties(m_physicalDevice, &props);
    return props.limits.maxPerStageDescriptorStorageBuffers > 0
        ? props.limits.maxPerStageDescriptorStorageBuffers
        : BaseDriver::MaxComputeStorageBuffersPerStage();
  }

  void VulkanDriver::CreateInstance() {
    VkApplicationInfo appInfo = { VK_STRUCTURE_TYPE_APPLICATION_INFO };
    appInfo.pApplicationName = "T850 Engine";
    appInfo.applicationVersion = VK_MAKE_VERSION(1, 0, 0);
    appInfo.pEngineName = "T850";
    appInfo.engineVersion = VK_MAKE_VERSION(1, 0, 0);
#if defined(OS_MAC)
    // MoltenVK is a portability driver and exposes Vulkan 1.4; 1.1 is the first
    // version that formally allows VK_KHR_portability_enumeration.
    appInfo.apiVersion = VK_API_VERSION_1_1;
#else
    appInfo.apiVersion = VK_API_VERSION_1_0;
#endif

    std::vector<const char*> extensions;
#if defined(OS_WINDOWS) || defined(OS_LINUX) || defined(OS_MAC)
    // Get SDL-required extensions
    uint32_t sdlExtCount = 0;
    const char* const* sdlExts = SDL_Vulkan_GetInstanceExtensions(&sdlExtCount);
    for (uint32_t i = 0; i < sdlExtCount; i++)
      extensions.push_back(sdlExts[i]);
#if defined(OS_MAC)
    // macOS has no system Vulkan; the loader only enumerates MoltenVK when the
    // portability enumeration extension and instance flag are requested.
    extensions.push_back(VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME);
#endif
#elif defined(OS_ANDROID)
    extensions.push_back(VK_KHR_SURFACE_EXTENSION_NAME);
    extensions.push_back(VK_KHR_ANDROID_SURFACE_EXTENSION_NAME);
#endif

#ifdef T8_VULKAN_VALIDATION
    // Check if validation layer is available
    uint32_t layerCount = 0;
    vkEnumerateInstanceLayerProperties(&layerCount, nullptr);
    std::vector<VkLayerProperties> availableLayers(layerCount);
    vkEnumerateInstanceLayerProperties(&layerCount, availableLayers.data());
    bool validationAvailable = false;
    for (auto& lp : availableLayers) {
      if (strcmp(lp.layerName, "VK_LAYER_KHRONOS_validation") == 0) {
        validationAvailable = true;
        break;
      }
    }
    const char* validationLayers[] = { "VK_LAYER_KHRONOS_validation" };
    if (validationAvailable) {
      extensions.push_back(VK_EXT_DEBUG_UTILS_EXTENSION_NAME);
      T8_LOG_INFO("[Vulkan] Validation layer available — enabling");
    } else {
      T8_LOG_INFO("[Vulkan] Validation layer NOT available — install Vulkan SDK for validation");
    }
#endif

    VkInstanceCreateInfo ci = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO };
    ci.pApplicationInfo = &appInfo;
    ci.enabledExtensionCount = (uint32_t)extensions.size();
    ci.ppEnabledExtensionNames = extensions.data();
#if defined(OS_MAC)
    ci.flags |= VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
#endif

#ifdef T8_VULKAN_VALIDATION
    if (validationAvailable) {
      ci.enabledLayerCount = 1;
      ci.ppEnabledLayerNames = validationLayers;

      // Enable synchronization validation to catch barrier/layout hazards
      static VkValidationFeatureEnableEXT enabledFeatures[] = {
        VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT,
        VK_VALIDATION_FEATURE_ENABLE_BEST_PRACTICES_EXT
      };
      static VkValidationFeaturesEXT validationFeatures = { VK_STRUCTURE_TYPE_VALIDATION_FEATURES_EXT };
      validationFeatures.enabledValidationFeatureCount = 2;
      validationFeatures.pEnabledValidationFeatures = enabledFeatures;
      ci.pNext = &validationFeatures;
      T8_LOG_INFO("[Vulkan] Synchronization validation + best practices ENABLED");
    }
#endif

    VkResult res = vkCreateInstance(&ci, nullptr, &m_instance);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateInstance failed res=%d", res);
      return;
    }
    T8_LOG_INFO("[Vulkan] Instance created (%u extensions)", (uint32_t)extensions.size());
  }

  void VulkanDriver::CreateDevice() {
    // Pick physical device
    uint32_t deviceCount = 0;
    vkEnumeratePhysicalDevices(m_instance, &deviceCount, nullptr);
    if (deviceCount == 0) {
      T8_LOG_ERROR("[Vulkan] No GPU with Vulkan support found");
      return;
    }
    std::vector<VkPhysicalDevice> devices(deviceCount);
    vkEnumeratePhysicalDevices(m_instance, &deviceCount, devices.data());

    // Pick first discrete GPU, or fallback to first device
    m_physicalDevice = devices[0];
    for (auto& dev : devices) {
      VkPhysicalDeviceProperties props;
      vkGetPhysicalDeviceProperties(dev, &props);
      if (props.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU) {
        m_physicalDevice = dev;
        break;
      }
    }

    VkPhysicalDeviceProperties selectedProps;
    vkGetPhysicalDeviceProperties(m_physicalDevice, &selectedProps);
    SetRuntimeGpuInfo(selectedProps.deviceName, selectedProps.vendorID, selectedProps.deviceID);
    T8_LOG_INFO("[Vulkan] GPU: %s (vendor=0x%04x device=0x%04x)", selectedProps.deviceName, selectedProps.vendorID, selectedProps.deviceID);

    // Find a present-capable graphics queue, preferring one that also supports compute.
    uint32_t queueFamilyCount = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(m_physicalDevice, &queueFamilyCount, nullptr);
    std::vector<VkQueueFamilyProperties> queueFamilies(queueFamilyCount);
    vkGetPhysicalDeviceQueueFamilyProperties(m_physicalDevice, &queueFamilyCount, queueFamilies.data());

    uint32_t firstGraphicsPresentQueueFamily = UINT32_MAX;
    m_graphicsQueueFamily = UINT32_MAX;
    for (uint32_t i = 0; i < queueFamilyCount; i++) {
      VkBool32 supportsPresent = VK_FALSE;
      if (vkGetPhysicalDeviceSurfaceSupportKHR(m_physicalDevice, i, m_surface,
                                               &supportsPresent) != VK_SUCCESS ||
          supportsPresent != VK_TRUE) {
        continue;
      }
      if (queueFamilies[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) {
        if (firstGraphicsPresentQueueFamily == UINT32_MAX)
          firstGraphicsPresentQueueFamily = i;
        if (queueFamilies[i].queueFlags & VK_QUEUE_COMPUTE_BIT) {
          m_graphicsQueueFamily = i;
          break;
        }
      }
    }
    if (m_graphicsQueueFamily == UINT32_MAX)
      m_graphicsQueueFamily = firstGraphicsPresentQueueFamily;
    if (m_graphicsQueueFamily == UINT32_MAX) {
      T8_LOG_ERROR("[Vulkan] No graphics queue family supports surface presentation");
      return;
    }
    m_presentQueueFamily = m_graphicsQueueFamily;
    m_supportsComputeShaders =
      (queueFamilies[m_graphicsQueueFamily].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0;

    // Query features before creating device (best practice)
    VkPhysicalDeviceFeatures supportedFeatures = {};
    vkGetPhysicalDeviceFeatures(m_physicalDevice, &supportedFeatures);
    const auto supportsStorageImage = [&](VkFormat format) {
      VkFormatProperties properties = {};
      vkGetPhysicalDeviceFormatProperties(m_physicalDevice, format, &properties);
      return (properties.optimalTilingFeatures & VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) != 0;
    };
    m_supportsComputeTextures = m_supportsComputeShaders &&
      supportsStorageImage(VK_FORMAT_R8G8B8A8_UNORM) &&
      supportsStorageImage(VK_FORMAT_R16G16B16A16_SFLOAT);

    float queuePriority = 1.0f;
    VkDeviceQueueCreateInfo queueCI = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO };
    queueCI.queueFamilyIndex = m_graphicsQueueFamily;
    queueCI.queueCount = 1;
    queueCI.pQueuePriorities = &queuePriority;

    std::vector<const char*> deviceExtensions = {
      VK_KHR_SWAPCHAIN_EXTENSION_NAME,
      VK_KHR_MAINTENANCE1_EXTENSION_NAME,  // negative viewport height for Y-flip
    };
#if defined(OS_MAC)
    // MoltenVK advertises VK_KHR_portability_subset and the Vulkan spec requires it
    // to be enabled whenever the implementation supports it.
    uint32_t deviceExtCount = 0;
    vkEnumerateDeviceExtensionProperties(m_physicalDevice, nullptr, &deviceExtCount, nullptr);
    std::vector<VkExtensionProperties> deviceExtProps(deviceExtCount);
    vkEnumerateDeviceExtensionProperties(m_physicalDevice, nullptr, &deviceExtCount, deviceExtProps.data());
    // The name macro only lives in vulkan_beta.h; use the literal so this stays on core headers.
    constexpr const char* kPortabilitySubsetExtensionName = "VK_KHR_portability_subset";
    m_hasPortabilitySubset = false;
    for (const auto& ext : deviceExtProps) {
      if (std::strcmp(ext.extensionName, kPortabilitySubsetExtensionName) == 0) {
        deviceExtensions.push_back(kPortabilitySubsetExtensionName);
        m_hasPortabilitySubset = true;
        break;
      }
    }
    if (m_hasPortabilitySubset) {
      T8_LOG_INFO("[Vulkan] VK_KHR_portability_subset enabled; shader modules rename SPIR-V type names");
    }
#endif

    VkPhysicalDeviceFeatures deviceFeatures = {};
    deviceFeatures.samplerAnisotropy = supportedFeatures.samplerAnisotropy ? VK_TRUE : VK_FALSE;

    VkDeviceCreateInfo deviceCI = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO };
    deviceCI.queueCreateInfoCount = 1;
    deviceCI.pQueueCreateInfos = &queueCI;
    deviceCI.enabledExtensionCount = static_cast<uint32_t>(deviceExtensions.size());
    deviceCI.ppEnabledExtensionNames = deviceExtensions.data();
    deviceCI.pEnabledFeatures = &deviceFeatures;

    VkResult res = vkCreateDevice(m_physicalDevice, &deviceCI, nullptr, &m_device);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateDevice failed res=%d", res);
      return;
    }
    static_cast<VulkanDevice*>(T8Device)->m_device = m_device;

    vkGetDeviceQueue(m_device, m_graphicsQueueFamily, 0, &m_graphicsQueue);
    m_presentQueue = m_graphicsQueue;
    T8_LOG_INFO(
      "[Vulkan] Logical device created, graphics queue family=%u compute=%s computeTextures=%s",
      m_graphicsQueueFamily,
      m_supportsComputeShaders ? "yes" : "no",
      m_supportsComputeTextures ? "yes" : "no");
  }

  void VulkanDriver::CreateAllocator() {
    VmaAllocatorCreateInfo allocCI = {};
    allocCI.physicalDevice = m_physicalDevice;
    allocCI.device = m_device;
    allocCI.instance = m_instance;
    allocCI.vulkanApiVersion = VK_API_VERSION_1_0;
#if defined(OS_ANDROID)
    VmaVulkanFunctions vmaVulkanFunctions = {};
    vmaVulkanFunctions.vkGetInstanceProcAddr = vkGetInstanceProcAddr;
    vmaVulkanFunctions.vkGetDeviceProcAddr = vkGetDeviceProcAddr;
    allocCI.pVulkanFunctions = &vmaVulkanFunctions;
#endif

    VkResult res = vmaCreateAllocator(&allocCI, &m_allocator);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vmaCreateAllocator failed res=%d", res);
      return;
    }
    T8_LOG_INFO("[Vulkan] VMA allocator created");
  }

  bool VulkanDriver::CreatePlatformSurface() {
    if (!m_nativeWindow || !m_instance) return false;
    if (m_surface) return true;

#if defined(OS_WINDOWS) || defined(OS_LINUX) || defined(OS_MAC)
    SDL_Window* sdlWin = (SDL_Window*)m_nativeWindow;
    if (!SDL_Vulkan_CreateSurface(sdlWin, m_instance, nullptr, &m_surface)) {
      T8_LOG_ERROR("[Vulkan] SDL_Vulkan_CreateSurface failed: %s", SDL_GetError());
      return false;
    }
    T8_LOG_INFO("[Vulkan] Surface created via SDL");
    return true;
#elif defined(OS_ANDROID)
    VkAndroidSurfaceCreateInfoKHR surfaceCI = { VK_STRUCTURE_TYPE_ANDROID_SURFACE_CREATE_INFO_KHR };
    surfaceCI.window = static_cast<ANativeWindow*>(m_nativeWindow);
    VkResult surfaceResult = vkCreateAndroidSurfaceKHR(m_instance, &surfaceCI, nullptr, &m_surface);
    if (surfaceResult != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateAndroidSurfaceKHR failed res=%d", surfaceResult);
      return false;
    }
    T8_LOG_INFO("[Vulkan] Surface created from ANativeWindow");
    return true;
#else
    return false;
#endif
  }

  void VulkanDriver::DestroyWindowSurfaceResources(bool destroySurface) {
    if (!m_device && !m_instance) return;

    m_renderPassActive = false;
    m_activeRenderPass = VK_NULL_HANDLE;
    m_frameStarted = false;
    m_lastPipeline = VK_NULL_HANDLE;
    m_lastPipelineLayout = VK_NULL_HANDLE;
    m_latePresentRT = -1;
    m_latePresentAttachment = 0;

    if (m_device) {
      if (m_allocator) {
        for (auto& cleanupList : m_deferredCleanup) {
          for (auto& db : cleanupList)
            vmaDestroyBuffer(m_allocator, db.buffer, db.alloc);
          cleanupList.clear();
        }
      }

      ClearPipelineCache();

      for (auto& fb : m_backbufferFramebuffers)
        if (fb) { vkDestroyFramebuffer(m_device, fb, nullptr); fb = VK_NULL_HANDLE; }
      m_backbufferFramebuffers.clear();

      if (m_depthImageView) { vkDestroyImageView(m_device, m_depthImageView, nullptr); m_depthImageView = VK_NULL_HANDLE; }
      if (m_depthImage)     { vmaDestroyImage(m_allocator, m_depthImage, m_depthAllocation); m_depthImage = VK_NULL_HANDLE; m_depthAllocation = VK_NULL_HANDLE; }

      if (m_backbufferRenderPass) { vkDestroyRenderPass(m_device, m_backbufferRenderPass, nullptr); m_backbufferRenderPass = VK_NULL_HANDLE; }
      if (m_backbufferRenderPassLoad) { vkDestroyRenderPass(m_device, m_backbufferRenderPassLoad, nullptr); m_backbufferRenderPassLoad = VK_NULL_HANDLE; }

      DestroySwapchainImageSemaphores();

      for (auto& iv : m_swapChainImageViews)
        if (iv) vkDestroyImageView(m_device, iv, nullptr);
      m_swapChainImageViews.clear();
      m_swapChainImages.clear();

      if (m_swapChain) { vkDestroySwapchainKHR(m_device, m_swapChain, nullptr); m_swapChain = VK_NULL_HANDLE; }
    }

    if (destroySurface && m_surface && m_instance) {
      vkDestroySurfaceKHR(m_instance, m_surface, nullptr);
      m_surface = VK_NULL_HANDLE;
    }

    m_swapChainSupportsTransferDst = false;
    m_swapChainExtent = {};
    m_imageIndex = 0;
    m_currentFrame = 0;
    m_frameSlotWaited = false;
    m_swapchainNeedsRecreate = false;
  }

  bool VulkanDriver::SuspendWindowSurface() {
    if (!m_device) return false;
    FlushGPUResources();
    DestroyWindowSurfaceResources(true);
    m_nativeWindow = nullptr;
    T8_LOG_INFO("[Vulkan] Window surface suspended; device and assets remain resident");
    return true;
  }

  bool VulkanDriver::ResumeWindowSurface(void* nativeWindow, int newW, int newH) {
    if (!m_device || !m_instance || !nativeWindow || newW <= 0 || newH <= 0) return false;

    FlushGPUResources();
    DestroyWindowSurfaceResources(true);

    m_nativeWindow = nativeWindow;
    width = newW;
    height = newH;

    if (!CreatePlatformSurface()) return false;

    CreateSwapChain();
    if (!m_swapChain) return false;
    CreateBackBufferViews();
    CreateRenderPass();
    CreateDepthBuffer();
    CreateFramebuffers();

    m_viewport = { 0.f, (float)m_swapChainExtent.height, (float)m_swapChainExtent.width, -(float)m_swapChainExtent.height, 0.f, 1.f };
    m_scissorRect = { {0, 0}, m_swapChainExtent };
    m_currentFrame = 0;
    m_frameStarted = false;
    m_frameSlotWaited = false;
    m_renderPassActive = false;
    m_activeRenderPass = VK_NULL_HANDLE;
    m_swapchainNeedsRecreate = false;
    T8_LOG_INFO("[Vulkan] Window surface resumed (%dx%d)", width, height);
    return true;
  }

  void VulkanDriver::CreateSwapChain() {
    if (!m_surface) {
      T8_LOG_ERROR("[Vulkan] Cannot create swapchain without a surface");
      return;
    }

    // Query surface capabilities
    VkSurfaceCapabilitiesKHR surfCaps;
    vkGetPhysicalDeviceSurfaceCapabilitiesKHR(m_physicalDevice, m_surface, &surfCaps);

    uint32_t formatCount = 0;
    vkGetPhysicalDeviceSurfaceFormatsKHR(m_physicalDevice, m_surface, &formatCount, nullptr);
    std::vector<VkSurfaceFormatKHR> formats(formatCount);
    vkGetPhysicalDeviceSurfaceFormatsKHR(m_physicalDevice, m_surface, &formatCount, formats.data());

    // Prefer B8G8R8A8_UNORM, SRGB_NONLINEAR
    m_swapChainFormat = formats[0].format;
    VkColorSpaceKHR colorSpace = formats[0].colorSpace;
    for (auto& fmt : formats) {
      if (fmt.format == VK_FORMAT_B8G8R8A8_UNORM && fmt.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
        m_swapChainFormat = fmt.format;
        colorSpace = fmt.colorSpace;
        break;
      }
    }

    // Pick present mode: prefer MAILBOX, fallback to FIFO
    uint32_t presentModeCount = 0;
    vkGetPhysicalDeviceSurfacePresentModesKHR(m_physicalDevice, m_surface, &presentModeCount, nullptr);
    std::vector<VkPresentModeKHR> presentModes(presentModeCount);
    vkGetPhysicalDeviceSurfacePresentModesKHR(m_physicalDevice, m_surface, &presentModeCount, presentModes.data());

    VkPresentModeKHR chosenMode = VK_PRESENT_MODE_FIFO_KHR;
#if !defined(OS_ANDROID)
    for (auto mode : presentModes) {
      if (mode == VK_PRESENT_MODE_IMMEDIATE_KHR) { chosenMode = mode; break; }
    }
    // Fallback to MAILBOX if IMMEDIATE unavailable
    if (chosenMode == VK_PRESENT_MODE_FIFO_KHR) {
      for (auto mode : presentModes) {
        if (mode == VK_PRESENT_MODE_MAILBOX_KHR) { chosenMode = mode; break; }
      }
    }
#endif
    T8_LOG_INFO("[Vulkan] Present mode: %d (0=IMMEDIATE,1=MAILBOX,2=FIFO)", (int)chosenMode);
    T8_LOG_INFO("[Vulkan] Surface caps extent=%ux%u minImages=%u maxImages=%u currentTransform=0x%x supportedTransforms=0x%x usage=0x%x composite=0x%x",
                surfCaps.currentExtent.width, surfCaps.currentExtent.height,
                surfCaps.minImageCount, surfCaps.maxImageCount,
                surfCaps.currentTransform, surfCaps.supportedTransforms,
                surfCaps.supportedUsageFlags, surfCaps.supportedCompositeAlpha);

    m_swapChainExtent = { (uint32_t)width, (uint32_t)height };
    if (surfCaps.currentExtent.width != UINT32_MAX)
      m_swapChainExtent = surfCaps.currentExtent;
    if (!ResolveSwapchainExtent(surfCaps, width, height, m_swapChainExtent)) {
      T8_LOG_INFO("[Vulkan] Swap chain not created: surface extent undefined (current=%ux%u, requested %dx%d)",
                  surfCaps.currentExtent.width, surfCaps.currentExtent.height, width, height);
      m_swapChainExtent = { 0, 0 };
      return;
    }
    if (surfCaps.currentExtent.width == 0 || surfCaps.currentExtent.height == 0) {
      T8_LOG_INFO("[Vulkan] Surface extent undefined (current=%ux%u); using requested %ux%u",
                  surfCaps.currentExtent.width, surfCaps.currentExtent.height,
                  m_swapChainExtent.width, m_swapChainExtent.height);
    }

    uint32_t imageCount = surfCaps.minImageCount + 1;
    if (surfCaps.maxImageCount > 0 && imageCount > surfCaps.maxImageCount)
      imageCount = surfCaps.maxImageCount;
    if (imageCount < kBackBufferCount) imageCount = kBackBufferCount;

    VkSwapchainCreateInfoKHR scCI = { VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR };
    scCI.surface = m_surface;
    scCI.minImageCount = imageCount;
    scCI.imageFormat = m_swapChainFormat;
    scCI.imageColorSpace = colorSpace;
    scCI.imageExtent = m_swapChainExtent;
    scCI.imageArrayLayers = 1;
    m_swapChainSupportsTransferDst = (surfCaps.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_DST_BIT) != 0;
    scCI.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    if (m_swapChainSupportsTransferDst) {
      scCI.imageUsage |= VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    } else {
      T8_LOG_INFO("[Vulkan] Swapchain does not report TRANSFER_DST support; late-present copy disabled");
    }
    scCI.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
    const VkSurfaceTransformFlagBitsKHR preTransform = ChooseSwapchainPreTransform(surfCaps);
    scCI.preTransform = preTransform;
    const VkCompositeAlphaFlagBitsKHR compositeAlpha = ChooseSwapchainCompositeAlpha(surfCaps);
    scCI.compositeAlpha = compositeAlpha;
    scCI.presentMode = chosenMode;
    scCI.clipped = VK_TRUE;

    VkResult res = vkCreateSwapchainKHR(m_device, &scCI, nullptr, &m_swapChain);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateSwapchainKHR failed res=%d", res);
      return;
    }
    T8_LOG_INFO("[Vulkan] Swap chain created (%ux%u, %u images, mode=%d, preTransform=0x%x, compositeAlpha=0x%x)",
                m_swapChainExtent.width, m_swapChainExtent.height, imageCount, chosenMode, preTransform, compositeAlpha);
  }

  void VulkanDriver::CreateBackBufferViews() {
    uint32_t imageCount = 0;
    vkGetSwapchainImagesKHR(m_device, m_swapChain, &imageCount, nullptr);
    m_swapChainImages.resize(imageCount);
    vkGetSwapchainImagesKHR(m_device, m_swapChain, &imageCount, m_swapChainImages.data());

    m_swapChainImageViews.resize(imageCount);
    for (uint32_t i = 0; i < imageCount; i++) {
      VkImageViewCreateInfo ivCI = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO };
      ivCI.image = m_swapChainImages[i];
      ivCI.viewType = VK_IMAGE_VIEW_TYPE_2D;
      ivCI.format = m_swapChainFormat;
      ivCI.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      ivCI.subresourceRange.levelCount = 1;
      ivCI.subresourceRange.layerCount = 1;
      vkCreateImageView(m_device, &ivCI, nullptr, &m_swapChainImageViews[i]);
    }
    CreateSwapchainImageSemaphores(imageCount);
    T8_LOG_INFO("[Vulkan] Back buffer image views created (%u)", imageCount);
  }

  void VulkanDriver::CreateRenderPass() {
    VkAttachmentDescription colorAttachment = {};
    colorAttachment.format = m_swapChainFormat;
    colorAttachment.samples = VK_SAMPLE_COUNT_1_BIT;
    colorAttachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
    colorAttachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    colorAttachment.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    colorAttachment.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
    colorAttachment.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
    colorAttachment.finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;

    VkAttachmentDescription depthAttachment = {};
    depthAttachment.format = VK_FORMAT_D32_SFLOAT;
    depthAttachment.samples = VK_SAMPLE_COUNT_1_BIT;
    depthAttachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
    depthAttachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    depthAttachment.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
    depthAttachment.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
    depthAttachment.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
    depthAttachment.finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;

    VkAttachmentReference colorRef = { 0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL };
    VkAttachmentReference depthRef = { 1, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL };

    VkSubpassDescription subpass = {};
    subpass.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS;
    subpass.colorAttachmentCount = 1;
    subpass.pColorAttachments = &colorRef;
    subpass.pDepthStencilAttachment = &depthRef;

    VkSubpassDependency dependency = {};
    dependency.srcSubpass = VK_SUBPASS_EXTERNAL;
    dependency.dstSubpass = 0;
    dependency.srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
    dependency.dstStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT;
    dependency.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
    dependency.dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;

    VkAttachmentDescription attachments[] = { colorAttachment, depthAttachment };
    VkRenderPassCreateInfo rpCI = { VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO };
    rpCI.attachmentCount = 2;
    rpCI.pAttachments = attachments;
    rpCI.subpassCount = 1;
    rpCI.pSubpasses = &subpass;
    rpCI.dependencyCount = 1;
    rpCI.pDependencies = &dependency;

    VkResult res = vkCreateRenderPass(m_device, &rpCI, nullptr, &m_backbufferRenderPass);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateRenderPass failed res=%d", res);
      return;
    }

    // Create a LOAD variant for restarting the backbuffer pass after RT pops
    colorAttachment.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
    colorAttachment.initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    depthAttachment.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
    depthAttachment.initialLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
    attachments[0] = colorAttachment;
    attachments[1] = depthAttachment;
    res = vkCreateRenderPass(m_device, &rpCI, nullptr, &m_backbufferRenderPassLoad);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkCreateRenderPass (load) failed res=%d", res);
    }

    T8_LOG_INFO("[Vulkan] Backbuffer render passes created (clear + load)");
  }

  void VulkanDriver::CreateDepthBuffer() {
    VkImageCreateInfo imgCI = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO };
    imgCI.imageType = VK_IMAGE_TYPE_2D;
    imgCI.format = VK_FORMAT_D32_SFLOAT;
    imgCI.extent = { (uint32_t)width, (uint32_t)height, 1 };
    imgCI.mipLevels = 1;
    imgCI.arrayLayers = 1;
    imgCI.samples = VK_SAMPLE_COUNT_1_BIT;
    imgCI.tiling = VK_IMAGE_TILING_OPTIMAL;
    imgCI.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;

    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;

    VkResult res = vmaCreateImage(m_allocator, &imgCI, &allocCI, &m_depthImage, &m_depthAllocation, nullptr);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] Depth image creation failed res=%d", res);
      return;
    }
    vmaSetAllocationName(m_allocator, m_depthAllocation, "T850 swapchain depth image");

    VkImageViewCreateInfo ivCI = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO };
    ivCI.image = m_depthImage;
    ivCI.viewType = VK_IMAGE_VIEW_TYPE_2D;
    ivCI.format = VK_FORMAT_D32_SFLOAT;
    ivCI.subresourceRange.aspectMask = VK_IMAGE_ASPECT_DEPTH_BIT;
    ivCI.subresourceRange.levelCount = 1;
    ivCI.subresourceRange.layerCount = 1;

    res = vkCreateImageView(m_device, &ivCI, nullptr, &m_depthImageView);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] Depth image view creation failed res=%d", res);
      return;
    }
    T8_LOG_INFO("[Vulkan] Depth buffer created (%dx%d)", width, height);
  }

  void VulkanDriver::CreateFramebuffers() {
    uint32_t imageCount = (uint32_t)m_swapChainImageViews.size();
    m_backbufferFramebuffers.resize(imageCount, VK_NULL_HANDLE);
    for (uint32_t i = 0; i < imageCount; i++) {
      VkImageView attachments[] = { m_swapChainImageViews[i], m_depthImageView };

      VkFramebufferCreateInfo fbCI = { VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO };
      fbCI.renderPass = m_backbufferRenderPass;
      fbCI.attachmentCount = 2;
      fbCI.pAttachments = attachments;
      fbCI.width = m_swapChainExtent.width;
      fbCI.height = m_swapChainExtent.height;
      fbCI.layers = 1;

      VkResult res = vkCreateFramebuffer(m_device, &fbCI, nullptr, &m_backbufferFramebuffers[i]);
      if (res != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] vkCreateFramebuffer[%u] failed res=%d", i, res);
      }
    }
    T8_LOG_INFO("[Vulkan] Framebuffers created (%u)", (uint32_t)m_swapChainImageViews.size());
  }

  void VulkanDriver::CreateCommandInfrastructure() {
    // Main command pool
    VkCommandPoolCreateInfo poolCI = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO };
    poolCI.queueFamilyIndex = m_graphicsQueueFamily;
    poolCI.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
    vkCreateCommandPool(m_device, &poolCI, nullptr, &m_commandPool);

    // Transient command pool for upload helpers
    VkCommandPoolCreateInfo transientPoolCI = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO };
    transientPoolCI.queueFamilyIndex = m_graphicsQueueFamily;
    transientPoolCI.flags = VK_COMMAND_POOL_CREATE_TRANSIENT_BIT;
    vkCreateCommandPool(m_device, &transientPoolCI, nullptr, &m_transientCommandPool);

    // Allocate per-frame command buffers
    VkCommandBufferAllocateInfo allocInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
    allocInfo.commandPool = m_commandPool;
    allocInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    allocInfo.commandBufferCount = kBackBufferCount;
    vkAllocateCommandBuffers(m_device, &allocInfo, m_commandBuffers);

    static_cast<VulkanDeviceContext*>(T8DeviceContext)->m_commandBuffer = m_commandBuffers[0];
    T8_LOG_INFO("[Vulkan] Command infrastructure created (%u command buffers)", kBackBufferCount);
  }

  void VulkanDriver::CreateSyncObjects() {
    VkSemaphoreCreateInfo semCI = { VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    VkFenceCreateInfo fenceCI = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    fenceCI.flags = VK_FENCE_CREATE_SIGNALED_BIT;

    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      vkCreateSemaphore(m_device, &semCI, nullptr, &m_imageAvailableSemaphores[i]);
      vkCreateSemaphore(m_device, &semCI, nullptr, &m_renderFinishedSemaphores[i]);
      vkCreateFence(m_device, &fenceCI, nullptr, &m_inFlightFences[i]);
    }
    T8_LOG_INFO("[Vulkan] Sync objects created (%u frames in flight, %u swapchain images)",
                FramesInFlight(), kBackBufferCount);
  }

  void VulkanDriver::CreateSwapchainImageSemaphores(uint32_t imageCount) {
    DestroySwapchainImageSemaphores();
    m_imageRenderFinishedSemaphores.resize(imageCount, VK_NULL_HANDLE);

    VkSemaphoreCreateInfo semCI = { VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
    for (uint32_t i = 0; i < imageCount; ++i) {
      VkResult res = vkCreateSemaphore(m_device, &semCI, nullptr, &m_imageRenderFinishedSemaphores[i]);
      if (res != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] vkCreateSemaphore(imageRenderFinished[%u]) failed res=%d", i, res);
      }
    }
    T8_LOG_INFO("[Vulkan] Swapchain image present semaphores created (%u)", imageCount);
  }

  void VulkanDriver::DestroySwapchainImageSemaphores() {
    if (!m_device)
      return;
    for (VkSemaphore sem : m_imageRenderFinishedSemaphores) {
      if (sem)
        vkDestroySemaphore(m_device, sem, nullptr);
    }
    m_imageRenderFinishedSemaphores.clear();
  }

  void VulkanDriver::CreateDescriptorPool() {
    constexpr uint32_t kDescriptorSetsPerFrame = 8192;
    constexpr uint32_t kUniformDescriptorsPerFrame = 8192;
    constexpr uint32_t kCombinedImageDescriptorsPerFrame = 65536;
    VkDescriptorPoolSize poolSizes[] = {
      { VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_SAMPLER, kUniformDescriptorsPerFrame },
      { VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, kCombinedImageDescriptorsPerFrame },
    };

    VkDescriptorPoolCreateInfo dpCI = { VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO };
    dpCI.maxSets = kDescriptorSetsPerFrame;
    dpCI.poolSizeCount = static_cast<uint32_t>(std::size(poolSizes));
    dpCI.pPoolSizes = poolSizes;
    dpCI.flags = 0;

    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      VkResult res = vkCreateDescriptorPool(m_device, &dpCI, nullptr, &m_descriptorPools[i]);
      if (res != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] vkCreateDescriptorPool[%u] failed res=%d", i, res);
      }
    }
    T8_LOG_INFO("[Vulkan] Descriptor pools created (%u, sets/frame=%u ubo/frame=%u imageSampler/frame=%u)",
                kBackBufferCount,
                kDescriptorSetsPerFrame,
                kUniformDescriptorsPerFrame,
                kCombinedImageDescriptorsPerFrame);
  }

  void VulkanDriver::InitDriver() {
    T8Device = new VulkanDevice;
    T8DeviceContext = new VulkanDeviceContext;
    m_framesInFlight = VulkanFramesInFlightEnv();
    m_frameSlotWaited = false;

    CreateInstance();

#ifdef T8_VULKAN_VALIDATION
    // Setup debug messenger for validation layer output
    {
      auto createFunc = (PFN_vkCreateDebugUtilsMessengerEXT)
          vkGetInstanceProcAddr(m_instance, "vkCreateDebugUtilsMessengerEXT");
      if (createFunc) {
        VkDebugUtilsMessengerCreateInfoEXT dbgCI = { VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT };
        dbgCI.messageSeverity = VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT |
                                 VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT |
                                 VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT;
        dbgCI.messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT |
                             VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                             VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT;
        dbgCI.pfnUserCallback = [](VkDebugUtilsMessageSeverityFlagBitsEXT severity,
                                    VkDebugUtilsMessageTypeFlagsEXT,
                                    const VkDebugUtilsMessengerCallbackDataEXT* data,
                                    void*) -> VkBool32 {
          if (severity & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT)
            T8_LOG_ERROR("[VK_VALIDATION] %s", data->pMessage);
          else if (severity & VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT)
            T8_LOG_INFO("[VK_VALIDATION:WARN] %s", data->pMessage);
          else
            T8_LOG_DEBUG("[VK_VALIDATION] %s", data->pMessage);
          return VK_FALSE;
        };
        createFunc(m_instance, &dbgCI, nullptr, &m_debugMessenger);
        T8_LOG_INFO("[Vulkan] Validation layers enabled with debug messenger");
      }
    }
#endif

    CreatePlatformSurface();

    CreateDevice();
    T8_LOG_INFO("[Vulkan] >> CreateAllocator...");
    CreateAllocator();
    T8_LOG_INFO("[Vulkan] >> CreateCommandInfrastructure...");
    CreateCommandInfrastructure();
    T8_LOG_INFO("[Vulkan] >> CreateSwapChain...");
    CreateSwapChain();
    T8_LOG_INFO("[Vulkan] >> CreateBackBufferViews...");
    CreateBackBufferViews();
    T8_LOG_INFO("[Vulkan] >> CreateRenderPass...");
    CreateRenderPass();
    T8_LOG_INFO("[Vulkan] >> CreateDepthBuffer...");
    CreateDepthBuffer();
    T8_LOG_INFO("[Vulkan] >> CreateFramebuffers...");
    CreateFramebuffers();
    T8_LOG_INFO("[Vulkan] >> CreateSyncObjects...");
    CreateSyncObjects();
    T8_LOG_INFO("[Vulkan] >> CreateDescriptorPool...");
    CreateDescriptorPool();

    // Pipeline cache
    const std::string driverSignature = GetVulkanDriverCacheSignature(m_physicalDevice);
    ShaderDiskCache::EnsureApiMetadata("vulkan", driverSignature);
    std::vector<uint8_t> pipelineCacheBytes;
    ShaderDiskCache::LoadApiArtifact("vulkan", "pipeline_cache.bin", pipelineCacheBytes);
    VkPipelineCacheCreateInfo pcCI = { VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO };
    pcCI.initialDataSize = pipelineCacheBytes.size();
    pcCI.pInitialData = pipelineCacheBytes.empty() ? nullptr : pipelineCacheBytes.data();
    vkCreatePipelineCache(m_device, &pcCI, nullptr, &m_vkPipelineCache);

    // Per-frame CB ring buffers
    {
      VkBufferCreateInfo bufInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
      bufInfo.size = kCBRingBufferSize;
      // STORAGE_BUFFER: compute dispatches bind per-dispatch inline data from this ring.
      bufInfo.usage = VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
                      VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
      bufInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE;

      VmaAllocationCreateInfo allocCI = {};
      allocCI.usage = VMA_MEMORY_USAGE_AUTO;
      allocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT |
                      VMA_ALLOCATION_CREATE_MAPPED_BIT;

      for (uint32_t i = 0; i < kBackBufferCount; i++) {
        VmaAllocationInfo allocInfo = {};
        vmaCreateBuffer(m_allocator, &bufInfo, &allocCI,
                        &m_cbRingBuffers[i], &m_cbRingAllocations[i], &allocInfo);
        char ringName[48];
        std::snprintf(ringName, sizeof(ringName), "T850 CB ring slot %u", i);
        vmaSetAllocationName(m_allocator, m_cbRingAllocations[i], ringName);
        m_cbRingMapped[i] = allocInfo.pMappedData;
      }
      T8_LOG_INFO("[Vulkan] CB ring buffers created (%u KB x %u)", kCBRingBufferSize / 1024, kBackBufferCount);
    }

    // Negative height flips Y to match D3D/GL NDC (requires VK_KHR_maintenance1)
    m_viewport = { 0.f, (float)m_swapChainExtent.height, (float)m_swapChainExtent.width, -(float)m_swapChainExtent.height, 0.f, 1.f };
    m_scissorRect = { {0, 0}, m_swapChainExtent };

    CreateDummyTexture();

    T8_LOG_INFO("[Vulkan] Driver initialized (%dx%d)", width, height);
  }

  void VulkanDriver::CreateSurfaces() {}
  void VulkanDriver::DestroySurfaces() {}
  void VulkanDriver::Update() {}

  bool VulkanDriver::ResizeSwapchain(int newW, int newH) {
    if (newW <= 0 || newH <= 0) return false;

      // Validate the surface before tearing anything down: recreating against an undefined
      // (0x0) extent destroys the working swap chain and leaves the window black forever.
      VkSurfaceCapabilitiesKHR caps = {};
      VkExtent2D targetExtent = {};
      if (!m_surface || !m_physicalDevice ||
          vkGetPhysicalDeviceSurfaceCapabilitiesKHR(m_physicalDevice, m_surface, &caps) != VK_SUCCESS ||
          !ResolveSwapchainExtent(caps, newW, newH, targetExtent)) {
        if (!m_swapchainSurfaceWaitLogged) {
          T8_LOG_INFO("[Vulkan] ResizeSwapchain deferred: surface extent not available yet "
                      "(current=%ux%u, requested %dx%d)", caps.currentExtent.width,
                      caps.currentExtent.height, newW, newH);
          m_swapchainSurfaceWaitLogged = true;
        }
        return false;
      }
      m_swapchainSurfaceWaitLogged = false;
      newW = static_cast<int>(targetExtent.width);
      newH = static_cast<int>(targetExtent.height);

      T8_LOG_INFO("[Vulkan] ResizeSwapchain %dx%d -> %dx%d", width, height, newW, newH);

    // Flush GPU: wait for idle AND reset command buffers/descriptor pools
    // so no stale references to resources we're about to destroy
    FlushGPUResources();

    // Destroy old framebuffers, depth, image views
    for (auto& fb : m_backbufferFramebuffers)
      if (fb) vkDestroyFramebuffer(m_device, fb, nullptr);
    m_backbufferFramebuffers.clear();

    if (m_depthImageView) { vkDestroyImageView(m_device, m_depthImageView, nullptr); m_depthImageView = VK_NULL_HANDLE; }
    if (m_depthImage) { vmaDestroyImage(m_allocator, m_depthImage, m_depthAllocation); m_depthImage = VK_NULL_HANDLE; }

    for (auto& iv : m_swapChainImageViews)
      vkDestroyImageView(m_device, iv, nullptr);
    m_swapChainImageViews.clear();
    m_swapChainImages.clear();
    DestroySwapchainImageSemaphores();

    // Destroy old swap chain
    VkSwapchainKHR oldSwapChain = m_swapChain;
    m_swapChain = VK_NULL_HANDLE;
    if (oldSwapChain) vkDestroySwapchainKHR(m_device, oldSwapChain, nullptr);

    // Update dimensions
    width = newW;
    height = newH;

    // Recreate swap chain, views, depth, framebuffers
    CreateSwapChain();
    if (!m_swapChain) {
      // Surface lost the extent between the probe above and creation; stay on the flag so
      // the next frame retries instead of presenting to a dead swap chain.
      m_swapchainNeedsRecreate = true;
      return false;
    }
    CreateBackBufferViews();
    CreateDepthBuffer();
    CreateFramebuffers();

    // Update viewport
    m_viewport = { 0.f, (float)m_swapChainExtent.height, (float)m_swapChainExtent.width, -(float)m_swapChainExtent.height, 0.f, 1.f };
    m_scissorRect = { {0, 0}, m_swapChainExtent };

    // Invalidate pipeline cache entries that reference the old backbuffer render pass
    // (render passes themselves are NOT recreated — same formats, same attachments)

    // Reset frame state
    m_currentFrame = 0;
    m_frameStarted = false;
    m_frameSlotWaited = false;
    m_renderPassActive = false;
    m_swapchainNeedsRecreate = false;

    T8_LOG_INFO("[Vulkan] Swapchain recreated (%dx%d)", width, height);
    return true;
  }

  void VulkanDriver::FlushGPUResources() {
    if (!m_device) return;
    if (m_frameStarted) CompleteFrame(FrameCompletionMode::SubmitNoPresent);
    WaitForGPU();
    for (auto& retired : m_retiredCompute) {
      for (auto& release : retired) release();
      retired.clear();
    }
    // Reset all command buffers to release references to resources
    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      if (m_commandBuffers[i])
        vkResetCommandBuffer(m_commandBuffers[i], 0);
    }
    // Reset descriptor pools to release descriptor set references
    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      if (m_descriptorPools[i])
        vkResetDescriptorPool(m_device, m_descriptorPools[i], 0);
    }
    T8_LOG_INFO("[Vulkan] GPU flushed, command buffers and descriptor pools reset");
  }

  void VulkanDriver::DestroyDriver() {
    FlushGPUResources();
    // GPU is idle now: release every pending asynchronous readback staging buffer before the VMA
    // allocator (and device) is destroyed. Pending tickets are dropped with the driver.
    if (m_allocator) {
      for (auto& frameSlots : m_pendingReadbacks) {
        for (PendingReadback& slot : frameSlots) {
          if (slot.buffer) {
            // Persistently mapped (VMA_ALLOCATION_CREATE_MAPPED_BIT): vmaDestroyBuffer unmaps
            // the block; calling vmaUnmapMemory here asserts on a persistent map.
            vmaDestroyBuffer(m_allocator, slot.buffer, slot.allocation);
          }
          slot = PendingReadback{};
        }
      }
    }
    // An active (unended) resource upload batch: the GPU is idle after FlushGPUResources, so
    // release its command buffer and staging allocations too (EndResourceUploadBatch never ran).
    if (m_uploadBatchCmd || !m_uploadBatchBuffers.empty() || m_uploadBatchDepth > 0) {
      T8_LOG_ERROR("[Vulkan] DestroyDriver: releasing an active upload batch (depth=%d, staging=%zu)",
                   m_uploadBatchDepth, m_uploadBatchBuffers.size());
      if (m_uploadBatchCmd)
        vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &m_uploadBatchCmd);
      m_uploadBatchCmd = VK_NULL_HANDLE;
      for (const DeferredBuffer& buffer : m_uploadBatchBuffers)
        vmaDestroyBuffer(m_allocator, buffer.buffer, buffer.alloc);
      m_uploadBatchBuffers.clear();
      m_uploadBatchDepth = 0;
      m_uploadBatchCommandCount = 0;
    }
    for (PendingUploadBatch& batch : m_pendingUploadBatches) {
      if (batch.commandBuffer)
        vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &batch.commandBuffer);
      if (batch.fence) vkDestroyFence(m_device, batch.fence, nullptr);
      for (const DeferredBuffer& buffer : batch.buffers)
        vmaDestroyBuffer(m_allocator, buffer.buffer, buffer.alloc);
    }
    m_pendingUploadBatches.clear();
    for (const RetiredEngineBuffer& retired : m_retiredBuffers)
      if (retired.buffer) retired.buffer->release();
    m_retiredBuffers.clear();
    if (m_allocator) {
      for (auto& cleanupList : m_deferredCleanup) {
        for (auto& db : cleanupList)
          vmaDestroyBuffer(m_allocator, db.buffer, db.alloc);
        cleanupList.clear();
      }
    }

    DestroyShaders();
    T8_LOG_INFO("[Vulkan] Pipeline cache: entries=%zu hits=%llu misses=%llu evictions=%llu",
          m_pipelineCache.size(), static_cast<unsigned long long>(m_pipelineCacheHits),
          static_cast<unsigned long long>(m_pipelineCacheMisses),
          static_cast<unsigned long long>(m_pipelineCacheEvictions));
    DestroyRTs();
    DestroyTextures();

    // Destroy pipeline cache entries
    ClearPipelineCache();

    if (m_vkPipelineCache) {
      size_t cacheSize = 0;
      if (vkGetPipelineCacheData(m_device, m_vkPipelineCache, &cacheSize, nullptr) == VK_SUCCESS && cacheSize > 0) {
        std::vector<uint8_t> cacheData(cacheSize);
        if (vkGetPipelineCacheData(m_device, m_vkPipelineCache, &cacheSize, cacheData.data()) == VK_SUCCESS) {
          ShaderDiskCache::StoreApiArtifact("vulkan", "pipeline_cache.bin", cacheData.data(), cacheSize);
        }
      }
      vkDestroyPipelineCache(m_device, m_vkPipelineCache, nullptr);
      m_vkPipelineCache = VK_NULL_HANDLE;
    }

    // Destroy dummy texture
    if (m_dummySampler)   { vkDestroySampler(m_device, m_dummySampler, nullptr); m_dummySampler = VK_NULL_HANDLE; }
    if (m_dummyImageView) { vkDestroyImageView(m_device, m_dummyImageView, nullptr); m_dummyImageView = VK_NULL_HANDLE; }
    if (m_dummyImage)     { vmaDestroyImage(m_allocator, m_dummyImage, m_dummyAllocation); m_dummyImage = VK_NULL_HANDLE; }
    if (m_dummyCubeImageView) { vkDestroyImageView(m_device, m_dummyCubeImageView, nullptr); m_dummyCubeImageView = VK_NULL_HANDLE; }
    if (m_dummyCubeImage) { vmaDestroyImage(m_allocator, m_dummyCubeImage, m_dummyCubeAllocation); m_dummyCubeImage = VK_NULL_HANDLE; }

    // Destroy CB ring buffers
    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      if (m_cbRingBuffers[i]) {
        vmaDestroyBuffer(m_allocator, m_cbRingBuffers[i], m_cbRingAllocations[i]);
        m_cbRingBuffers[i] = VK_NULL_HANDLE;
        m_cbRingMapped[i] = nullptr;
      }
    }

    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      if (m_descriptorPools[i]) { vkDestroyDescriptorPool(m_device, m_descriptorPools[i], nullptr); m_descriptorPools[i] = VK_NULL_HANDLE; }
    }

    for (uint32_t i = 0; i < kBackBufferCount; i++) {
      if (m_imageAvailableSemaphores[i]) vkDestroySemaphore(m_device, m_imageAvailableSemaphores[i], nullptr);
      if (m_renderFinishedSemaphores[i]) vkDestroySemaphore(m_device, m_renderFinishedSemaphores[i], nullptr);
      if (m_inFlightFences[i])           vkDestroyFence(m_device, m_inFlightFences[i], nullptr);
    }
    DestroySwapchainImageSemaphores();

    for (auto& fb : m_backbufferFramebuffers)
      if (fb) { vkDestroyFramebuffer(m_device, fb, nullptr); fb = VK_NULL_HANDLE; }
    m_backbufferFramebuffers.clear();

    if (m_depthImageView) { vkDestroyImageView(m_device, m_depthImageView, nullptr); m_depthImageView = VK_NULL_HANDLE; }
    if (m_depthImage)     { vmaDestroyImage(m_allocator, m_depthImage, m_depthAllocation); m_depthImage = VK_NULL_HANDLE; }

    if (m_backbufferRenderPass) { vkDestroyRenderPass(m_device, m_backbufferRenderPass, nullptr); m_backbufferRenderPass = VK_NULL_HANDLE; }
    if (m_backbufferRenderPassLoad) { vkDestroyRenderPass(m_device, m_backbufferRenderPassLoad, nullptr); m_backbufferRenderPassLoad = VK_NULL_HANDLE; }

    for (auto& iv : m_swapChainImageViews)
      vkDestroyImageView(m_device, iv, nullptr);
    m_swapChainImageViews.clear();
    m_swapChainImages.clear();

    if (m_swapChain) { vkDestroySwapchainKHR(m_device, m_swapChain, nullptr); m_swapChain = VK_NULL_HANDLE; }

    if (m_transientCommandPool) { vkDestroyCommandPool(m_device, m_transientCommandPool, nullptr); m_transientCommandPool = VK_NULL_HANDLE; }
    if (m_commandPool) { vkDestroyCommandPool(m_device, m_commandPool, nullptr); m_commandPool = VK_NULL_HANDLE; }

    if (m_allocator) { vmaDestroyAllocator(m_allocator); m_allocator = VK_NULL_HANDLE; }

    if (m_surface) { vkDestroySurfaceKHR(m_instance, m_surface, nullptr); m_surface = VK_NULL_HANDLE; }

    if (m_device) { vkDestroyDevice(m_device, nullptr); m_device = VK_NULL_HANDLE; }

#ifdef T8_VULKAN_VALIDATION
    if (m_debugMessenger) {
      auto func = (PFN_vkDestroyDebugUtilsMessengerEXT)vkGetInstanceProcAddr(m_instance, "vkDestroyDebugUtilsMessengerEXT");
      if (func) func(m_instance, m_debugMessenger, nullptr);
      m_debugMessenger = VK_NULL_HANDLE;
    }
#endif

    if (m_instance) { vkDestroyInstance(m_instance, nullptr); m_instance = VK_NULL_HANDLE; }

    // InitDriver() allocates these first, so either can still be null if
    // a bad_alloc (or an early InitDriver failure) left DestroyDriver
    // running in the catch -- guard both; normal drivers have both set.
    if (T8Device) {
      T8Device->release();
      delete T8Device;
      T8Device = nullptr;
    }
    if (T8DeviceContext) {
      T8DeviceContext->release();
      delete T8DeviceContext;
      T8DeviceContext = nullptr;
    }

    T8_LOG_INFO("[Vulkan] Driver destroyed");
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Synchronization
  // ══════════════════════════════════════════════════════

  void VulkanDriver::SubmitCurrentFrameAndWait(VkCommandBuffer cmd) {
    VkSemaphore waitSem[] = { m_imageAvailableSemaphores[m_currentFrame] };
    VkPipelineStageFlags waitStage[] = { VK_PIPELINE_STAGE_ALL_COMMANDS_BIT };

    VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
    const bool mustWaitForAcquire = m_frameAcquiredSwapchainImage && !m_screenshotConsumedSemaphore;
    submitInfo.waitSemaphoreCount = mustWaitForAcquire ? 1 : 0;
    submitInfo.pWaitSemaphores = mustWaitForAcquire ? waitSem : nullptr;
    submitInfo.pWaitDstStageMask = mustWaitForAcquire ? waitStage : nullptr;
    submitInfo.commandBufferCount = 1;
    submitInfo.pCommandBuffers = &cmd;

    VkResult submitRes = vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, VK_NULL_HANDLE);
    if (submitRes != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] mid-frame vkQueueSubmit failed res=%d", submitRes);
      return;
    }

    vkQueueWaitIdle(m_graphicsQueue);
    if (mustWaitForAcquire)
      m_screenshotConsumedSemaphore = true;
  }

  void VulkanDriver::WaitForFence(uint32_t frameIndex) {
    vkWaitForFences(m_device, 1, &m_inFlightFences[frameIndex], VK_TRUE, UINT64_MAX);
    for (auto& release : m_retiredCompute[frameIndex]) release();
    m_retiredCompute[frameIndex].clear();
  }

  void VulkanDriver::RetireComputeResource(std::function<void()> release) {
    const uint32_t slot = m_frameStarted ? m_currentFrame : (m_currentFrame + m_framesInFlight - 1) % m_framesInFlight;
    m_retiredCompute[slot].push_back(std::move(release));
  }

  void VulkanDriver::WaitForGPU() {
    if (m_device) {
      vkDeviceWaitIdle(m_device);
      // WaitForFrameSlot (called before input) resets the current slot's fence. If the frame is
      // then abandoned without a submit - a resize or background transition inside ProcessInput,
      // FlushGPUResources between frames - that fence is left unsignaled although the GPU is
      // idle, and the next WaitForFrameSlot would wait forever. Signal idle resets with an empty
      // submit; mid-frame calls keep the fence for the frame's own pending submission.
      if (!m_frameStarted && m_graphicsQueue) {
        VkSubmitInfo emptySubmit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
        bool submitted = false;
        for (uint32_t i = 0; i < kBackBufferCount; ++i) {
          VkFence fence = m_inFlightFences[i];
          if (fence && vkGetFenceStatus(m_device, fence) == VK_NOT_READY) {
            vkQueueSubmit(m_graphicsQueue, 1, &emptySubmit, fence);
            submitted = true;
          }
        }
        // Leave the GPU idle and the fences signaled again; the next WaitForFrameSlot then
        // resets and reuses its slot normally.
        if (submitted) {
          vkQueueWaitIdle(m_graphicsQueue);
          // The early WaitForFrameSlot already consumed this frame's slot wait, but the empty
          // submit re-signaled the fence it reset. Clear the flag so BeginFrame's
          // WaitForFrameSlot waits (immediately, the fence is signaled), resets the fence again
          // and the frame submit uses an unsignaled fence. Mid-frame calls keep the flag and
          // the fence for the frame's own pending submission.
          // The extra m_frameSlotWaits increment from that second slot wait is harmless:
          // RequestComputeReadback records the current count when the frame is open, so the
          // next visit to the slot still advances it once for that request (same delivery
          // frame as without the interruption).
          m_frameSlotWaited = false;
        }
      }
      m_gpuCompletedSubmissionSerial = m_gpuSubmissionSerial;
    }
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Frame lifecycle
  // ══════════════════════════════════════════════════════

  void VulkanDriver::WaitForFrameSlot() {
    if (m_frameStarted || m_frameSlotWaited || !m_device ||
        !m_inFlightFences[m_currentFrame]) return;
    const auto started = std::chrono::steady_clock::now();
    WaitForFence(m_currentFrame);
    // Strict readback delivery: only this slot's fence wait advances its generation.
    ++m_frameSlotWaits[m_currentFrame];
  #if T850_ENABLE_GPU_PROFILING
    m_gpuCompletedSubmissionSerial = (std::max)(
      m_gpuCompletedSubmissionSerial, m_frameGpuSubmissionSerial[m_currentFrame]);
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->Poll();
  #endif
    vkResetFences(m_device, 1, &m_inFlightFences[m_currentFrame]);
    m_frameSlotWaited = true;
    RecordFrameSlotWaitTelemetry(std::chrono::duration<double, std::milli>(
        std::chrono::steady_clock::now() - started).count());
  }

  void VulkanDriver::BeginFrame(FrameTargetMode target) {
    if (m_frameStarted)
      return;
    PublishPendingFrameSlotWaitTelemetry();

    const bool useSwapchain = target == FrameTargetMode::Swapchain && !IsOffscreenEnabled();
    m_frameUsesSwapchain = useSwapchain;
    m_frameAcquiredSwapchainImage = false;
    if (m_swapchainNeedsRecreate) {
      // Recover before acquiring even when this frame renders to a render target: the
      // frame still ends in a present, and presenting a swap chain the surface rejected
      // keeps it broken forever.
      T8_LOG_INFO("[Vulkan] Recreating suboptimal swapchain before acquire");
      if (!ResizeSwapchain(width, height)) {
        // No usable surface extent yet (Android window not laid out, minimised window).
        // Skip the frame; the flag stays set so the next frame retries.
        m_swapchainNeedsRecreate = true;
        m_frameStarted = false;
        return;
      }
    }

    {
      T8_PROFILE_CPU_SCOPE(t850::g_profiler, "VK_FenceWait");
      T8_TELEMETRY_SCOPE("gpu.gpu_wait");
      WaitForFrameSlot();
    }

    for (auto iterator = m_retiredBuffers.begin(); iterator != m_retiredBuffers.end();) {
      if (iterator->framesRemaining > 0) --iterator->framesRemaining;
      if (iterator->framesRemaining == 0) {
        if (iterator->buffer) iterator->buffer->release();
        iterator = m_retiredBuffers.erase(iterator);
      } else {
        ++iterator;
      }
    }

    if (useSwapchain) {
      VkResult res = m_swapChain ? vkAcquireNextImageKHR(m_device, m_swapChain, UINT64_MAX,
                                            m_imageAvailableSemaphores[m_currentFrame],
                                            VK_NULL_HANDLE, &m_imageIndex)
                                 : VK_ERROR_SURFACE_LOST_KHR;
      if (res == VK_SUCCESS || res == VK_SUBOPTIMAL_KHR) {
        m_frameAcquiredSwapchainImage = true;
      }
      if (res == VK_ERROR_OUT_OF_DATE_KHR || res == VK_ERROR_SURFACE_LOST_KHR) {
        T8_LOG_INFO("[Vulkan] Swap chain out of date (res=%d), recreating...", res);
        if (!ResizeSwapchain(width, height)) {
          m_swapchainNeedsRecreate = true;
          m_frameStarted = false;
          return;
        }
        // After recreation, fences are re-signaled by WaitForGPU inside ResizeSwapchain.
        // Reset the fence for the current frame before re-acquiring.
        WaitForFence(m_currentFrame);
        // ResizeSwapchain reset m_currentFrame to 0; this wait reuses that slot, so advance its
        // readback generation the same way WaitForFrameSlot does.
        ++m_frameSlotWaits[m_currentFrame];
        vkResetFences(m_device, 1, &m_inFlightFences[m_currentFrame]);
        m_frameSlotWaited = true;
        // Re-acquire after recreation
        res = vkAcquireNextImageKHR(m_device, m_swapChain, UINT64_MAX,
                                    m_imageAvailableSemaphores[m_currentFrame],
                                    VK_NULL_HANDLE, &m_imageIndex);
        if (res != VK_SUCCESS && res != VK_SUBOPTIMAL_KHR) {
          T8_LOG_ERROR("[Vulkan] vkAcquireNextImageKHR failed after recreation res=%d", res);
          m_frameStarted = false;
          return;
        }
        m_frameAcquiredSwapchainImage = true;
      } else if (res != VK_SUCCESS && res != VK_SUBOPTIMAL_KHR) {
        T8_LOG_ERROR("[Vulkan] vkAcquireNextImageKHR failed res=%d", res);
        m_frameStarted = false;
        return;
      } else if (res == VK_SUBOPTIMAL_KHR) {
        if (ShouldRecreateSwapchainAfterSuboptimal(m_physicalDevice, m_surface, m_swapChainExtent)) {
          m_swapchainNeedsRecreate = true;
        } else {
          LogIgnoredStableSuboptimalSwapchainOnce();
        }
      }
    }

    for (auto iterator = m_pendingUploadBatches.begin();
         iterator != m_pendingUploadBatches.end();) {
      if (iterator->fence && vkGetFenceStatus(m_device, iterator->fence) != VK_SUCCESS) {
        ++iterator;
        continue;
      }
      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &iterator->commandBuffer);
      if (iterator->fence) vkDestroyFence(m_device, iterator->fence, nullptr);
      for (const DeferredBuffer& buffer : iterator->buffers)
        vmaDestroyBuffer(m_allocator, buffer.buffer, buffer.alloc);
      iterator = m_pendingUploadBatches.erase(iterator);
    }

    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    vkResetCommandBuffer(cmd, 0);

    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cmd, &beginInfo);

    static_cast<VulkanDeviceContext*>(T8DeviceContext)->m_commandBuffer = cmd;

    // Flush profiler query pool reset (must happen before any render pass)
    if (t850::g_profiler) t850::g_profiler->FlushDeferredQueryReset(cmd);

    // Reset per-frame descriptor pool and pending state
    vkResetDescriptorPool(m_device, m_descriptorPools[m_currentFrame], 0);
    m_descriptorSetCache.clear();
    // A fresh pool generation: restart the budget accounting, and note that this
    // frame belongs to whoever called BeginFrame (the renderer, if it got here first).
    m_descriptorSetsThisGeneration = 0;
    m_computeDispatchesThisFrame = 0;
    m_frameOpenedByCompute = false;
    m_cbRingOffset = 0;
    m_cbDirty = false;
    memset(m_pendingTextures, 0, sizeof(m_pendingTextures));

    // Clean up deferred staging buffers from this frame slot (now safe — GPU done with it)
    for (auto& db : m_deferredCleanup[m_currentFrame]) {
      vmaDestroyBuffer(m_allocator, db.buffer, db.alloc);
    }
    m_deferredCleanup[m_currentFrame].clear();

    // Reserve a dummy CB region so draws without explicit CB still have valid descriptors.
    // Every logical CB slot starts at this dummy slice; ConstantBuffer::Set(slot)
    // overwrites only the slot it owns.
    for (auto& cb : m_pendingCBs) {
      cb = {};
      cb.bufferInfo.buffer = m_cbRingBuffers[m_currentFrame];
      cb.bufferInfo.offset = 0;
      cb.bufferInfo.range  = 256;
      cb.tracerId = -1;
    }
    m_cbRingOffset = 256;

    m_lastPipeline = VK_NULL_HANDLE;
    m_lastPipelineLayout = VK_NULL_HANDLE;
    m_screenshotConsumedSemaphore = false;
    m_frameStarted = true;
  #if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->BeginFrame();
  #endif

    // Reset topology to triangle list at the start of each frame
    static_cast<VulkanDeviceContext*>(T8DeviceContext)->m_topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
    static_cast<VulkanDeviceContext*>(T8DeviceContext)->m_vertexStride = 0;
  }

  bool VulkanDriver::EnsureFrameSwapchainImage() {
    if (m_frameAcquiredSwapchainImage) return true;
    if (!m_frameStarted || IsOffscreenEnabled() || !m_swapChain || m_swapchainNeedsRecreate) return false;

    // A scene that dispatches compute in OnUpdate (the fluid solver) opens the frame as
    // Offscreen, so BeginFrame never acquired; without this the frame is never presented.
    const VkResult res = vkAcquireNextImageKHR(m_device, m_swapChain, UINT64_MAX,
                                               m_imageAvailableSemaphores[m_currentFrame],
                                               VK_NULL_HANDLE, &m_imageIndex);
    if (res == VK_SUCCESS || res == VK_SUBOPTIMAL_KHR) {
      m_frameAcquiredSwapchainImage = true;
      if (res == VK_SUBOPTIMAL_KHR) {
        if (ShouldRecreateSwapchainAfterSuboptimal(m_physicalDevice, m_surface, m_swapChainExtent)) {
          m_swapchainNeedsRecreate = true;
        } else {
          LogIgnoredStableSuboptimalSwapchainOnce();
        }
      }
      return true;
    }
    // The command buffer is recording, so recreation waits for the next BeginFrame.
    if (res == VK_ERROR_OUT_OF_DATE_KHR || res == VK_ERROR_SURFACE_LOST_KHR) {
      T8_LOG_INFO("[Vulkan] Swap chain out of date at first backbuffer use (res=%d); recreating next frame", res);
      m_swapchainNeedsRecreate = true;
    } else {
      T8_LOG_ERROR("[Vulkan] vkAcquireNextImageKHR failed res=%d", res);
    }
    return false;
  }

  void VulkanDriver::EndFrame() {}

  void VulkanDriver::RetireBuffer(Buffer* buffer) {
    if (buffer) m_retiredBuffers.push_back(RetiredEngineBuffer{buffer, m_framesInFlight});
  }

  VkCommandBuffer VulkanDriver::GetTransientCommandBuffer() {
    VkCommandBufferAllocateInfo allocInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
    allocInfo.commandPool = m_transientCommandPool;
    allocInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    allocInfo.commandBufferCount = 1;
    VkCommandBuffer cmd;
    vkAllocateCommandBuffers(m_device, &allocInfo, &cmd);
    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cmd, &beginInfo);
    return cmd;
  }

  void VulkanDriver::SubmitTransientCommandBuffer(VkCommandBuffer cmd) {
    vkEndCommandBuffer(cmd);
    VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
    submitInfo.commandBufferCount = 1;
    submitInfo.pCommandBuffers = &cmd;
    vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, VK_NULL_HANDLE);
    vkQueueWaitIdle(m_graphicsQueue);
    vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cmd);
  }

  void VulkanDriver::BeginResourceUploadBatch() {
    ++m_uploadBatchDepth;
  }

  void VulkanDriver::EndResourceUploadBatch() {
    if (m_uploadBatchDepth <= 0)
      return;
    --m_uploadBatchDepth;
    if (m_uploadBatchDepth > 0)
      return;

    for (auto iterator = m_pendingUploadBatches.begin();
         iterator != m_pendingUploadBatches.end();) {
      if (iterator->fence && vkGetFenceStatus(m_device, iterator->fence) != VK_SUCCESS) {
        ++iterator;
        continue;
      }
      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &iterator->commandBuffer);
      if (iterator->fence) vkDestroyFence(m_device, iterator->fence, nullptr);
      for (const DeferredBuffer& buffer : iterator->buffers)
        vmaDestroyBuffer(m_allocator, buffer.buffer, buffer.alloc);
      iterator = m_pendingUploadBatches.erase(iterator);
    }

    if (m_uploadBatchCmd) {
      vkEndCommandBuffer(m_uploadBatchCmd);

      VkFence fence = VK_NULL_HANDLE;
      VkFenceCreateInfo fenceInfo = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
      if (vkCreateFence(m_device, &fenceInfo, nullptr, &fence) != VK_SUCCESS)
        fence = VK_NULL_HANDLE;

      VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      submitInfo.commandBufferCount = 1;
      submitInfo.pCommandBuffers = &m_uploadBatchCmd;
      if (fence) {
        vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, fence);
        PendingUploadBatch pending;
        pending.commandBuffer = m_uploadBatchCmd;
        pending.fence = fence;
        pending.buffers = std::move(m_uploadBatchBuffers);
        m_pendingUploadBatches.push_back(std::move(pending));
        T8_LOG_INFO("[Vulkan] Resource upload batch submitted: %u copy operation(s)", m_uploadBatchCommandCount);
      } else {
        // No fence to wait on: submit, wait idle and release the batch now instead of
        // queueing a pending entry with an invalid null fence.
        T8_LOG_ERROR("[Vulkan] Upload batch fence creation failed; submitting and waiting idle");
        vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, VK_NULL_HANDLE);
        vkQueueWaitIdle(m_graphicsQueue);
        vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &m_uploadBatchCmd);
        for (const DeferredBuffer& buffer : m_uploadBatchBuffers)
          vmaDestroyBuffer(m_allocator, buffer.buffer, buffer.alloc);
      }
      m_uploadBatchCmd = VK_NULL_HANDLE;
    }
    m_uploadBatchBuffers.clear();
    m_uploadBatchCommandCount = 0;
  }

  VkCommandBuffer VulkanDriver::GetResourceUploadCommandBuffer() {
    if (m_uploadBatchCmd)
      return m_uploadBatchCmd;

    VkCommandBufferAllocateInfo allocInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
    allocInfo.commandPool = m_transientCommandPool;
    allocInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    allocInfo.commandBufferCount = 1;
    if (vkAllocateCommandBuffers(m_device, &allocInfo, &m_uploadBatchCmd) != VK_SUCCESS) {
      m_uploadBatchCmd = VK_NULL_HANDLE;
      return VK_NULL_HANDLE;
    }

    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    if (vkBeginCommandBuffer(m_uploadBatchCmd, &beginInfo) != VK_SUCCESS) {
      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &m_uploadBatchCmd);
      m_uploadBatchCmd = VK_NULL_HANDLE;
      return VK_NULL_HANDLE;
    }
    return m_uploadBatchCmd;
  }

  void VulkanDriver::KeepResourceUploadBuffer(VkBuffer buffer, VmaAllocation alloc) {
    if (!buffer || !alloc)
      return;
    m_uploadBatchBuffers.push_back({ buffer, alloc });
    ++m_uploadBatchCommandCount;
  }

  void VulkanDriver::DeferCleanup(VkBuffer buffer, VmaAllocation alloc) {
    m_deferredCleanup[m_currentFrame].push_back({ buffer, alloc });
  }

  void VulkanDriver::BuildPipelineObjects() {
    T8_LOG_INFO("[Vulkan] BuildPipelineObjects");
  }

  void VulkanDriver::Clear() {
    if (!m_frameStarted) {
      BeginFrame();
      m_frameStarted = true;
    }

    if ((CurrentRT < 0 || IsCurrentOffscreenTarget()) && BindOffscreenTarget(true))
      return;

    if (CurrentRT < 0) {
      VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
      EnsureFrameSwapchainImage();

      // End any active render pass before starting a new one
      EndRenderPassIfActive(cmd);

      VkClearValue clearValues[2] = {};
      clearValues[0].color = { {0.227f, 0.227f, 0.227f, 1.0f} };
      clearValues[1].depthStencil = { 0.0f, 0 };

      VkRenderPassBeginInfo rpBegin = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
      rpBegin.renderPass = m_backbufferRenderPass;
      rpBegin.framebuffer = m_backbufferFramebuffers[m_imageIndex];
      rpBegin.renderArea.offset = { 0, 0 };
      rpBegin.renderArea.extent = m_swapChainExtent;
      rpBegin.clearValueCount = 2;
      rpBegin.pClearValues = clearValues;

      vkCmdBeginRenderPass(cmd, &rpBegin, VK_SUBPASS_CONTENTS_INLINE);
      m_activeRenderPass = m_backbufferRenderPass;
      m_renderPassActive = true;

      vkCmdSetViewport(cmd, 0, 1, &m_viewport);
      vkCmdSetScissor(cmd, 0, 1, &m_scissorRect);
      T8_TRACE(EvClearRT(-1, 1u | 2u, 0.227f, 0.227f, 0.227f, 1.0f, 0.0f, 0));
    }
  }

  void VulkanDriver::ClearWithColor(float r, float g, float b, float a) {
    if (!m_frameStarted) {
      BeginFrame();
      m_frameStarted = true;
    }

    if (!m_renderPassActive) {
      Clear();
    }
    if (!m_renderPassActive) {
      return;
    }

    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    std::vector<VkClearAttachment> attachments;
    VkClearRect clearRect = {};
    clearRect.rect.offset = { 0, 0 };
    clearRect.baseArrayLayer = 0;
    clearRect.layerCount = 1;

    if (CurrentRT >= 0 && CurrentRT < static_cast<int>(RTs.size()) && RTs[CurrentRT]) {
      VulkanRT* rt = static_cast<VulkanRT*>(RTs[CurrentRT]);
      for (int colorIndex = 0; colorIndex < rt->number_RT; ++colorIndex) {
        VkClearAttachment attachment = {};
        attachment.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
        attachment.colorAttachment = static_cast<uint32_t>(colorIndex);
        attachment.clearValue.color = {{ r, g, b, a }};
        attachments.push_back(attachment);
      }
      if (rt->m_depthImage) {
        VkClearAttachment attachment = {};
        attachment.aspectMask = VK_IMAGE_ASPECT_DEPTH_BIT;
        attachment.clearValue.depthStencil = { 0.0f, 0 };
        attachments.push_back(attachment);
      }
      clearRect.rect.extent = { static_cast<uint32_t>(rt->w), static_cast<uint32_t>(rt->h) };
    } else {
      VkClearAttachment colorAttachment = {};
      colorAttachment.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      colorAttachment.colorAttachment = 0;
      colorAttachment.clearValue.color = {{ r, g, b, a }};
      attachments.push_back(colorAttachment);

      VkClearAttachment depthAttachment = {};
      depthAttachment.aspectMask = VK_IMAGE_ASPECT_DEPTH_BIT;
      depthAttachment.clearValue.depthStencil = { 0.0f, 0 };
      attachments.push_back(depthAttachment);
      clearRect.rect.extent = m_swapChainExtent;
    }

    if (!attachments.empty() && clearRect.rect.extent.width > 0 && clearRect.rect.extent.height > 0) {
      vkCmdClearAttachments(cmd,
                            static_cast<uint32_t>(attachments.size()),
                            attachments.data(),
                            1,
                            &clearRect);
      T8_TRACE(EvClearRT(CurrentRT,
                         (CurrentRT >= 0 && CurrentRT < static_cast<int>(RTs.size()) && RTs[CurrentRT])
                             ? ((static_cast<VulkanRT*>(RTs[CurrentRT])->number_RT > 0 ? 1u : 0u) |
                                (static_cast<VulkanRT*>(RTs[CurrentRT])->m_depthImage ? 2u : 0u))
                             : (1u | 2u),
                         r, g, b, a, 0.0f, 0));
    }
  }

  void VulkanDriver::ClearBackbufferWithColor(float r, float g, float b, float a) {
    if (!m_frameStarted) {
      BeginFrame(FrameTargetMode::Swapchain);
    }
    EnsureFrameSwapchainImage();

    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    if (m_renderPassActive) {
      vkCmdEndRenderPass(cmd);
      m_renderPassActive = false;
      m_activeRenderPass = VK_NULL_HANDLE;
    }

    CurrentRT = -1;
    VkClearValue clearValues[2] = {};
    clearValues[0].color = { { r, g, b, a } };
    clearValues[1].depthStencil = { 0.0f, 0 };

    VkRenderPassBeginInfo rpBegin = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
    rpBegin.renderPass = m_backbufferRenderPass;
    rpBegin.framebuffer = m_backbufferFramebuffers[m_imageIndex];
    rpBegin.renderArea.offset = { 0, 0 };
    rpBegin.renderArea.extent = m_swapChainExtent;
    rpBegin.clearValueCount = 2;
    rpBegin.pClearValues = clearValues;

    vkCmdBeginRenderPass(cmd, &rpBegin, VK_SUBPASS_CONTENTS_INLINE);
    m_activeRenderPass = m_backbufferRenderPass;
    m_renderPassActive = true;
    vkCmdSetViewport(cmd, 0, 1, &m_viewport);
    vkCmdSetScissor(cmd, 0, 1, &m_scissorRect);
    T8_TRACE(EvClearRT(-1, 1u | 2u, r, g, b, a, 0.0f, 0));
  }

  void VulkanDriver::EnsureBackbufferRenderPass() {
    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    if (!m_renderPassActive) {
      EnsureFrameSwapchainImage();
      // Begin the backbuffer render pass with LOAD_OP_LOAD (preserve existing content)
      VkRenderPassBeginInfo rpInfo = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
      rpInfo.renderPass  = m_backbufferRenderPassLoad;
      rpInfo.framebuffer = m_backbufferFramebuffers[m_imageIndex];
      rpInfo.renderArea.offset = { 0, 0 };
      rpInfo.renderArea.extent = m_swapChainExtent;
      vkCmdBeginRenderPass(cmd, &rpInfo, VK_SUBPASS_CONTENTS_INLINE);
      m_renderPassActive = true;
      m_activeRenderPass = m_backbufferRenderPassLoad;
      vkCmdSetViewport(cmd, 0, 1, &m_viewport);
      vkCmdSetScissor(cmd, 0, 1, &m_scissorRect);
    }
  }

  void VulkanDriver::SetLatePresentSource(int rtID, int attachment) {
    m_latePresentRT = rtID;
    m_latePresentAttachment = attachment;
  }

  bool VulkanDriver::CopyLatePresentSourceToSwapchain(VkCommandBuffer cmd) {
    const int rtID = m_latePresentRT;
    const int attachment = m_latePresentAttachment;
    m_latePresentRT = -1;
    m_latePresentAttachment = 0;

    if (!m_swapChainSupportsTransferDst) {
      return false;
    }

    if (rtID < 0 || attachment < COLOR0_ATTACHMENT ||
        rtID >= static_cast<int>(RTs.size()) || !RTs[rtID]) {
      return false;
    }

    auto* rt = static_cast<VulkanRT*>(RTs[rtID]);
    const int colorIndex = attachment;
    if (colorIndex < 0 || colorIndex >= rt->number_RT ||
        colorIndex >= static_cast<int>(rt->vColorImages.size())) {
      return false;
    }

    const VkFormat srcFormat = (colorIndex < static_cast<int>(rt->m_colorFormats.size()))
      ? rt->m_colorFormats[colorIndex]
      : rt->m_colorFormat;

    if (m_renderPassActive) {
      vkCmdEndRenderPass(cmd);
      m_renderPassActive = false;
      m_activeRenderPass = VK_NULL_HANDLE;
    }

    VkImageLayout srcOldLayout = rt->vColorLayouts[colorIndex];
    if (srcOldLayout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) {
      TransitionImageLayout(cmd, rt->vColorImages[colorIndex],
                            srcOldLayout,
                            VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                            VK_IMAGE_ASPECT_COLOR_BIT);
      rt->vColorLayouts[colorIndex] = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
    }

    TransitionImageLayout(cmd, m_swapChainImages[m_imageIndex],
                          VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                          VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                          VK_IMAGE_ASPECT_COLOR_BIT);

    auto formatTexelBytes = [](VkFormat fmt) -> uint32_t {
      switch (fmt) {
        case VK_FORMAT_R8G8B8A8_UNORM:
        case VK_FORMAT_B8G8R8A8_UNORM:
        case VK_FORMAT_R8G8B8A8_SRGB:
        case VK_FORMAT_B8G8R8A8_SRGB:
        case VK_FORMAT_A2B10G10R10_UNORM_PACK32:
        case VK_FORMAT_A2R10G10B10_UNORM_PACK32:
          return 4;
        case VK_FORMAT_R16_SFLOAT:
          return 2;
        case VK_FORMAT_R16G16B16A16_SFLOAT:
          return 8;
        case VK_FORMAT_R32_SFLOAT:
          return 4;
        default:
          return 0;
      }
    };

    const bool sameExtent =
      rt->w == static_cast<int>(m_swapChainExtent.width) &&
      rt->h == static_cast<int>(m_swapChainExtent.height);
    const bool copyCompatible =
      formatTexelBytes(srcFormat) != 0 &&
      formatTexelBytes(srcFormat) == formatTexelBytes(m_swapChainFormat);

    static bool loggedLatePresent = false;
    if (!loggedLatePresent) {
      T8_LOG_INFO("[Vulkan] Late present copy source rt=%d attachment=%d size=%dx%d srcFmt=%d swapFmt=%d swapSize=%ux%u path=%s",
                  rtID, attachment, rt->w, rt->h, (int)srcFormat, (int)m_swapChainFormat,
                  m_swapChainExtent.width, m_swapChainExtent.height,
                  (sameExtent && copyCompatible) ? "copy" : "blit");
      loggedLatePresent = true;
    }

    if (sameExtent && copyCompatible) {
      VkImageCopy copy = {};
      copy.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      copy.srcSubresource.baseArrayLayer = 0;
      copy.srcSubresource.layerCount = 1;
      copy.dstSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      copy.dstSubresource.baseArrayLayer = 0;
      copy.dstSubresource.layerCount = 1;
      copy.extent = {
        static_cast<uint32_t>(rt->w),
        static_cast<uint32_t>(rt->h),
        1
      };
      vkCmdCopyImage(cmd,
                     rt->vColorImages[colorIndex], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                     m_swapChainImages[m_imageIndex], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                     1, &copy);
    } else {
      VkFormatProperties srcProps = {};
      VkFormatProperties dstProps = {};
      vkGetPhysicalDeviceFormatProperties(m_physicalDevice, srcFormat, &srcProps);
      vkGetPhysicalDeviceFormatProperties(m_physicalDevice, m_swapChainFormat, &dstProps);
      const bool canBlit =
        (srcProps.optimalTilingFeatures & VK_FORMAT_FEATURE_BLIT_SRC_BIT) != 0 &&
        (dstProps.optimalTilingFeatures & VK_FORMAT_FEATURE_BLIT_DST_BIT) != 0;
      if (!canBlit) {
        T8_LOG_INFO("[Vulkan] Late present skipped: blit unsupported for srcFmt=%d dstFmt=%d",
                    (int)srcFormat, (int)m_swapChainFormat);
        if (srcOldLayout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) {
          TransitionImageLayout(cmd, rt->vColorImages[colorIndex],
                                VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                                srcOldLayout,
                                VK_IMAGE_ASPECT_COLOR_BIT);
          rt->vColorLayouts[colorIndex] = srcOldLayout;
        }
        return true;
      }

      VkImageBlit blit = {};
      blit.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      blit.srcSubresource.baseArrayLayer = 0;
      blit.srcSubresource.layerCount = 1;
      blit.srcOffsets[0] = { 0, 0, 0 };
      blit.srcOffsets[1] = { rt->w, rt->h, 1 };
      blit.dstSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      blit.dstSubresource.baseArrayLayer = 0;
      blit.dstSubresource.layerCount = 1;
      blit.dstOffsets[0] = { 0, 0, 0 };
      blit.dstOffsets[1] = {
        static_cast<int32_t>(m_swapChainExtent.width),
        static_cast<int32_t>(m_swapChainExtent.height),
        1
      };
      vkCmdBlitImage(cmd,
                     rt->vColorImages[colorIndex], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                     m_swapChainImages[m_imageIndex], VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                     1, &blit, VK_FILTER_NEAREST);
    }

    if (srcOldLayout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) {
      TransitionImageLayout(cmd, rt->vColorImages[colorIndex],
                            VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                            srcOldLayout,
                            VK_IMAGE_ASPECT_COLOR_BIT);
      rt->vColorLayouts[colorIndex] = srcOldLayout;
    }

    return true;
  }

  void VulkanDriver::SwapBuffers() {
    CompleteFrame(FrameCompletionMode::Present);
  }

  void VulkanDriver::CompleteFrame(FrameCompletionMode mode) {
    T8_TELEMETRY_SET("gpu.ring.peak_bytes", m_cbRingOffset);
    T8_TELEMETRY_SET("gpu.ring.capacity_bytes", kCBRingBufferSize);
    T8_TELEMETRY_ADD("gpu.ring.overflows", 0);
    T8_LOG_TRACE("[Vulkan] SwapBuffers");
    if (!m_frameStarted) {
      return;
    }
    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];

    // A frame submission requires an unsignaled fence (VUID-vkQueueSubmit-fence-00063).
    // WaitForFrameSlot resets it before the frame opens; an already-signaled fence means the
    // wait/reset bookkeeping missed a path (for example an early wait whose fence WaitForGPU
    // re-signaled), and waiting on it later would return while this frame is still running.
    // Report it in every build and recover so the submission stays valid.
    const auto ensureFrameFenceUnsignaled = [this](const char* path) {
      const VkFence fence = m_inFlightFences[m_currentFrame];
      if (!m_device || !fence) return;
      const VkResult status = vkGetFenceStatus(m_device, fence);
      // Only VK_SUCCESS means signaled. VK_NOT_READY is the normal case; errors such as
      // VK_ERROR_DEVICE_LOST pass through to vkQueueSubmit, whose result path handles them,
      // instead of reporting a signaled fence and aborting in Debug.
      if (status != VK_SUCCESS) return;
      T8_LOG_ERROR("[Vulkan] Frame fence already signaled before %s submit: slot=%u "
                   "status=%d frameSlotWaited=%d; resetting fence",
                   path, m_currentFrame, static_cast<int>(status),
                   m_frameSlotWaited ? 1 : 0);
      assert(false && "Vulkan frame fence already signaled before submit");
      vkResetFences(m_device, 1, &fence);
    };

    if (mode == FrameCompletionMode::Present && !IsOffscreenEnabled()) EnsureFrameSwapchainImage();
    // Presenting an image this frame never acquired (or a swap chain the surface already
    // rejected) leaves the window black on drivers that answer OUT_OF_DATE forever.
    const bool presentToSwapchain = mode == FrameCompletionMode::Present && !IsOffscreenEnabled() &&
                                    m_frameAcquiredSwapchainImage && m_swapChain != VK_NULL_HANDLE;

    if (!presentToSwapchain) {
      if (m_renderPassActive) {
        vkCmdEndRenderPass(cmd);
        m_renderPassActive = false;
        m_activeRenderPass = VK_NULL_HANDLE;
      }

    #if T850_ENABLE_GPU_PROFILING
      if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->EndFrame();
    #endif
      VkResult endRes = vkEndCommandBuffer(cmd);
      if (endRes != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] vkEndCommandBuffer failed res=%d", endRes);
      }

      VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      const VkPipelineStageFlags waitStage = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
      if (m_frameAcquiredSwapchainImage && !m_screenshotConsumedSemaphore) {
        submitInfo.waitSemaphoreCount = 1;
        submitInfo.pWaitSemaphores = &m_imageAvailableSemaphores[m_currentFrame];
        submitInfo.pWaitDstStageMask = &waitStage;
      }
      submitInfo.commandBufferCount = 1;
      submitInfo.pCommandBuffers = &cmd;

      ensureFrameFenceUnsignaled("offscreen");
      VkResult submitRes;
      {
        T8_TELEMETRY_SCOPE("gpu.submit");
        submitRes = vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, m_inFlightFences[m_currentFrame]);
      }
      if (submitRes != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] offscreen vkQueueSubmit failed res=%d", submitRes);
        if (submitRes == VK_ERROR_DEVICE_LOST) {
          T8_LOG_ERROR("[Vulkan] Device lost! Waiting for idle...");
          vkDeviceWaitIdle(m_device);
        }
      }
            if (submitRes == VK_SUCCESS) {
        const uint64_t serial = ++m_gpuSubmissionSerial;
        m_frameGpuSubmissionSerial[m_currentFrame] = serial;
      #if T850_ENABLE_GPU_PROFILING
        if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->OnSubmitted(serial);
      #endif
            }

      m_frameStarted = false;
      m_frameSlotWaited = false;
      if (IsOffscreenEnabled()) {
        CompleteOffscreenFrame();
      } else {
        CurrentRT = -1;
      }
      m_currentFrame = (m_currentFrame + 1) % m_framesInFlight;
      return;
    }

    bool latePresentCopied = false;
#if defined(OS_ANDROID)
    latePresentCopied = CopyLatePresentSourceToSwapchain(cmd);
#endif

    if (m_prePresentOverlayCallback) {
      if (latePresentCopied) {
        TransitionImageLayout(cmd, m_swapChainImages[m_imageIndex],
                              VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                              VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                              VK_IMAGE_ASPECT_COLOR_BIT);
        latePresentCopied = false;
      }
      EnsureBackbufferRenderPass();
      m_prePresentOverlayCallback();
      m_prePresentOverlayCallback = nullptr;
    }

    // End the render pass if one is active
    if (m_renderPassActive) {
      vkCmdEndRenderPass(cmd);
      m_renderPassActive = false;
      m_activeRenderPass = VK_NULL_HANDLE;
    }

    // Transition backbuffer from COLOR_ATTACHMENT → PRESENT_SRC for presentation
    TransitionImageLayout(cmd, m_swapChainImages[m_imageIndex],
                          latePresentCopied ? VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                          VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
                          VK_IMAGE_ASPECT_COLOR_BIT);

    // End command buffer
  #if T850_ENABLE_GPU_PROFILING
    if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->EndFrame();
  #endif
    VkResult endRes = vkEndCommandBuffer(cmd);
    if (endRes != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkEndCommandBuffer failed res=%d", endRes);
    }

    // Submit
    VkSemaphore waitSemaphores[] = { m_imageAvailableSemaphores[m_currentFrame] };
    VkPipelineStageFlags waitStages[] = {
      static_cast<VkPipelineStageFlags>(
          latePresentCopied ? VK_PIPELINE_STAGE_TRANSFER_BIT : VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT)
    };
    VkSemaphore presentSemaphore =
      (m_imageIndex < m_imageRenderFinishedSemaphores.size())
        ? m_imageRenderFinishedSemaphores[m_imageIndex]
        : m_renderFinishedSemaphores[m_currentFrame];
    VkSemaphore signalSemaphores[] = { presentSemaphore };

    VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
    submitInfo.waitSemaphoreCount = m_screenshotConsumedSemaphore ? 0 : 1;
    submitInfo.pWaitSemaphores = waitSemaphores;
    submitInfo.pWaitDstStageMask = waitStages;
    submitInfo.commandBufferCount = 1;
    submitInfo.pCommandBuffers = &cmd;
    submitInfo.signalSemaphoreCount = 1;
    submitInfo.pSignalSemaphores = signalSemaphores;

    ensureFrameFenceUnsignaled("present");
    VkResult submitRes;
    {
      T8_TELEMETRY_SCOPE("gpu.submit");
      submitRes = vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, m_inFlightFences[m_currentFrame]);
    }
    if (submitRes != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkQueueSubmit failed res=%d", submitRes);
      if (submitRes == VK_ERROR_DEVICE_LOST) {
        T8_LOG_ERROR("[Vulkan] Device lost! Waiting for idle...");
        vkDeviceWaitIdle(m_device);
      }
    }
        if (submitRes == VK_SUCCESS) {
      const uint64_t serial = ++m_gpuSubmissionSerial;
      m_frameGpuSubmissionSerial[m_currentFrame] = serial;
    #if T850_ENABLE_GPU_PROFILING
      if (g_gpuTimestampProfiler) g_gpuTimestampProfiler->OnSubmitted(serial);
    #endif
        }

    // Present
    VkPresentInfoKHR presentInfo = { VK_STRUCTURE_TYPE_PRESENT_INFO_KHR };
    presentInfo.waitSemaphoreCount = 1;
    presentInfo.pWaitSemaphores = signalSemaphores;
    presentInfo.swapchainCount = 1;
    presentInfo.pSwapchains = &m_swapChain;
    presentInfo.pImageIndices = &m_imageIndex;

    VkResult presentRes;
    {
      T8_TELEMETRY_SCOPE("gpu.present");
      presentRes = vkQueuePresentKHR(m_presentQueue, &presentInfo);
    }
    if (presentRes == VK_ERROR_OUT_OF_DATE_KHR || presentRes == VK_ERROR_SURFACE_LOST_KHR ||
        presentRes == VK_SUBOPTIMAL_KHR) {
      if (presentRes == VK_SUBOPTIMAL_KHR &&
          !ShouldRecreateSwapchainAfterSuboptimal(m_physicalDevice, m_surface, m_swapChainExtent)) {
        LogIgnoredStableSuboptimalSwapchainOnce();
      } else {
        T8_LOG_INFO("[Vulkan] Present: swap chain needs recreation (res=%d)", presentRes);
        m_swapchainNeedsRecreate = true;
      }
    } else if (presentRes != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] vkQueuePresentKHR failed res=%d", presentRes);
    }

    ++m_presentedFrameCount;
    if ((m_presentedFrameCount % 300) == 0) {
      T8_LOG_DEBUG("[Vulkan] Present: %llu frames, image %u, %ux%u",
                   static_cast<unsigned long long>(m_presentedFrameCount), m_imageIndex,
                   m_swapChainExtent.width, m_swapChainExtent.height);
    }

    m_currentFrame = (m_currentFrame + 1) % m_framesInFlight;
    m_frameStarted = false;
    m_frameSlotWaited = false;
  }

  void VulkanDriver::SetBlendState(BlendStates state) {
    T8_LOG_TRACE("[Vulkan] SetBlendState(%d)", state);
    m_currentBlend = state;
    T8_TRACE(EvSetBlend((int)state));
#ifdef T850_RENDER_TRACE
    RefreshTracePendingRenderState();
#endif
  }

  void VulkanDriver::SetDepthStencilState(DepthStencilStates state) {
    T8_LOG_TRACE("[Vulkan] SetDepthStencilState(%d)", state);
    m_currentDepth = state;
    T8_TRACE(EvSetDepth((int)state));
#ifdef T850_RENDER_TRACE
    RefreshTracePendingRenderState();
#endif
  }

  void VulkanDriver::SetCullFace(FaceCulling state) {
    T8_LOG_TRACE("[Vulkan] SetCullFace(%d)", state);
    m_currentCull = state;
    m_FaceCulling = state;
    T8_TRACE(EvSetCull((int)state));
#ifdef T850_RENDER_TRACE
    RefreshTracePendingRenderState();
#endif
  }

#ifdef T850_RENDER_TRACE
  void VulkanDriver::RefreshTracePendingRenderState() {
    if (!T8_TRACE_ACTIVE()) return;
    int numAtt = 1;
    if (CurrentRT >= 0 && CurrentRT < (int)RTs.size() && RTs[CurrentRT])
      numAtt = RTs[CurrentRT]->number_RT > 0 ? RTs[CurrentRT]->number_RT : 1;
    g_renderTracer->RecomputePendingRenderStateVulkan(numAtt);
  }
#endif

  void VulkanDriver::PopRT() {
    T8_LOG_TRACE("[Vulkan] PopRT (CurrentRT=%d)", CurrentRT);
    T8_TRACE(EvPopRT());

    if (CurrentRT >= 0 && CurrentRT < (int)RTs.size() && RTs[CurrentRT]) {
      VulkanRT* rt = static_cast<VulkanRT*>(RTs[CurrentRT]);
      VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];

      // 1. End the current RT's render pass (guarded)
      if (m_renderPassActive) {
        vkCmdEndRenderPass(cmd);
        m_renderPassActive = false;
      }

      // 2. Transition color images from COLOR_ATTACHMENT → SHADER_READ_ONLY
      for (int i = 0; i < rt->number_RT; i++) {
        TransitionImageLayout(cmd, rt->vColorImages[i],
                              VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                              VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                              VK_IMAGE_ASPECT_COLOR_BIT);
        rt->vColorLayouts[i] = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
      }

      // 3. Transition depth from DEPTH_STENCIL_ATTACHMENT → SHADER_READ_ONLY
      bool hasDepth = (rt->depth_format != BaseRT::NOTHING);
      if (hasDepth && rt->m_depthImage) {
        TransitionImageLayout(cmd, rt->m_depthImage,
                              VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
                              VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                              VK_IMAGE_ASPECT_DEPTH_BIT);
        rt->m_depthLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
      }

      if (IsOffscreenEnabled()) {
        CurrentRT = -1;
#ifdef T850_RENDER_TRACE
        RefreshTracePendingRenderState();
#endif
        return;
      }

      // Backbuffer rendering is resumed lazily by DrawIndexed/overlay code.
      // This avoids repeatedly opening LOAD render passes between offscreen
      // passes when nothing is actually drawn to the swapchain.
    }

    CurrentRT = -1;
#ifdef T850_RENDER_TRACE
    RefreshTracePendingRenderState();
#endif
  }

  void VulkanDriver::SaveScreenshot(std::string path) {
    // End the current render pass if active
    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    if (m_renderPassActive) {
      vkCmdEndRenderPass(cmd);
      m_renderPassActive = false;
    }

    // Close and submit current command buffer, wait for GPU
    // Must wait on image-available semaphore (first submit using this swapchain image)
    vkEndCommandBuffer(cmd);
    SubmitCurrentFrameAndWait(cmd);

    // Get swap chain image
    VkImage srcImage = m_swapChainImages[m_imageIndex];
    uint32_t w = (uint32_t)width;
    uint32_t h = (uint32_t)height;

    // Create staging buffer for readback
    VkDeviceSize bufSize = w * h * 4;
    VkBufferCreateInfo bufInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    bufInfo.size = bufSize;
    bufInfo.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;
    allocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
    {
      VkBuffer stagingBuf = VK_NULL_HANDLE;
      VmaAllocation stagingAlloc = VK_NULL_HANDLE;
      VmaAllocationInfo stagingAllocInfo = {};
      if (vmaCreateBuffer(m_allocator, &bufInfo, &allocCI, &stagingBuf, &stagingAlloc,
                          &stagingAllocInfo) != VK_SUCCESS || !stagingAllocInfo.pMappedData) {
        T8_LOG_ERROR("[Vulkan] SaveScreenshot staging allocation failed (%llu bytes)",
                     static_cast<unsigned long long>(bufSize));
        if (stagingBuf) vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
        goto reopen;
      }
      vmaSetAllocationName(m_allocator, stagingAlloc, "T850 SaveRTColorFloat staging");

      // Record copy command
      VkCommandBuffer copyCmd = VK_NULL_HANDLE;
      VkCommandBufferAllocateInfo cmdAlloc = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
      cmdAlloc.commandPool = m_transientCommandPool;
      cmdAlloc.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
      cmdAlloc.commandBufferCount = 1;
      VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
      beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
      if (vkAllocateCommandBuffers(m_device, &cmdAlloc, &copyCmd) != VK_SUCCESS || !copyCmd ||
          vkBeginCommandBuffer(copyCmd, &beginInfo) != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] SaveScreenshot copy command buffer setup failed");
        if (copyCmd) vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
        vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
        goto reopen;
      }

      // Transition swapchain image to TRANSFER_SRC (image is in COLOR_ATTACHMENT after render pass)
      TransitionImageLayout(copyCmd, srcImage,
        VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        VK_IMAGE_ASPECT_COLOR_BIT);

      VkBufferImageCopy region = {};
      region.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      region.imageSubresource.layerCount = 1;
      region.imageExtent = { w, h, 1 };
      vkCmdCopyImageToBuffer(copyCmd, srcImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                             stagingBuf, 1, &region);

      // Transition back to COLOR_ATTACHMENT (we restart the render pass next)
      TransitionImageLayout(copyCmd, srcImage,
        VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        VK_IMAGE_ASPECT_COLOR_BIT);

      vkEndCommandBuffer(copyCmd);
      VkSubmitInfo copySubmit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      copySubmit.commandBufferCount = 1;
      copySubmit.pCommandBuffers = &copyCmd;
      vkQueueSubmit(m_graphicsQueue, 1, &copySubmit, VK_NULL_HANDLE);
      vkQueueWaitIdle(m_graphicsQueue);
      vmaInvalidateAllocation(m_allocator, stagingAlloc, 0, bufSize);

      // Read pixels and write PPM
      const uint8_t* pixels = (const uint8_t*)stagingAllocInfo.pMappedData;
      std::vector<uint8_t> rgb(w * h * 3);
      for (uint32_t i = 0; i < w * h; i++) {
        rgb[i * 3 + 0] = pixels[i * 4 + 0]; // R (or B if BGRA)
        rgb[i * 3 + 1] = pixels[i * 4 + 1]; // G
        rgb[i * 3 + 2] = pixels[i * 4 + 2]; // B (or R if BGRA)
      }

      // Check if format is BGRA and swap
      if (m_swapChainFormat == VK_FORMAT_B8G8R8A8_UNORM || m_swapChainFormat == VK_FORMAT_B8G8R8A8_SRGB) {
        for (uint32_t i = 0; i < w * h; i++) {
          std::swap(rgb[i * 3 + 0], rgb[i * 3 + 2]);
        }
      }

      std::ofstream out(path + ".ppm", std::ios::binary);
      out << "P6\n" << w << " " << h << "\n255\n";
      out.write((const char*)rgb.data(), rgb.size());
      T8_LOG_INFO("[Vulkan] Saved %s.ppm (%ux%u)", path.c_str(), w, h);

      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
      vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
    }

reopen:
    // Reopen command buffer for continued rendering
    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    vkResetCommandBuffer(m_commandBuffers[m_currentFrame], 0);
    vkBeginCommandBuffer(m_commandBuffers[m_currentFrame], &beginInfo);

    // Restart backbuffer render pass
    VkRenderPassBeginInfo rpBegin = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
    rpBegin.renderPass = m_backbufferRenderPass;
    rpBegin.framebuffer = m_backbufferFramebuffers[m_imageIndex];
    rpBegin.renderArea.extent = { (uint32_t)width, (uint32_t)height };
    VkClearValue clears[2] = {};
    clears[0].color = {{0.227f, 0.227f, 0.227f, 1.0f}};
    clears[1].depthStencil = {0.0f, 0};
    rpBegin.clearValueCount = 2;
    rpBegin.pClearValues = clears;
    vkCmdBeginRenderPass(m_commandBuffers[m_currentFrame], &rpBegin, VK_SUBPASS_CONTENTS_INLINE);
    m_renderPassActive = true;
    m_activeRenderPass = m_backbufferRenderPass;
  }

  void VulkanDriver::SaveRTToFile(int rtID, int attachment, std::string path) {
    if (rtID < 0 || rtID >= (int)RTs.size() || !RTs[rtID]) return;
    VulkanRT* rt = static_cast<VulkanRT*>(RTs[rtID]);

    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    const bool frameOpen = m_frameStarted;

    if (frameOpen) {
      // End any active render pass before readback.
      if (m_renderPassActive) {
        vkCmdEndRenderPass(cmd);
        m_renderPassActive = false;
      }

      // Flush command buffer.
      vkEndCommandBuffer(cmd);
      SubmitCurrentFrameAndWait(cmd);
    } else {
      vkQueueWaitIdle(m_graphicsQueue);
    }

    VkImage srcImage = VK_NULL_HANDLE;
    VkImageLayout srcLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    VkFormat fmt = VK_FORMAT_R8G8B8A8_UNORM;
    uint32_t w = (uint32_t)rt->w;
    uint32_t h = (uint32_t)rt->h;
    VkImageAspectFlags aspect = VK_IMAGE_ASPECT_COLOR_BIT;

    if (attachment == DEPTH_ATTACHMENT) {
      if (!rt->m_depthImage) goto reopen;
      srcImage = rt->m_depthImage;
      fmt = rt->m_depthFormat;
      srcLayout = rt->m_depthLayout;
      aspect = VK_IMAGE_ASPECT_DEPTH_BIT;
    } else if (attachment >= 0 && attachment < rt->number_RT) {
      srcImage = rt->vColorImages[attachment];
      fmt = (attachment < (int)rt->m_colorFormats.size()) ? rt->m_colorFormats[attachment] : rt->m_colorFormat;
      srcLayout = (attachment < (int)rt->vColorLayouts.size()) ? rt->vColorLayouts[attachment] : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    } else {
      goto reopen;
    }

    {
      // Determine bytes per pixel from format
      uint32_t bpp = 4;
      bool isFloat16 = (fmt == VK_FORMAT_R16_SFLOAT || fmt == VK_FORMAT_R16G16B16A16_SFLOAT);
      bool isFloat32 = (fmt == VK_FORMAT_R32_SFLOAT || fmt == VK_FORMAT_D32_SFLOAT);
      bool isR8 = (fmt == VK_FORMAT_R8_UNORM);
      if (isFloat16) bpp = (fmt == VK_FORMAT_R16_SFLOAT) ? 2 : 8;
      else if (isFloat32) bpp = 4;
      else if (isR8) bpp = 1;

      VkDeviceSize bufSize = (VkDeviceSize)w * h * bpp;
      VkBufferCreateInfo bufCI = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
      bufCI.size = bufSize;
      bufCI.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT;
      VmaAllocationCreateInfo allocCI = {};
      allocCI.usage = VMA_MEMORY_USAGE_AUTO;
      allocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
      VkBuffer stagingBuf = VK_NULL_HANDLE;
      VmaAllocation stagingAlloc = VK_NULL_HANDLE;
      VmaAllocationInfo stagingInfo = {};
      if (vmaCreateBuffer(m_allocator, &bufCI, &allocCI, &stagingBuf, &stagingAlloc,
                          &stagingInfo) != VK_SUCCESS || !stagingInfo.pMappedData) {
        T8_LOG_ERROR("[Vulkan] SaveRTToFile staging allocation failed (%llu bytes)",
                     static_cast<unsigned long long>(bufSize));
        if (stagingBuf) vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
        goto reopen;
      }
      vmaSetAllocationName(m_allocator, stagingAlloc, "T850 SaveRTToFile staging");

      // Record copy
      VkCommandBuffer copyCmd = VK_NULL_HANDLE;
      VkCommandBufferAllocateInfo cmdAlloc = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
      cmdAlloc.commandPool = m_transientCommandPool;
      cmdAlloc.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
      cmdAlloc.commandBufferCount = 1;
      VkCommandBufferBeginInfo beginCI = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
      beginCI.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
      if (vkAllocateCommandBuffers(m_device, &cmdAlloc, &copyCmd) != VK_SUCCESS || !copyCmd ||
          vkBeginCommandBuffer(copyCmd, &beginCI) != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] SaveRTToFile copy command buffer setup failed");
        if (copyCmd) vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
        vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
        goto reopen;
      }

      TransitionImageLayout(copyCmd, srcImage, srcLayout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, aspect);

      VkBufferImageCopy region = {};
      region.imageSubresource.aspectMask = aspect;
      region.imageSubresource.layerCount = 1;
      region.imageExtent = { w, h, 1 };
      vkCmdCopyImageToBuffer(copyCmd, srcImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, stagingBuf, 1, &region);

      TransitionImageLayout(copyCmd, srcImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, srcLayout, aspect);

      vkEndCommandBuffer(copyCmd);
      VkSubmitInfo copySubmit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      copySubmit.commandBufferCount = 1;
      copySubmit.pCommandBuffers = &copyCmd;
      vkQueueSubmit(m_graphicsQueue, 1, &copySubmit, VK_NULL_HANDLE);
      vkQueueWaitIdle(m_graphicsQueue);
      vmaInvalidateAllocation(m_allocator, stagingAlloc, 0, bufSize);

      // Convert to RGB PPM
      const uint8_t* pixels = (const uint8_t*)stagingInfo.pMappedData;
      std::vector<uint8_t> rgb(w * h * 3);
      // IEEE 754 binary16 → float (matches D3D11/D3D12 PPM dump path so cross-API
      // diffs reflect actual shader output, not dump-format mismatch).
      auto h2f = [](uint16_t h) -> float {
        uint32_t sign = (h >> 15) & 1; uint32_t exp = (h >> 10) & 0x1F; uint32_t mant = h & 0x3FF;
        if (exp == 0) return sign ? -0.0f : 0.0f;
        if (exp == 31) return sign ? -1e30f : 1e30f;
        float f = ((float)mant / 1024.0f + 1.0f) * ldexpf(1.0f, (int)exp - 15);
        return sign ? -f : f;
      };
      for (uint32_t i = 0; i < w * h; i++) {
        if (bpp == 4 && !isFloat32) {
          rgb[i*3+0] = pixels[i*4+0];
          rgb[i*3+1] = pixels[i*4+1];
          rgb[i*3+2] = pixels[i*4+2];
        } else if (isFloat16 && bpp == 8) {
          // RGBA16F → uint8 via IEEE 754 half-float decode
          const uint16_t* fp = (const uint16_t*)(pixels + i * 8);
          for (int c = 0; c < 3; c++) {
            float v = h2f(fp[c]);
            v = v < 0 ? 0 : (v > 1 ? 1 : v);
            rgb[i*3+c] = (uint8_t)(v * 255.0f);
          }
        } else if (isR8) {
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = pixels[i];
        } else if (isFloat32) {
          const float* fp = (const float*)(pixels + i * 4);
          float v = *fp; v = v < 0 ? 0 : (v > 1 ? 1 : v);
          uint8_t b = (uint8_t)(v * 255.0f);
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = b;
        } else if (isFloat16 && bpp == 2) {
          // R16_SFLOAT → uint8 via IEEE 754 half-float decode (NOT uint16 normalized).
          // The previous (float)(*fp)/65535.0f path treated half-float bytes as a
          // normalized integer, which silently misinterpreted negative half-floats
          // (e.g. log(luminance) < 0) as ~0.5+ on the PPM, producing a fake "Vulkan
          // Keep color target values in the same range during cross-API diffs.
          const uint16_t* fp = (const uint16_t*)(pixels + i * 2);
          float v = h2f(*fp);
          v = v < 0 ? 0 : (v > 1 ? 1 : v);
          uint8_t b = (uint8_t)(v * 255.0f);
          rgb[i*3+0] = rgb[i*3+1] = rgb[i*3+2] = b;
        }
      }

      // BGRA swap for backbuffer format
      if (fmt == VK_FORMAT_B8G8R8A8_UNORM || fmt == VK_FORMAT_B8G8R8A8_SRGB) {
        for (uint32_t i = 0; i < w * h; i++)
          std::swap(rgb[i*3+0], rgb[i*3+2]);
      }

      std::ofstream out(path + ".ppm", std::ios::binary);
      out << "P6\n" << w << " " << h << "\n255\n";
      out.write((const char*)rgb.data(), rgb.size());
      T8_LOG_INFO("[Vulkan] Saved %s.ppm (%ux%u fmt=%d)", path.c_str(), w, h, (int)fmt);

      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
      vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
    }

reopen:
    if (!frameOpen)
      return;

    // Reopen command buffer
    vkResetCommandBuffer(m_commandBuffers[m_currentFrame], 0);
    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(m_commandBuffers[m_currentFrame], &beginInfo);

    if (IsOffscreenEnabled()) {
      BindOffscreenTarget(false);
      return;
    }

    // Restart backbuffer render pass (LOAD to preserve)
    VkRenderPassBeginInfo rpBegin = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
    rpBegin.renderPass = m_backbufferRenderPassLoad;
    rpBegin.framebuffer = m_backbufferFramebuffers[m_imageIndex];
    rpBegin.renderArea.extent = m_swapChainExtent;
    vkCmdBeginRenderPass(m_commandBuffers[m_currentFrame], &rpBegin, VK_SUBPASS_CONTENTS_INLINE);
    m_renderPassActive = true;
    m_activeRenderPass = m_backbufferRenderPassLoad;

    vkCmdSetViewport(m_commandBuffers[m_currentFrame], 0, 1, &m_viewport);
    vkCmdSetScissor(m_commandBuffers[m_currentFrame], 0, 1, &m_scissorRect);
  }

  bool VulkanDriver::ReadRTColorFloat(int rtID, int attachment, float outRGBA[4]) {
    T8_TELEMETRY_SCOPE("gpu.vulkan.read_rt_color_float");
    T8_TELEMETRY_ADD("gpu.readRTColorFloat.count", 1.0);
    if (!outRGBA || rtID < 0 || rtID >= (int)RTs.size() || !RTs[rtID] || attachment < 0)
      return false;
    VulkanRT* rt = static_cast<VulkanRT*>(RTs[rtID]);
    if (!rt || attachment >= rt->number_RT)
      return false;

    VkCommandBuffer cmd = m_commandBuffers[m_currentFrame];
    const bool frameOpen = m_frameStarted;

    if (frameOpen) {
      if (m_renderPassActive) {
        vkCmdEndRenderPass(cmd);
        m_renderPassActive = false;
      }
      vkEndCommandBuffer(cmd);
      SubmitCurrentFrameAndWait(cmd);
    } else {
      vkQueueWaitIdle(m_graphicsQueue);
    }

    bool ok = false;
    VkImage srcImage = rt->vColorImages[attachment];
    VkImageLayout srcLayout = (attachment < (int)rt->vColorLayouts.size()) ? rt->vColorLayouts[attachment] : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    VkFormat fmt = (attachment < (int)rt->m_colorFormats.size()) ? rt->m_colorFormats[attachment] : rt->m_colorFormat;

    uint32_t bpp = 4;
    const bool isR8 = (fmt == VK_FORMAT_R8_UNORM);
    const bool isR16F = (fmt == VK_FORMAT_R16_SFLOAT);
    const bool isR32F = (fmt == VK_FORMAT_R32_SFLOAT);
    const bool isRGBA16F = (fmt == VK_FORMAT_R16G16B16A16_SFLOAT);
    const bool isRGBA32F = (fmt == VK_FORMAT_R32G32B32A32_SFLOAT);
    const bool isRGBA8 = (fmt == VK_FORMAT_R8G8B8A8_UNORM || fmt == VK_FORMAT_B8G8R8A8_UNORM || fmt == VK_FORMAT_B8G8R8A8_SRGB);
    if (isR8) bpp = 1;
    else if (isR16F) bpp = 2;
    else if (isR32F) bpp = 4;
    else if (isRGBA16F) bpp = 8;
    else if (isRGBA32F) bpp = 16;
    else if (isRGBA8) bpp = 4;
    else goto reopen_read_float;

    {
      VkBufferCreateInfo bufCI = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
      bufCI.size = bpp;
      bufCI.usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT;
      VmaAllocationCreateInfo allocCI = {};
      allocCI.usage = VMA_MEMORY_USAGE_AUTO;
      allocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
      VkBuffer stagingBuf = VK_NULL_HANDLE;
      VmaAllocation stagingAlloc = VK_NULL_HANDLE;
      VmaAllocationInfo stagingInfo = {};
      if (vmaCreateBuffer(m_allocator, &bufCI, &allocCI, &stagingBuf, &stagingAlloc, &stagingInfo) != VK_SUCCESS)
        goto reopen_read_float;
      vmaSetAllocationName(m_allocator, stagingAlloc, "T850 ReadRTColorFloat staging");

      VkCommandBuffer copyCmd = VK_NULL_HANDLE;
      VkCommandBufferAllocateInfo cmdAlloc = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
      cmdAlloc.commandPool = m_transientCommandPool;
      cmdAlloc.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
      cmdAlloc.commandBufferCount = 1;
      VkCommandBufferBeginInfo beginCI = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
      beginCI.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
      if (vkAllocateCommandBuffers(m_device, &cmdAlloc, &copyCmd) != VK_SUCCESS || !copyCmd ||
          vkBeginCommandBuffer(copyCmd, &beginCI) != VK_SUCCESS) {
        T8_LOG_ERROR("[Vulkan] ReadRTColorFloat copy command buffer setup failed");
        if (copyCmd) vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
        vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
        goto reopen_read_float;
      }

      TransitionImageLayout(copyCmd, srcImage, srcLayout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_ASPECT_COLOR_BIT);
      VkBufferImageCopy region = {};
      region.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      region.imageSubresource.layerCount = 1;
      region.imageExtent = { 1, 1, 1 };
      vkCmdCopyImageToBuffer(copyCmd, srcImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, stagingBuf, 1, &region);
      TransitionImageLayout(copyCmd, srcImage, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, srcLayout, VK_IMAGE_ASPECT_COLOR_BIT);

      vkEndCommandBuffer(copyCmd);
      VkSubmitInfo copySubmit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      copySubmit.commandBufferCount = 1;
      copySubmit.pCommandBuffers = &copyCmd;
      {
        T8_TELEMETRY_SCOPE("gpu.vulkan.read_rt_submit");
        vkQueueSubmit(m_graphicsQueue, 1, &copySubmit, VK_NULL_HANDLE);
      }
      {
        T8_TELEMETRY_SCOPE("gpu.vulkan.read_rt_wait_idle");
        vkQueueWaitIdle(m_graphicsQueue);
      }
      vmaInvalidateAllocation(m_allocator, stagingAlloc, 0, bpp);

      auto h2f = [](uint16_t h) -> float {
        uint32_t sign = (h >> 15) & 1;
        uint32_t exp = (h >> 10) & 0x1F;
        uint32_t mant = h & 0x3FF;
        if (exp == 0) return sign ? -0.0f : 0.0f;
        if (exp == 31) return sign ? -1e30f : 1e30f;
        float f = ((float)mant / 1024.0f + 1.0f) * ldexpf(1.0f, (int)exp - 15);
        return sign ? -f : f;
      };

      const uint8_t* pixels = (const uint8_t*)stagingInfo.pMappedData;
      outRGBA[0] = outRGBA[1] = outRGBA[2] = 0.0f;
      outRGBA[3] = 1.0f;
      if (isR8) {
        outRGBA[0] = outRGBA[1] = outRGBA[2] = pixels[0] / 255.0f;
      } else if (isR16F) {
        outRGBA[0] = outRGBA[1] = outRGBA[2] = h2f(*(const uint16_t*)pixels);
      } else if (isR32F) {
        outRGBA[0] = outRGBA[1] = outRGBA[2] = *(const float*)pixels;
      } else if (isRGBA16F) {
        const uint16_t* fp = (const uint16_t*)pixels;
        outRGBA[0] = h2f(fp[0]); outRGBA[1] = h2f(fp[1]); outRGBA[2] = h2f(fp[2]); outRGBA[3] = h2f(fp[3]);
      } else if (isRGBA32F) {
        const float* fp = (const float*)pixels;
        outRGBA[0] = fp[0]; outRGBA[1] = fp[1]; outRGBA[2] = fp[2]; outRGBA[3] = fp[3];
      } else if (fmt == VK_FORMAT_B8G8R8A8_UNORM || fmt == VK_FORMAT_B8G8R8A8_SRGB) {
        outRGBA[0] = pixels[2] / 255.0f; outRGBA[1] = pixels[1] / 255.0f; outRGBA[2] = pixels[0] / 255.0f; outRGBA[3] = pixels[3] / 255.0f;
      } else {
        outRGBA[0] = pixels[0] / 255.0f; outRGBA[1] = pixels[1] / 255.0f; outRGBA[2] = pixels[2] / 255.0f; outRGBA[3] = pixels[3] / 255.0f;
      }
      ok = true;

      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &copyCmd);
      vmaDestroyBuffer(m_allocator, stagingBuf, stagingAlloc);
    }

  reopen_read_float:
    if (frameOpen) {
      vkResetCommandBuffer(m_commandBuffers[m_currentFrame], 0);
      VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
      beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
      vkBeginCommandBuffer(m_commandBuffers[m_currentFrame], &beginInfo);

      if (IsOffscreenEnabled()) {
        BindOffscreenTarget(false);
      } else {
        VkRenderPassBeginInfo rpBegin = { VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO };
        rpBegin.renderPass = m_backbufferRenderPassLoad;
        rpBegin.framebuffer = m_backbufferFramebuffers[m_imageIndex];
        rpBegin.renderArea.extent = m_swapChainExtent;
        vkCmdBeginRenderPass(m_commandBuffers[m_currentFrame], &rpBegin, VK_SUBPASS_CONTENTS_INLINE);
        m_renderPassActive = true;
        m_activeRenderPass = m_backbufferRenderPassLoad;
        vkCmdSetViewport(m_commandBuffers[m_currentFrame], 0, 1, &m_viewport);
        vkCmdSetScissor(m_commandBuffers[m_currentFrame], 0, 1, &m_scissorRect);
      }
    }
    return ok;
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Upload & ring buffer helpers
  // ══════════════════════════════════════════════════════

  void VulkanDriver::UploadBufferData(VkBuffer dest, const void* data, VkDeviceSize dataSize) {
    // Create staging buffer
    VkBufferCreateInfo stagingInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    stagingInfo.size = dataSize;
    stagingInfo.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;

    VmaAllocationCreateInfo stagingAllocCI = {};
    stagingAllocCI.usage = VMA_MEMORY_USAGE_AUTO;
    stagingAllocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT |
                           VMA_ALLOCATION_CREATE_MAPPED_BIT;

    VkBuffer stagingBuffer = VK_NULL_HANDLE;
    VmaAllocation stagingAlloc = VK_NULL_HANDLE;
    VmaAllocationInfo stagingAllocInfo = {};
    if (vmaCreateBuffer(m_allocator, &stagingInfo, &stagingAllocCI, &stagingBuffer, &stagingAlloc,
                        &stagingAllocInfo) != VK_SUCCESS || !stagingAllocInfo.pMappedData) {
      T8_LOG_ERROR("[Vulkan] UploadBufferData staging allocation failed (%llu bytes)",
                   static_cast<unsigned long long>(dataSize));
      if (stagingBuffer) vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
      return;
    }
    vmaSetAllocationName(m_allocator, stagingAlloc, "T850 UploadBufferData staging");
    memcpy(stagingAllocInfo.pMappedData, data, static_cast<size_t>(dataSize));
    RuntimeTelemetry::RecordActiveStaging(dataSize, 1);
    vmaFlushAllocation(m_allocator, stagingAlloc, 0, dataSize);

    auto recordCopy = [&](VkCommandBuffer cmd) {
      VkBufferCopy copyRegion = {};
      copyRegion.size = dataSize;
      vkCmdCopyBuffer(cmd, stagingBuffer, dest, 1, &copyRegion);
      VkBufferMemoryBarrier barrier = { VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER };
      barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
      barrier.dstAccessMask = VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT | VK_ACCESS_INDEX_READ_BIT |
        VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
      barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
      barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
      barrier.buffer = dest;
      barrier.offset = 0;
      barrier.size = dataSize;
      vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT,
               VK_PIPELINE_STAGE_ALL_GRAPHICS_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                           0, 0, nullptr, 1, &barrier, 0, nullptr);
    };

    if (IsResourceUploadBatchActive()) {
      VkCommandBuffer cmd = GetResourceUploadCommandBuffer();
      if (!cmd) {
        T8_LOG_ERROR("[Vulkan] UploadBufferData: cannot allocate the resource upload batch command buffer");
        vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
        return;
      }
      recordCopy(cmd);
      KeepResourceUploadBuffer(stagingBuffer, stagingAlloc);
      ++m_uploadBatchCommandCount;
      return;
    }

    // Record and submit copy command
    VkCommandBufferAllocateInfo cmdAlloc = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
    cmdAlloc.commandPool = m_transientCommandPool;
    cmdAlloc.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    cmdAlloc.commandBufferCount = 1;

    VkCommandBuffer cmd = VK_NULL_HANDLE;
    if (vkAllocateCommandBuffers(m_device, &cmdAlloc, &cmd) != VK_SUCCESS ||
        !cmd) {
      T8_LOG_ERROR("[Vulkan] UploadBufferData: cannot allocate a upload command buffer");
      vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
      return;
    }

    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    if (vkBeginCommandBuffer(cmd, &beginInfo) != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] UploadBufferData: cannot begin the upload command buffer");
      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cmd);
      vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
      return;
    }

    recordCopy(cmd);

    vkEndCommandBuffer(cmd);

    VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
    submitInfo.commandBufferCount = 1;
    submitInfo.pCommandBuffers = &cmd;
    vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, VK_NULL_HANDLE);
    vkQueueWaitIdle(m_graphicsQueue);

    vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cmd);
    vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
  }

  VkDescriptorBufferInfo VulkanDriver::AllocateCBData(const void* data, uint32_t dataSize) {
    uint32_t alignedSize = (dataSize + 255) & ~255u;
    if (m_cbRingOffset + alignedSize > kCBRingBufferSize) {
      RuntimeTelemetry::RecordRingOverflow();
      // Wrapping mid-frame would overwrite UBO data still being read by earlier
      // draws in the same command buffer (descriptor sets point at fixed offsets
      // via dynamic offset). The result looks like flicker / z-fighting because
      // shaders read partially-stale matrices. Crash loud so we can grow the
      // ring rather than corrupt rendering silently.
      T8_LOG_ERROR("[Vulkan] CB ring buffer overflow! offset=%u + size=%u > %u (peak so far=%u)",
                   m_cbRingOffset, alignedSize, kCBRingBufferSize, m_cbRingPeakUsage);
      assert(false && "Vulkan CB ring buffer overflow — increase kCBRingBufferSize");
      // Fail-stop in release builds: return a dummy descriptor pointing into the
      // reserved 0..256 dummy region. The draw will be visually wrong but we
      // won't trash earlier draws in the same frame.
      VkDescriptorBufferInfo info = {};
      info.buffer = m_cbRingBuffers[m_currentFrame];
      info.offset = 0;
      info.range  = (alignedSize <= 256) ? alignedSize : 256;
      return info;
    }

    uint32_t bufIdx = m_currentFrame;
    unsigned char* dst = (unsigned char*)m_cbRingMapped[bufIdx] + m_cbRingOffset;
    memcpy(dst, data, dataSize);
    RuntimeTelemetry::RecordStaging(RuntimeTelemetry::UploadResource::Uniform, dataSize);
    vmaFlushAllocation(m_allocator, m_cbRingAllocations[bufIdx], m_cbRingOffset, alignedSize);

    VkDescriptorBufferInfo info = {};
    info.buffer = m_cbRingBuffers[bufIdx];
    info.offset = m_cbRingOffset;
    info.range = alignedSize;

    m_cbRingOffset += alignedSize;
    T8_TELEMETRY_SET("gpu.ring.peak_bytes", m_cbRingOffset);
    T8_TELEMETRY_SET("gpu.ring.capacity_bytes", kCBRingBufferSize);
    if (m_cbRingOffset > m_cbRingPeakUsage) m_cbRingPeakUsage = m_cbRingOffset;
    return info;
  }

  VulkanDriver::VBRingAlloc VulkanDriver::AllocateVBRing(const void* data, uint32_t size) {
    // Must align to 256 so subsequent UBO allocations from the same ring stay aligned
    uint32_t aligned = (size + 255) & ~255u;
    if (m_cbRingOffset + aligned > kCBRingBufferSize) {
      RuntimeTelemetry::RecordRingOverflow();
      T8_LOG_ERROR("[Vulkan] CB ring buffer overflow in VB path! offset=%u + size=%u > %u (peak so far=%u)",
                   m_cbRingOffset, aligned, kCBRingBufferSize, m_cbRingPeakUsage);
      assert(false && "Vulkan CB ring buffer overflow (VB path) — increase kCBRingBufferSize");
      return { VK_NULL_HANDLE, 0, false };
    }
    uint32_t bufIdx = m_currentFrame;
    unsigned char* dst = (unsigned char*)m_cbRingMapped[bufIdx] + m_cbRingOffset;
    memcpy(dst, data, size);
    RuntimeTelemetry::RecordActiveStaging(size);
    vmaFlushAllocation(m_allocator, m_cbRingAllocations[bufIdx], m_cbRingOffset, aligned);
    VBRingAlloc alloc;
    alloc.buffer = m_cbRingBuffers[bufIdx];
    alloc.offset = m_cbRingOffset;
    alloc.valid = true;
    m_cbRingOffset += aligned;
    T8_TELEMETRY_SET("gpu.ring.peak_bytes", m_cbRingOffset);
    T8_TELEMETRY_SET("gpu.ring.capacity_bytes", kCBRingBufferSize);
    if (m_cbRingOffset > m_cbRingPeakUsage) m_cbRingPeakUsage = m_cbRingOffset;
    return alloc;
  }

  void VulkanDriver::BindBackBufferNoDepth() {
    T8_LOG_TRACE("[Vulkan] BindBackBufferNoDepth");
    // In Vulkan, depth test is controlled by PSO state (NONE), so this is a no-op.
    // The depth attachment remains bound but the pipeline disables depth testing.
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Descriptor set allocation & binding
  // ══════════════════════════════════════════════════════

  VkDescriptorSet VulkanDriver::AllocateDescriptorSet(VkDescriptorSetLayout layout) {
    VkDescriptorSetAllocateInfo allocInfo = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO };
    allocInfo.descriptorPool = m_descriptorPools[m_currentFrame];
    allocInfo.descriptorSetCount = 1;
    allocInfo.pSetLayouts = &layout;

    VkDescriptorSet ds = VK_NULL_HANDLE;
    VkResult res = vkAllocateDescriptorSets(m_device, &allocInfo, &ds);
    if (res != VK_SUCCESS) {
      T8_LOG_ERROR("[Vulkan] AllocateDescriptorSets failed res=%d frame=%u cachedSets=%zu setsThisGeneration=%u",
                   res,
                   m_currentFrame,
                   m_descriptorSetCache.size(),
                   m_descriptorSetsThisGeneration);
      return VK_NULL_HANDLE;
    }
    ++m_descriptorSetsThisGeneration;
    return ds;
  }

  bool VulkanDriver::RecycleOverflowingComputeFrame() {
    // Only frames opened by the compute path may be recycled. A renderer-owned frame
    // already has descriptor sets recorded for its draws; resetting the pool under it
    // would leave those bindings dangling. A frame that acquired a swap chain image
    // belongs to the renderer too: it must present that image.
    if (!m_frameStarted || !m_frameOpenedByCompute || m_frameAcquiredSwapchainImage)
      return false;

    // The budget is a fraction of maxSets rather than a small batch size on purpose:
    // one interactive frame uses only a few hundred sets, so it can never reach this
    // and the renderer path is untouched. A headless loop keeps allocating until it
    // does reach it, which is exactly the case that used to run the pool dry.
    constexpr uint32_t kDescriptorSetBudget = 6144;   // 75% of the 8192 maxSets
    // Cached sets let a headless loop record thousands of dispatches into one submit.
    // On the Steam Deck that exceeded amdgpu's 5 s job timeout and lost the device;
    // an interactive Backyard frame records ~700.
    constexpr uint32_t kDispatchBudget = 2048;
    if (m_descriptorSetsThisGeneration < kDescriptorSetBudget && m_computeDispatchesThisFrame < kDispatchBudget)
      return false;

    T8_LOG_DEBUG("[Vulkan][Compute] Recycling the compute-owned frame at %u descriptor sets, %u dispatches",
                 m_descriptorSetsThisGeneration, m_computeDispatchesThisFrame);

    // Finish the command buffer and wait: resetting a pool invalidates every set
    // allocated from it, so none may still be referenced by in-flight work.
    CompleteFrame(FrameCompletionMode::SubmitNoPresent);
    WaitForGPU();
    // CompleteFrame cleared m_frameStarted, so the next BeginFrame() opens a fresh
    // frame and resets the pool for this slot.
    return true;
  }

  void VulkanDriver::BindPendingDescriptors(VkCommandBuffer cmd, VulkanShader* shader) {
    std::vector<std::pair<int, int>> cbSlots; // descriptor binding -> logical slot
    cbSlots.reserve(VulkanShader::kMaxCBufferSlots);
    for (int slot = 0; slot < VulkanShader::kMaxCBufferSlots; slot++) {
      int binding = shader->cbvBindings[slot];
      if (binding >= 0) cbSlots.emplace_back(binding, slot);
    }
    std::sort(cbSlots.begin(), cbSlots.end(),
              [](const auto& a, const auto& b) { return a.first < b.first; });

    std::vector<uint32_t> dynamicOffsets;
    dynamicOffsets.reserve(cbSlots.size());
    for (const auto& cb : cbSlots) {
      const int slot = cb.second;
      dynamicOffsets.push_back((uint32_t)m_pendingCBs[slot].bufferInfo.offset);
    }

    // Compute a fingerprint from layout + texture bindings (image view AND sampler)
    // to reuse descriptor sets when the same textures+samplers are bound across
    // multiple draws (e.g. same material, different passes).
    //
    // IMPORTANT: sampler must be part of the fingerprint. The descriptor type is
    // VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, so two draws that bind the same
    // imageView with different samplers MUST get different descriptor sets.
    // Without sampler in the key, the second draw would silently reuse the first
    // draw's descriptor (with the wrong sampler) — visible as e.g. shadow-edge
    // flicker when the same depth texture is sampled with different filter modes
    // across passes.
    uint64_t fingerprint = (uint64_t)(uintptr_t)shader->m_descriptorSetLayout;
    for (int i = 0; i < VulkanShader::kMaxTextureSlots; i++) {
      if (m_pendingTextures[i].imageView) {
        fingerprint ^= ((uint64_t)(uintptr_t)m_pendingTextures[i].imageView) * (0x9e3779b97f4a7c15ULL + i);
        fingerprint ^= ((uint64_t)(uintptr_t)m_pendingTextures[i].sampler)   * (0xc6a4a7935bd1e995ULL + i);
      }
    }
    for (const auto& cb : cbSlots) {
      const int binding = cb.first;
      const int slot = cb.second;
      const VkDescriptorBufferInfo& info = m_pendingCBs[slot].bufferInfo;
      fingerprint ^= ((uint64_t)(uintptr_t)info.buffer) * (0x94d049bb133111ebULL + binding);
      fingerprint ^= ((uint64_t)info.range)             * (0xbf58476d1ce4e5b9ULL + binding);
    }

    auto it = m_descriptorSetCache.find(fingerprint);
    VkDescriptorSet ds;

    if (it != m_descriptorSetCache.end()) {
      ds = it->second;
    } else {
      ds = AllocateDescriptorSet(shader->m_descriptorSetLayout);
      if (!ds) return;

      std::vector<VkWriteDescriptorSet> writes;
      std::vector<VkDescriptorImageInfo> imageInfos;
      std::vector<VkDescriptorBufferInfo> bufferInfos;
      writes.reserve(cbSlots.size() + VulkanShader::kMaxTextureSlots);
      imageInfos.reserve(VulkanShader::kMaxTextureSlots);
      bufferInfos.reserve(cbSlots.size());

      // UBO bindings — offset=0 in descriptor, actual offsets passed as dynamic offsets
      for (const auto& cb : cbSlots) {
        const int binding = cb.first;
        const int slot = cb.second;
        VkDescriptorBufferInfo cbBufInfo = m_pendingCBs[slot].bufferInfo;
        cbBufInfo.offset = 0;
        bufferInfos.push_back(cbBufInfo);

        VkWriteDescriptorSet w = { VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET };
        w.dstSet = ds;
        w.dstBinding = (uint32_t)binding;
        w.descriptorCount = 1;
        w.descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
        w.pBufferInfo = &bufferInfos.back();
        writes.push_back(w);
      }

      // Texture bindings (from reflected srv bindings)
      for (int slot = 0; slot < VulkanShader::kMaxTextureSlots; slot++) {
        if (shader->srvBindings[slot] < 0) continue;

        VkDescriptorImageInfo imgInfo = {};
        imgInfo.imageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        // Use cubemap dummy for slots that expect cubemap views
        VkImageView defaultView = shader->srvIsCubemap[slot] ? m_dummyCubeImageView : m_dummyImageView;
        imgInfo.imageView = m_pendingTextures[slot].imageView ? m_pendingTextures[slot].imageView : defaultView;
        imgInfo.sampler   = m_pendingTextures[slot].sampler   ? m_pendingTextures[slot].sampler   : m_dummySampler;

        imageInfos.push_back(imgInfo);

        VkWriteDescriptorSet w = { VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET };
        w.dstSet = ds;
        w.dstBinding = (uint32_t)shader->srvBindings[slot];
        w.descriptorCount = 1;
        w.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
        w.pImageInfo = &imageInfos.back();
        writes.push_back(w);
      }

      if (!writes.empty()) {
        vkUpdateDescriptorSets(m_device, (uint32_t)writes.size(), writes.data(), 0, nullptr);
      }

      m_descriptorSetCache[fingerprint] = ds;
    }

    // Always rebind with current dynamic UBO offset
    uint32_t dynOffsetCount = (uint32_t)dynamicOffsets.size();
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS,
                            shader->m_pipelineLayout, 0, 1, &ds,
                            dynOffsetCount, dynamicOffsets.empty() ? nullptr : dynamicOffsets.data());
#ifdef T850_RENDER_TRACE
    if (T8_TRACE_ACTIVE()) {
      // Emit one commit event per slot the shader actually consumes — this
      // reflects what the GPU will see (including dummy-image fallbacks for
      // unbound slots, which is exactly the kind of mismatch we need to
      // catch when comparing two API traces).
      for (int slot = 0; slot < VulkanShader::kMaxTextureSlots; slot++) {
        if (shader->srvBindings[slot] < 0) continue;
        bool hasUserBind = (m_pendingTextures[slot].imageView != VK_NULL_HANDLE);
        int  texId       = hasUserBind ? m_pendingTextures[slot].tracerTexId : -1;
        const char* nm   = hasUserBind && m_pendingTextures[slot].tracerName[0]
                            ? m_pendingTextures[slot].tracerName : "<dummy>";
        const char* stage = hasUserBind && m_pendingTextures[slot].tracerStage[0]
                            ? m_pendingTextures[slot].tracerStage : "ps";
        // viewId reuses the imageView raw pointer cast to int — not a stable
        // resource id but unique enough to flag mismatches between two API
        // traces (different VkImageView pointers => different views).
        int viewId    = (int)(uintptr_t)m_pendingTextures[slot].imageView;
        // samplerId now points to a logical signature so cross-API trace
        // diffs surface real mismatches; falls back to the VkSampler raw
        // pointer for unbound/dummy slots.
        int samplerId = hasUserBind && m_pendingTextures[slot].tracerSamplerId >= 0
                          ? m_pendingTextures[slot].tracerSamplerId
                          : (int)(uintptr_t)m_pendingTextures[slot].sampler;
        g_renderTracer->EvBindTextureCommit(slot, texId, viewId, samplerId, nm ? nm : "", stage);
      }
      // Commit each logical cbuffer slot the shader actually consumes.
      for (const auto& cb : cbSlots) {
        const int slot = cb.second;
        if (m_pendingCBs[slot].tracerId >= 0) {
          g_renderTracer->EvBindCBufferCommit(slot, m_pendingCBs[slot].tracerId);
        }
      }
    }
#endif
  }

  // ══════════════════════════════════════════════════════
  //  VulkanDriver — Dummy texture for unbound slots
  // ══════════════════════════════════════════════════════

  void VulkanDriver::CreateDummyTexture() {
    // 1x1 white pixel
    uint8_t pixel[4] = { 255, 255, 255, 255 };

    VkImageCreateInfo imgCI = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO };
    imgCI.imageType = VK_IMAGE_TYPE_2D;
    imgCI.format = VK_FORMAT_R8G8B8A8_UNORM;
    imgCI.extent = { 1, 1, 1 };
    imgCI.mipLevels = 1;
    imgCI.arrayLayers = 1;
    imgCI.samples = VK_SAMPLE_COUNT_1_BIT;
    imgCI.tiling = VK_IMAGE_TILING_OPTIMAL;
    imgCI.usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    imgCI.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    imgCI.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;

    VmaAllocationCreateInfo allocCI = {};
    allocCI.usage = VMA_MEMORY_USAGE_AUTO;

    vmaCreateImage(m_allocator, &imgCI, &allocCI, &m_dummyImage, &m_dummyAllocation, nullptr);
    if (m_dummyAllocation) vmaSetAllocationName(m_allocator, m_dummyAllocation, "T850 dummy texture");

    // Upload pixel via staging buffer
    VkBufferCreateInfo stagingInfo = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    stagingInfo.size = 4;
    stagingInfo.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;

    VmaAllocationCreateInfo stagingAllocCI = {};
    stagingAllocCI.usage = VMA_MEMORY_USAGE_AUTO;
    stagingAllocCI.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT |
                           VMA_ALLOCATION_CREATE_MAPPED_BIT;

    VkBuffer stagingBuffer = VK_NULL_HANDLE;
    VmaAllocation stagingAlloc = VK_NULL_HANDLE;
    VmaAllocationInfo stagingAllocInfo = {};
    bool stagingReady = vmaCreateBuffer(m_allocator, &stagingInfo, &stagingAllocCI, &stagingBuffer,
                                        &stagingAlloc, &stagingAllocInfo) == VK_SUCCESS &&
                        stagingAllocInfo.pMappedData;
    if (stagingReady) {
      vmaSetAllocationName(m_allocator, stagingAlloc, "T850 dummy texture staging");
      memcpy(stagingAllocInfo.pMappedData, pixel, 4);
    } else {
      T8_LOG_ERROR("[Vulkan] CreateDummyTexture staging allocation failed");
      if (stagingBuffer) vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);
    }

    VkCommandBufferAllocateInfo cmdAlloc = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO };
    cmdAlloc.commandPool = m_transientCommandPool;
    cmdAlloc.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    cmdAlloc.commandBufferCount = 1;

    VkCommandBuffer cmd = VK_NULL_HANDLE;
    VkCommandBufferBeginInfo beginInfo = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    beginInfo.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    if (vkAllocateCommandBuffers(m_device, &cmdAlloc, &cmd) == VK_SUCCESS && cmd &&
        vkBeginCommandBuffer(cmd, &beginInfo) == VK_SUCCESS) {
      TransitionImageLayout(cmd, m_dummyImage,
                            VK_IMAGE_LAYOUT_UNDEFINED,
                            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                            VK_IMAGE_ASPECT_COLOR_BIT);

      if (stagingReady) {
        VkBufferImageCopy region = {};
        region.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
        region.imageSubresource.layerCount = 1;
        region.imageExtent = { 1, 1, 1 };
        vkCmdCopyBufferToImage(cmd, stagingBuffer, m_dummyImage,
                               VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
      } else {
        VkClearColorValue white = {{ 1.0f, 1.0f, 1.0f, 1.0f }};
        VkImageSubresourceRange whiteRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
        vkCmdClearColorImage(cmd, m_dummyImage, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                             &white, 1, &whiteRange);
      }

      TransitionImageLayout(cmd, m_dummyImage,
                            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                            VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                            VK_IMAGE_ASPECT_COLOR_BIT);

      vkEndCommandBuffer(cmd);

      VkSubmitInfo submitInfo = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      submitInfo.commandBufferCount = 1;
      submitInfo.pCommandBuffers = &cmd;
      vkQueueSubmit(m_graphicsQueue, 1, &submitInfo, VK_NULL_HANDLE);
      vkQueueWaitIdle(m_graphicsQueue);

      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cmd);
    } else {
      T8_LOG_ERROR("[Vulkan] CreateDummyTexture upload command buffer setup failed");
      if (cmd) vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cmd);
    }
    if (stagingReady) vmaDestroyBuffer(m_allocator, stagingBuffer, stagingAlloc);

    // Image view
    VkImageViewCreateInfo ivCI = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO };
    ivCI.image = m_dummyImage;
    ivCI.viewType = VK_IMAGE_VIEW_TYPE_2D;
    ivCI.format = VK_FORMAT_R8G8B8A8_UNORM;
    ivCI.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
    ivCI.subresourceRange.levelCount = 1;
    ivCI.subresourceRange.layerCount = 1;
    vkCreateImageView(m_device, &ivCI, nullptr, &m_dummyImageView);

    // Sampler
    VkSamplerCreateInfo sampCI = { VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO };
    sampCI.magFilter = VK_FILTER_NEAREST;
    sampCI.minFilter = VK_FILTER_NEAREST;
    sampCI.addressModeU = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    sampCI.addressModeV = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    sampCI.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    vkCreateSampler(m_device, &sampCI, nullptr, &m_dummySampler);

    // Dummy cubemap (1x1x6 faces) for unbound cubemap slots (e.g. texEnv)
    VkImageCreateInfo cubeCI = imgCI;
    cubeCI.flags = VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT;
    cubeCI.arrayLayers = 6;
    VkImage dummyCubeImage = VK_NULL_HANDLE;
    VmaAllocation dummyCubeAlloc = VK_NULL_HANDLE;
    vmaCreateImage(m_allocator, &cubeCI, &allocCI, &dummyCubeImage, &dummyCubeAlloc, nullptr);
    if (dummyCubeAlloc) vmaSetAllocationName(m_allocator, dummyCubeAlloc, "T850 dummy cubemap");

    // Transition cube to SHADER_READ_ONLY (clear first to avoid UNDEFINED→read-only warning)
    {
      VkCommandBuffer cubeCmd;
      vkAllocateCommandBuffers(m_device, &cmdAlloc, &cubeCmd);
      vkBeginCommandBuffer(cubeCmd, &beginInfo);

      VkImageMemoryBarrier barrier = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER };
      barrier.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
      barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
      barrier.image = dummyCubeImage;
      barrier.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
      barrier.subresourceRange.levelCount = 1;
      barrier.subresourceRange.layerCount = 6;
      barrier.srcAccessMask = 0;
      barrier.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
      vkCmdPipelineBarrier(cubeCmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                           VK_PIPELINE_STAGE_TRANSFER_BIT, 0,
                           0, nullptr, 0, nullptr, 1, &barrier);

      VkClearColorValue clearColor = {{ 0.0f, 0.0f, 0.0f, 1.0f }};
      VkImageSubresourceRange clearRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 6 };
      vkCmdClearColorImage(cubeCmd, dummyCubeImage,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &clearColor, 1, &clearRange);

      barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
      barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
      barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
      barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
      vkCmdPipelineBarrier(cubeCmd, VK_PIPELINE_STAGE_TRANSFER_BIT,
                           VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0,
                           0, nullptr, 0, nullptr, 1, &barrier);

      vkEndCommandBuffer(cubeCmd);
      VkSubmitInfo cubeSubmit = { VK_STRUCTURE_TYPE_SUBMIT_INFO };
      cubeSubmit.commandBufferCount = 1;
      cubeSubmit.pCommandBuffers = &cubeCmd;
      vkQueueSubmit(m_graphicsQueue, 1, &cubeSubmit, VK_NULL_HANDLE);
      vkQueueWaitIdle(m_graphicsQueue);
      vkFreeCommandBuffers(m_device, m_transientCommandPool, 1, &cubeCmd);
    }

    VkImageViewCreateInfo cubeIvCI = ivCI;
    cubeIvCI.image = dummyCubeImage;
    cubeIvCI.viewType = VK_IMAGE_VIEW_TYPE_CUBE;
    cubeIvCI.subresourceRange.layerCount = 6;
    vkCreateImageView(m_device, &cubeIvCI, nullptr, &m_dummyCubeImageView);

    m_dummyCubeImage = dummyCubeImage;
    m_dummyCubeAllocation = dummyCubeAlloc;

    T8_LOG_INFO("[Vulkan] Dummy textures created (2D + Cube)");
  }

} // namespace t850

#endif // OS_WINDOWS
