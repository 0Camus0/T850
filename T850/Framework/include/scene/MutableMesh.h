#pragma once

#include <scene/MutableMeshData.h>
#include <scene/PrimitiveBase.h>
#include <scene/RenderMesh.h>

#include <string>

namespace t850 {

class MutableMesh final : public PrimitiveBase {
public:
  MutableMesh();
  ~MutableMesh() override;

  MutableMesh(const MutableMesh&) = delete;
  MutableMesh& operator=(const MutableMesh&) = delete;

  bool ReplaceSnapshot(MutableMeshSnapshot snapshot, std::string* error = nullptr,
                       bool retainCpuGeometry = true);
  bool Ready() const { return m_vertexBuffer && m_indexBuffer && m_vertexCount > 0 && m_indexCount > 0; }
  uint64_t Version() const { return m_snapshot.version; }
  // Increments on every committed snapshot replacement (regardless of whether the
  // caller bumped MutableMeshSnapshot::version), so render-graph caching can tell
  // that the GPU geometry was replaced. Scene snapshots (Minecraft chunks) often
  // leave version at 0 and have the same counts/bounds after a block edit.
  uint64_t GeometryRevision() const { return m_geometryRevision; }
  std::size_t VertexCount() const { return m_vertexCount; }
  std::size_t IndexCount() const { return m_indexCount; }
  const AABB& LocalBounds() const { return m_snapshot.localBounds; }
  const MutableMeshSnapshot& Snapshot() const { return m_snapshot; }

  void Load(const char* path) override;
  void Create() override;
  void Transform(float* transform) override;
  void Draw(float* transform, float* viewProjection) override;
  bool MayDrawInPass(uint8_t pass) const override;
  void Destroy() override;

private:
  bool CompileShaders();
  void RetireGeometryBuffers();
  void FillMaterialConstants(const MutableMeshMaterial& material,
                             RenderMesh::MeshMaterialCBuffer& constants) const;

  MutableMeshSnapshot m_snapshot;
  std::vector<Texture*> m_materialTextures;
  uint64_t m_geometryRevision = 0;
  std::size_t m_vertexCount = 0;
  std::size_t m_indexCount = 0;
  VertexBuffer* m_vertexBuffer = nullptr;
  IndexBuffer* m_indexBuffer = nullptr;
  ConstantBuffer* m_combinedCB = nullptr;
  ConstantBuffer* m_frameCB = nullptr;
  ConstantBuffer* m_instanceCB = nullptr;
  ConstantBuffer* m_materialCB = nullptr;
  XMATRIX44 m_transform;
  std::string m_vertexShaderSource;
  std::string m_fragmentShaderSource;
  std::string m_vertexShaderName;
  std::string m_fragmentShaderName;
  ShaderFamilyId m_shaderFamily;
  bool m_created = false;
  bool m_shadersCompiled = false;
};

} // namespace t850
