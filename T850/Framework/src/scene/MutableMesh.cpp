#include <pch.h>

#include <scene/MutableMesh.h>

#include <core/EngineContext.h>
#include <debug/RuntimeTelemetry.h>
#include <scene/RenderQueue.h>
#include <utils/Log.h>
#include <utils/Utils.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>

namespace t850 {
namespace {

void SetIdentityUVTransforms(RenderMesh::MeshMaterialCBuffer& constants) {
  const XVECTOR3 row0(1.0f, 0.0f, 0.0f, 0.0f);
  const XVECTOR3 row1(0.0f, 1.0f, 0.0f, 0.0f);
  constants.BaseColorUVTransform0 = row0;
  constants.BaseColorUVTransform1 = row1;
  constants.NormalUVTransform0 = row0;
  constants.NormalUVTransform1 = row1;
  constants.MetallicUVTransform0 = row0;
  constants.MetallicUVTransform1 = row1;
  constants.EmissiveUVTransform0 = row0;
  constants.EmissiveUVTransform1 = row1;
  constants.SheenColorUVTransform0 = row0;
  constants.SheenColorUVTransform1 = row1;
  constants.SheenRoughnessUVTransform0 = row0;
  constants.SheenRoughnessUVTransform1 = row1;
  constants.ClearcoatUVTransform0 = row0;
  constants.ClearcoatUVTransform1 = row1;
  constants.ClearcoatRoughnessUVTransform0 = row0;
  constants.ClearcoatRoughnessUVTransform1 = row1;
  constants.OcclusionUVTransform0 = row0;
  constants.OcclusionUVTransform1 = row1;
  constants.SpecularFactorUVTransform0 = row0;
  constants.SpecularFactorUVTransform1 = row1;
  constants.SpecularColorUVTransform0 = row0;
  constants.SpecularColorUVTransform1 = row1;
  constants.TransmissionUVTransform0 = row0;
  constants.TransmissionUVTransform1 = row1;
  constants.LightmapUVTransform0 = row0;
  constants.LightmapUVTransform1 = row1;
}

void CopyInstance(RenderMesh::CBuffer& combined, const RenderMesh::MeshInstanceCBuffer& instance) {
  combined.WVP = instance.WVP;
  combined.World = instance.World;
  combined.WorldView = instance.WorldView;
  combined.TimeParams = instance.TimeParams;
}

void CopyFrame(RenderMesh::CBuffer& combined, const RenderMesh::MeshFrameCBuffer& frame) {
  combined.Light0Pos = frame.Light0Pos;
  combined.Light0Col = frame.Light0Col;
  combined.CameraPos = frame.CameraPos;
  combined.CameraInfo = frame.CameraInfo;
  combined.ParallaxSettings = frame.ParallaxSettings;
  combined.ParallaxShadowSettings = frame.ParallaxShadowSettings;
  combined.Light0Dir = frame.Light0Dir;
  for (int index = 0; index < 128; ++index) {
    combined.LightPositions[index] = frame.LightPositions[index];
    combined.LightColors[index] = frame.LightColors[index];
  }
  for (int index = 0; index < 32; ++index) combined.LightRadius[index] = frame.LightRadius[index];
  combined.CameraVP = frame.CameraVP;
}

void CopyMaterial(RenderMesh::CBuffer& combined, const RenderMesh::MeshMaterialCBuffer& material) {
  combined.AmbientColor = material.AmbientColor;
  combined.DiffuseColor = material.DiffuseColor;
  combined.SpecularColor = material.SpecularColor;
  combined.PBRParams = material.PBRParams;
  combined.Intensities = material.Intensities;
  combined.EmissiveColor = material.EmissiveColor;
  combined.AlphaParams = material.AlphaParams;
  combined.ForwardParams = material.ForwardParams;
  combined.TexCoordSets = material.TexCoordSets;
  combined.MaterialParams = material.MaterialParams;
  combined.MaterialParams2 = material.MaterialParams2;
  combined.MaterialParams3 = material.MaterialParams3;
  combined.MaterialParams4 = material.MaterialParams4;
  combined.MaterialParams5 = material.MaterialParams5;
  combined.MaterialParams6 = material.MaterialParams6;
  combined.MaterialParams7 = material.MaterialParams7;
  combined.MaterialParams8 = material.MaterialParams8;
  combined.MaterialParams9 = material.MaterialParams9;
  combined.BaseColorUVTransform0 = material.BaseColorUVTransform0;
  combined.BaseColorUVTransform1 = material.BaseColorUVTransform1;
  combined.NormalUVTransform0 = material.NormalUVTransform0;
  combined.NormalUVTransform1 = material.NormalUVTransform1;
  combined.MetallicUVTransform0 = material.MetallicUVTransform0;
  combined.MetallicUVTransform1 = material.MetallicUVTransform1;
  combined.EmissiveUVTransform0 = material.EmissiveUVTransform0;
  combined.EmissiveUVTransform1 = material.EmissiveUVTransform1;
  combined.SheenColorUVTransform0 = material.SheenColorUVTransform0;
  combined.SheenColorUVTransform1 = material.SheenColorUVTransform1;
  combined.SheenRoughnessUVTransform0 = material.SheenRoughnessUVTransform0;
  combined.SheenRoughnessUVTransform1 = material.SheenRoughnessUVTransform1;
  combined.ClearcoatUVTransform0 = material.ClearcoatUVTransform0;
  combined.ClearcoatUVTransform1 = material.ClearcoatUVTransform1;
  combined.ClearcoatRoughnessUVTransform0 = material.ClearcoatRoughnessUVTransform0;
  combined.ClearcoatRoughnessUVTransform1 = material.ClearcoatRoughnessUVTransform1;
  combined.OcclusionUVTransform0 = material.OcclusionUVTransform0;
  combined.OcclusionUVTransform1 = material.OcclusionUVTransform1;
  combined.SpecularFactorUVTransform0 = material.SpecularFactorUVTransform0;
  combined.SpecularFactorUVTransform1 = material.SpecularFactorUVTransform1;
  combined.SpecularColorUVTransform0 = material.SpecularColorUVTransform0;
  combined.SpecularColorUVTransform1 = material.SpecularColorUVTransform1;
  combined.TransmissionUVTransform0 = material.TransmissionUVTransform0;
  combined.TransmissionUVTransform1 = material.TransmissionUVTransform1;
  combined.LightmapUVTransform0 = material.LightmapUVTransform0;
  combined.LightmapUVTransform1 = material.LightmapUVTransform1;
  combined.WaterParams = material.WaterParams;
}

bool DrawsInPass(MutableMeshAlphaMode alphaMode, uint8_t pass, bool forwardDrawsAll = false) {
  if (pass == PassType::FORWARD || pass == PassType::NONE)
    return forwardDrawsAll || alphaMode == MutableMeshAlphaMode::Blend;
  if (pass == PassType::GBUFFER || pass == PassType::SHADOW_MAP || pass == PassType::RADIAL_DEPTH) {
    return alphaMode != MutableMeshAlphaMode::Blend;
  }
  return false;
}

} // namespace

MutableMesh::MutableMesh() {
  m_transform.Identity();
}

MutableMesh::~MutableMesh() {
  Destroy();
}

void MutableMesh::Load(const char* path) {
  T8_LOG_ERROR("[MutableMesh] File loading is unsupported%s%s", path ? ": " : "", path ? path : "");
}

void MutableMesh::Create() {
  if (m_created) return;
  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  if (!context.device || !context.driver) {
    T8_LOG_ERROR("[MutableMesh] Create requires an initialized engine context");
    return;
  }

  BufferDesc desc;
  desc.usage = BufferUsage::DEFAULT;
  desc.byteWidth = sizeof(RenderMesh::CBuffer);
  m_combinedCB = static_cast<ConstantBuffer*>(context.device->CreateBuffer(BufferType::CONSTANT, desc));
  desc.byteWidth = sizeof(RenderMesh::MeshFrameCBuffer);
  m_frameCB = static_cast<ConstantBuffer*>(context.device->CreateBuffer(BufferType::CONSTANT, desc));
  desc.byteWidth = sizeof(RenderMesh::MeshInstanceCBuffer);
  m_instanceCB = static_cast<ConstantBuffer*>(context.device->CreateBuffer(BufferType::CONSTANT, desc));
  desc.byteWidth = sizeof(RenderMesh::MeshMaterialCBuffer);
  m_materialCB = static_cast<ConstantBuffer*>(context.device->CreateBuffer(BufferType::CONSTANT, desc));

  char* vertexSource = nullptr;
  char* fragmentSource = nullptr;
  if (context.driver->UsesGLSL()) {
    vertexSource = file2string("Shaders/VS_Mesh.glsl");
    fragmentSource = file2string("Shaders/FS_Mesh.glsl");
    m_vertexShaderName = "VS_Mesh.glsl";
    m_fragmentShaderName = "FS_Mesh.glsl";
  } else {
    vertexSource = file2string("Shaders/VS_Mesh.hlsl");
    fragmentSource = file2string("Shaders/FS_Mesh.hlsl");
    m_vertexShaderName = "VS_Mesh.hlsl";
    m_fragmentShaderName = "FS_Mesh.hlsl";
  }
  if (vertexSource && fragmentSource) {
    m_vertexShaderSource = vertexSource;
    m_fragmentShaderSource = fragmentSource;
  }
  free(vertexSource);
  free(fragmentSource);
  m_shaderFamily = BaseDriver::IdentifyShaderFamily(
      m_vertexShaderSource, m_fragmentShaderSource, m_vertexShaderName, m_fragmentShaderName);

  m_created = m_combinedCB && m_frameCB && m_instanceCB && m_materialCB &&
      !m_vertexShaderSource.empty() && !m_fragmentShaderSource.empty();
  if (!m_created) T8_LOG_ERROR("[MutableMesh] Failed to create constant buffers or load shaders");
}

bool MutableMesh::CompileShaders() {
  if (m_shadersCompiled) return true;
  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  if (!m_created || !context.driver) return false;

  const uint64_t layouts[] = {
      ShaderKey::HAS_NORMALS | ShaderKey::HAS_TEXCOORD0,
      ShaderKey::HAS_NORMALS | ShaderKey::HAS_TEXCOORD0 | ShaderKey::DIFFUSE_MAP};
  const uint8_t passes[] = {PassType::FORWARD, PassType::GBUFFER, PassType::SHADOW_MAP, PassType::RADIAL_DEPTH};
  for (uint64_t layout : layouts) {
    for (uint8_t pass : passes) {
      // Materials can change at run time, so keep both alpha-test variants for every
      // pass. Deferred graphs draw only BLEND in FORWARD, but direct forward fallbacks
      // (forwardDrawsAll) also draw OPAQUE and MASK materials there.
      for (int variant = 0; variant < 2; ++variant) {
        ShaderKey key(layout);
        key.setPass(pass);
        if (variant != 0) key.bits |= ShaderKey::NO_ALPHA_TEST;
        context.driver->CreateShader(
            m_vertexShaderSource, m_fragmentShaderSource, key, m_vertexShaderName, m_fragmentShaderName);
        if (!context.driver->GetShader(key, m_shaderFamily)) return false;
      }
    }
  }
  m_shadersCompiled = true;
  return true;
}

bool MutableMesh::ReplaceSnapshot(MutableMeshSnapshot snapshot, std::string* error,
                                  bool retainCpuGeometry) {
  T8_CPU_WORK("gpu.upload_batch");
  T8_UPLOAD_SOURCE(RuntimeTelemetry::UploadSource::Streaming);
  if (!m_created) Create();
  if (!m_created || !CompileShaders()) {
    if (error) *error = "mutable mesh GPU resources are unavailable";
    return false;
  }
  if (!ValidateMutableMeshSnapshot(snapshot, error)) return false;
  if (Ready() && snapshot.version < m_snapshot.version) {
    if (error) *error = "mutable mesh snapshot is older than the committed version";
    return false;
  }

  if (snapshot.Empty()) {
    RetireGeometryBuffers();
    m_snapshot = std::move(snapshot);
    m_vertexCount = 0;
    m_indexCount = 0;
    ++m_geometryRevision;
    return true;
  }

  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  struct UploadBatchGuard {
    BaseDriver* driver = nullptr;
    ~UploadBatchGuard() { if (driver) driver->EndResourceUploadBatch(); }
  } uploadBatchGuard{context.driver};
  context.driver->BeginResourceUploadBatch();
  // The new geometry buffers are not owned by this mesh until the tail of this function.
  // A LoadingCancelled thrown out of CreateTexture below must retire them, not leak them.
  struct PendingGeometryGuard {
    BaseDriver* driver = nullptr;
    VertexBuffer* vertexBuffer = nullptr;
    IndexBuffer* indexBuffer = nullptr;
    ~PendingGeometryGuard() {
      if (!driver) return;
      if (vertexBuffer) driver->RetireBuffer(vertexBuffer);
      if (indexBuffer) driver->RetireBuffer(indexBuffer);
    }
    void Release() { vertexBuffer = nullptr; indexBuffer = nullptr; }
  } pendingGeometry{context.driver};
  BufferDesc vertexDesc;
  vertexDesc.byteWidth = static_cast<int>(snapshot.vertices.size() * sizeof(MutableMeshVertex));
  vertexDesc.usage = BufferUsage::DEFAULT;
  VertexBuffer* newVertexBuffer = static_cast<VertexBuffer*>(context.device->CreateBuffer(
      BufferType::VERTEX, vertexDesc, snapshot.vertices.data()));
  pendingGeometry.vertexBuffer = newVertexBuffer;
  BufferDesc indexDesc;
  indexDesc.byteWidth = static_cast<int>(snapshot.indices.size() * sizeof(uint32_t));
  indexDesc.usage = BufferUsage::DEFAULT;
  IndexBuffer* newIndexBuffer = static_cast<IndexBuffer*>(context.device->CreateBuffer(
      BufferType::INDEX, indexDesc, snapshot.indices.data()));
  pendingGeometry.indexBuffer = newIndexBuffer;
  context.driver->EndResourceUploadBatch();
  uploadBatchGuard.driver = nullptr;
  if (!newVertexBuffer || !newIndexBuffer) {
    if (error) *error = "mutable mesh buffer creation failed";
    return false;
  }

  std::vector<Texture*> materialTextures(snapshot.materials.size(), nullptr);
  for (size_t index = 0; index < snapshot.materials.size(); ++index) {
    const auto& material = snapshot.materials[index];
    if (material.baseColorTexture.empty()) continue;
    std::string texturePath = material.baseColorTexture;
    if (texturePath.starts_with("Textures/")) texturePath.erase(0, 9);
    const int textureId = context.driver->CreateTexture(texturePath);
    if (textureId < 0) {
      if (error) *error = "Cannot load terrain material texture: " + material.baseColorTexture;
      return false;
    }
    materialTextures[index] = context.driver->GetTexture(textureId);
  }
  RetireGeometryBuffers();
  m_materialTextures = std::move(materialTextures);
  m_vertexBuffer = newVertexBuffer;
  m_indexBuffer = newIndexBuffer;
  pendingGeometry.Release();
  m_vertexCount = snapshot.vertices.size();
  m_indexCount = snapshot.indices.size();
  m_snapshot = std::move(snapshot);
  ++m_geometryRevision;
  if (!retainCpuGeometry) {
    std::vector<MutableMeshVertex>().swap(m_snapshot.vertices);
    std::vector<uint32_t>().swap(m_snapshot.indices);
    std::vector<char>().swap(m_vertexBuffer->sysMemCpy);
    std::vector<char>().swap(m_indexBuffer->sysMemCpy);
  }
  T8_TELEMETRY_ADD("render.mutable_mesh.commits", 1.0);
  T8_TELEMETRY_ADD("render.mutable_mesh.upload_bytes",
      static_cast<double>(vertexDesc.byteWidth + indexDesc.byteWidth));
  return true;
}

void MutableMesh::Transform(float* transform) {
  if (transform) std::memcpy(&m_transform.m[0][0], transform, sizeof(m_transform.m));
}

void MutableMesh::FillMaterialConstants(
    const MutableMeshMaterial& material, RenderMesh::MeshMaterialCBuffer& constants) const {
  constants = RenderMesh::MeshMaterialCBuffer{};
  constants.AmbientColor = pScProp ? pScProp->AmbientColor : XVECTOR3(0.1f, 0.1f, 0.1f, 1.0f);
  constants.DiffuseColor = material.baseColor;
  constants.SpecularColor = XVECTOR3(0.04f, 0.04f, 0.04f, 1.0f);
  constants.PBRParams = XVECTOR3(material.metallic, material.roughness, 0.0f, 0.0f);
  constants.Intensities = XVECTOR3(1.0f, 1.0f, 1.0f, 1.0f);
  constants.EmissiveColor = material.emissiveColor;
  constants.AlphaParams = XVECTOR3(
      static_cast<float>(material.alphaMode), material.alphaCutoff,
      material.doubleSided ? 1.0f : 0.0f, 0.0f);
  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  constants.ForwardParams = XVECTOR3(
      context.driver ? static_cast<float>(context.driver->width) : 1.0f,
      context.driver ? static_cast<float>(context.driver->height) : 1.0f,
      Textures[7] ? 1.0f : 0.0f, 1.5f);
  constants.MaterialParams = XVECTOR3(0.0f, 0.0f, 0.0f, 1.0f);
  constants.MaterialParams2 = XVECTOR3(0.0f, 0.0f, Textures[9] ? 1.0f : 0.0f, 0.0f);
  constants.MaterialParams9 = XVECTOR3(0.0f, 1.0f, 0.0f, 1.0f);
  SetIdentityUVTransforms(constants);
}

bool MutableMesh::MayDrawInPass(uint8_t pass) const {
  return Ready() && std::any_of(m_snapshot.sections.begin(), m_snapshot.sections.end(), [&](const auto& section) {
    return DrawsInPass(m_snapshot.materials[section.materialIndex].alphaMode, pass, m_forwardPassDrawsAll);
  });
}

void MutableMesh::Draw(float* transform, float* viewProjection) {
  (void)viewProjection;
  T8_TELEMETRY_ADD("render.mutable_mesh.draw.calls", 1);
  if (transform) Transform(transform);
  if (!Ready() || !pScProp) return;
  const uint8_t pass = gKey.getPass();
  const bool forwardDrawsAll = m_forwardPassDrawsAll &&
      (pass == PassType::FORWARD || pass == PassType::NONE);
  if (!MayDrawInPass(pass)) {
    T8_TELEMETRY_ADD("render.mutable_mesh.empty_pass", 1.0);
    return;
  }
  Camera* camera = pScProp->GetPrimaryCamera();
  if (!camera) return;

  if (pScProp->FrustumCullingEnabled) {
    RenderMesh::AABB bounds;
    bounds.min = m_snapshot.localBounds.vMin;
    bounds.max = m_snapshot.localBounds.vMax;
    XVECTOR3 planes[6];
    MeshDrawStateTracker::Get().GetFrustumPlanes(camera->VP, planes);
    if (RenderMesh::ClassifyAABBFrustum(bounds, m_transform, planes) == RenderMesh::FrustumResult::Outside) {
      T8_TELEMETRY_ADD("render.mutable_mesh.culled", 1.0);
      return;
    }
  }

  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  if (!context.driver || !context.deviceContext) return;
  RenderMesh::MeshInstanceCBuffer instance;
  instance.World = m_transform;
  instance.WVP = m_transform * camera->VP;
  instance.WorldView = m_transform * camera->View;

  MeshDrawStateTracker& tracker = MeshDrawStateTracker::Get();
  const bool ownsScope = !tracker.InScope();
  if (ownsScope) tracker.Begin();
  const bool usesGLSL = context.driver->UsesGLSL();
  const float parallax[8] = {};
  RenderMesh::MeshFrameCBuffer frame;
  RenderMesh::SharedFrameConstants* sharedFrame = nullptr;
  if (!usesGLSL) {
    bool fill = false;
    sharedFrame = RenderMesh::SharedFrameConstants::Acquire(
        context.device, RenderMesh::SharedFrameConstants::Kind::Mutable,
        *camera, *pScProp, parallax, fill);
    if (sharedFrame) {
      if (fill) {
        RenderMesh::FillSharedFrameConstants(RenderMesh::SharedFrameConstants::Kind::Mutable,
                                             *camera, *pScProp, parallax, sharedFrame->data);
        sharedFrame->Commit(*context.deviceContext);
      }
    } else {
      RenderMesh::FillSharedFrameConstants(RenderMesh::SharedFrameConstants::Kind::Mutable,
                                           *camera, *pScProp, parallax, frame);
    }
  } else {
    RenderMesh::FillSharedFrameConstants(RenderMesh::SharedFrameConstants::Kind::Mutable,
                                         *camera, *pScProp, parallax, frame);
  }
  tracker.BindIndexedGeometry(
      *context.deviceContext, m_vertexBuffer, sizeof(MutableMeshVertex), 0,
      m_indexBuffer, IndexBufferFormat::R32, Topology::TRIANLE_LIST);

  for (const MutableMeshSection& section : m_snapshot.sections) {
    const MutableMeshMaterial& material = m_snapshot.materials[section.materialIndex];
    if (!DrawsInPass(material.alphaMode, pass, m_forwardPassDrawsAll)) continue;
    ShaderKey key(ShaderKey::HAS_NORMALS | ShaderKey::HAS_TEXCOORD0);
    Texture* baseColor = section.materialIndex < m_materialTextures.size() && m_materialTextures[section.materialIndex]
      ? m_materialTextures[section.materialIndex] : Textures[0];
    if (material.usesBaseColorTexture && baseColor) key.bits |= ShaderKey::DIFFUSE_MAP;
    if (material.alphaMode != MutableMeshAlphaMode::Mask) key.bits |= ShaderKey::NO_ALPHA_TEST;
    key.setPass(pass == PassType::NONE ? PassType::FORWARD : pass);
    ShaderBase* shader = context.driver->GetShader(key, m_shaderFamily);
    if (!shader) continue;
    if (forwardDrawsAll) {
      context.driver->SetBlendState(material.alphaMode == MutableMeshAlphaMode::Blend
          ? BaseDriver::ALPHA_BLEND : BaseDriver::BLEND_OPAQUE);
    }
    const BaseDriver::FaceCulling previousCull = context.driver->m_FaceCulling;
    const bool changedCull = material.doubleSided && previousCull != BaseDriver::FRONT_AND_BACK;
    if (changedCull) context.driver->SetCullFace(BaseDriver::FRONT_AND_BACK);
    shader->Set(*context.deviceContext);
    tracker.OnShaderChanged(shader);

    RenderMesh::MeshMaterialCBuffer materialConstants;
    FillMaterialConstants(material, materialConstants);
    if (usesGLSL) {
      RenderMesh::CBuffer combined{};
      CopyInstance(combined, instance);
      CopyFrame(combined, frame);
      CopyMaterial(combined, materialConstants);
      tracker.UpdateAndBindConstantBuffer(
          *context.deviceContext, m_combinedCB, 0, &combined, sizeof(combined));
    } else {
      if (sharedFrame) {
        tracker.BindConstantBuffer(*context.deviceContext, sharedFrame->gpu, 0);
      } else {
        tracker.UpdateAndBindConstantBuffer(
            *context.deviceContext, m_frameCB, 0, &frame, sizeof(frame));
      }
      tracker.UpdateAndBindConstantBuffer(
          *context.deviceContext, m_instanceCB, 1, &instance, sizeof(instance));
      tracker.UpdateAndBindConstantBuffer(
          *context.deviceContext, m_materialCB, 2, &materialConstants, sizeof(materialConstants));
    }
    if (key.has(ShaderKey::DIFFUSE_MAP)) {
      if (tracker.ShouldBindTexture(0, baseColor)) baseColor->Set(*context.deviceContext, 0, "DiffuseTex");
      baseColor->SetSampler(*context.deviceContext, 0);
    }
    context.deviceContext->DrawIndexed(section.indexCount, section.firstIndex, 0);
    if (changedCull) context.driver->SetCullFace(previousCull);
    T8_TELEMETRY_ADD("render.mutable_mesh.draw_calls", 1.0);
  }
  if (ownsScope) tracker.End();
}

void MutableMesh::RetireGeometryBuffers() {
  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  if (m_vertexBuffer) {
    if (context.driver) context.driver->RetireBuffer(m_vertexBuffer);
    else m_vertexBuffer->release();
  }
  if (m_indexBuffer) {
    if (context.driver) context.driver->RetireBuffer(m_indexBuffer);
    else m_indexBuffer->release();
  }
  m_vertexBuffer = nullptr;
  m_indexBuffer = nullptr;
}

void MutableMesh::Destroy() {
  // Idempotent and safe on a half-built mesh: Create() can leave a subset of the constant
  // buffers behind while m_created is still false, and ReplaceSnapshot() can be interrupted
  // with the previous geometry still live.
  EngineContext& context = pEngineContext ? *pEngineContext : t850::GetEngineContext();
  RetireGeometryBuffers();
  auto retire = [&](Buffer*& buffer) {
    if (!buffer) return;
    if (context.driver) context.driver->RetireBuffer(buffer);
    else buffer->release();
    buffer = nullptr;
  };
  Buffer* combined = m_combinedCB;
  Buffer* frame = m_frameCB;
  Buffer* instance = m_instanceCB;
  Buffer* material = m_materialCB;
  retire(combined);
  retire(frame);
  retire(instance);
  retire(material);
  m_combinedCB = nullptr;
  m_frameCB = nullptr;
  m_instanceCB = nullptr;
  m_materialCB = nullptr;
  m_materialTextures.clear();
  m_snapshot = MutableMeshSnapshot{};
  m_vertexCount = 0;
  m_indexCount = 0;
  m_vertexShaderSource.clear();
  m_fragmentShaderSource.clear();
  m_shaderFamily = ShaderFamilyId{};
  m_created = false;
  m_shadersCompiled = false;
}

} // namespace t850
