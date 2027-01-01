#include <pch.h>
#include <scene/RenderGraph.h>
#include <scene/ParticleSystem.h>
#include <debug/GpuTimestampProfiler.h>
#include <scene/RenderGraphDescriptor.h>
#include <scene/SceneProp.h>
#include <scene/ShadowSystem.h>
#include <scene/PrimitiveInstance.h>
#include <scene/RenderSkinnedMesh.h>
#include <scene/MutableMesh.h>
#include <terrain/HeightmapMesh.h>
#include <scene/RenderQueue.h>     // MeshDrawStateTracker
#include <utils/Camera.h>
#include <video/BaseDriver.h>
#include <Descriptors.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>
#include <utils/RuntimeProfile.h>
#include <utils/ComputeKernelRegistry.h>
#include <core/Config.h>

#ifdef _MSC_VER
#pragma warning(push)
#pragma warning(disable: 4267 4244)
#endif
#include <glaze/glaze.hpp>
#ifdef _MSC_VER
#pragma warning(pop)
#endif

#include <debug/Profiler.h>
#include <debug/LoadingProgress.h>
#include <debug/RuntimeTelemetry.h>

#include <fstream>
#include <sstream>
#include <cstdio>
#include <cstdlib>
#include <unordered_map>
#include <unordered_set>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <optional>
#include <set>

namespace t850 {

RenderGraph::~RenderGraph() = default;
RenderGraph::RenderGraph(RenderGraph&&) noexcept = default;
RenderGraph& RenderGraph::operator=(RenderGraph&&) noexcept = default;

// ---- JSON loading via glaze ----

struct RenderGraphRTDescPresenceProbe {
  std::optional<int> color_count;
};
struct RenderGraphPresenceProbe {
  std::vector<RenderGraphRTDescPresenceProbe> render_targets;
};

bool LoadRenderGraphDescriptor(const std::string& path, RenderGraphDesc& desc,
                               std::vector<uint8_t>* colorCountExplicit) {
  LoadingProgress::ScopedStep loadingStep("Loading render graph", path, 1.0f);
  std::string json;
  if (!ResourceLocator::Instance().ReadText(path, json)) {
    T8_LOG_ERROR("[RenderGraph] Cannot open '%s'", path.c_str());
    return false;
  }

  auto ec = glz::read<glz::opts{.error_on_unknown_keys = true}>(desc, json);
  if (ec) {
    std::string err = glz::format_error(ec, json);
    T8_LOG_ERROR("[RenderGraph] Parse error '%s': %s", path.c_str(), err.c_str());
    return false;
  }

  if (colorCountExplicit) {
    colorCountExplicit->assign(desc.render_targets.size(), 0);
    RenderGraphPresenceProbe probe;
    auto pec = glz::read<glz::opts{.error_on_unknown_keys = false}>(probe, json);
    if (!pec && probe.render_targets.size() == desc.render_targets.size()) {
      for (size_t i = 0; i < probe.render_targets.size(); ++i)
        (*colorCountExplicit)[i] = probe.render_targets[i].color_count.has_value() ? 1 : 0;
    }
  }

  T8_LOG_INFO("[RenderGraph] Loaded '%s': %zu render targets, %zu passes",
              path.c_str(), desc.render_targets.size(), desc.passes.size());
  return true;
}

// ---- String -> enum resolution tables ----

static const std::unordered_map<std::string, int> s_attachmentMap = {
  {"DEPTH",  BaseDriver::DEPTH_ATTACHMENT},
  {"COLOR0", BaseDriver::COLOR0_ATTACHMENT},
  {"COLOR1", BaseDriver::COLOR1_ATTACHMENT},
  {"COLOR2", BaseDriver::COLOR2_ATTACHMENT},
  {"COLOR3", BaseDriver::COLOR3_ATTACHMENT},
  {"COLOR4", BaseDriver::COLOR4_ATTACHMENT},
  {"COLOR5", BaseDriver::COLOR5_ATTACHMENT},
  {"COLOR6", BaseDriver::COLOR6_ATTACHMENT},
  {"COLOR7", BaseDriver::COLOR7_ATTACHMENT},
};

namespace {

std::optional<ComputeBindingType> ResolveComputeAccess(std::string_view access) {
  if (access == "constants") return ComputeBindingType::Constants32;
  if (access == "sampled") return ComputeBindingType::ReadOnlyTexture;
  if (access == "storage_write") return ComputeBindingType::ReadWriteTexture;
  if (access == "sampler") return ComputeBindingType::Sampler;
  // StructuredBuffer bindings, resolved from the graph's compute_buffers[] registry.
  // "buffer_read" is a StructuredBuffer (tN), "buffer_write" is an RWStructuredBuffer (uN).
  if (access == "buffer_read") return ComputeBindingType::ReadOnlyBuffer;
  if (access == "buffer_write") return ComputeBindingType::ReadWriteBuffer;
  return std::nullopt;
}

bool ParseRenderTargetReference(std::string_view reference,
                                std::string& renderTarget,
                                int& attachment) {
  if (reference.empty() || reference.front() == '@')
    return false;
  const size_t separator = reference.find(':');
  renderTarget = std::string(reference.substr(0, separator));
  const std::string attachmentName = separator == std::string_view::npos
    ? "COLOR0" : std::string(reference.substr(separator + 1));
  const auto found = s_attachmentMap.find(attachmentName);
  if (renderTarget.empty() || found == s_attachmentMap.end())
    return false;
  attachment = found->second;
  return true;
}

std::string ResourceIdentity(const std::string& renderTarget, int attachment) {
  return renderTarget + ":" + std::to_string(attachment);
}

} // namespace

static const std::unordered_map<std::string, int> s_colorFormatMap = {
  {"NONE",    BaseRT::NOTHING},
  {"RGBA8",   BaseRT::RGBA8},
  {"RGBA16F", BaseRT::RGBA16F},
  {"RGBA32F", BaseRT::RGBA32F},
  {"R8",      BaseRT::R8},
  {"F16",     BaseRT::F16},
  {"F32",     BaseRT::F32},
  {"RGB8",    BaseRT::RGB8},
};

static const std::unordered_map<std::string, int> s_depthFormatMap = {
  {"NONE",    BaseRT::NOTHING},
  {"FD16",    BaseRT::FD16},
  {"F32",     BaseRT::F32},
  {"CUBE_F32", BaseRT::CUBE_F32},
};

// Pass name -> PassType::E
static const std::unordered_map<std::string, uint8_t> s_passMap = {
  {"DEFAULT_PASS",          PassType::NONE},
  {"FORWARD_PASS",          PassType::FORWARD},
  {"GBUFF_PASS",            PassType::GBUFFER},
  {"SHADOW_MAP_PASS",       PassType::SHADOW_MAP},
  {"FSQUAD_1_TEX",          PassType::FSQUAD_1_TEX},
  {"FSQUAD_2_TEX",          PassType::FSQUAD_2_TEX},
  {"FSQUAD_3_TEX",          PassType::FSQUAD_3_TEX},
  {"DEFERRED_PASS",         PassType::DEFERRED},
  {"SHADOW_COMP_PASS",      PassType::SHADOW_COMP},
  {"VERTICAL_BLUR_PASS",    PassType::VERTICAL_BLUR},
  {"HORIZONTAL_BLUR_PASS",  PassType::HORIZONTAL_BLUR},
  {"BRIGHT_PASS",           PassType::BRIGHT},
  {"HDR_COMP_PASS",         PassType::HDR_COMP},
  {"ADAPT_LUMINANCE_PASS",  PassType::ADAPT_LUMINANCE},
  {"COC_PASS",              PassType::COC},
  {"COMBINE_COC_PASS",      PassType::COMBINE_COC},
  {"DOF_PASS",              PassType::DOF},
  {"DOF_PASS_2",            PassType::DOF_2},
  {"BACKBUFFER_PASS",       PassType::BACKBUFFER},
  {"RAY_MARCH",             PassType::RAY_MARCH},
  {"RADIAL_DEPTH_PASS",     PassType::RADIAL_DEPTH},
  {"LIGHT_RAY_MARCHING",    PassType::LIGHT_RAY_MARCHING},
  {"LIGHT_ADD",             PassType::LIGHT_ADD},
  {"PARTICLE_COMPOSITE",    PassType::PARTICLE_COMPOSITE},
  {"FADE_PASS",             PassType::FADE},
  {"GOD_RAY_CALCULATION_PASS", PassType::GOD_RAY_CALCULATION},
  {"GOD_RAY_BLEND_PASS",    PassType::GOD_RAY_BLEND},
  {"SSAO_PASS",             PassType::SSAO},
  {"DEFERRED_LDR_PASS",     PassType::DEFERRED_LDR},
  {"DEFERRED_LIGHT_VOLUME_PASS", PassType::DEFERRED_LIGHT_VOLUME},
  {"CASCADE_DEBUG_PASS",    PassType::CASCADE_DEBUG},
};

// Feature name -> ShaderKey feature bit
static const std::unordered_map<std::string, uint64_t> s_featureMap = {
  {"USE_OMNIDIRECTIONAL_SHADOWS", ShaderKey::OMNI_SHADOWS},
};

static const std::unordered_map<std::string, int> s_depthStencilMap = {
  {"READ_WRITE", BaseDriver::READ_WRITE},
  {"READ",       BaseDriver::READ},
  {"NONE",       BaseDriver::NONE},
};

static const std::unordered_map<std::string, int> s_cullFaceMap = {
  {"FRONT_FACES",    BaseDriver::FRONT_FACES},
  {"BACK_FACES",     BaseDriver::BACK_FACES},
  {"FRONT_AND_BACK", BaseDriver::FRONT_AND_BACK},
};

static const std::unordered_map<std::string, int> s_blendMap = {
  {"BLEND_DEFAULT",     BaseDriver::BLEND_DEFAULT},
  {"BLEND_OPAQUE",      BaseDriver::BLEND_OPAQUE},
  {"ADDITIVE",          BaseDriver::ADDITIVE},
  {"ALPHA_BLEND",       BaseDriver::ALPHA_BLEND},
  {"NON_PREMULTIPLIED", BaseDriver::NON_PREMULTIPLIED},
};

int RenderGraph::ResolveAttachment(const std::string& name) {
  auto it = s_attachmentMap.find(name);
  return (it != s_attachmentMap.end()) ? it->second : BaseDriver::COLOR0_ATTACHMENT;
}

int RenderGraph::ResolveColorFormat(const std::string& name) {
  auto it = s_colorFormatMap.find(name);
  return (it != s_colorFormatMap.end()) ? it->second : -1;
}

int RenderGraph::ResolveDepthFormat(const std::string& name) {
  auto it = s_depthFormatMap.find(name);
  return (it != s_depthFormatMap.end()) ? it->second : -1;
}

ShaderKey RenderGraph::ResolveSignature(const std::string& name) {
  ShaderKey key(0);
  auto pit = s_passMap.find(name);
  if (pit != s_passMap.end()) {
    key.setPass(pit->second);
    return key;
  }
  auto fit = s_featureMap.find(name);
  if (fit != s_featureMap.end()) {
    key.bits = fit->second;
    return key;
  }
  T8_LOG_ERROR("[RenderGraph] Unknown signature '%s'", name.c_str());
  return key;
}

int RenderGraph::ResolveDepthStencilState(const std::string& name) {
  if (name.empty()) return -1;
  auto it = s_depthStencilMap.find(name);
  return (it != s_depthStencilMap.end()) ? it->second : -1;
}

int RenderGraph::ResolveCullFace(const std::string& name) {
  if (name.empty()) return -1;
  auto it = s_cullFaceMap.find(name);
  return (it != s_cullFaceMap.end()) ? it->second : -1;
}

int RenderGraph::ResolveBlendState(const std::string& name) {
  if (name.empty()) return -1;
  auto it = s_blendMap.find(name);
  return (it != s_blendMap.end()) ? it->second : -1;
}

RenderPassKind RenderGraph::ResolvePassKind(const std::string& name) {
  if (name == "shadow_depth") return RenderPassKind::ShadowDepth;
  return RenderPassKind::Normal;
}

bool RenderGraph::IsShadowPass(const RenderPassDesc& pass) {
  if (ResolvePassKind(pass.kind) == RenderPassKind::ShadowDepth) return true;
  // Legacy graphs without a pass kind: recognize their shadow-depth pass by
  // its mesh draw signature.
  if (pass.execution != "graphics" || pass.draws.empty()) return false;
  for (const DrawCmd& draw : pass.draws) {
    if (draw.type != "mesh" || draw.signature != "SHADOW_MAP_PASS") return false;
  }
  return true;
}

void RenderGraph::InvalidateShadowCache() {
  m_shadowSmallValid = false;
  m_shadowLargeValid = false;
  m_shadowCacheKeptLastFrame = false;
  m_shadowSmallKey.clear();
  m_shadowLargeKey.clear();
  m_shadowBonePoses.clear();
}

namespace {

// Exact byte writer shared by the small and large shadow-cache key parts.
struct ShadowKeyWriter {
  std::vector<uint8_t>& out;
  explicit ShadowKeyWriter(std::vector<uint8_t>& target) : out(target) {}

  void put(const void* data, std::size_t bytes) {
    if (bytes == 0 || data == nullptr) return;
    const uint8_t* p = static_cast<const uint8_t*>(data);
    out.insert(out.end(), p, p + bytes);
  }
  template <typename T>
  void putVal(const T& value) { put(&value, sizeof(value)); }
  void putString(const std::string& value) {
    const uint64_t size = static_cast<uint64_t>(value.size());
    put(&size, sizeof(size));
    if (size > 0) put(value.data(), static_cast<std::size_t>(size));
  }
  void putVec(const XVECTOR3& value) {
    put(&value.x, sizeof(float));
    put(&value.y, sizeof(float));
    put(&value.z, sizeof(float));
  }
  void putMatrix(const XMATRIX44& m) { put(m.m, sizeof(m.m)); }
  void putCamera(const ::Camera& cam) {
    putVec(cam.Eye); putVec(cam.Look); putVec(cam.Right); putVec(cam.Up);
    putMatrix(cam.View); putMatrix(cam.Projection); putMatrix(cam.VP);
    putVal(cam.NPlane); putVal(cam.FPlane); putVal(cam.Fov); putVal(cam.AspectRatio);
    putVal(cam.Width); putVal(cam.Height);
    const uint8_t flags = static_cast<uint8_t>(
        (cam.LeftHanded ? 1u : 0u) | (cam.Ortho ? 2u : 0u) |
        (cam.PortraitHorizontalFov ? 4u : 0u));
    putVal(flags);
  }
  void putLight(const Light& light) {
    putString(light.Id); putString(light.Name);
    putVec(light.Position); putVec(light.Direction); putVec(light.Color);
    putVal(light.Type); putVal(light.Enabled); putVal(light.radius); putVal(light.Intensity);
  }
  void putState(const StateDesc& st) {
    putString(st.depth_stencil); putString(st.cull_face); putString(st.blend);
  }
  void putPoolAlloc(const PoolAlloc& alloc) {
    putVal(alloc.poolId); putVal(alloc.offsetElems); putVal(alloc.count);
  }
};

} // namespace

bool RenderGraph::BuildShadowCacheSmallKey(
    BaseDriver* driver, const SceneProps& props,
    PrimitiveInst* meshes, int meshCount,
    ::Camera* mainCam, ::Camera* lightCam,
    std::vector<uint8_t>& out, bool& boneChanged) {
  boneChanged = false;
  return BuildShadowCachePart(driver, props, meshes, meshCount, mainCam, lightCam,
                              false, out, boneChanged);
}

bool RenderGraph::BuildShadowCacheLargeKey(
    BaseDriver* driver, const SceneProps& props,
    PrimitiveInst* meshes, int meshCount,
    ::Camera* mainCam, ::Camera* lightCam,
    std::vector<uint8_t>& out) {
  bool ignoredBoneChanged = false;
  return BuildShadowCachePart(driver, props, meshes, meshCount, mainCam, lightCam,
                              true, out, ignoredBoneChanged);
}

bool RenderGraph::BuildShadowCachePart(
    BaseDriver* driver, const SceneProps& props,
    PrimitiveInst* meshes, int meshCount,
    ::Camera* mainCam, ::Camera* lightCam,
    bool largePart, std::vector<uint8_t>& out, bool& boneChanged) {
  if (!driver) return false;
  out.clear();
  ShadowKeyWriter writer(out);
  const auto put = [&writer](const void* data, std::size_t bytes) { writer.put(data, bytes); };
  const auto putVal = [&writer](const auto& value) { writer.putVal(value); };
  const auto putString = [&writer](const std::string& value) { writer.putString(value); };
  const auto putVec = [&writer](const XVECTOR3& value) { writer.putVec(value); };
  const auto putMatrix = [&writer](const XMATRIX44& m) { writer.putMatrix(m); };
  const auto putCamera = [&writer](const ::Camera& cam) { writer.putCamera(cam); };
  const auto putLight = [&writer](const Light& light) { writer.putLight(light); };
  const auto putState = [&writer](const StateDesc& st) { writer.putState(st); };
  const auto putPoolAlloc = [&writer](const PoolAlloc& alloc) { writer.putPoolAlloc(alloc); };
  bool boneChangedLocal = false;
  std::size_t boneOccurrence = 0;

  // Shared by instanced skinned meshes and terrain placement visuals. Only the
  // small key records bone state; changed poses are reported through boneChanged.
  const auto recordSkinnedState = [&](const RenderSkinnedMesh* skinned) {
    const bool hasSkin = skinned->HasSkinData();
    const uint8_t hasSkinByte = hasSkin ? 1u : 0u;
    const uint8_t quatByte = skinned->GetUseQuatSkinning() ? 1u : 0u;
    const uint8_t snapshotByte = skinned->HasSnapshotBoneMatrices() ? 1u : 0u;
    putVal(hasSkinByte); putVal(quatByte);
    putVal(skinned->GetBoneTextureWidth()); putVal(snapshotByte);
    if (!hasSkin) return;
    const std::vector<float>& boneData = skinned->GetBoneTextureData();
    bool differs = boneOccurrence >= m_shadowBonePoses.size();
    if (!differs) {
      const std::vector<float>& stored = m_shadowBonePoses[boneOccurrence];
      differs = stored.size() != boneData.size() ||
                (!boneData.empty() &&
                 std::memcmp(stored.data(), boneData.data(),
                             boneData.size() * sizeof(float)) != 0);
    }
    if (differs) {
      boneChangedLocal = true;
      if (boneOccurrence >= m_shadowBonePoses.size())
        m_shadowBonePoses.push_back(boneData);
      else
        m_shadowBonePoses[boneOccurrence] = boneData;
    }
    ++boneOccurrence;
  };

  if (!largePart) {
    // Quality / shadow settings that can change the shadow pass or its shaders.
    putVal(props.ToogleShadow); putVal(props.ToogleSSAO); putVal(props.ToogleDOF);
    putVal(props.ToogleParallax); putVal(props.ToogleParallaxShadow); putVal(props.ToogleGodRays);
    putVal(props.FrustumCullingEnabled); putVal(props.PointLightsEnabled);
    putVal(props.CascadeDebugRegionsEnabled); putVal(props.CascadeDebugOpacity);
    putVal(props.ShadowBias); putVal(props.ShadowMin); putVal(props.ShadowMapResolution);
    putVal(props.PCFScale); putVal(props.PCFSamples);
    putVal(props.ParallaxLowSamples); putVal(props.ParallaxHighSamples); putVal(props.ParallaxHeight);
    putVal(props.ParallaxShadowMinLayers); putVal(props.ParallaxShadowMaxLayers);
    putVal(props.ParallaxShadowSoftness); putVal(props.ParallaxShadowStrength);
    putVal(props.LightRadiusScale); putVal(props.LightIntensityScale); putVal(props.LightVolumeSteps);
    putVal(props.GoodRaysResolution);
    putVal(props.SSAOKernel.KernelSize); putVal(props.SSAOKernel.Radius);
    putVal(props.DOF_Near_Samples_squared); putVal(props.DOF_Far_Samples_squared);

    // Lights and light cameras.
    putVal(props.Lights.size());
    for (const Light& light : props.Lights) putLight(light);
    putVal(props.pLightCameras.size());
    for (const ::Camera* cam : props.pLightCameras) {
      const uint8_t has = cam ? 1u : 0u;
      putVal(has);
      if (cam) putCamera(*cam);
    }

    // CSM projections / cascade setup and their resolved cameras.
    putVal(props.Shadows.projections.size());
    for (const ShadowProjectionRuntime& projection : props.Shadows.projections) {
      const ShadowProjectionDesc& desc = projection.resolvedDesc;
      putString(desc.id); putString(desc.light_id); putVal(desc.legacy_light_index);
      putString(desc.technique); putString(desc.target); putVal(desc.enabled);
      putVal(desc.resolution); putVal(desc.cascade_count); putVal(desc.split_lambda);
      putVal(desc.near_distance); putVal(desc.far_distance);
      putVal(desc.caster_depth_padding); putVal(desc.blend_fraction);
      putVal(desc.point_near_distance); putVal(desc.point_far_distance);
      putVal(projection.resolvedLightIndex); putVal(projection.viewCount);
      putVal(projection.atlasColumns); putVal(projection.atlasRows);
      putVal(projection.atlasWidth); putVal(projection.atlasHeight);
      put(projection.splitBoundaries, sizeof(projection.splitBoundaries));
      const int views = (std::min)(projection.viewCount, kMaxShadowViewsPerProjection);
      for (int view = 0; view < views; ++view) {
        const ShadowViewRuntime& v = projection.views[view];
        putVal(static_cast<uint8_t>(v.kind)); putVal(v.subresource);
        putVal(v.viewport.x); putVal(v.viewport.y); putVal(v.viewport.width); putVal(v.viewport.height);
        putCamera(v.camera);
        putMatrix(v.viewProjection);
        putVal(v.atlasScaleBias.scaleX); putVal(v.atlasScaleBias.scaleY);
        putVal(v.atlasScaleBias.biasX); putVal(v.atlasScaleBias.biasY);
        for (int corner = 0; corner < 8; ++corner) putVec(v.frustumCorners[corner]);
      }
    }
  }

  bool anyEnabledShadowPass = false;
  for (const GraphNode& node : m_nodes) {
    const RenderPassDesc& pass = *node.desc;
    if (!IsShadowPass(pass)) continue;
    const bool disabled = m_disabledPasses.count(pass.name) != 0;
    if (!largePart) putVal(static_cast<uint8_t>(disabled ? 1u : 0u));
    if (disabled) continue;
    anyEnabledShadowPass = true;
    // Only simple graphics mesh shadow passes are cached; anything else (compute,
    // cube faces, texture inputs, callbacks, environment binding) redraws conservatively.
    if (pass.execution != "graphics" || pass.cube_faces != 0 || !pass.inputs.empty() ||
        pass.draws.empty() || pass.bind_environment_map) return false;
    if (node.rt_handle < 0 || node.rt_handle >= static_cast<int>(driver->RTs.size()) ||
        !driver->RTs[node.rt_handle]) return false;
    if (!largePart) {
      const BaseRT* rt = driver->RTs[node.rt_handle];
      putVal(node.rt_handle); putVal(rt->w); putVal(rt->h); putVal(rt->number_RT);
      putVal(rt->color_format); putVal(rt->depth_format); putVal(rt->GenMips);
      putVal(rt->AllowUnorderedAccess);
      putVal(rt->perColorFormats.size());
      for (int format : rt->perColorFormats) putVal(format);

      putString(pass.name); putString(pass.target); putString(pass.kind); putString(pass.camera);
      putString(pass.shadow_projection);
      putVal(pass.shadow_projection_index); putVal(pass.shadow_view_index);
      putVal(static_cast<uint8_t>(pass.shadow_view_kind)); putVal(pass.shadow_subresource);
      put(pass.viewport.data(), sizeof(pass.viewport));
      putVal(pass.push); putVal(pass.pop); putVal(pass.clear);
      put(pass.clear_color.data(), sizeof(pass.clear_color)); putVal(pass.clear_depth);
      putState(pass.state); putState(pass.post_state);
      putVal(pass.active_light_camera); putVal(pass.gauss_kernel);
      putVal(pass.cube_faces); putString(pass.per_face_camera);

      const ::Camera* selectedCamera = nullptr;
      if (pass.shadow_projection_index >= 0 && pass.shadow_view_index >= 0 &&
          pass.shadow_projection_index < static_cast<int>(props.Shadows.projections.size())) {
        const ShadowProjectionRuntime& projection = props.Shadows.projections[pass.shadow_projection_index];
        if (pass.shadow_view_index < projection.viewCount)
          selectedCamera = &projection.views[pass.shadow_view_index].camera;
      }
      if (!selectedCamera && pass.camera == "light" && lightCam) selectedCamera = lightCam;
      else if (!selectedCamera && pass.camera == "main" && mainCam) selectedCamera = mainCam;
      if (!selectedCamera) selectedCamera = props.GetPrimaryCamera();
      if (!selectedCamera) return false;
      putCamera(*selectedCamera);

      putVal(pass.draws.size());
    }
    for (const DrawCmd& draw : pass.draws) {
      if (!largePart) {
        putString(draw.type); putString(draw.signature); putString(draw.callback);
        putVal(draw.extra_signatures.size());
        for (const std::string& extra : draw.extra_signatures) putString(extra);
        putVal(draw.mesh_indices.size());
        for (int index : draw.mesh_indices) putVal(index);
      }
      if (draw.type != "mesh") return false;
      ShaderKey signature = ResolveSignature(draw.signature);
      for (const std::string& extra : draw.extra_signatures)
        signature.bits |= ResolveSignature(extra).bits;
      if (!largePart) putVal(signature.bits);

      const auto emitMesh = [&](int meshIndex) -> bool {
        if (!meshes || meshIndex < 0 || meshIndex >= meshCount) return true;
        const PrimitiveInst& inst = meshes[meshIndex];
        const bool hasBase = inst.pBase != nullptr;
        const uint8_t visibleByte = inst.Visible ? 1u : 0u;
        const bool drawable = visibleByte && hasBase &&
            inst.AllowsPass(signature.getPass()) &&
            inst.pBase->MayDrawInPass(signature.getPass());
        // Non-drawable/hidden casters contribute nothing to either part: any change
        // that makes them drawn (or hides a drawn caster) adds or removes their entry.
        if (!drawable) return true;

        if (!largePart) {
          putVal(meshIndex);
          putVal(inst.pBase);
          putVal(visibleByte);
          put(inst.Final.m, sizeof(inst.Final.m));
          putVal(inst.PersistentFeatureBits);
          putVal(inst.DrawPassMask);
          putVal(inst.InstanceMaterialMaps);

          const RenderSkinnedMesh* skinned = inst.GetSkinnedMesh();
          const uint8_t isSkinned = skinned ? 1u : 0u;
          putVal(isSkinned);
          if (skinned) recordSkinnedState(skinned);

          if (const HeightmapMesh* heightmap = dynamic_cast<const HeightmapMesh*>(inst.pBase)) {
            putVal(static_cast<uint8_t>(3));
            putVal(heightmap->GeometryRevision());
            putVal(heightmap->PlacementStateHash());
            const ::Camera* lodCamera = props.GetPrimaryCamera();
            if (!lodCamera) lodCamera = mainCam;
            XMATRIX44 world{};
            std::memcpy(world.m, inst.Final.m, sizeof(world.m));
            putVal(heightmap->ActiveLodFor(lodCamera, &world));
            putVal(static_cast<uint8_t>(heightmap->Editing() ? 1u : 0u));
            putVal(heightmap->LodCount());
            putVal(heightmap->LodDistance());
            for (std::size_t placement = 0; placement < heightmap->PlacementVisualCount(); ++placement) {
              const RenderSkinnedMesh* placementSkinned =
                  heightmap->PlacementSkinnedMeshAt(placement);
              putVal(static_cast<uint8_t>(placementSkinned ? 1u : 0u));
              if (placementSkinned) recordSkinnedState(placementSkinned);
            }
          } else if (const MutableMesh* mutableMesh = dynamic_cast<const MutableMesh*>(inst.pBase)) {
            putVal(static_cast<uint8_t>(2));
            putVal(mutableMesh->GeometryRevision());
          } else if (dynamic_cast<const RenderMesh*>(inst.pBase)) {
            putVal(static_cast<uint8_t>(1));
          } else {
            putVal(static_cast<uint8_t>(0));
          }
          return true;
        }

        putVal(meshIndex);
        putVal(inst.EntityId);
        putVal(inst.m_brightness);
        putVal(inst.m_fParallaxLowSamples); putVal(inst.m_fParallaxHighSamples);
        putVal(inst.m_fParallaxHeight);
        // Persistent material slots only: 7/9 are transient scene depth/color inputs and
        // 10..15 are environment slots, which the shadow shader does not read.
        for (int slot = 0; slot < MaxPrimitiveTextures; ++slot) {
          if (slot == 7 || slot == 9 || (slot >= 10 && slot <= 15)) continue;
          Texture* texture = inst.Textures[slot];
          putVal(texture);
        }

        if (const HeightmapMesh* heightmap = dynamic_cast<const HeightmapMesh*>(inst.pBase)) {
          putVal(static_cast<uint8_t>(3));
          putVal(heightmap->GeometryRevision());
          putVal(heightmap->PlacementStateHash());
          putVal(static_cast<uint8_t>(heightmap->Editing() ? 1u : 0u));
          putVal(heightmap->LodCount());
          putVal(heightmap->LodDistance());
        } else if (const MutableMesh* mutableMesh = dynamic_cast<const MutableMesh*>(inst.pBase)) {
          putVal(static_cast<uint8_t>(2));
          putVal(mutableMesh->Version());
          const uint8_t ready = mutableMesh->Ready() ? 1u : 0u;
          putVal(ready);
          putVal(mutableMesh->VertexCount()); putVal(mutableMesh->IndexCount());
          const MutableMeshSnapshot& snapshot = mutableMesh->Snapshot();
          putVal(snapshot.version);
          putVal(snapshot.vertices.size()); putVal(snapshot.indices.size());
          putVec(snapshot.localBounds.vMin); putVec(snapshot.localBounds.vMax);
          putVal(snapshot.sections.size());
          for (const MutableMeshSection& section : snapshot.sections) {
            putVal(section.firstIndex); putVal(section.indexCount); putVal(section.materialIndex);
          }
          putVal(snapshot.materials.size());
          for (const MutableMeshMaterial& material : snapshot.materials) {
            putVec(material.baseColor); putVec(material.emissiveColor);
            putVal(material.metallic); putVal(material.roughness); putVal(material.alphaCutoff);
            putVal(static_cast<uint8_t>(material.alphaMode));
            const uint8_t doubleSided = material.doubleSided ? 1u : 0u;
            const uint8_t usesTexture = material.usesBaseColorTexture ? 1u : 0u;
            putVal(doubleSided); putVal(usesTexture);
            putString(material.baseColorTexture);
          }
        } else if (const RenderMesh* mesh = dynamic_cast<const RenderMesh*>(inst.pBase)) {
          putVal(static_cast<uint8_t>(1));
          putVal(mesh->m_asset);
          putVal(mesh->Info.size());
          for (const RenderMesh::MeshInfo& info : mesh->Info) {
            const uint8_t visible = info.visible ? 1u : 0u;
            putVal(visible);
            putVal(info.VertexSize); putVal(info.NumVertex);
            putVal(info.IB); putVal(info.VB);
            putPoolAlloc(info.vbPoolAlloc);
            putVec(info.bounds.min); putVec(info.bounds.max);
            putVal(info.SubSets.size());
            for (const RenderMesh::SubSetInfo& subset : info.SubSets) {
              putVal(subset.key.bits);
              putVal(subset.IB);
              const uint8_t ib32 = subset.IB32Bit ? 1u : 0u;
              putVal(ib32);
              putVal(subset.VertexStart); putVal(subset.NumVertex);
              putVal(subset.TriStart); putVal(subset.NumTris);
              putVal(subset.VertexSize);
              const uint8_t aligned = subset.bAlignedVertex ? 1u : 0u;
              const uint8_t fresnel = subset.bUseFresnel ? 1u : 0u;
              putVal(aligned); putVal(fresnel);
              putPoolAlloc(subset.ibPoolAlloc);
              putVal(subset.meshAssetSubmeshIndex);
              putVec(subset.bounds.min); putVec(subset.bounds.max);
              const MaterialAsset* mat = subset.matAsset;
              putVal(mat);
              if (mat) {
                putVal(mat->contentHash); putVal(mat->featureKey.bits);
                put(&mat->params, sizeof(mat->params));
                for (int slot = 0; slot < static_cast<int>(MatTexSlot::Count); ++slot)
                  putVal(mat->textures[slot]);
              }
              // Legacy material fields (the fallback draw path reads these when matAsset
              // is null; hashing them also keeps the key tied to actual subset state).
              putVal(subset.DiffuseTex); putVal(subset.SpecularTex); putVal(subset.GlossfTex);
              putVal(subset.NormalTex); putVal(subset.ReflectTex); putVal(subset.ParalaxTex);
              putVal(subset.MetallicTex); putVal(subset.EmissiveTex); putVal(subset.SheenColorTex);
              putVal(subset.SheenRoughnessTex); putVal(subset.ClearcoatTex);
              putVal(subset.ClearcoatRoughnessTex); putVal(subset.OcclusionTex);
              putVal(subset.SpecularFactorTex); putVal(subset.SpecularColorTex);
              putVal(subset.TransmissionTex); putVal(subset.LightmapTex);
              putVec(subset.AmbientColor); putVec(subset.DiffuseColor); putVec(subset.SpecularColor);
              putVec(subset.PBRParams); putVec(subset.Intensities); putVec(subset.EmissiveColor);
              putVal(subset.MatID); putVal(subset.AlphaMode); putVal(subset.AlphaCutoff);
              const uint8_t doubleSided = subset.DoubleSided ? 1u : 0u;
              const uint8_t unlit = subset.Unlit ? 1u : 0u;
              putVal(doubleSided); putVal(subset.TransmissionFactor); putVal(subset.IOR);
              putVal(subset.ClearcoatFactor); putVal(subset.ClearcoatRoughness);
              putVal(subset.OcclusionStrength); putVec(subset.SheenColor);
              putVal(subset.SheenRoughness); putVal(unlit);
              putVal(subset.DiffuseTexCoord); putVal(subset.NormalTexCoord);
              putVal(subset.MetallicTexCoord); putVal(subset.EmissiveTexCoord);
              putVal(subset.SheenColorTexCoord); putVal(subset.SheenRoughnessTexCoord);
              putVal(subset.ClearcoatTexCoord); putVal(subset.ClearcoatRoughnessTexCoord);
              putVal(subset.OcclusionTexCoord); putVal(subset.SpecularFactorTexCoord);
              putVal(subset.SpecularColorTexCoord); putVal(subset.TransmissionTexCoord);
              putVal(subset.NormalScale); putVal(subset.LightmapTexCoord);
              putVal(subset.LightmapIntensity);
              putVec(subset.BaseColorUVTransform0); putVec(subset.BaseColorUVTransform1);
            }
          }
        } else {
          return false;  // unknown primitive: conservative redraw
        }
        return true;
      };

      if (draw.mesh_indices.empty()) {
        for (int meshIndex = 0; meshIndex < meshCount; ++meshIndex)
          if (!emitMesh(meshIndex)) return false;
      } else {
        for (int meshIndex : draw.mesh_indices)
          if (!emitMesh(meshIndex)) return false;
      }
    }
  }
  if (!largePart) {
    if (boneOccurrence != m_shadowBonePoses.size()) {
      boneChangedLocal = true;
      if (boneOccurrence < m_shadowBonePoses.size())
        m_shadowBonePoses.resize(boneOccurrence);
    }
    boneChanged = boneChangedLocal;
  }
  return anyEnabledShadowPass;
}

// ---- Parse "RTName:ATTACHMENT" ----

RenderGraph::ResolvedTexture RenderGraph::ResolveTextureInput(const std::string& source) const {
  ResolvedTexture result{};
  result.rt_handle = -1;
  result.attachment = BaseDriver::COLOR0_ATTACHMENT;
  result.is_builtin = false;

  if (source.empty()) return result;

  // Built-in textures: @ssao_noise, @environment_map
  if (source[0] == '@') {
    result.is_builtin = true;
    result.builtin = source;
    return result;
  }

  // Parse "RTName:ATTACHMENT"
  auto colon = source.find(':');
  if (colon == std::string::npos) {
    // Just an RT name, default to COLOR0
    auto it = m_rtHandles.find(source);
    if (it != m_rtHandles.end()) result.rt_handle = it->second;
    else T8_LOG_ERROR("[RenderGraph] Unknown RT '%s'", source.c_str());
    return result;
  }

  std::string rtName = source.substr(0, colon);
  std::string attName = source.substr(colon + 1);

  auto it = m_rtHandles.find(rtName);
  if (it != m_rtHandles.end()) result.rt_handle = it->second;
  else T8_LOG_ERROR("[RenderGraph] Unknown RT '%s' in '%s'", rtName.c_str(), source.c_str());

  result.attachment = ResolveAttachment(attName);
  return result;
}

// ---- Load & Build ----

namespace {

// Copies `source` into `resolved` and expands every RT that names a target-owned colour
// layout into concrete color_count/color_formats. The source descriptor keeps the layout
// name only, so GetSourceDescriptor() exposes the parsed JSON and GetEffectiveDescriptor()
// exposes the resolved attachment list.
bool ResolveLayouts(const RenderGraphDesc& source, RenderGraphDesc& resolved,
                    const std::vector<uint8_t>* colorCountAuthored,
                    std::string* diagnostic) {
  resolved = source;
  for (size_t rtIndex = 0; rtIndex < resolved.render_targets.size(); ++rtIndex) {
    RTDesc& rt = resolved.render_targets[rtIndex];
    if (rt.layout.empty()) continue;
    ProfileRenderTargetLayoutDesc resolvedLayout;
    std::string layoutDiag;
    if (!ResolveProfileRenderTargetLayout(GetActiveProfileTarget(), rt.layout, resolvedLayout, &layoutDiag)) {
      T8_LOG_ERROR("[RenderGraph][InvalidRenderTarget] target='%s' feature='layout=%s'",
                   rt.name.c_str(), rt.layout.c_str());
      if (!layoutDiag.empty()) {
        T8_LOG_ERROR("[RenderGraph] Target '%s' layout '%s': %s",
                     rt.name.c_str(), rt.layout.c_str(), layoutDiag.c_str());
      }
      if (diagnostic)
        *diagnostic = layoutDiag.empty()
          ? ("unknown render target layout '" + rt.layout + "'")
          : layoutDiag;
      return false;
    }
    const size_t resolvedCount = resolvedLayout.colorFormats.size();
    if (!rt.color_formats.empty() && rt.color_formats != resolvedLayout.colorFormats) {
      T8_LOG_ERROR("[RenderGraph][InvalidRenderTarget] target='%s' feature='layout=%s' layout mismatch: authored color_formats differ from resolved layout",
                   rt.name.c_str(), rt.layout.c_str());
      if (diagnostic)
        *diagnostic = "render target '" + rt.name + "' authored color_formats differ from layout '" + rt.layout + "'";
      return false;
    }
    const bool colorCountWasAuthored =
      colorCountAuthored && rtIndex < colorCountAuthored->size() && (*colorCountAuthored)[rtIndex] != 0;
    if ((colorCountWasAuthored || rt.color_count != 1) &&
        static_cast<size_t>(rt.color_count) != resolvedCount) {
      T8_LOG_ERROR("[RenderGraph][InvalidRenderTarget] target='%s' feature='layout=%s' layout mismatch: authored color_count=%d differs from resolved %zu",
                   rt.name.c_str(), rt.layout.c_str(), rt.color_count, resolvedCount);
      if (diagnostic)
        *diagnostic = "render target '" + rt.name + "' authored color_count differs from layout '" + rt.layout + "'";
      return false;
    }
    rt.color_count = static_cast<int>(resolvedCount);
    rt.color_formats = resolvedLayout.colorFormats;
  }
  return true;
}

} // namespace

bool RenderGraph::Load(const std::string& path) {
  InvalidateShadowCache();
  m_disabledPasses.clear();
  m_sourceDesc = RenderGraphDesc{};
  m_effectiveDesc = RenderGraphDesc{};
  m_nodes.clear();
  m_edges.clear();
  m_rtHandles.clear();
  m_initializedTargetsPending = true;
  m_rtColorCountAuthored.clear();

  if (!LoadRenderGraphDescriptor(path, m_sourceDesc, &m_rtColorCountAuthored))
    return false;

  // Expand "particles" passes: a pass that names a ParticleSystem gets the splat kernel and
  // its bindings filled in from the system descriptor, so authors never hand-write the
  // splat ABI. Everything downstream then sees an ordinary compute pass.
  std::vector<ComputeBufferDescJson> particleBuffers;
  std::vector<RenderPassDesc> expandedPasses;
  expandedPasses.reserve(m_sourceDesc.passes.size() * 2);
  for (RenderPassDesc& pass : m_sourceDesc.passes) {
    if (pass.particle_system.empty()) {
      expandedPasses.push_back(pass);
      continue;
    }
    if (pass.execution == "graphics")
      pass.execution = "compute_if_supported";
    const ParticleSystemDesc* system = ParticleSystemRegistry::Instance().Find(pass.particle_system);
    if (!system) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' references unknown particle system '%s'",
                   pass.name.c_str(), pass.particle_system.c_str());
      return false;
    }
    pass.compute_shader = "Shaders/CS_ParticleSplat.hlsl";
    pass.compute_entry = "CS";
    pass.compute_permutation = "base";
    pass.compute_extent_from = pass.target;
    if (!system->enabled || (system->source == ParticleSourceKind::Procedural && system->count <= 0)) {
      pass.execution = "graphics";   // disabled system: nothing to dispatch
      continue;
    }
    if (pass.compute_resources.empty()) {
      // Buffers the splat kernel needs. A buffer-source system supplies its own positions;
      // the graph always creates the projected/tile scratch and the camera matrix, sized
      // from the dispatch extent.
      const std::string positions = system->source == ParticleSourceKind::Buffer
        ? system->buffer : ("__particle_positions_" + system->name);
      const std::string velocities = system->source == ParticleSourceKind::Buffer
        ? (system->velocity_buffer.empty() ? positions : system->velocity_buffer)
        : ("__particle_positions_" + system->name);
      const std::string projected = "__particle_projected_" + system->name;
      const std::string tiles = "__particle_tiles_" + system->name;

      auto addBuffer = [&](const std::string& name, int stride, int count, const char* accessVal) {
        for (const ComputeBufferDescJson& existing : m_sourceDesc.compute_buffers)
          if (existing.name == name) return;
        for (const ComputeBufferDescJson& existing : particleBuffers)
          if (existing.name == name) return;
        ComputeBufferDescJson b;
        b.name = name;
        b.structure_stride = stride;
        b.element_count = count;
        b.access = accessVal;
        b.clear = true;
        particleBuffers.push_back(b);
      };
      const int count = (std::max)(system->buffer_capacity,
                                   system->buffer_count > 0 ? system->buffer_count
                                   : (system->count > 0 ? system->count : 4096));
      if (system->source == ParticleSourceKind::Buffer && positions.rfind("__", 0) == 0)
        addBuffer(positions, 16, count, "read_only");
      if (velocities.rfind("__", 0) == 0) addBuffer(velocities, 16, count, "read_only");
      addBuffer(projected, 16, count, "read_write");
      // The tile buffer is indexed by TileCountX * TileCountY, which comes from the render
      // target, NOT from the particle count. Sizing it from `count` under-allocated at
      // 1080p (32,400 tiles needed vs 30,464) and would write out of bounds. "$window"
      // sizes it from the viewport at creation; the per-tile word count is 1.
      addBuffer(tiles, 4, 0, "read_write");
      for (ComputeBufferDescJson& b : particleBuffers)
        if (b.name == tiles) { b.size_ref = "$window_tiles"; b.element_count = 0; }

      pass.compute_resources = {
        {std::string("@kernel_constants"), "constants", 0},
        {positions, "buffer_read", 0},
        {projected, "buffer_write", 0},
        {tiles, "buffer_write", 1},
        // Soft-particle occlusion. The splat samples the opaque scene depth and fades
        // splats behind it; without this binding the water draws over the pool coping,
        // the deck and the house. `sampled` also records a graph edge from the GBuffer,
        // so the pass cannot run before the depth it reads is written.
        {"GBuffer:DEPTH", "sampled", 2},
        {pass.target + ":COLOR0", "storage_write", 3},
      };
    }

    // Two dispatches: stamp then resolve. A single compute dispatch has no grid-wide
    // barrier, so the resolve pass could read tile bits that the stamp has not written yet,
    // and with Iteration fixed at 0 the resolve never ran at all -- the target stayed empty.
    RenderPassDesc stamp = pass;
    stamp.name = pass.name + " (stamp)";
    stamp.compute_permutation = "stamp";
    expandedPasses.push_back(stamp);

    RenderPassDesc resolve = pass;
    resolve.name = pass.name + " (resolve)";
    resolve.compute_permutation = "resolve";
    expandedPasses.push_back(resolve);
    continue;
  }
  // Any particle pass that was disabled above kept execution == graphics; keep it as-is.
  if (!expandedPasses.empty()) {
    size_t written = 0;
    for (const RenderPassDesc& original : m_sourceDesc.passes) {
      if (!original.particle_system.empty() && original.execution == "graphics") {
        RenderPassDesc disabled = original;
        expandedPasses.insert(expandedPasses.begin() + (std::min)(written, expandedPasses.size()), disabled);
      }
      ++written;
    }
  }
  m_sourceDesc.passes = std::move(expandedPasses);
  for (const ComputeBufferDescJson& b : particleBuffers)
    m_sourceDesc.compute_buffers.push_back(b);

  // Expand named RT colour layouts into a resolved copy. Everything validated and created
  // downstream uses this copy; m_sourceDesc keeps the parsed layout name only.
  RenderGraphDesc resolvedDesc;
  std::string layoutDiagnostic;
  if (!ResolveLayouts(m_sourceDesc, resolvedDesc, &m_rtColorCountAuthored, &layoutDiagnostic))
    return false;

  // Named compute buffers: names must be unique and non-empty, and every buffer needs a
  // positive element count and a 4-byte-multiple stride (the driver rejects anything else).
  std::unordered_set<std::string> computeBufferNames;
  for (const ComputeBufferDescJson& buffer : resolvedDesc.compute_buffers) {
    if (buffer.name.empty() || !computeBufferNames.insert(buffer.name).second) {
      T8_LOG_ERROR("[RenderGraph] Compute buffer names must be nonempty and unique: '%s'",
                   buffer.name.c_str());
      return false;
    }
    if (buffer.structure_stride <= 0 || buffer.structure_stride % 4 != 0) {
      T8_LOG_ERROR("[RenderGraph] Compute buffer '%s' has invalid structure_stride %d (must be a positive multiple of 4)",
                   buffer.name.c_str(), buffer.structure_stride);
      return false;
    }
    // A size_ref'd buffer is sized at creation; otherwise element_count must be positive.
    if (buffer.size_ref.empty() && buffer.element_count <= 0) {
      T8_LOG_ERROR("[RenderGraph] Compute buffer '%s' needs element_count > 0 or a size_ref",
                   buffer.name.c_str());
      return false;
    }
    if (buffer.access != "read_only" && buffer.access != "read_write") {
      T8_LOG_ERROR("[RenderGraph] Compute buffer '%s' has invalid access '%s' (read_only|read_write)",
                   buffer.name.c_str(), buffer.access.c_str());
      return false;
    }
  }

  std::unordered_map<std::string, const RTDesc*> renderTargets;
  for (const RTDesc& renderTarget : resolvedDesc.render_targets) {
    if (renderTarget.name.empty() ||
        !renderTargets.emplace(renderTarget.name, &renderTarget).second) {
      T8_LOG_ERROR("[RenderGraph] Render target names must be nonempty and unique: '%s'",
                   renderTarget.name.c_str());
      return false;
    }
    const auto invalid = [&](const std::string& feature) {
      T8_LOG_ERROR("[RenderGraph][InvalidRenderTarget] target='%s' feature='%s'",
                   renderTarget.name.c_str(), feature.c_str());
      return false;
    };
    if (ResolveColorFormat(renderTarget.color_format) < 0)
      return invalid("color_format=" + renderTarget.color_format);
    if (ResolveDepthFormat(renderTarget.depth_format) < 0)
      return invalid("depth_format=" + renderTarget.depth_format);
    if (renderTarget.color_count < 0 || renderTarget.color_count > 8)
      return invalid("color_count=" + std::to_string(renderTarget.color_count));
    if (!renderTarget.color_formats.empty() &&
        renderTarget.color_formats.size() != static_cast<size_t>(renderTarget.color_count))
      return invalid("color_formats count does not match color_count");
    for (const auto& format : renderTarget.color_formats) {
      if (ResolveColorFormat(format) < 0 || format == "NONE")
        return invalid("color_formats=" + format);
    }
    if (renderTarget.color_count > 0 && renderTarget.color_formats.empty() &&
        renderTarget.color_format == "NONE")
      return invalid("color attachments require a color format");
    if (renderTarget.color_count == 0 && renderTarget.depth_format == "NONE")
      return invalid("no color or depth attachments");
    if (renderTarget.size[0] < 0 || renderTarget.size[1] < 0)
      return invalid("negative extent");
  }

  for (const auto& pass : resolvedDesc.passes) {
    if (pass.cube_faces != 0 && (pass.cube_faces != 6 || !renderTargets.contains(pass.target) ||
        renderTargets.at(pass.target)->depth_format != "CUBE_F32")) {
      T8_LOG_ERROR("[RenderGraph][InvalidRenderTarget] pass='%s' target='%s' feature=cube_faces requires six faces and CUBE_F32",
                   pass.name.c_str(), pass.target.c_str());
      return false;
    }
    if (pass.execution != "graphics" && pass.execution != "compute_if_supported") {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' has unknown execution mode '%s'",
                   pass.name.c_str(), pass.execution.c_str());
      return false;
    }
    if (pass.execution == "graphics" &&
        (!pass.compute_shader.empty() || !pass.compute_extent_from.empty() ||
         !pass.compute_resources.empty())) {
      T8_LOG_ERROR("[RenderGraph] Graphics pass '%s' contains compute-only fields",
                   pass.name.c_str());
      return false;
    }
    if (pass.execution == "compute_if_supported") {
      if (pass.compute_shader.empty() || pass.compute_entry.empty() ||
          pass.compute_extent_from.empty() || pass.compute_resources.empty()) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' has an incomplete compute declaration",
                     pass.name.c_str());
        return false;
      }
      if (pass.compute_depth <= 0) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' has invalid compute depth %d",
                     pass.name.c_str(), pass.compute_depth);
        return false;
      }
      const ComputeKernelDefinition* kernel = FindComputeKernel(pass.compute_shader);
      if (!kernel || pass.compute_entry != kernel->entryPoint) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' has unknown compute kernel '%s:%s'",
                     pass.name.c_str(), pass.compute_shader.c_str(),
                     pass.compute_entry.c_str());
        return false;
      }
      if (!SupportsComputePermutation(*kernel, pass.compute_permutation)) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' has unsupported permutation '%s'",
                     pass.name.c_str(), pass.compute_permutation.c_str());
        return false;
      }

      std::set<std::pair<ComputeBindingType, uint32_t>> expectedBindings;
      for (size_t index = 0; index < kernel->bindings.size(); ++index) {
        expectedBindings.emplace(kernel->bindings[index].type,
                                 kernel->bindings[index].shaderRegister);
      }
      std::set<std::pair<ComputeBindingType, uint32_t>> declaredBindings;
      std::unordered_set<std::string> sampledResources;
      std::unordered_set<std::string> writtenResources;
        std::unordered_map<int, std::string> sampledRegisters, samplerRegisters;
        std::string extentName;
        int extentIndex = 0;
        // The dispatch extent may come from a render target OR from a named compute buffer.
        // A buffer gives a 1D dispatch of element_count threads along X, which is what every
        // particle kernel in this engine wants.
        bool extentIsBuffer = false;
        const ComputeBufferDescJson* extentBuffer = nullptr;
        for (const ComputeBufferDescJson& candidate : resolvedDesc.compute_buffers)
          if (candidate.name == pass.compute_extent_from) extentBuffer = &candidate;
        bool extentIsExternal = false;
        for (const ParticleSystemDesc& sys : ParticleSystemRegistry::Instance().Systems())
          if (std::find(sys.extra_buffers.begin(), sys.extra_buffers.end(), pass.compute_extent_from) !=
              sys.extra_buffers.end()) extentIsExternal = true;
        if (ParticleBufferRegistry::Instance().Find(pass.compute_extent_from) != nullptr)
          extentIsExternal = true;
        if (extentBuffer || extentIsExternal) {
          // An externally owned buffer (a solver's particle pool) gives a 1D extent of its
          // published element count at dispatch time.
          extentIsBuffer = true;
        } else if (!ParseRenderTargetReference(pass.compute_extent_from, extentName, extentIndex) ||
                   !renderTargets.count(extentName)) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' compute_extent_from '%s' is neither a render target nor a compute buffer",
                       pass.name.c_str(), pass.compute_extent_from.c_str());
          return false;
        }
        const RTDesc* extentPtr = extentIsBuffer ? nullptr : renderTargets.at(extentName);
        const RTDesc& extent = extentIsBuffer ? RTDesc{} : *extentPtr;
      for (const ComputeResourceDesc& resource : pass.compute_resources) {
        const std::optional<ComputeBindingType> type = ResolveComputeAccess(resource.access);
        if (!type || resource.shader_register < 0) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' has invalid compute access '%s' or register %d",
                       pass.name.c_str(), resource.access.c_str(), resource.shader_register);
          return false;
        }
        const auto bindingKey = std::make_pair(
          *type, static_cast<uint32_t>(resource.shader_register));
        if (!expectedBindings.count(bindingKey) ||
            !declaredBindings.insert(bindingKey).second) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' has unexpected or duplicate compute binding '%s' register %d",
                       pass.name.c_str(), resource.access.c_str(), resource.shader_register);
          return false;
        }
        if (*type == ComputeBindingType::Constants32) {
          if (resource.resource != "@kernel_constants") {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' constants must use @kernel_constants",
                         pass.name.c_str());
            return false;
          }
          continue;
        }

        // A StructuredBuffer resource references compute_buffers[] by name. Names are
        // distinguished from RT references by prefix-free lookup: if the string names a
        // declared buffer, it is a buffer, otherwise it must parse as RT:ATTACHMENT.
        if (*type == ComputeBindingType::ReadOnlyBuffer || *type == ComputeBindingType::ReadWriteBuffer) {
          const auto bufferIt = resolvedDesc.compute_buffers.end();
          const ComputeBufferDescJson* declared = nullptr;
          for (const ComputeBufferDescJson& candidate : resolvedDesc.compute_buffers)
            if (candidate.name == resource.resource) declared = &candidate;
          (void)bufferIt;
          // A buffer published by a subsystem (ParticleBufferRegistry) is valid even though
          // the graph does not create it: the owner manages its lifetime.
          // A buffer a ParticleSystem declares is owned by that system's subsystem and may
          // be published after the graph loads (e.g. once a solver has seeded). Accept it by
          // declaration; the dispatch path resolves the live pointer and fails loudly there
          // if it is still missing.
          bool declaredBySystem = false;
          for (const ParticleSystemDesc& sys : ParticleSystemRegistry::Instance().Systems()) {
            if (sys.buffer == resource.resource || sys.velocity_buffer == resource.resource ||
                (!sys.anisotropy_buffer.empty() && sys.anisotropy_buffer == resource.resource) ||
                std::find(sys.extra_buffers.begin(), sys.extra_buffers.end(), resource.resource) !=
                    sys.extra_buffers.end()) {
              declaredBySystem = true;
              break;
            }
          }
          const bool externalBuffer = declaredBySystem ||
            ParticleBufferRegistry::Instance().Find(resource.resource) != nullptr;
          if (!declared && externalBuffer) {
            // Owned by a subsystem: record the binding (an external pool may be the pass's
            // dispatch extent) but there is no graph-side declaration to check.
            (*type == ComputeBindingType::ReadOnlyBuffer ? sampledResources : writtenResources)
                .insert("buffer:" + resource.resource);
            continue;
          }
          if (!declared) {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' references unknown compute buffer '%s' (declare it in compute_buffers[])",
                         pass.name.c_str(), resource.resource.c_str());
            return false;
          }
          // A read_write-created buffer may be bound read-only, but a read_only buffer may
          // never be bound for writing: the driver validates the descriptor access too.
          if (*type == ComputeBindingType::ReadWriteBuffer && declared->access != "read_write") {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' writes compute buffer '%s' declared read_only",
                         pass.name.c_str(), resource.resource.c_str());
            return false;
          }
          const std::string identity = "buffer:" + resource.resource;
          if (*type == ComputeBindingType::ReadOnlyBuffer) {
            sampledResources.insert(identity);
          } else {
            // A kernel may bind the SAME buffer twice for writing through different
            // registers (e.g. ping-pong partners aliasing one allocation). Multiple writes
            // to one buffer are legal for StructuredBuffers: each thread addresses its own
            // element, unlike a storage texture which has a single dispatch-sized extent.
            writtenResources.insert(identity);
          }
          continue;
        }

        // Built-in environment cube (the scene's sky map), resolved at dispatch time. Only a
        // sampled texture may name it; the kernel must declare the binding with dimension cube.
        if (resource.resource == "@environment_map") {
          if (*type != ComputeBindingType::ReadOnlyTexture) {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' binds @environment_map with access '%s'; only sampled is valid",
                         pass.name.c_str(), resource.access.c_str());
            return false;
          }
          continue;
        }

        std::string renderTargetName;
        int attachment = BaseDriver::COLOR0_ATTACHMENT;
        if (!ParseRenderTargetReference(resource.resource, renderTargetName, attachment)) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' has invalid compute resource '%s'",
                       pass.name.c_str(), resource.resource.c_str());
          return false;
        }
        const auto renderTargetIt = renderTargets.find(renderTargetName);
        if (renderTargetIt == renderTargets.end()) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' references unknown compute target '%s'",
                       pass.name.c_str(), renderTargetName.c_str());
          return false;
        }
        const RTDesc& renderTarget = *renderTargetIt->second;
        if ((attachment == BaseDriver::DEPTH_ATTACHMENT && renderTarget.depth_format == "NONE") ||
            (attachment != BaseDriver::DEPTH_ATTACHMENT &&
             (attachment < 0 || attachment >= renderTarget.color_count))) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' references unavailable attachment '%s'",
                       pass.name.c_str(), resource.resource.c_str());
          return false;
        }
        const std::string identity = ResourceIdentity(renderTargetName, attachment);
        const ComputeBindingLayoutDesc* layout = nullptr;
        for (size_t index = 0; index < kernel->bindings.size(); ++index)
          if (kernel->bindings[index].type == *type && kernel->bindings[index].shaderRegister == resource.shader_register)
            layout = &kernel->bindings[index];
        if (!layout) return false;
        if (attachment == BaseDriver::DEPTH_ATTACHMENT && renderTarget.depth_format == "CUBE_F32") return false;
        if (!extentIsBuffer &&
            (layout->matchOutputExtent || *type == ComputeBindingType::ReadWriteTexture) &&
            (renderTarget.size != extent.size || renderTarget.size_ref != extent.size_ref)) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' resource '%s' must match its dispatch extent", pass.name.c_str(), resource.resource.c_str());
          return false;
        }
        if (*type == ComputeBindingType::ReadOnlyTexture) {
          sampledResources.insert(identity);
          sampledRegisters.emplace(resource.shader_register, identity);
        } else if (*type == ComputeBindingType::Sampler) {
          samplerRegisters.emplace(resource.shader_register, identity);
        } else if (*type == ComputeBindingType::ReadWriteTexture) {
          if (attachment == BaseDriver::DEPTH_ATTACHMENT || !renderTarget.storage) {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' storage output '%s' is not a storage-enabled color target",
                         pass.name.c_str(), resource.resource.c_str());
            return false;
          }
          if (!renderTarget.color_formats.empty() && attachment >= static_cast<int>(renderTarget.color_formats.size())) return false;
          const std::string& format = renderTarget.color_formats.empty()
            ? renderTarget.color_format : renderTarget.color_formats[attachment];
          // F32 is the engine's single-channel 32-bit float colour format; every backend
          // maps it to the R32Float storage format. There is no separate "R32F" name.
          const char* required = layout->storageFormat == ComputeStorageFormat::Rgba16Float ? "RGBA16F"
            : layout->storageFormat == ComputeStorageFormat::R32Float ? "F32" : "RGBA8";
          if (layout->storageFormat == ComputeStorageFormat::Unspecified || format != required) {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' storage format '%s' does not match kernel '%s'",
              pass.name.c_str(), format.c_str(), required);
            return false;
          }
          if (!writtenResources.insert(identity).second) {
            T8_LOG_ERROR("[RenderGraph] Pass '%s' writes '%s' more than once",
                         pass.name.c_str(), resource.resource.c_str());
            return false;
          }
        }
      }
      if (declaredBindings != expectedBindings) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' does not declare the kernel's complete binding layout",
                     pass.name.c_str());
        return false;
      }
      for (const auto& [shaderRegister, sampler] : samplerRegisters) {
        if (!sampledRegisters.count(shaderRegister) || sampledRegisters.at(shaderRegister) != sampler) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' sampler '%s' has no matching sampled resource",
                       pass.name.c_str(), sampler.c_str());
          return false;
        }
      }
      for (const std::string& written : writtenResources) {
        if (sampledResources.count(written)) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' reads and writes '%s' in one dispatch",
                       pass.name.c_str(), written.c_str());
          return false;
        }
      }
      std::string extentTarget;
      int extentAttachment = BaseDriver::COLOR0_ATTACHMENT;
      if (extentIsBuffer) {
        // A buffer extent defines a 1D dispatch size; it may be read (a scatter over the
        // projected particle table) as well as written, so accept either binding.
        const std::string extentIdentity = "buffer:" + pass.compute_extent_from;
        if (!writtenResources.count(extentIdentity) && !sampledResources.count(extentIdentity)) {
          T8_LOG_ERROR("[RenderGraph] Pass '%s' compute_extent_from buffer '%s' is not bound by this pass",
                       pass.name.c_str(), pass.compute_extent_from.c_str());
          return false;
        }
      } else if (!ParseRenderTargetReference(pass.compute_extent_from,
                                             extentTarget, extentAttachment) ||
                 !writtenResources.count(ResourceIdentity(extentTarget, extentAttachment))) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' compute_extent_from must name a storage output",
                     pass.name.c_str());
        return false;
      }
    }

    for (const auto& draw : pass.draws) {
      if (draw.signature != "LIGHT_ADD") continue;
      bool hasSlot0 = false;
      bool hasSlot1 = false;
      for (const auto& input : pass.inputs) {
        hasSlot0 = hasSlot0 || input.slot == 0;
        hasSlot1 = hasSlot1 || input.slot == 1;
      }
      if (!hasSlot0 || !hasSlot1) {
        T8_LOG_ERROR(
          "[RenderGraph] Pass '%s' uses LIGHT_ADD without texture slots 0 and 1; use FSQUAD_1_TEX for a copy",
          pass.name.c_str());
        return false;
      }
    }
  }
  if (!ValidateResourceLifetimes(resolvedDesc))
    return false;
  m_effectiveDesc = std::move(resolvedDesc);

  // Graph is built after CreateRenderTargets (needs RT handle map)
  return true;
}

// ---- Shadow configuration & pass expansion ----

void RenderGraph::MergeShadowOverrides(
  const std::vector<ShadowProjectionOverrideDesc>& baseOverrides,
  const std::vector<ShadowProjectionOverrideDesc>& runtimeOverrides) {
  // Apply base overrides first, then runtime overrides (runtime wins).
  auto apply = [&](const std::vector<ShadowProjectionOverrideDesc>& overrides) {
    for (const auto& ov : overrides) {
      for (auto& proj : m_effectiveDesc.shadow_projections) {
        if (proj.id != ov.projection_id)
          continue;
        if (ov.enabled.has_value()) proj.enabled = *ov.enabled;
        if (ov.resolution.has_value()) proj.resolution = *ov.resolution;
        if (ov.cascade_count.has_value()) proj.cascade_count = *ov.cascade_count;
        if (ov.split_lambda.has_value()) proj.split_lambda = *ov.split_lambda;
        if (ov.near_distance.has_value()) proj.near_distance = *ov.near_distance;
        if (ov.far_distance.has_value()) proj.far_distance = *ov.far_distance;
        if (ov.caster_depth_padding.has_value()) proj.caster_depth_padding = *ov.caster_depth_padding;
        if (ov.blend_fraction.has_value()) proj.blend_fraction = *ov.blend_fraction;
      }
    }
  };
  apply(baseOverrides);
  apply(runtimeOverrides);
}

void RenderGraph::SizeShadowTarget(RTDesc& rt, const SceneProps& props) {
  // Find the effective projection by ID.
  for (const auto& proj : m_effectiveDesc.shadow_projections) {
    if (proj.id != rt.shadow_projection)
      continue;
    int tileRes = proj.resolution > 0 ? proj.resolution : static_cast<int>(props.ShadowMapResolution);
    int viewCount = 1;
    ShadowTechnique technique = ShadowSystem::ResolveTechnique(proj.technique);
    switch (technique) {
      case ShadowTechnique::DirectionalSingle: viewCount = 1; break;
      case ShadowTechnique::DirectionalCascaded: viewCount = proj.cascade_count; break;
      case ShadowTechnique::PointCube: viewCount = 6; break;
      case ShadowTechnique::PointDualParaboloid: viewCount = 2; break;
    }
    int columns = 1, rows = 1;
    ShadowSystem::ComputeAtlasLayout(viewCount, columns, rows);
    if (technique == ShadowTechnique::PointCube) {
      rt.size = { tileRes, tileRes };
    } else if (technique == ShadowTechnique::PointDualParaboloid) {
      rt.size = { 2 * tileRes, tileRes };
    } else {
      rt.size = { columns * tileRes, rows * tileRes };
    }
    return;
  }
}

bool RenderGraph::ExpandDirectionalProjection(
  SceneProps& props,
  const ShadowProjectionDesc& projection,
  int projectionIndex,
  std::string* error) {
  if (!projection.enabled)
    return true;

  ShadowTechnique technique = ShadowSystem::ResolveTechnique(projection.technique);
  const int N = (technique == ShadowTechnique::DirectionalCascaded)
    ? projection.cascade_count : 1;
  if (N < 1 || N > 6) {
    if (error) *error = "Shadow projection '" + projection.id + "' cascade_count out of range 1..6";
    return false;
  }

  // Find the authored shadow-depth template pass for this projection, or the
  // first legacy "Shadow Depth" pass for compatibility.
  int templateIndex = -1;
  for (int i = 0; i < static_cast<int>(m_effectiveDesc.passes.size()); ++i) {
    const auto& p = m_effectiveDesc.passes[i];
    if (ResolvePassKind(p.kind) == RenderPassKind::ShadowDepth && p.shadow_projection == projection.id) {
      templateIndex = i;
      break;
    }
  }
  if (templateIndex < 0) {
    for (int i = 0; i < static_cast<int>(m_effectiveDesc.passes.size()); ++i) {
      if (m_effectiveDesc.passes[i].name == "Shadow Depth") {
        templateIndex = i;
        break;
      }
    }
  }
  if (templateIndex < 0) {
    if (error) *error = "Shadow projection '" + projection.id + "' has no shadow-depth template pass";
    return false;
  }

  const RenderPassDesc templatePass = m_effectiveDesc.passes[templateIndex];

  // Compute atlas layout for viewports.
  int columns = 1, rows = 1;
  ShadowSystem::ComputeAtlasLayout(N, columns, rows);
  int tileRes = projection.resolution > 0 ? projection.resolution : static_cast<int>(props.ShadowMapResolution);

  // Build N generated passes.
  std::vector<RenderPassDesc> generated;
  generated.reserve(N);
  for (int v = 0; v < N; ++v) {
    RenderPassDesc p = templatePass;
    p.name = "Shadow Depth " + std::to_string(v);
    p.kind = "shadow_depth";
    p.shadow_projection = projection.id;
    p.shadow_projection_index = projectionIndex;
    p.shadow_view_index = v;
    p.shadow_view_kind = (N > 1) ? ShadowViewKind::AtlasTile : ShadowViewKind::WholeTexture2D;
    p.shadow_subresource = -1;

    int tileX = v % columns;
    int tileY = v / columns;
    p.viewport = { tileX * tileRes, tileY * tileRes, tileRes, tileRes };

    // Grouped push/pop/clear policy:
    //   pass 0: push true, pop false (clears)
    //   middle: push false, pop false
    //   last:   push false, pop true
    p.push = (v == 0);
    p.pop = (v == N - 1);
    p.clear = (v == 0);

    generated.push_back(p);
  }

  // Replace the template pass with the generated passes.
  m_effectiveDesc.passes.erase(m_effectiveDesc.passes.begin() + templateIndex);
  m_effectiveDesc.passes.insert(m_effectiveDesc.passes.begin() + templateIndex,
                                generated.begin(), generated.end());
  return true;
}

bool RenderGraph::Configure(
  SceneProps& props,
  const std::vector<ShadowProjectionOverrideDesc>& baseOverrides,
  const std::vector<ShadowProjectionOverrideDesc>& runtimeOverrides,
  std::string* error) {
  InvalidateShadowCache();
  // Always restart from the source descriptor, resolving named RT colour layouts again.
  RenderGraphDesc resolvedDesc;
  std::string layoutDiagnostic;
  if (!ResolveLayouts(m_sourceDesc, resolvedDesc, &m_rtColorCountAuthored, &layoutDiagnostic)) {
    if (error) *error = layoutDiagnostic.empty()
      ? "render target layout resolution failed" : layoutDiagnostic;
    return false;
  }
  m_effectiveDesc = std::move(resolvedDesc);

  // Merge typed shadow overrides into projection baselines.
  MergeShadowOverrides(baseOverrides, runtimeOverrides);

  // Validate + initialize runtime projection records.
  if (!ShadowSystem::ResolveDescriptors(m_effectiveDesc, props, props.Shadows, error))
    return false;

  // Expand each enabled directional projection into generated passes.
  // Iterate over a copy of the projection list (indices shift as passes expand).
  const auto projections = m_effectiveDesc.shadow_projections;
  for (int pi = 0; pi < static_cast<int>(projections.size()); ++pi) {
    const auto& proj = projections[pi];
    if (!proj.enabled)
      continue;
    ShadowTechnique technique = ShadowSystem::ResolveTechnique(proj.technique);
    if (technique != ShadowTechnique::DirectionalSingle &&
        technique != ShadowTechnique::DirectionalCascaded) {
      if (error) *error = "Shadow projection '" + proj.id + "' uses an unsupported technique";
      return false;
    }
    if (!ExpandDirectionalProjection(props, proj, pi, error))
      return false;
  }

  return true;
}

// Creates the graph's named compute buffers. Called with the render targets, on the render
// thread, so the buffers share their lifetime with the RTs.
bool RenderGraph::CreateComputeBuffers(BaseDriver* driver, int widthOverride, int heightOverride) {
  m_computeBuffers.clear();
  m_computeBufferHandles.clear();
  m_computeBufferWindowSizes.clear();
  m_computeBufferDescs = m_sourceDesc.compute_buffers;
  if (!driver) return true;

  for (const ComputeBufferDescJson& spec : m_computeBufferDescs) {
    ComputeBufferDesc desc;
    desc.structureStride = static_cast<uint32_t>(spec.structure_stride);
    int elements = spec.element_count;
    if (!spec.size_ref.empty()) {
      // "$window" scales the element count by the current viewport pixel count, which is how
      // a per-pixel particle buffer follows resolution changes without re-authoring the JSON.
      const int w = widthOverride > 0 ? widthOverride : driver->width;
      const int h = heightOverride > 0 ? heightOverride : driver->height;
      if (spec.size_ref == "$window") {
        // element_count, when set, is the number of elements per pixel (multi-channel
        // per-pixel accumulators); 0 means one.
        elements = (std::max)(w * h, 1) * (std::max)(spec.element_count, 1);
        m_computeBufferWindowSizes[spec.name] = {static_cast<uint32_t>((std::max)(w, 1)),
                                                 static_cast<uint32_t>((std::max)(h, 1))};
      } else if (spec.size_ref == "$window_tiles") {
        // One word per 8x8 pixel tile of the viewport, plus one tile row/col of slack so
        // rounding at the edge cannot index past the end.
        const int tx = (std::max)(w, 1) / 8 + 1;
        const int ty = (std::max)(h, 1) / 8 + 1;
        elements = tx * ty;
      }
    }
    if (elements <= 0) elements = 1;
    desc.byteWidth = static_cast<uint32_t>(elements) * desc.structureStride;
    desc.access = spec.access == "read_only" ? ComputeBufferAccess::ReadOnly : ComputeBufferAccess::ReadWrite;
    desc.debugName = "GraphBuffer:" + spec.name;

    std::vector<uint32_t> zero;
    const void* initial = nullptr;
    if (spec.clear) {
      zero.assign(static_cast<size_t>(desc.byteWidth) / sizeof(uint32_t), 0u);
      initial = zero.data();
    }
    std::unique_ptr<ComputeBuffer> buffer = driver->CreateComputeBuffer(desc, initial);
    if (!buffer) {
      T8_LOG_ERROR("[RenderGraph] Cannot create compute buffer '%s' (%d x %u bytes)",
                   spec.name.c_str(), elements, desc.structureStride);
      return false;
    }
    m_computeBufferHandles.emplace(spec.name, static_cast<int>(m_computeBuffers.size()));
    m_computeBuffers.push_back(std::move(buffer));
    T8_LOG_INFO("[RenderGraph] Compute buffer '%s': %d elements x %u bytes (%s)",
                spec.name.c_str(), elements, desc.structureStride,
                spec.access == "read_only" ? "read_only" : "read_write");
  }
  return true;
}

bool RenderGraph::CreateRenderTargets(BaseDriver* driver, const SceneProps& props) {
  return CreateRenderTargets(driver, props, 0, 0);
}

bool RenderGraph::CreateRenderTargets(BaseDriver* driver, const SceneProps& props, int widthOverride, int heightOverride) {
  DestroyRenderTargets(driver);
  if (!driver) return false;
  struct TargetAllocation {
    const RTDesc* descriptor;
    int width;
    int height;
    int color;
    int depth;
    bool mips;
    bool storage;
    std::vector<int> formats;
  };
  std::vector<TargetAllocation> allocations;
  const auto targetPass = [&](const std::string& target) {
    for (const auto& pass : m_effectiveDesc.passes) {
      if (pass.target == target) return pass.name;
    }
    return std::string("<unreferenced>");
  };

#if defined(OS_ANDROID)
  constexpr float kAndroidScreenRenderScale = 0.5f;
  bool loggedAndroidRenderScale = false;
#endif

  for (auto& rt : m_effectiveDesc.render_targets) {
    int cf = ResolveColorFormat(rt.color_format);
    int df = ResolveDepthFormat(rt.depth_format);

    int w = rt.size[0];
    int h = rt.size[1];

    // Shadow-referenced targets are sized from their projection.
    if (!rt.shadow_projection.empty()) {
      SizeShadowTarget(rt, props);
      w = rt.size[0];
      h = rt.size[1];
    }

    if (rt.shadow_projection.empty() && !rt.size_ref.empty()) {
      if (rt.size_ref == "$window_half") {
        // Half the viewport (rounded up), e.g. the screen-space fluid depth and thickness.
        const int baseW = widthOverride > 0 ? widthOverride : driver->width;
        const int baseH = heightOverride > 0 ? heightOverride : driver->height;
        w = (std::max)(1, (baseW + 1) / 2);
        h = (std::max)(1, (baseH + 1) / 2);
      } else if (rt.size_ref == "$shadow_resolution") {
        w = h = static_cast<int>(props.ShadowMapResolution);
      } else if (rt.size_ref == "$god_rays_resolution") {
        w = h = static_cast<int>(props.GoodRaysResolution);
      }
    }

#if defined(OS_ANDROID)
    const bool usesBackbufferSize = rt.size[0] == 0 && rt.size[1] == 0 && rt.size_ref.empty();
    if (usesBackbufferSize && driver && driver->width > 0 && driver->height > 0) {
      w = (std::max)(1, static_cast<int>(std::round(static_cast<float>(driver->width) * kAndroidScreenRenderScale)));
      h = (std::max)(1, static_cast<int>(std::round(static_cast<float>(driver->height) * kAndroidScreenRenderScale)));
      if (!loggedAndroidRenderScale) {
        T8_LOG_INFO("[RenderGraph] Android screen render scale %.2f: %dx%d -> %dx%d",
                    kAndroidScreenRenderScale, driver->width, driver->height, w, h);
        loggedAndroidRenderScale = true;
      }
    }
#endif

    if (rt.size[0] == 0 && rt.size[1] == 0 && rt.size_ref.empty()) {
      if (widthOverride > 0) w = widthOverride;
      if (heightOverride > 0) h = heightOverride;
    }

    // CreateRT's final argument controls mip generation, not linear filtering.
    // Keep it opt-in per target so bloom/intermediate passes never sample
    // implicit mips unexpectedly.
    const bool generateMips = rt.generate_mips && driver->SupportsRenderTargetMipGeneration();
    if (rt.generate_mips && !generateMips) {
      T8_LOG_INFO("[RenderGraph][CapabilityFallback] pass='%s' target='%s' backend=%s feature=generate_mips fallback=single_level",
                  targetPass(rt.name).c_str(), rt.name.c_str(), driver->ApiTag());
    }
    const bool allowStorage = rt.storage && driver->SupportsComputeTextures();
    if (rt.storage && !allowStorage) {
      T8_LOG_INFO("[RenderGraph] Creating RT '%s' without storage usage on API=%s",
                  rt.name.c_str(), driver->ApiTag());
    }
    std::vector<int> perCF;
    for (const auto& fmt : rt.color_formats) perCF.push_back(ResolveColorFormat(fmt));
    if (w == 0) w = driver->width;
    if (h == 0) h = driver->height;
    std::string diagnostic;
    if (!driver->ValidateRenderTarget(rt.color_count, cf, df, w, h, generateMips, perCF, diagnostic)) {
      T8_LOG_ERROR("[RenderGraph] pass='%s' target='%s' backend=%s %s",
                   targetPass(rt.name).c_str(), rt.name.c_str(), driver->ApiTag(), diagnostic.c_str());
      return false;
    }
    allocations.push_back({&rt, w, h, cf, df, generateMips, allowStorage, std::move(perCF)});
  }

  for (const auto& allocation : allocations) {
    const auto& rt = *allocation.descriptor;
    const int w = allocation.width;
    const int h = allocation.height;
    const bool generateMips = allocation.mips;
    const int handle = allocation.formats.empty()
      ? driver->CreateRT(rt.color_count, allocation.color, allocation.depth, w, h, generateMips, allocation.storage)
      : driver->CreateRT(rt.color_count, allocation.formats, allocation.depth, w, h, generateMips, allocation.storage);
    if (handle < 0 || handle >= static_cast<int>(driver->RTs.size()) || !driver->RTs[handle]) {
      T8_LOG_ERROR("[RenderGraph][AllocationFailed] pass='%s' target='%s' backend=%s handle=%d",
                   targetPass(rt.name).c_str(), rt.name.c_str(), driver->ApiTag(), handle);
      DestroyRenderTargets(driver);
      return false;
    }
    auto applyFilter = [&](Texture* tex) {
      if (!tex) return;
      tex->params &= ~(TextBasicParams::NEAREST_FILTER | TextBasicParams::LINEAR_FILTER);
      tex->params |= rt.linear_filter ? TextBasicParams::LINEAR_FILTER : TextBasicParams::NEAREST_FILTER;
      tex->SetTextureParams();
    };
    for (int attachment = 0; attachment < rt.color_count; ++attachment) {
      if (Texture* tex = driver->GetRTTexture(handle, attachment)) {
        applyFilter(tex);
        tex->mipmaps = 1;
        if (generateMips && driver->SupportsRenderTargetMipGeneration()) {
          unsigned int maxDim = (tex->x > tex->y) ? tex->x : tex->y;
          unsigned int levels = 1;
          while (maxDim > 1) { maxDim >>= 1; ++levels; }
          tex->mipmaps = levels;
        }
      }
    }
    applyFilter(driver->GetRTTexture(handle, BaseDriver::DEPTH_ATTACHMENT));
    m_rtHandles[rt.name] = handle;

    T8_LOG_INFO("[RenderGraph] Created RT '%s' -> handle %d (%dx%d, %d colors, cf=%s, df=%s)",
                rt.name.c_str(), handle, w, h, rt.color_count,
                rt.color_format.c_str(), rt.depth_format.c_str());
  }

  // Named compute buffers share the RT lifetime and the resolved viewport dimensions.
  if (!CreateComputeBuffers(driver, widthOverride, heightOverride)) {
    DestroyRenderTargets(driver);
    return false;
  }

  // Now that RT handles are resolved, build the DAG
  m_initializedTargetsPending = true;
  BuildGraph();
  CreateComputePipelines(driver);
  return true;
}

void RenderGraph::DestroyRenderTargets(BaseDriver* driver) {
  InvalidateShadowCache();
  m_initializedTargetsPending = true;
  // Compute buffers share the RT lifetime.
  m_computeBuffers.clear();
  m_computeBufferHandles.clear();
  const bool hasResources = !m_rtHandles.empty() || !m_computePipelines.empty();
  m_computePipelines.clear();
  if (driver && hasResources) driver->FlushGPUResources();
  m_loggedComputeDispatches.clear();
  if (!driver) {
    m_rtHandles.clear();
    m_nodes.clear();
    m_edges.clear();
    return;
  }
  std::vector<int> handles;
  handles.reserve(m_rtHandles.size());
  for (const auto& entry : m_rtHandles) {
    if (entry.second >= 0) {
      handles.push_back(entry.second);
    }
  }
  std::sort(handles.begin(), handles.end());
  handles.erase(std::unique(handles.begin(), handles.end()), handles.end());
  for (int handle : handles) {
    driver->DestroyRT(handle);
  }
  m_rtHandles.clear();
  m_nodes.clear();
  m_edges.clear();
}

void RenderGraph::CreateComputePipelines(BaseDriver* driver) {
  m_computePipelines.clear();
  m_loggedComputeDispatches.clear();
  m_failedComputeTargets.clear();
  if (!driver)
    return;

  for (const GraphNode& node : m_nodes) {
    const RenderPassDesc& pass = *node.desc;
    if (pass.execution == "graphics")
      continue;
    const ComputeKernelDefinition* kernel = FindComputeKernel(pass.compute_shader);
    if (!kernel)
      continue;
    // A particle pass is compute-only: the splat has no raster implementation, and its
    // `draws` list is empty. Gating it on postProcessMode meant the default (Raster) config
    // created no pipeline and drew nothing at all, logged only at INFO. postProcessMode
    // selects between CS and PS versions of *optional* effects; it cannot make a particle
    // pass renderable, so it must not disable it.
    // An explicit screen-space particle pass declares `particle_context` instead of
    // `particle_system`; it is just as compute-only.
    const bool computeOnly = !pass.particle_system.empty() || !pass.particle_context.empty();
    if (!computeOnly && g_config.postProcessMode != Config::PostProcessMode::Compute) {
      T8_LOG_INFO("[RenderGraph] Pass '%s' using graphics implementation by post-process mode on API=%s",
                  pass.name.c_str(), driver->ApiTag());
      continue;
    }
    if (!driver->SupportsComputeTextures()) {
      if (computeOnly) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' is compute-only but API=%s cannot bind compute "
                     "textures; the pass will draw nothing",
                     pass.name.c_str(), driver->ApiTag());
        m_failedComputeTargets.insert(pass.target);
      } else {
        T8_LOG_INFO("[RenderGraph] Pass '%s' using raster fallback on API=%s",
                    pass.name.c_str(), driver->ApiTag());
      }
      continue;
    }
    std::string source;
    if (!ResourceLocator::Instance().ReadText(pass.compute_shader, source)) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' cannot load compute shader '%s'",
                   pass.name.c_str(), pass.compute_shader.c_str());
      if (computeOnly) m_failedComputeTargets.insert(pass.target);
      continue;
    }

    ComputePipelineDesc pipelineDesc;
    pipelineDesc.source = std::move(source);
    pipelineDesc.entryPoint = pass.compute_entry;
    pipelineDesc.debugName = pass.compute_shader;
    pipelineDesc.permutationName = pass.compute_permutation;
    ConfigureComputePipelineDesc(*kernel, pipelineDesc);
    std::unique_ptr<ComputePipeline> pipeline = driver->CreateComputePipeline(pipelineDesc);
    if (!pipeline) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' failed to create compute pipeline", pass.name.c_str());
      if (computeOnly) m_failedComputeTargets.insert(pass.target);
      continue;
    }
    if (!pipeline->threadGroupSize[0] || !pipeline->threadGroupSize[1] ||
        !pipeline->threadGroupSize[2]) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' created a pipeline without reflected workgroup dimensions",
                   pass.name.c_str());
      if (computeOnly) m_failedComputeTargets.insert(pass.target);
      continue;
    }
    m_computePipelines[node.index] = std::move(pipeline);
    T8_LOG_INFO("[RenderGraph] Pass '%s' enabled compute kernel '%s' on API=%s",
                pass.name.c_str(), pass.compute_shader.c_str(), driver->ApiTag());
  }
}

bool RenderGraph::ExecuteComputePass(const GraphNode& node, BaseDriver* driver, SceneProps& props,
                                     const EnvironmentMapSet* envMaps) {
  const auto pipelineIt = m_computePipelines.find(node.index);
  if (!driver || pipelineIt == m_computePipelines.end() || !pipelineIt->second)
    return false;

  const RenderPassDesc& pass = *node.desc;
  const ComputeKernelDefinition* kernel = FindComputeKernel(pass.compute_shader);
  if (!kernel) {
    T8_LOG_ERROR("[RenderGraph] Pass '%s' has no registered compute executor", pass.name.c_str());
    return false;
  }

  // Dispatch extent: a render target gives a 2D (x,y) grid, a named compute buffer gives a
  // 1D grid of element_count threads. `extentW`/`extentH` are what the dispatch uses.
  BaseRT* outputRT = nullptr;
  uint32_t extentW = 0, extentH = 0;
  const auto bufferExtentIt = m_computeBufferHandles.find(pass.compute_extent_from);
  const bool extentIsGraphBuffer = bufferExtentIt != m_computeBufferHandles.end();
  int externalCount = 0;
  const bool extentIsExternal = !extentIsGraphBuffer &&
      ParticleBufferRegistry::Instance().Find(pass.compute_extent_from, &externalCount) != nullptr;
  const bool extentIsBuffer = extentIsGraphBuffer || extentIsExternal;
  if (extentIsExternal) {
    // A solver-owned pool: one thread per published element.
    extentW = static_cast<uint32_t>((std::max)(externalCount, 0));
    extentH = 1u;
    if (extentW == 0u) return true;   // nothing published yet: nothing to do
  } else if (extentIsGraphBuffer) {
    const int index = bufferExtentIt->second;
    if (index < 0 || index >= static_cast<int>(m_computeBuffers.size()) || !m_computeBuffers[index]) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' has an invalid compute extent buffer '%s'",
                   pass.name.c_str(), pass.compute_extent_from.c_str());
      return false;
    }
    const ComputeBufferDesc& desc = m_computeBuffers[index]->descriptor;
    extentW = desc.structureStride > 0 ? desc.byteWidth / desc.structureStride : 1u;
    extentH = 1u;
    // A "$window" buffer is one element per pixel, row-major: dispatch it as width x height
    // (kernels index id.x + id.y * OutputWidth). A 1D grid exceeds 65535 groups at 4K.
    const auto windowIt = m_computeBufferWindowSizes.find(pass.compute_extent_from);
    if (windowIt != m_computeBufferWindowSizes.end()) {
      extentW = windowIt->second.first;
      extentH = windowIt->second.second;
    }
  } else {
    const ResolvedTexture extentResource = ResolveTextureInput(pass.compute_extent_from);
    if (extentResource.is_builtin || extentResource.rt_handle < 0 ||
        extentResource.rt_handle >= static_cast<int>(driver->RTs.size()) ||
        !driver->RTs[extentResource.rt_handle]) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' has an invalid compute extent resource",
                   pass.name.c_str());
      return false;
    }
    outputRT = driver->RTs[extentResource.rt_handle];
    if (outputRT->w <= 0 || outputRT->h <= 0) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' has invalid compute output dimensions %dx%d",
                   pass.name.c_str(), outputRT->w, outputRT->h);
      return false;
    }
    extentW = static_cast<uint32_t>(outputRT->w);
    extentH = static_cast<uint32_t>(outputRT->h);
  }

  // A particle-extent dispatch is 1D over a buffer, but its kernels still need the SCREEN
  // size for projection and pixel-index math. When the pass names a render target, that
  // target's dimensions are the screen size; the buffer only defines the thread count.
  uint32_t constantsW = extentW;
  uint32_t constantsH = extentH;
  if (extentIsBuffer && !pass.target.empty()) {
    const auto targetIt = m_rtHandles.find(pass.target);
    if (targetIt != m_rtHandles.end() && targetIt->second >= 0 &&
        targetIt->second < static_cast<int>(driver->RTs.size()) && driver->RTs[targetIt->second]) {
      constantsW = static_cast<uint32_t>(driver->RTs[targetIt->second]->w);
      constantsH = static_cast<uint32_t>(driver->RTs[targetIt->second]->h);
    }
  }

  std::vector<ComputeBindingDesc> bindings;
  bindings.reserve(pass.compute_resources.size());
  std::vector<uint32_t> constantWords;
  for (const ComputeResourceDesc& resource : pass.compute_resources) {
    const std::optional<ComputeBindingType> type = ResolveComputeAccess(resource.access);
    if (!type)
      return false;
    ComputeBindingDesc binding;
    binding.type = *type;
    binding.shaderRegister = static_cast<uint32_t>(resource.shader_register);
    if (*type == ComputeBindingType::Constants32) {
      ComputeKernelConstantsContext constantsContext;
      constantsContext.sceneProps = &props;
      constantsContext.outputWidth = constantsW;
      constantsContext.outputHeight = constantsH;
      constantsContext.frameIndex = m_frameIndex;
      constantsContext.permutation = pass.compute_permutation;
      // Particle passes need the system name so their constants come from that descriptor
      // rather than from loose SceneProps globals. A screen-space pass names the system in
      // `particle_context`; the splat pass names it in `particle_system`.
      constantsContext.particleSystem = !pass.particle_system.empty()
          ? std::string_view(pass.particle_system) : std::string_view(pass.particle_context);
      constantsContext.passStage = pass.compute_stage;
      std::string error;
      if (!BuildComputeConstants(*kernel, constantsContext, constantWords, error)) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' cannot build constants: %s",
                     pass.name.c_str(), error.c_str());
        return false;
      }
      binding.constants = constantWords.data();
      binding.constantCount = static_cast<uint32_t>(constantWords.size());
    } else if (*type == ComputeBindingType::ReadOnlyBuffer || *type == ComputeBindingType::ReadWriteBuffer) {
      const auto bufferIt = m_computeBufferHandles.find(resource.resource);
      if (bufferIt != m_computeBufferHandles.end() && bufferIt->second >= 0 &&
          bufferIt->second < static_cast<int>(m_computeBuffers.size()) &&
          m_computeBuffers[bufferIt->second]) {
        binding.buffer = m_computeBuffers[bufferIt->second].get();
      } else if (ComputeBuffer* external = ParticleBufferRegistry::Instance().Find(resource.resource)) {
        // A buffer owned by a subsystem (a solver, a simulation) and published by name.
        binding.buffer = external;
      } else {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' cannot resolve compute buffer '%s'",
                     pass.name.c_str(), resource.resource.c_str());
        return false;
      }
    } else if (resource.resource == "@environment_map") {
      const int index = envMaps ? (envMaps->Sky >= 0 ? envMaps->Sky : envMaps->SpecularIBL) : -1;
      binding.texture = index >= 0 ? driver->GetTexture(index) : nullptr;
      if (!binding.texture) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' samples @environment_map but the scene has no environment cube",
                     pass.name.c_str());
        return false;
      }
    } else {
      const ResolvedTexture resolved = ResolveTextureInput(resource.resource);
      if (resolved.is_builtin || resolved.rt_handle < 0 ||
          resolved.rt_handle >= static_cast<int>(driver->RTs.size())) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' cannot resolve compute resource '%s'",
                     pass.name.c_str(), resource.resource.c_str());
        return false;
      }
      binding.texture = driver->GetRTTexture(resolved.rt_handle, resolved.attachment);
      if (!binding.texture)
        return false;
      for (size_t index = 0; index < kernel->bindings.size(); ++index) {
        const auto& layout = kernel->bindings[index];
        if (layout.type == binding.type && layout.shaderRegister == binding.shaderRegister &&
            (layout.matchOutputExtent || layout.type == ComputeBindingType::ReadWriteTexture)) {
          const auto* target = driver->RTs[resolved.rt_handle];
          if (!outputRT || !target || target->w != outputRT->w || target->h != outputRT->h) return false;
        }
      }
    }
    bindings.push_back(binding);
  }

  const std::array<uint32_t, 3>& threads = pipelineIt->second->threadGroupSize;
  // A normal 2D dispatch for every compute pass, particles included. Particle kernels used to
  // be forced into a 1D grid over W*H threads, which exceeds the 65535-groups-per-dimension
  // limit above 4.2 MP (3440x1440, 3840x2160) and silently drew nothing there. The splat
  // kernel derives its flat index from id.xy instead.
  uint32_t groupsX = (extentW + threads[0] - 1u) / threads[0];
  uint32_t groupsY = (extentH + threads[1] - 1u) / threads[1];
  // Every backend caps a dispatch at 65535 groups per dimension (D3D11/D3D12 hard limit,
  // Vulkan min guarantee). A large 1D buffer dispatch must fail loudly here rather than
  // silently dispatch a truncated grid.
  constexpr uint32_t kMaxDispatchGroups = 65535u;
  if (groupsX > kMaxDispatchGroups || groupsY > kMaxDispatchGroups) {
    T8_LOG_ERROR("[RenderGraph][DispatchTooLarge] pass='%s' extent=%ux%u groups=%ux%u backend=%s "
                 "(max %u per dimension; enlarge the kernel's group size or split the work)",
                 pass.name.c_str(), extentW, extentH, groupsX, groupsY, driver->ApiTag(),
                 kMaxDispatchGroups);
    return false;
  }
  const uint32_t groupsZ = (static_cast<uint32_t>(pass.compute_depth) + threads[2] - 1u) / threads[2];
  const bool dispatched = driver->DispatchCompute(
    *pipelineIt->second, bindings, groupsX, groupsY, groupsZ);
  // Backend-agnostic particle probe. Set T850_PARTICLE_DEBUG=1 to read the stamp's
  // scratch buffers back after every stamp dispatch and log what it actually wrote.
  // This is how a backend-specific binding/stride problem is separated from the shader.
  if (dispatched && std::getenv("T850_PARTICLE_DEBUG") &&
      pass.name.find("(stamp)") != std::string::npos) {
    for (const auto& entry : m_computeBufferHandles) {
      const std::string& bufferName = entry.first;
      const bool projected = bufferName.rfind("__particle_projected_", 0) == 0;
      const bool tiles = bufferName.rfind("__particle_tiles_", 0) == 0;
      if (!projected && !tiles) continue;
      const int handle = entry.second;
      if (handle < 0 || handle >= static_cast<int>(m_computeBuffers.size()) ||
          !m_computeBuffers[handle]) continue;
      const ComputeBufferDesc& desc = m_computeBuffers[handle]->descriptor;
      const uint32_t elements = desc.structureStride ? desc.byteWidth / desc.structureStride : 0;
      // The projected table is sized to buffer_capacity (131072), not the live particle count.
      // Probe only the live prefix, otherwise every stamp readback scans 131k entries.
      uint32_t probeElements = elements;
      if (projected) {
        const std::string prefix = "__particle_projected_";
        const std::string systemName = bufferName.substr(prefix.size());
        if (const ParticleSystemDesc* system = ParticleSystemRegistry::Instance().Find(systemName))
          probeElements = (std::min)(elements, static_cast<uint32_t>((std::max)(system->buffer_count, 0)));
      }
      std::vector<uint8_t> raw(desc.byteWidth);
      if (!driver->ReadComputeBuffer(*m_computeBuffers[handle], raw.data(), raw.size())) {
        T8_LOG_INFO("[ParticleProbe] '%s' readback failed (%u bytes)", bufferName.c_str(), desc.byteWidth);
        continue;
      }
      if (projected && desc.structureStride == 16) {
        const float* p = reinterpret_cast<const float*>(raw.data());
        uint32_t live = 0;
        float minU = 1e9f, maxU = -1e9f, minV = 1e9f, maxV = -1e9f, minZ = 1e9f, maxZ = -1e9f;
        for (uint32_t i = 0; i < probeElements; ++i) {
          const float u = p[i * 4 + 0], v = p[i * 4 + 1], z = p[i * 4 + 2];
          if (z <= 0.0f) continue;
          ++live;
          minU = (std::min)(minU, u); maxU = (std::max)(maxU, u);
          minV = (std::min)(minV, v); maxV = (std::max)(maxV, v);
          minZ = (std::min)(minZ, z); maxZ = (std::max)(maxZ, z);
        }
        T8_LOG_INFO("[ParticleProbe] projected: live=%u/%u (capacity %u) uv=[%.3f..%.3f, %.3f..%.3f] z=[%.2f..%.2f]",
                    live, probeElements, elements, minU, maxU, minV, maxV, minZ, maxZ);
      } else if (tiles && desc.structureStride == 4) {
        const uint32_t* w = reinterpret_cast<const uint32_t*>(raw.data());
        uint32_t current = 0, nonzero = 0;
        for (uint32_t i = 0; i < elements; ++i) {
          if (w[i] == m_frameIndex) ++current;
          if (w[i] != 0u) ++nonzero;
        }
        T8_LOG_INFO("[ParticleProbe] tiles: frame=%u current=%u nonzero=%u total=%u",
                    m_frameIndex, current, nonzero, elements);
      }
    }
  }
  if (dispatched && m_loggedComputeDispatches.insert(node.index).second) {
    T8_LOG_INFO("[RenderGraph] Pass '%s' dispatched compute %u x %u x %u for %dx%dx%d output",
          pass.name.c_str(), groupsX, groupsY, groupsZ,
          static_cast<int>(extentW), static_cast<int>(extentH), pass.compute_depth);
  }
  return dispatched;
}

void RenderGraph::BuildGraph() {
  m_nodes.clear();
  m_edges.clear();

  std::unordered_map<std::string, const RTDesc*> renderTargets;
  for (const RTDesc& target : m_effectiveDesc.render_targets)
    renderTargets.emplace(target.name, &target);

  // Build a map: RT attachment identity -> index of its last writer.
  std::unordered_map<std::string, int> lastWriter;

  m_nodes.resize(m_effectiveDesc.passes.size());

  for (int i = 0; i < static_cast<int>(m_effectiveDesc.passes.size()); i++) {
    const auto& passDesc = m_effectiveDesc.passes[i];
    auto& node = m_nodes[i];
    node.index = i;
    node.desc = &m_effectiveDesc.passes[i];
    node.profileScope = Profiler::RegisterScope(passDesc.name.c_str());
    node.telemetryScope = RuntimeTelemetry::RegisterScope("render.pass." + passDesc.name);
    node.drawCounter = RuntimeTelemetry::RegisterCounter("render.pass." + passDesc.name + ".draws");
    node.indexCounter = RuntimeTelemetry::RegisterCounter("render.pass." + passDesc.name + ".indices");

    // Resolve RT handle for this pass's target
    if (!passDesc.target.empty()) {
      auto it = m_rtHandles.find(passDesc.target);
      node.rt_handle = (it != m_rtHandles.end()) ? it->second : -1;
    } else {
      node.rt_handle = -1;
    }

    std::unordered_set<std::string> recordedReads;
    auto recordRead = [&](const std::string& source, int slot) {
      if (source.empty() || source[0] == '@')
        return;

      std::string rtName;
      int attachment = BaseDriver::COLOR0_ATTACHMENT;
      if (!ParseRenderTargetReference(source, rtName, attachment))
        return;
      const std::string readIdentity = ResourceIdentity(rtName, attachment);
      if (!recordedReads.insert(readIdentity).second)
        return;

      auto writerIt = lastWriter.find(readIdentity);
      if (writerIt == lastWriter.end())
        return;
      const int fromPass = writerIt->second;
      GraphEdge edge;
      edge.from_pass = fromPass;
      edge.to_pass = i;
      edge.rt = rtName;
      edge.attachment = attachment;
      edge.slot = slot;
      m_edges.push_back(edge);
      if (std::find(node.inputs_from.begin(), node.inputs_from.end(), fromPass) == node.inputs_from.end())
        node.inputs_from.push_back(fromPass);
      if (std::find(m_nodes[fromPass].outputs_to.begin(), m_nodes[fromPass].outputs_to.end(), i) == m_nodes[fromPass].outputs_to.end())
        m_nodes[fromPass].outputs_to.push_back(i);
    };

    for (const auto& input : passDesc.inputs)
      recordRead(input.source, input.slot);
    for (const ComputeResourceDesc& resource : passDesc.compute_resources) {
      if (resource.access == "sampled")
        recordRead(resource.resource, resource.shader_register);
    }

    if (passDesc.execution == "graphics" && !passDesc.target.empty()) {
      const auto target = renderTargets.find(passDesc.target);
      if (target != renderTargets.end()) {
        for (int attachment = 0; attachment < target->second->color_count; ++attachment)
          lastWriter[ResourceIdentity(passDesc.target, attachment)] = i;
        if (target->second->depth_format != "NONE")
          lastWriter[ResourceIdentity(passDesc.target, BaseDriver::DEPTH_ATTACHMENT)] = i;
      }
    }
    for (const ComputeResourceDesc& resource : passDesc.compute_resources) {
      if (resource.access != "storage_write")
        continue;  // built-in, no graph edge
      std::string rtName;
      int attachment = BaseDriver::COLOR0_ATTACHMENT;
      if (ParseRenderTargetReference(resource.resource, rtName, attachment))
        lastWriter[ResourceIdentity(rtName, attachment)] = i;
    }
  }

  T8_LOG_INFO("[RenderGraph] Built graph: %zu nodes, %zu edges", m_nodes.size(), m_edges.size());
}

bool RenderGraph::ValidateResourceLifetimes(const RenderGraphDesc& desc) const {
  std::unordered_map<std::string, const RTDesc*> renderTargets;
  std::unordered_set<std::string> available;
  for (const RTDesc& target : desc.render_targets) {
    renderTargets.emplace(target.name, &target);
    if (!target.initialized) continue;
    for (int attachment = 0; attachment < target.color_count; ++attachment)
      available.insert(ResourceIdentity(target.name, attachment));
    if (target.depth_format != "NONE")
      available.insert(ResourceIdentity(target.name, BaseDriver::DEPTH_ATTACHMENT));
  }

  std::unordered_set<std::string> passNames;
  for (const RenderPassDesc& pass : desc.passes) {
    if (pass.name.empty() || !passNames.insert(pass.name).second) {
      T8_LOG_ERROR("[RenderGraph] Pass names must be nonempty and unique: '%s'", pass.name.c_str());
      return false;
    }
    if (!pass.target.empty() && !renderTargets.contains(pass.target)) {
      T8_LOG_ERROR("[RenderGraph] Pass '%s' targets unknown render target '%s'",
                   pass.name.c_str(), pass.target.c_str());
      return false;
    }

    auto validateRead = [&](const std::string& source) {
      if (source.empty() || source.front() == '@') return true;
      std::string targetName;
      int attachment = BaseDriver::COLOR0_ATTACHMENT;
      if (!ParseRenderTargetReference(source, targetName, attachment) ||
          !renderTargets.contains(targetName)) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' reads unknown resource '%s'",
                     pass.name.c_str(), source.c_str());
        return false;
      }
      const std::string identity = ResourceIdentity(targetName, attachment);
      if (!available.contains(identity)) {
        T8_LOG_ERROR("[RenderGraph] Pass '%s' reads '%s' before it is initialized or written",
                     pass.name.c_str(), source.c_str());
        return false;
      }
      return true;
    };

    for (const TextureInput& input : pass.inputs)
      if (!validateRead(input.source)) return false;
    for (const ComputeResourceDesc& resource : pass.compute_resources)
      if (resource.access == "sampled" && !validateRead(resource.resource)) return false;

    if (pass.execution == "graphics" && !pass.target.empty()) {
      const RTDesc& target = *renderTargets.at(pass.target);
      for (int attachment = 0; attachment < target.color_count; ++attachment)
        available.insert(ResourceIdentity(pass.target, attachment));
      if (target.depth_format != "NONE")
        available.insert(ResourceIdentity(pass.target, BaseDriver::DEPTH_ATTACHMENT));
    }
    for (const ComputeResourceDesc& resource : pass.compute_resources) {
      if (resource.access != "storage_write") continue;
      std::string targetName;
      int attachment = BaseDriver::COLOR0_ATTACHMENT;
      if (ParseRenderTargetReference(resource.resource, targetName, attachment))
        available.insert(ResourceIdentity(targetName, attachment));
    }
  }
  return true;
}

int RenderGraph::GetRTHandle(const std::string& name) const {
  auto it = m_rtHandles.find(name);
  return (it != m_rtHandles.end()) ? it->second : -1;
}

// ---- Print ----

void RenderGraph::PrintGraph() const {
  if (t850::Log::GetMaxLevel() < t850::Log::LVL_DEBUG) return;
  printf("\n=== Render Graph ===\n");
  for (const auto& node : m_nodes) {
    printf("[%2d] %-30s -> RT: %-20s (handle %d)\n",
           node.index,
           node.desc->name.c_str(),
           node.desc->target.c_str(),
           node.rt_handle);

    if (!node.inputs_from.empty()) {
      printf("       depends on: ");
      for (int dep : node.inputs_from) printf("[%d]%s ", dep, m_nodes[dep].desc->name.c_str());
      printf("\n");
    }
    if (!node.outputs_to.empty()) {
      printf("       feeds into: ");
      for (int out : node.outputs_to) printf("[%d]%s ", out, m_nodes[out].desc->name.c_str());
      printf("\n");
    }
  }

  printf("\n--- Edges ---\n");
  for (const auto& e : m_edges) {
    printf("  [%d]%s -(%s:%d)-> [%d]%s slot %d\n",
           e.from_pass, m_nodes[e.from_pass].desc->name.c_str(),
           e.rt.c_str(), e.attachment,
           e.to_pass, m_nodes[e.to_pass].desc->name.c_str(),
           e.slot);
  }
  printf("====================\n\n");
}

// ---- Execution ----

void RenderGraph::Execute(
  BaseDriver* driver,
  SceneProps& props,
  PrimitiveInst* meshes, int meshCount,
  PrimitiveInst* quads,
  ::Camera* mainCam,
  ::Camera* lightCam,
  ::Camera* omniCams,
  const EnvironmentMapSet& envMaps,
  int finalOutputRT,
  CustomDrawCallback customDraw)
{
  if (!driver) return;
  if (m_initializedTargetsPending) {
    for (const RTDesc& target : m_effectiveDesc.render_targets) {
      if (!target.initialized) continue;
      const auto handle = m_rtHandles.find(target.name);
      if (handle == m_rtHandles.end() || handle->second < 0) continue;
      driver->PushRT(handle->second);
      driver->ClearWithColor(0.0f, 0.0f, 0.0f, 0.0f);
      driver->PopRT();
    }
    m_initializedTargetsPending = false;
  }

  // One monotonic counter per Execute. Particle kernels stamp it into their per-tile buffer so
  // tiles touched in earlier frames stop being treated as live (no per-frame clear needed).
  // Start at 1 so a freshly created, zeroed buffer never matches.
  if (++m_frameIndex == 0) m_frameIndex = 1;

  for (int meshIndex = 0; meshes && meshIndex < meshCount; ++meshIndex) {
    if (!meshes[meshIndex].Visible) continue;
    RenderSkinnedMesh* skinned = meshes[meshIndex].GetSkinnedMesh();
    if (skinned && skinned->HasSkinData()) skinned->UploadBoneTexture();
  }

  const bool shadowsEnabled = props.ToogleShadow != 0;
  const bool ssaoEnabled = props.ToogleSSAO != 0;
  props.DeferredLightVolumesEnabled = false;
  for (const auto& node : m_nodes) {
    if (m_disabledPasses.count(node.desc->name)) continue;
    for (const auto& draw : node.desc->draws) {
      if (draw.signature == "DEFERRED_LIGHT_VOLUME_PASS") {
        props.DeferredLightVolumesEnabled = true;
        break;
      }
    }
    if (props.DeferredLightVolumesEnabled) break;
  }

  // Apply the state side effects a skipped shadow pass would leave behind (its
  // camera selection is scoped and restored by ExecutePass, so drawing is not needed).
  const auto applySkippedPassState = [&](const RenderPassDesc& pass) {
    const auto applyState = [&](const StateDesc& st) {
      const int ds = ResolveDepthStencilState(st.depth_stencil);
      if (ds >= 0) driver->SetDepthStencilState(static_cast<BaseDriver::DepthStencilStates>(ds));
      const int cf = ResolveCullFace(st.cull_face);
      if (cf >= 0) driver->SetCullFace(static_cast<BaseDriver::FaceCulling>(cf));
      const int bs = ResolveBlendState(st.blend);
      if (bs >= 0) driver->SetBlendState(static_cast<BaseDriver::BlendStates>(bs));
    };
    applyState(pass.state);
    applyState(pass.post_state);
    if (pass.active_light_camera >= 0) props.ActiveLightCamera = pass.active_light_camera;
    if (pass.gauss_kernel >= 0) props.ActiveGaussKernel = pass.gauss_kernel;
  };

  bool keepShadowMaps = false;
  if (!shadowsEnabled) {
    InvalidateShadowCache();
  } else {
    bool boneChanged = false;
    if (!BuildShadowCacheSmallKey(driver, props, meshes, meshCount, mainCam, lightCam,
                                  m_shadowSmallScratch, boneChanged)) {
      m_shadowSmallValid = false;
      m_shadowLargeValid = false;
      m_shadowSmallKey.clear();
      m_shadowLargeKey.clear();
      m_shadowBonePoses.clear();
    } else {
      const bool smallEqual = m_shadowSmallValid && !boneChanged &&
                              m_shadowSmallScratch == m_shadowSmallKey;
      if (!smallEqual) {
        // Small part changed (or there is no previous small part): redraw and
        // invalidate the stored large part. The small build already updated the
        // stored bone poses to the new frame's data.
        m_shadowSmallKey = m_shadowSmallScratch;
        m_shadowSmallValid = true;
        m_shadowLargeValid = false;
      } else if (!BuildShadowCacheLargeKey(driver, props, meshes, meshCount,
                                           mainCam, lightCam, m_shadowLargeScratch)) {
        // Unsupported primitive: keep redrawing conservatively.
        m_shadowLargeValid = false;
      } else if (!m_shadowLargeValid) {
        // Small part settled but the large part has not been stored yet: build and
        // store it and redraw once more so the next frame can compare and keep.
        m_shadowLargeKey = m_shadowLargeScratch;
        m_shadowLargeValid = true;
      } else if (m_shadowLargeScratch == m_shadowLargeKey) {
        keepShadowMaps = true;
      } else {
        // Large part differs (e.g. material or mesh parameters changed while the
        // frame-varying inputs stayed equal): redraw and store the new large part.
        m_shadowLargeKey = m_shadowLargeScratch;
      }
    }
  }

  std::size_t shadowPassesKept = 0;
  for (const auto& node : m_nodes) {
    if (m_disabledPasses.count(node.desc->name)) continue;
    if (!shadowsEnabled && ResolvePassKind(node.desc->kind) == RenderPassKind::ShadowDepth) continue;
    if (keepShadowMaps && IsShadowPass(*node.desc)) {
      T8_TELEMETRY_ADD("render.pass.shadow_kept", 1.0);
      applySkippedPassState(*node.desc);
      ++shadowPassesKept;
      continue;
    }
    if (!shadowsEnabled && !ssaoEnabled &&
        (node.desc->name == "Shadow Accumulation" ||
         node.desc->name == "Shadow Blur V" ||
         node.desc->name == "Shadow Blur H")) {
      continue;
    }
  #if T850_ENABLE_GPU_PROFILING
    GpuTimestampRegionGuard gpuPass(g_gpuTimestampProfiler, node.desc->name);
  #endif
    ExecutePass(node, driver, props, meshes, meshCount, quads,
          mainCam, lightCam, omniCams, envMaps, finalOutputRT, customDraw);
  }
  if (keepShadowMaps && !m_shadowCacheKeptLastFrame) {
    T8_LOG_INFO("[RenderGraph] Shadow depth map kept: inputs unchanged (%zu pass(es) skipped)",
                shadowPassesKept);
  } else if (!keepShadowMaps && m_shadowCacheKeptLastFrame) {
    T8_LOG_DEBUG("[RenderGraph] Shadow depth map redrawn: inputs changed");
  }
  m_shadowCacheKeptLastFrame = keepShadowMaps;
  if (mainCam && !props.pCameras.empty()) {
    props.SetPrimaryCamera(mainCam);
  }
}

void RenderGraph::ExecutePass(
  const GraphNode& node,
  BaseDriver* driver,
  SceneProps& props,
  PrimitiveInst* meshes, int meshCount,
  PrimitiveInst* quads,
  ::Camera* mainCam,
  ::Camera* lightCam,
  ::Camera* omniCams,
  const EnvironmentMapSet& envMaps,
  int finalOutputRT,
  const CustomDrawCallback& customDraw)
{
  const auto& pass = *node.desc;
  const auto rtAt = [&](int handle) -> BaseRT* {
    if (!driver || handle < 0 || handle >= static_cast<int>(driver->RTs.size()))
      return nullptr;
    return driver->RTs[handle];
  };
  T8_LOG_TRACE("[RenderGraph] Begin pass='%s' target=%d finalOutput=%d push=%d pop=%d execution=%s currentRT=%d",
               pass.name.c_str(), node.rt_handle, finalOutputRT, pass.push ? 1 : 0,
               pass.pop ? 1 : 0, pass.execution.c_str(), driver ? driver->CurrentRT : -1);
  // If a compute-only pass could not get a pipeline, its target holds no data. Skip any pass
  // that samples it rather than compositing an empty or undefined texture.
  if (!m_failedComputeTargets.empty()) {
    for (const TextureInput& input : pass.inputs) {
      const size_t colon = input.source.find(':');
      const std::string target = colon == std::string::npos
          ? input.source : input.source.substr(0, colon);
      if (m_failedComputeTargets.count(target)) {
        T8_LOG_INFO("[RenderGraph] Skipping pass '%s': input '%s' has no compute output",
                    pass.name.c_str(), input.source.c_str());
        return;
      }
    }
  }
  ScopedPrimaryCameraOverride cameraScope(props);
#if T850_ENABLE_PROFILING
  ProfileScopeGuard profilePass(t850::g_profiler, node.profileScope);
  RuntimeTelemetry::ScopedTimer telemetryPass(node.telemetryScope);
  RuntimeTelemetry::DrawCounterScope passWork(node.drawCounter, node.indexCounter);
#endif
  T8_TELEMETRY_ADD("render.pass.count", 1.0);
  const bool shadowsEnabled = props.ToogleShadow != 0;
  const bool ssaoEnabled = props.ToogleSSAO != 0;

  const auto mayDrawMesh = [&](int meshIndex, ShaderKey signature) {
    return meshes && meshIndex >= 0 && meshIndex < meshCount && meshes[meshIndex].Visible &&
      meshes[meshIndex].pBase && meshes[meshIndex].pBase->MayDrawInPass(signature.getPass());
  };

  auto shouldSkipTextureInput = [&](const TextureInput& input) -> bool {
    if (!shadowsEnabled && input.source == "DepthPass:DEPTH") {
      return true;
    }
    if (pass.name == "Shadow Accumulation" && !ssaoEnabled && input.source == "GBuffer:COLOR3") {
      return true;
    }
    if (!ssaoEnabled && input.source == "@ssao_noise") {
      return true;
    }
    if (!shadowsEnabled && !ssaoEnabled && input.source.rfind("ShadowAccum:", 0) == 0) {
      return true;
    }
    return false;
  };

  auto clearTextureSlot = [](PrimitiveInst& primitive, int slot) {
    if (slot >= 0 && slot < MaxPrimitiveTextures) {
      primitive.SetTexture(nullptr, slot);
    }
  };

  // Pre-pass state changes
  int ds = ResolveDepthStencilState(pass.state.depth_stencil);
  if (ds >= 0) driver->SetDepthStencilState(static_cast<BaseDriver::DepthStencilStates>(ds));

  int cf = ResolveCullFace(pass.state.cull_face);
  if (cf >= 0) driver->SetCullFace(static_cast<BaseDriver::FaceCulling>(cf));

  int bs = ResolveBlendState(pass.state.blend);
  if (bs >= 0) driver->SetBlendState(static_cast<BaseDriver::BlendStates>(bs));

  const auto applyPostState = [&]() {
    int postDs = ResolveDepthStencilState(pass.post_state.depth_stencil);
    if (postDs >= 0)
      driver->SetDepthStencilState(static_cast<BaseDriver::DepthStencilStates>(postDs));

    int postCf = ResolveCullFace(pass.post_state.cull_face);
    if (postCf >= 0)
      driver->SetCullFace(static_cast<BaseDriver::FaceCulling>(postCf));

    int postBs = ResolveBlendState(pass.post_state.blend);
    if (postBs >= 0)
      driver->SetBlendState(static_cast<BaseDriver::BlendStates>(postBs));
  };

  // Camera selection: generated shadow passes use their dedicated cascade camera.
  if (ResolvePassKind(pass.kind) == RenderPassKind::ShadowDepth &&
      pass.shadow_projection_index >= 0 &&
      pass.shadow_view_index >= 0 &&
      pass.shadow_projection_index < static_cast<int>(props.Shadows.projections.size())) {
    auto& projection = props.Shadows.projections[pass.shadow_projection_index];
    if (pass.shadow_view_index < projection.viewCount) {
      props.SetPrimaryCamera(&projection.views[pass.shadow_view_index].camera);
    }
  } else if (pass.camera == "light" && lightCam) {
    props.SetPrimaryCamera(lightCam);
  } else if (pass.camera == "main" && mainCam) {
    props.SetPrimaryCamera(mainCam);
  }

  // Active light camera
  if (pass.active_light_camera >= 0) {
    props.ActiveLightCamera = pass.active_light_camera;
  }

  // Gauss kernel selection
  if (pass.gauss_kernel >= 0) {
    props.ActiveGaussKernel = pass.gauss_kernel;
  }

  if (pass.execution == "compute_if_supported" &&
      m_computePipelines.find(node.index) != m_computePipelines.end()) {
    if (ExecuteComputePass(node, driver, props, &envMaps)) {
      applyPostState();
      return;
    }
    T8_LOG_ERROR("[RenderGraph] Pass '%s' compute dispatch failed; using graphics fallback",
                 pass.name.c_str());
  }

  // Cubemap loop pass
  BaseRT* cubeRT = rtAt(node.rt_handle);
  if (pass.cube_faces > 0 && cubeRT) {
    driver->PushRT(node.rt_handle);

    // Clear all faces first
    for (int face = 0; face < pass.cube_faces; face++) {
      cubeRT->ChangeCubeDepthTexture(face);
      driver->Clear();
    }

    // Draw each face
    for (int face = 0; face < pass.cube_faces; face++) {
      if (pass.per_face_camera == "omni" && omniCams) {
        props.SetPrimaryCamera(&omniCams[face]);
      }
      cubeRT->ChangeCubeDepthTexture(face);

      // Phase C step 3: open a pass-scoped state tracker so the
      // per-RenderMesh state (IBL textures, EnvMap, IB pool, shader)
      // dedupes across the multiple mesh draws in this pass.
      MeshDrawStateTracker::Get().Begin();
      for (const auto& draw : pass.draws) {
        ShaderKey sig = ResolveSignature(draw.signature);
        for (const auto& extraSig : draw.extra_signatures) {
          ShaderKey extra = ResolveSignature(extraSig);
          sig.bits |= extra.bits;
        }

        for (int mi : draw.mesh_indices) {
          if (mi < meshCount && meshes[mi].AllowsPass(sig.getPass())) {
            meshes[mi].SetGlobalKey(sig);
            meshes[mi].Draw();
            ShaderKey fwd(0); fwd.setPass(PassType::FORWARD);
            meshes[mi].SetGlobalKey(fwd);
          }
        }
      }
      MeshDrawStateTracker::Get().End();
    }

    driver->PopRT();

    // Restore camera after cubemap faces
    if (pass.per_face_camera == "omni" && mainCam) {
      props.SetPrimaryCamera(mainCam);
    }
  }
  else {
    // Standard pass: push RT, bind textures, draw, pop

    // Push RT (if we have a target and push is enabled)
    const bool finalOutputPass = node.rt_handle < 0 && finalOutputRT >= 0;
    if (finalOutputPass && pass.push) {
      driver->PushRT(finalOutputRT);
    } else if (node.rt_handle >= 0 && pass.push) {
      driver->PushRT(node.rt_handle);
    } else if (node.rt_handle >= 0 && !pass.push && driver->CurrentRT != node.rt_handle) {
      driver->PushRTLoad(node.rt_handle);
    } else if (node.rt_handle < 0 && !finalOutputPass && driver->IsOffscreenEnabled() && !driver->IsCurrentOffscreenTarget()) {
      driver->BindOffscreenTarget(false);
    }

    if (pass.clear) {
      driver->ClearWithColor(pass.clear_color[0], pass.clear_color[1],
                             pass.clear_color[2], pass.clear_color[3]);
    }

    // Per-pass viewport/scissor (generated shadow tiles).
    if (pass.viewport[2] > 0 && pass.viewport[3] > 0) {
      driver->SetViewport((float)pass.viewport[0], (float)pass.viewport[1],
                          (float)pass.viewport[2], (float)pass.viewport[3]);
      driver->SetScissorRect(pass.viewport[0], pass.viewport[1],
                             pass.viewport[2], pass.viewport[3]);
    } else if (BaseRT* target = rtAt(node.rt_handle)) {
      // Reset to the full target viewport for non-tile passes.
      const int tw = target->w;
      const int th = target->h;
      driver->SetViewport(0.0f, 0.0f, (float)tw, (float)th);
      driver->SetScissorRect(0, 0, tw, th);
    } else if (finalOutputPass && finalOutputRT >= 0 && rtAt(finalOutputRT)) {
      BaseRT* target = rtAt(finalOutputRT);
      const int tw = target->w;
      const int th = target->h;
      driver->SetViewport(0.0f, 0.0f, (float)tw, (float)th);
      driver->SetScissorRect(0, 0, tw, th);
    } else {
      // Default-output passes must not inherit a viewport from the previous RT.
      driver->SetViewport(0.0f, 0.0f, (float)driver->width, (float)driver->height);
      driver->SetScissorRect(0, 0, driver->width, driver->height);
    }

    const auto finishGraphicsPass = [&]() {
      const bool didPush = ((node.rt_handle >= 0 || finalOutputPass) && pass.push);
      const bool inheritedRT = (!pass.push && node.rt_handle >= 0);
      if (pass.pop && (didPush || inheritedRT)) driver->PopRT();
    };
    bool hasDrawWork = false;
    for (const auto& draw : pass.draws) {
      if (draw.type != "mesh") { hasDrawWork = true; break; }
      ShaderKey signature = ResolveSignature(draw.signature);
      for (const auto& extra : draw.extra_signatures) signature.bits |= ResolveSignature(extra).bits;
      if (draw.mesh_indices.empty()) {
        for (int meshIndex = 0; meshIndex < meshCount && !hasDrawWork; ++meshIndex)
          hasDrawWork = mayDrawMesh(meshIndex, signature);
      } else {
        for (const int meshIndex : draw.mesh_indices) {
          if (mayDrawMesh(meshIndex, signature)) { hasDrawWork = true; break; }
        }
      }
      if (hasDrawWork) break;
    }
    if (!hasDrawWork) {
      T8_TELEMETRY_ADD("render.pass.empty_mesh_work", 1);
      finishGraphicsPass();
      applyPostState();
      return;
    }

    for (int slot = 0; slot < MaxPrimitiveTextures; ++slot) {
      clearTextureSlot(quads[0], slot);
    }
    quads[0].SetEnvironmentMap(nullptr);

    std::array<Texture*, MaxPrimitiveTextures> meshInputTextures{};
    std::array<bool, MaxPrimitiveTextures> meshInputSlots{};
    // Bind input textures
    for (const auto& input : pass.inputs) {
      if (shouldSkipTextureInput(input)) {
        clearTextureSlot(quads[0], input.slot);
        if (input.slot >= 0 && input.slot < MaxPrimitiveTextures) {
          meshInputSlots[input.slot] = true;
          meshInputTextures[input.slot] = nullptr;
        }
        continue;
      }

      auto resolved = ResolveTextureInput(input.source);

      if (resolved.is_builtin) {
        if (resolved.builtin == "@ssao_noise") {
          quads[0].SetTexture(props.SSAOKernel.NoiseTex, input.slot);
        }
        // Other built-ins can be added here
      } else if (resolved.rt_handle >= 0) {
        Texture* tex = driver->GetRTTexture(resolved.rt_handle, resolved.attachment);
        quads[0].SetTexture(tex, input.slot);
        if (input.slot >= 0 && input.slot < MaxPrimitiveTextures) {
          meshInputSlots[input.slot] = true;
          meshInputTextures[input.slot] = tex;
        }
      }
    }

    auto textureOrNull = [&](int textureIndex) -> Texture* {
      return textureIndex >= 0 ? driver->GetTexture(textureIndex) : nullptr;
    };

    std::array<Texture*, 7> environmentTextures{};
    const auto refreshEnvironmentTextures = [&]() {
      if (!pass.bind_environment_map) return;
      const int charlieIndex = envMaps.CharlieIBL >= 0 ? envMaps.CharlieIBL : (envMaps.SpecularIBL >= 0 ? envMaps.SpecularIBL : envMaps.Sky);
      environmentTextures = {textureOrNull(envMaps.Sky),
        textureOrNull(envMaps.DiffuseIBL >= 0 ? envMaps.DiffuseIBL : envMaps.Sky),
        textureOrNull(envMaps.SpecularIBL >= 0 ? envMaps.SpecularIBL : envMaps.Sky),
        textureOrNull(envMaps.BrdfLUT), textureOrNull(charlieIndex),
        textureOrNull(envMaps.CharlieLUT), textureOrNull(envMaps.SheenELUT)};
    };
    refreshEnvironmentTextures();
    auto bindEnvironmentResources = [&](PrimitiveInst& primitive) {
      primitive.SetEnvironmentMap(environmentTextures[0]);
      primitive.SetTexture(environmentTextures[1], EnvironmentTextureSlot::DiffuseIBL);
      primitive.SetTexture(environmentTextures[2], EnvironmentTextureSlot::SpecularIBL);
      primitive.SetTexture(environmentTextures[3], EnvironmentTextureSlot::BrdfLUT);
      primitive.SetTexture(environmentTextures[4], EnvironmentTextureSlot::CharlieIBL);
      primitive.SetTexture(environmentTextures[5], EnvironmentTextureSlot::CharlieLUT);
      primitive.SetTexture(environmentTextures[6], EnvironmentTextureSlot::SheenELUT);
    };

    auto clearEnvironmentResources = [](PrimitiveInst& primitive) {
      primitive.SetEnvironmentMap(nullptr);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::DiffuseIBL);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::SpecularIBL);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::BrdfLUT);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::CharlieIBL);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::CharlieLUT);
      primitive.SetTexture(nullptr, EnvironmentTextureSlot::SheenELUT);
    };

    if (pass.bind_environment_map) {
      bindEnvironmentResources(quads[0]);
    } else {
      clearEnvironmentResources(quads[0]);
    }

    bool meshResourcesDirty = false;
    auto bindMeshPassResources = [&](PrimitiveInst& mesh) {
      if (meshResourcesDirty) {
        meshInputSlots.fill(false);
        for (const auto& input : pass.inputs) {
          if (input.slot < 0 || input.slot >= MaxPrimitiveTextures) continue;
          if (shouldSkipTextureInput(input)) {
            meshInputSlots[input.slot] = true;
            meshInputTextures[input.slot] = nullptr;
          } else {
            const auto resolved = ResolveTextureInput(input.source);
            if (!resolved.is_builtin && resolved.rt_handle >= 0) {
              meshInputSlots[input.slot] = true;
              meshInputTextures[input.slot] = driver->GetRTTexture(resolved.rt_handle, resolved.attachment);
            }
          }
        }
        refreshEnvironmentTextures();
        meshResourcesDirty = false;
      }
      // Material maps are persistent instance state (slots 0-6 and 8).
      // Only clear the transient mesh-pass inputs before rebinding them.
      clearTextureSlot(mesh, 7);  // scene depth
      clearTextureSlot(mesh, 9);  // scene color
      mesh.SetEnvironmentMap(nullptr);

      for (int slot = 0; slot < MaxPrimitiveTextures; ++slot) {
        if (meshInputSlots[slot]) mesh.SetTexture(meshInputTextures[slot], slot);
      }
      if (pass.bind_environment_map) {
        bindEnvironmentResources(mesh);
      } else {
        clearEnvironmentResources(mesh);
      }
    };

    // Execute draw commands
    // Phase C step 3: bracket the multi-mesh draw section with a
    // pass-scoped state tracker.
    bool meshTrackerOpened = false;
    auto openMeshTracker = [&]() {
      if (!meshTrackerOpened) {
        MeshDrawStateTracker::Get().Begin();
        meshTrackerOpened = true;
      }
    };
    for (const auto& draw : pass.draws) {
      if (draw.type == "callback") {
        if (meshTrackerOpened) { MeshDrawStateTracker::Get().End(); meshTrackerOpened = false; }
        if (customDraw && !draw.callback.empty())
          customDraw(draw.callback);
        meshResourcesDirty = true;
        continue;
      }

      ShaderKey sig = ResolveSignature(draw.signature);
      for (const auto& extraSig : draw.extra_signatures) {
        ShaderKey extra = ResolveSignature(extraSig);
        sig.bits |= extra.bits;
      }

      if (draw.type == "mesh") {
        openMeshTracker();
        if (draw.mesh_indices.empty()) {
          // Empty array = draw ALL meshes
          for (int mi = 0; mi < meshCount; ++mi) {
            if (!mayDrawMesh(mi, sig)) continue;
            bindMeshPassResources(meshes[mi]);
            if (!meshes[mi].AllowsPass(sig.getPass())) continue;
            meshes[mi].SetGlobalKey(sig);
            meshes[mi].Draw();
            ShaderKey fwd(0); fwd.setPass(PassType::FORWARD);
            meshes[mi].SetGlobalKey(fwd);
          }
        } else {
          for (int mi : draw.mesh_indices) {
            if (!mayDrawMesh(mi, sig)) continue;
            bindMeshPassResources(meshes[mi]);
            if (!meshes[mi].AllowsPass(sig.getPass())) continue;
            meshes[mi].SetGlobalKey(sig);
            meshes[mi].Draw();
            ShaderKey fwd(0); fwd.setPass(PassType::FORWARD);
            meshes[mi].SetGlobalKey(fwd);
          }
        }
      }
      else if (draw.type == "final_quad") {
        // Quad draws have a different binding model — close the
        // mesh tracker scope before non-mesh work to avoid
        // contaminating its assumptions.
        if (meshTrackerOpened) { MeshDrawStateTracker::Get().End(); meshTrackerOpened = false; }
        driver->SetDepthStencilState(BaseDriver::DepthStencilStates::NONE);
        for (const auto& input : pass.inputs) {
          if (shouldSkipTextureInput(input)) {
            clearTextureSlot(quads[0], input.slot);
            continue;
          }

          auto resolved = ResolveTextureInput(input.source);
          if (!resolved.is_builtin && resolved.rt_handle >= 0) {
            quads[0].SetTexture(driver->GetRTTexture(resolved.rt_handle, resolved.attachment), input.slot);
          }
        }
        quads[0].SetGlobalKey(sig);
        quads[0].Draw();
      }
      else {
        // fullscreen_quad (default)
        driver->SetDepthStencilState(BaseDriver::DepthStencilStates::NONE);
        quads[0].SetGlobalKey(sig);
        quads[0].Draw();
      }
    }
    if (meshTrackerOpened) { MeshDrawStateTracker::Get().End(); meshTrackerOpened = false; }

    // Pop RT
    finishGraphicsPass();
  }

  // Post-pass state restoration
  applyPostState();
}

} // namespace t850
