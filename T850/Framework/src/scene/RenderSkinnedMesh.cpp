#include <pch.h>
/*********************************************************
 * T850 Engine — Skinned Mesh Renderer
 *
 * Extends RenderMesh with GPU skinning. Overrides Create()
 * to detect skin data and allocate larger constant buffers
 * that include bone matrices. Overrides Draw() to update
 * animation and upload bone matrices before rendering.
 *
 * Also provides debug wireframe (mesh edges with depth test)
 * and octahedral skeleton bone visualization (no depth test).
 *********************************************************/

#include <video/BaseDriver.h>
#include <scene/RenderGraph.h>
#include <scene/RenderQueue.h>
#include <scene/RenderSkinnedMesh.h>
#include <utils/Log.h>
#include <core/Core.h>
#include <debug/RuntimeTelemetry.h>
#include <cstring>
#include <cmath>
#include <algorithm>
#include <cctype>
#include <initializer_list>
#include <string>

extern t850::AppBase *pApp;

namespace t850 {
  extern Device*        T8Device;
  extern DeviceContext*  T8DeviceContext;

  static constexpr unsigned MaterialSamplerSlot = 0;
  static constexpr unsigned LightmapSamplerSlot = 7;
  static constexpr unsigned EnvSamplerSlot = 4;
  static constexpr unsigned BoneTextureSlot = 24;

  namespace {
    bool IsForwardOnlySubset(const RenderMesh::SubSetInfo& subInfo) {
      // Match RenderMesh: MaterialAsset is the source of truth when present.
      if (const MaterialAsset* mat = subInfo.matAsset) {
        const MaterialParams& mp = mat->params;
        return mp.alphaMode == 2 || mp.transmissionFactor > 0.0f;
      }
      return subInfo.AlphaMode == 2 || subInfo.TransmissionFactor > 0.0f;
    }

    bool ShouldDrawSubsetInPass(const RenderMesh::SubSetInfo& subInfo, uint8_t pass,
                                bool forwardDrawsAll = false) {
      const bool forwardOnly = IsForwardOnlySubset(subInfo);
      if (pass == PassType::GBUFFER || pass == PassType::SHADOW_MAP || pass == PassType::RADIAL_DEPTH) {
        return !forwardOnly;
      }
      if (pass == PassType::FORWARD) {
        return forwardDrawsAll || forwardOnly;
      }
      return true;
    }

    float SubsetDistanceSqToCamera(const RenderMesh::SubSetInfo& subInfo, const XMATRIX44& world, const XVECTOR3& eye) {
      float lx = (subInfo.bounds.min.x + subInfo.bounds.max.x) * 0.5f;
      float ly = (subInfo.bounds.min.y + subInfo.bounds.max.y) * 0.5f;
      float lz = (subInfo.bounds.min.z + subInfo.bounds.max.z) * 0.5f;
      float wx = lx*world.m11 + ly*world.m21 + lz*world.m31 + world.m41;
      float wy = lx*world.m12 + ly*world.m22 + lz*world.m32 + world.m42;
      float wz = lx*world.m13 + ly*world.m23 + lz*world.m33 + world.m43;
      float dx = wx - eye.x;
      float dy = wy - eye.y;
      float dz = wz - eye.z;
      return dx*dx + dy*dy + dz*dz;
    }

    int ForwardSubsetGroup(const RenderMesh::SubSetInfo& subInfo, bool forwardDrawsAll = false) {
      const bool transmission = [&]() {
        if (const MaterialAsset* mat = subInfo.matAsset) {
          return mat->params.transmissionFactor > 0.0f;
        }
        return subInfo.TransmissionFactor > 0.0f;
      }();
      if (!forwardDrawsAll) return transmission ? 0 : 1;
      // One-pass forward fallback: opaque/masked first, then transmission, then blend.
      if (!IsForwardOnlySubset(subInfo)) return 0;
      return transmission ? 1 : 2;
    }

    int NonForwardSubsetGroup(const RenderMesh::SubSetInfo& subInfo) {
      return subInfo.AlphaMode == 1 ? 1 : 0;
    }

    int GeometryNonForwardGroup(const RenderMesh::MeshInfo& meshInfo, uint8_t pass) {
      bool hasDrawableSubset = false;
      bool hasMaskedSubset = false;
      for (const auto& subInfo : meshInfo.SubSets) {
        if (!ShouldDrawSubsetInPass(subInfo, pass))
          continue;
        hasDrawableSubset = true;
        if (NonForwardSubsetGroup(subInfo) == 1)
          hasMaskedSubset = true;
      }
      if (!hasDrawableSubset)
        return 2;
      return hasMaskedSubset ? 1 : 0;
    }

    int GeometryForwardGroup(const RenderMesh::MeshInfo& meshInfo, bool forwardDrawsAll = false) {
      int group = forwardDrawsAll ? 3 : 2;
      for (const auto& subInfo : meshInfo.SubSets) {
        if (forwardDrawsAll ? ShouldDrawSubsetInPass(subInfo, PassType::FORWARD, true)
                            : IsForwardOnlySubset(subInfo)) {
          int subsetGroup = ForwardSubsetGroup(subInfo, forwardDrawsAll);
          if (subsetGroup < group)
            group = subsetGroup;
        }
      }
      return group;
    }

    float GeometryForwardDistanceSq(const RenderMesh::MeshInfo& meshInfo, const XMATRIX44& world, const XVECTOR3& eye,
                                    bool forwardDrawsAll = false) {
      float distanceSq = -1.0f;
      for (const auto& subInfo : meshInfo.SubSets) {
        if (forwardDrawsAll ? ShouldDrawSubsetInPass(subInfo, PassType::FORWARD, true)
                            : IsForwardOnlySubset(subInfo)) {
          float subsetDistanceSq = SubsetDistanceSqToCamera(subInfo, world, eye);
          if (subsetDistanceSq > distanceSq)
            distanceSq = subsetDistanceSq;
        }
      }
      return distanceSq;
    }

    void ExtractMeshInstanceCB(RenderMesh::MeshInstanceCBuffer& dst, const RenderMesh::CBuffer& src) {
      dst.WVP = src.WVP;
      dst.World = src.World;
      dst.WorldView = src.WorldView;
      dst.TimeParams = src.TimeParams;
    }

    void CopyInstanceToCombined(RenderMesh::CBuffer& dst, const RenderMesh::MeshInstanceCBuffer& src) {
      dst.WVP = src.WVP;
      dst.World = src.World;
      dst.WorldView = src.WorldView;
      dst.TimeParams = src.TimeParams;
    }

    void CopyFrameToCombined(RenderMesh::CBuffer& dst, const RenderMesh::MeshFrameCBuffer& src) {
      dst.Light0Pos = src.Light0Pos;
      dst.Light0Col = src.Light0Col;
      dst.CameraPos = src.CameraPos;
      dst.CameraInfo = src.CameraInfo;
      dst.ParallaxSettings = src.ParallaxSettings;
      dst.ParallaxShadowSettings = src.ParallaxShadowSettings;
      dst.Light0Dir = src.Light0Dir;
      for (int li = 0; li < 128; li++) {
        dst.LightPositions[li] = src.LightPositions[li];
        dst.LightColors[li] = src.LightColors[li];
      }
      for (int ri = 0; ri < 32; ri++) {
        dst.LightRadius[ri] = src.LightRadius[ri];
      }
      dst.CameraVP = src.CameraVP;
    }

    void CopyMaterialToCombined(RenderMesh::CBuffer& dst, const RenderMesh::MeshMaterialCBuffer& src) {
      dst.AmbientColor = src.AmbientColor;
      dst.DiffuseColor = src.DiffuseColor;
      dst.SpecularColor = src.SpecularColor;
      dst.PBRParams = src.PBRParams;
      dst.Intensities = src.Intensities;
      dst.EmissiveColor = src.EmissiveColor;
      dst.AlphaParams = src.AlphaParams;
      dst.ForwardParams = src.ForwardParams;
      dst.TexCoordSets = src.TexCoordSets;
      dst.MaterialParams = src.MaterialParams;
      dst.MaterialParams2 = src.MaterialParams2;
      dst.MaterialParams3 = src.MaterialParams3;
      dst.MaterialParams4 = src.MaterialParams4;
      dst.MaterialParams5 = src.MaterialParams5;
      dst.MaterialParams6 = src.MaterialParams6;
      dst.MaterialParams7 = src.MaterialParams7;
      dst.MaterialParams8 = src.MaterialParams8;
      dst.MaterialParams9 = src.MaterialParams9;
      dst.BaseColorUVTransform0 = src.BaseColorUVTransform0;
      dst.BaseColorUVTransform1 = src.BaseColorUVTransform1;
      dst.NormalUVTransform0 = src.NormalUVTransform0;
      dst.NormalUVTransform1 = src.NormalUVTransform1;
      dst.MetallicUVTransform0 = src.MetallicUVTransform0;
      dst.MetallicUVTransform1 = src.MetallicUVTransform1;
      dst.EmissiveUVTransform0 = src.EmissiveUVTransform0;
      dst.EmissiveUVTransform1 = src.EmissiveUVTransform1;
      dst.SheenColorUVTransform0 = src.SheenColorUVTransform0;
      dst.SheenColorUVTransform1 = src.SheenColorUVTransform1;
      dst.SheenRoughnessUVTransform0 = src.SheenRoughnessUVTransform0;
      dst.SheenRoughnessUVTransform1 = src.SheenRoughnessUVTransform1;
      dst.ClearcoatUVTransform0 = src.ClearcoatUVTransform0;
      dst.ClearcoatUVTransform1 = src.ClearcoatUVTransform1;
      dst.ClearcoatRoughnessUVTransform0 = src.ClearcoatRoughnessUVTransform0;
      dst.ClearcoatRoughnessUVTransform1 = src.ClearcoatRoughnessUVTransform1;
      dst.OcclusionUVTransform0 = src.OcclusionUVTransform0;
      dst.OcclusionUVTransform1 = src.OcclusionUVTransform1;
      dst.SpecularFactorUVTransform0 = src.SpecularFactorUVTransform0;
      dst.SpecularFactorUVTransform1 = src.SpecularFactorUVTransform1;
      dst.SpecularColorUVTransform0 = src.SpecularColorUVTransform0;
      dst.SpecularColorUVTransform1 = src.SpecularColorUVTransform1;
      dst.TransmissionUVTransform0 = src.TransmissionUVTransform0;
      dst.TransmissionUVTransform1 = src.TransmissionUVTransform1;
      dst.LightmapUVTransform0 = src.LightmapUVTransform0;
      dst.LightmapUVTransform1 = src.LightmapUVTransform1;
      dst.WaterParams = src.WaterParams;
    }

    static constexpr unsigned kSkeletonBoneVertexCount = 6;
    static constexpr unsigned kSkeletonBoneIndexCount = 24;
    static constexpr unsigned short kSkeletonBoneIndices[kSkeletonBoneIndexCount] = {
      0, 2, 0, 3, 0, 4, 0, 5,
      1, 2, 1, 3, 1, 4, 1, 5,
      2, 4, 4, 3, 3, 5, 5, 2
    };

    XVECTOR3 SkeletonJointPositionLH(const xF::xBone& bone) {
      return XVECTOR3(bone.Combined.m[3][0],
                      bone.Combined.m[3][1],
                     -bone.Combined.m[3][2],
                      1.0f);
    }

    XVECTOR3 TransformPositionRowVector(const XVECTOR3& p, const XMATRIX44& m) {
      return XVECTOR3(
          p.x * m.m[0][0] + p.y * m.m[1][0] + p.z * m.m[2][0] + m.m[3][0],
          p.x * m.m[0][1] + p.y * m.m[1][1] + p.z * m.m[2][1] + m.m[3][1],
          p.x * m.m[0][2] + p.y * m.m[1][2] + p.z * m.m[2][2] + m.m[3][2],
          1.0f);
    }

    int ClampBoneIndexForAABB(float value, int boneCount) {
      if (boneCount <= 0 || !std::isfinite(value)) {
        return -1;
      }
      const int index = static_cast<int>(value);
      return index >= 0 && index < boneCount ? index : -1;
    }

    std::string LowerName(const std::string& name) {
      std::string out;
      out.reserve(name.size());
      for (unsigned char c : name) {
        out.push_back(static_cast<char>(std::tolower(c)));
      }
      return out;
    }

    bool NameContains(const std::string& name, const char* token) {
      return name.find(token) != std::string::npos;
    }

    bool NameContainsAny(const std::string& name, std::initializer_list<const char*> tokens) {
      for (const char* token : tokens) {
        if (NameContains(name, token)) {
          return true;
        }
      }
      return false;
    }

    bool IsDeformationHelperBoneName(const std::string& lowerName) {
      return NameContains(lowerName, "roll") || NameContains(lowerName, "twist") || NameContains(lowerName, "_pin");
    }

    bool IsAttachmentBoneName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {
          "armor", "weapon", "launcher", "blade", "serration", "guard",
          "thumb", "index", "middle", "ring", "pinky", "knuckle",
          "jaw", "tongue", "teeth", "lip", "brow", "nose", "nostril", "snarl",
          "cheek", "eye", "ear", "crease", "puff", "eyelid", "helmet"});
    }

    bool IsHumanoidDisplayBoneName(const std::string& lowerName) {
      if (lowerName.empty() || IsDeformationHelperBoneName(lowerName) || IsAttachmentBoneName(lowerName)) {
        return false;
      }
      if (NameContainsAny(lowerName, {"hips", "pelvis", "spine", "chest", "neck", "head", "clavicle"})) return true;
      if (NameContainsAny(lowerName, {"arm_upper", "upperarm", "upper_arm", "arm_lower", "lowerarm", "forearm", "lower_arm", "arm_hand"})) return true;
      if (NameContains(lowerName, "hand") && !NameContains(lowerName, "weapon")) return true;
      if (NameContainsAny(lowerName, {"leg_upper", "upperleg", "upper_leg", "thigh", "leg_lower", "lowerleg", "lower_leg", "calf", "shin", "leg_foot"})) return true;
      return NameContains(lowerName, "foot");
    }

    bool IsEndpointHelperForBone(const std::string& parentLowerName, const std::string& childLowerName) {
      if (NameContains(childLowerName, "end")) return true;
      if (NameContains(parentLowerName, "foot") && NameContainsAny(childLowerName, {"ball", "toe"})) return true;
      return false;
    }

    bool IsUpperLegName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"leg_upper", "upperleg", "upper_leg", "thigh"});
    }

    bool IsLowerLegName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"leg_lower", "lowerleg", "lower_leg", "calf", "shin"});
    }

    bool IsFootName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"leg_foot", "foot"});
    }

    bool IsUpperArmName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"arm_upper", "upperarm", "upper_arm"});
    }

    bool IsLowerArmName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"arm_lower", "lowerarm", "forearm", "lower_arm"});
    }

    bool IsHandName(const std::string& lowerName) {
      return NameContains(lowerName, "hand") && !NameContains(lowerName, "weapon");
    }

    int DisplayChildPriority(const std::string& parentLowerName, const std::string& childLowerName) {
      int score = 0;
      if (IsAttachmentBoneName(childLowerName)) score -= 1000;
      if (IsDeformationHelperBoneName(childLowerName)) score -= 300;
      if (NameContainsAny(parentLowerName, {"hips", "pelvis"})) {
        if (NameContainsAny(childLowerName, {"spine", "chest", "neck", "head"})) score += 600;
        if (IsUpperLegName(childLowerName)) score += 200;
      } else if (NameContainsAny(parentLowerName, {"spine", "chest"})) {
        if (NameContainsAny(childLowerName, {"spine", "chest", "neck", "head"})) score += 600;
        if (NameContains(childLowerName, "clavicle")) score += 150;
      } else if (NameContains(parentLowerName, "neck")) {
        if (NameContains(childLowerName, "head")) score += 600;
      } else if (NameContains(parentLowerName, "clavicle")) {
        if (IsUpperArmName(childLowerName)) score += 600;
      } else if (IsUpperArmName(parentLowerName)) {
        if (IsLowerArmName(childLowerName)) score += 600;
      } else if (IsLowerArmName(parentLowerName)) {
        if (IsHandName(childLowerName)) score += 600;
      } else if (IsUpperLegName(parentLowerName)) {
        if (IsLowerLegName(childLowerName)) score += 600;
      } else if (IsLowerLegName(parentLowerName)) {
        if (IsFootName(childLowerName)) score += 600;
      } else if (IsFootName(parentLowerName)) {
        if (NameContainsAny(childLowerName, {"ball", "toe"})) score += 600;
      }
      if (IsHumanoidDisplayBoneName(childLowerName)) score += 100;
      return score;
    }

    float Dot3(const XVECTOR3& a, const XVECTOR3& b) {
      return a.x * b.x + a.y * b.y + a.z * b.z;
    }

    XVECTOR3 Cross3(const XVECTOR3& a, const XVECTOR3& b) {
      return XVECTOR3(a.y * b.z - a.z * b.y,
                      a.z * b.x - a.x * b.z,
                      a.x * b.y - a.y * b.x,
                      0.0f);
    }

    XVECTOR3 Normalize3(const XVECTOR3& v, const XVECTOR3& fallback) {
      const float lenSq = Dot3(v, v);
      if (lenSq <= 0.00000001f) {
        return fallback;
      }
      const float invLen = 1.0f / std::sqrt(lenSq);
      return XVECTOR3(v.x * invLen, v.y * invLen, v.z * invLen, 0.0f);
    }

    float Length3(const XVECTOR3& v) {
      return std::sqrt((std::max)(0.0f, Dot3(v, v)));
    }

    void AppendUniqueChild(std::vector<unsigned int>& out, unsigned int childIndex) {
      if (std::find(out.begin(), out.end(), childIndex) == out.end()) {
        out.push_back(childIndex);
      }
    }

    std::vector<unsigned int> GetDisplayChildren(const std::vector<xF::xBone>& bones, int boneIndex) {
      std::vector<unsigned int> result;
      if (boneIndex < 0 || boneIndex >= static_cast<int>(bones.size())) {
        return result;
      }
      for (unsigned int childIndex : bones[boneIndex].Sons) {
        if (childIndex < bones.size()) {
          AppendUniqueChild(result, childIndex);
        }
      }
      for (unsigned int childIndex = 0; childIndex < bones.size(); ++childIndex) {
        if (bones[childIndex].Dad == static_cast<unsigned short>(boneIndex) &&
            childIndex != static_cast<unsigned int>(boneIndex)) {
          AppendUniqueChild(result, childIndex);
        }
      }
      return result;
    }

    bool IsSpineLikeDisplayName(const std::string& lowerName) {
      return NameContainsAny(lowerName, {"hips", "pelvis", "spine", "chest", "neck", "head"});
    }

    bool IsRedundantDisplayBone(const std::vector<xF::xBone>& bones, int boneIndex) {
      if (boneIndex < 0 || boneIndex >= static_cast<int>(bones.size())) {
        return true;
      }
      const xF::xBone& bone = bones[boneIndex];
      if (bone.Dad >= bones.size() || bone.Dad == static_cast<unsigned short>(boneIndex)) {
        return false;
      }
      const std::string boneName = LowerName(bone.Name);
      const std::string parentName = LowerName(bones[bone.Dad].Name);
      if (!IsSpineLikeDisplayName(boneName) || !IsSpineLikeDisplayName(parentName)) {
        return false;
      }
      return Length3(SkeletonJointPositionLH(bone) - SkeletonJointPositionLH(bones[bone.Dad])) < 0.001f;
    }

    struct DisplayEndpointCandidate {
      int boneIndex = -1;
      int score = 0;
      float length = 0.0f;
    };

    void GatherDisplayEndpointCandidates(const std::vector<xF::xBone>& bones,
                                         int ownerBoneIndex,
                                         int searchBoneIndex,
                                         unsigned depth,
                                         std::vector<DisplayEndpointCandidate>& outCandidates) {
      if (ownerBoneIndex < 0 || searchBoneIndex < 0 ||
          ownerBoneIndex >= static_cast<int>(bones.size()) ||
          searchBoneIndex >= static_cast<int>(bones.size()) ||
          depth > 4) {
        return;
      }

      const std::string ownerName = LowerName(bones[ownerBoneIndex].Name);
      const XVECTOR3 ownerPosition = SkeletonJointPositionLH(bones[ownerBoneIndex]);
      const std::vector<unsigned int> children = GetDisplayChildren(bones, searchBoneIndex);
      for (unsigned int childIndex : children) {
        const std::string childName = LowerName(bones[childIndex].Name);
        if (IsAttachmentBoneName(childName)) {
          continue;
        }

        const float length = Length3(SkeletonJointPositionLH(bones[childIndex]) - ownerPosition);
        const bool displayChild = IsHumanoidDisplayBoneName(childName);
        const bool endpointHelper = IsEndpointHelperForBone(ownerName, childName);
        if ((displayChild || endpointHelper) && length >= 0.001f) {
          outCandidates.push_back({
              static_cast<int>(childIndex),
              DisplayChildPriority(ownerName, childName) - static_cast<int>(depth) * 10,
              length});
        }

        const bool canSearchThroughChild =
            length < 0.001f ||
            IsDeformationHelperBoneName(childName) ||
            (!displayChild && !endpointHelper);
        if (canSearchThroughChild) {
          GatherDisplayEndpointCandidates(bones, ownerBoneIndex, static_cast<int>(childIndex), depth + 1, outCandidates);
        }
      }
    }

    int FindDisplayEndpointBone(const std::vector<xF::xBone>& bones, int boneIndex) {
      if (boneIndex < 0 || boneIndex >= static_cast<int>(bones.size())) {
        return -1;
      }
      if (!IsHumanoidDisplayBoneName(LowerName(bones[boneIndex].Name)) || IsRedundantDisplayBone(bones, boneIndex)) {
        return -1;
      }

      std::vector<DisplayEndpointCandidate> candidates;
      GatherDisplayEndpointCandidates(bones, boneIndex, boneIndex, 0, candidates);
      if (candidates.empty()) {
        return -1;
      }
      std::sort(candidates.begin(), candidates.end(), [](const DisplayEndpointCandidate& a, const DisplayEndpointCandidate& b) {
        if (a.score != b.score) {
          return a.score > b.score;
        }
        return a.length > b.length;
      });
      return candidates.front().boneIndex;
    }

    void WritePosition(std::vector<float>& positions, unsigned vertexIndex, const XVECTOR3& p) {
      const std::size_t base = static_cast<std::size_t>(vertexIndex) * 4;
      if (base + 3 >= positions.size()) {
        return;
      }
      positions[base + 0] = p.x;
      positions[base + 1] = p.y;
      positions[base + 2] = p.z;
      positions[base + 3] = 1.0f;
    }

    void WriteOctahedralBone(std::vector<float>& positions,
                             unsigned vertexOffset,
                             const XVECTOR3& root,
                             const XVECTOR3& tip) {
      XVECTOR3 axis = tip - root;
      float length = std::sqrt((std::max)(0.0f, Dot3(axis, axis)));
      if (length <= 0.0001f) {
        axis = XVECTOR3(0.0f, 1.0f, 0.0f, 0.0f);
        length = 0.02f;
      } else {
        axis = axis / length;
      }

      const XVECTOR3 ref = std::fabs(axis.y) < 0.85f
          ? XVECTOR3(0.0f, 1.0f, 0.0f, 0.0f)
          : XVECTOR3(1.0f, 0.0f, 0.0f, 0.0f);
      const XVECTOR3 sideA = Normalize3(Cross3(ref, axis), XVECTOR3(1.0f, 0.0f, 0.0f, 0.0f));
      const XVECTOR3 sideB = Normalize3(Cross3(axis, sideA), XVECTOR3(0.0f, 0.0f, 1.0f, 0.0f));
      const XVECTOR3 center = root + axis * (length * 0.38f);
      const float width = (std::max)(0.001f, length * 0.12f);

      WritePosition(positions, vertexOffset + 0, root);
      WritePosition(positions, vertexOffset + 1, tip);
      WritePosition(positions, vertexOffset + 2, center + sideA * width);
      WritePosition(positions, vertexOffset + 3, center - sideA * width);
      WritePosition(positions, vertexOffset + 4, center + sideB * width);
      WritePosition(positions, vertexOffset + 5, center - sideB * width);
    }

    void AppendOctahedralBoneIndices(std::vector<unsigned short>& indices, unsigned vertexOffset) {
      for (unsigned i = 0; i < kSkeletonBoneIndexCount; ++i) {
        indices.push_back(static_cast<unsigned short>(vertexOffset + kSkeletonBoneIndices[i]));
      }
    }
  }

  void RenderSkinnedMesh::Create() {
    // Call base Create() to set up geometry, materials, shaders, VB/IB
    RenderMesh::Create();

    // Check if the model has skin data
    if (!xFile || xFile->XMeshDataBase.empty()) return;
    xF::xMeshContainer* mc = xFile->XMeshDataBase[0];

    // Detect skin: check if any geometry has skin vertex attributes
    m_hasSkin = false;
    for (auto& geom : mc->Geometry) {
      if ((geom.VertexAttributes & xF::xMeshGeometry::HAS_SKINWEIGHTS0) &&
          (geom.VertexAttributes & xF::xMeshGeometry::HAS_SKININDEXES0)) {
        m_hasSkin = true;
        break;
      }
    }

    if (!m_hasSkin) {
      T8_LOG_INFO("[SkinnedMesh] No skin data found, will render as static");
      return;
    }

    // Use texture-based bone matrix skinning
    uint64_t skinBit = ShaderKey::HAS_SKINNING_TEX;

    for (size_t geometryIndex = 0; geometryIndex < Info.size(); ++geometryIndex) {
      if (geometryIndex >= mc->Geometry.size()) continue;
      const auto attributes = mc->Geometry[geometryIndex].VertexAttributes;
      if (!(attributes & xF::xMeshGeometry::HAS_SKINWEIGHTS0) ||
          !(attributes & xF::xMeshGeometry::HAS_SKININDEXES0)) continue;
      for (auto& subset : Info[geometryIndex].SubSets) {
        subset.key.bits |= skinBit;
      }
    }

    // Create bone texture (RGBA32F, each bone = 4 texels for 4 matrix rows)
    {
      int numBones = static_cast<int>(mc->SkeletonAnimated.Bones.size());
      if (numBones > kMaxBones) numBones = kMaxBones;
      int numTexels = numBones * 4; // 4 texels per bone
      m_boneTexWidth = static_cast<int>(std::ceil(std::sqrt(static_cast<float>(numTexels))));
      if (m_boneTexWidth < 1) m_boneTexWidth = 1;
      m_boneTexData.resize(m_boneTexWidth * m_boneTexWidth * 4, 0.0f); // RGBA per texel
      m_boneTexture = T8Device->CreateFloatTexture(m_boneTexWidth, m_boneTexWidth,
                                                    m_boneTexData.data());
      T8_LOG_INFO("[SkinnedMesh] Bone texture: %dx%d (%d bones, %d texels)",
                  m_boneTexWidth, m_boneTexWidth, numBones, numTexels);
    }

    // Recompile shaders with skinning enabled
    {
      char *vsSourceP = nullptr, *fsSourceP = nullptr;
      std::string vsName, fsName;
      if (g_pBaseDriver->UsesGLSL()) {
        vsSourceP = file2string("Shaders/VS_Mesh.glsl");
        fsSourceP = file2string("Shaders/FS_Mesh.glsl");
        vsName = "VS_Mesh.glsl"; fsName = "FS_Mesh.glsl";
      } else {
        vsSourceP = file2string("Shaders/VS_Mesh.hlsl");
        fsSourceP = file2string("Shaders/FS_Mesh.hlsl");
        vsName = "VS_Mesh.hlsl"; fsName = "FS_Mesh.hlsl";
      }
      if (!vsSourceP || !fsSourceP) {
        T8_LOG_ERROR("[SkinnedMesh] Create skipped: failed loading shader source(s) %s, %s",
                     vsName.c_str(), fsName.c_str());
        free(vsSourceP);
        free(fsSourceP);
        return;
      }

      std::string vstr(vsSourceP), fstr(fsSourceP);
      free(vsSourceP); free(fsSourceP);

      for (auto& meshInfo : Info) {
        for (auto& subset : meshInfo.SubSets) {
          const ShaderKey matKey = subset.key;
          g_pBaseDriver->CreateShader(vstr, fstr, matKey, vsName, fsName);
          static const uint8_t passes[] = {
            PassType::FORWARD, PassType::GBUFFER,
            PassType::SHADOW_MAP, PassType::RADIAL_DEPTH
          };
          for (uint8_t pass : passes) {
            ShaderKey k(matKey.bits);
            k.setPass(pass);
            g_pBaseDriver->CreateShader(vstr, fstr, k, vsName, fsName);
          }
        }
      }
    }

    // Compile wireframe shader (VS_Mesh + FS_WireMesh with skinning)
    {
      char *vsWireP = nullptr, *fsWireP = nullptr;
      std::string vsWireName, fsWireName;
      if (g_pBaseDriver->UsesGLSL()) {
        vsWireP = file2string("Shaders/VS_Mesh.glsl");
        fsWireP = file2string("Shaders/FS_WireMesh.glsl");
        vsWireName = "VS_Mesh.glsl"; fsWireName = "FS_WireMesh.glsl";
      } else {
        vsWireP = file2string("Shaders/VS_Mesh.hlsl");
        fsWireP = file2string("Shaders/FS_WireMesh.hlsl");
        vsWireName = "VS_Mesh.hlsl"; fsWireName = "FS_WireMesh.hlsl";
      }
      if (!vsWireP || !fsWireP) {
        T8_LOG_ERROR("[SkinnedMesh] Wireframe shader skipped: failed loading shader source(s) %s, %s",
                     vsWireName.c_str(), fsWireName.c_str());
        free(vsWireP);
        free(fsWireP);
      } else {
        std::string vsWStr(vsWireP), fsWStr(fsWireP);
        free(vsWireP); free(fsWireP);

        ShaderKey wireKey(0);
        wireKey.bits |= skinBit;
        if (!Info.empty() && !Info[0].SubSets.empty())
          wireKey.bits |= (Info[0].SubSets[0].key.bits & ShaderKey::VERTEX_ATTRIB_MASK);
        g_pBaseDriver->CreateShader(vsWStr, fsWStr, wireKey, vsWireName, fsWireName);
        const ShaderFamilyId wireFamily = BaseDriver::IdentifyShaderFamily(
          vsWStr, fsWStr, vsWireName, fsWireName);
        m_wireShader = g_pBaseDriver->GetShader(wireKey, wireFamily);
      }
    }

    // Allocate constant buffers — base CBuffer only (bones go via texture now)
    m_skinnedCBuffers.resize(Info.size());
    m_skinnedQTBuffers.resize(Info.size());
    for (std::size_t i = 0; i < Info.size(); i++) {
      if (Info[i].CB) {
        Info[i].CB->release();
      }
      BufferDesc bdesc;
      bdesc.byteWidth = sizeof(RenderMesh::CBuffer);
      bdesc.usage = BufferUsage::DEFAULT;
      Info[i].CB = (t850::ConstantBuffer*)T8Device->CreateBuffer(
          BufferType::CONSTANT, bdesc, nullptr);
    }

    // Initialize animation controller
    if (mc->Animation.isAnimInfo && !mc->Animation.Animations.empty()) {
      m_animController.Init(&mc->Animation, &mc->Skeleton, &mc->SkeletonAnimated);

      // Set skin weights from the first geometry's skin info
      for (auto& geom : mc->Geometry) {
        if (!geom.Info.SkinWeights.empty()) {
          m_animController.SetSkinWeights(geom.Info.SkinWeights);
          break;
        }
      }
    }

    T8_LOG_INFO("[SkinnedMesh] Created with %d bones, %zu animation sets",
                m_animController.GetNumBones(),
                mc->Animation.Animations.size());

    // Build wireframe and octahedral skeleton debug buffers
    BuildWireframeBuffers();
    BuildSkeletonBuffers();
    m_lineRenderer.Create();
  }

  // ── Wireframe buffer construction (per-geometry line-list IBs) ─

  void RenderSkinnedMesh::BuildWireframeBuffers() {
    if (!xFile || xFile->XMeshDataBase.empty()) return;
    xF::xMeshContainer* mc = xFile->XMeshDataBase[0];

    m_wireGeo.resize(mc->Geometry.size());

    for (std::size_t gi = 0; gi < mc->Geometry.size(); gi++) {
      auto& geom = mc->Geometry[gi];
      std::vector<unsigned int> lineIdx;

      if (geom.Indices32Bit && !geom.Triangles32.empty()) {
        const auto& tris = geom.Triangles32;
        for (std::size_t t = 0; t + 2 < tris.size(); t += 3) {
          unsigned int a = tris[t + 0], b = tris[t + 1], c = tris[t + 2];
          lineIdx.push_back(a); lineIdx.push_back(b);
          lineIdx.push_back(b); lineIdx.push_back(c);
          lineIdx.push_back(c); lineIdx.push_back(a);
        }
      } else {
        const auto& tris = geom.Triangles;
        for (std::size_t t = 0; t + 2 < tris.size(); t += 3) {
          unsigned int a = tris[t + 0], b = tris[t + 1], c = tris[t + 2];
          lineIdx.push_back(a); lineIdx.push_back(b);
          lineIdx.push_back(b); lineIdx.push_back(c);
          lineIdx.push_back(c); lineIdx.push_back(a);
        }
      }

      if (lineIdx.empty()) continue;

      unsigned maxVert = (unsigned)geom.Positions.size();
      m_wireGeo[gi].CreateLineIndexBuffer(lineIdx, maxVert);
    }
  }

  void RenderSkinnedMesh::BuildSkeletonBuffers() {
    if (!xFile || xFile->XMeshDataBase.empty()) return;
    xF::xMeshContainer* mc = xFile->XMeshDataBase[0];
    const auto& bones = mc->SkeletonAnimated.Bones;
    int n = (int)bones.size();
    if (n == 0) return;

    std::vector<unsigned short> lineIdx;
    unsigned vertCount = 0;
    m_skelSegments.clear();
    for (int i = 0; i < n; i++) {
      if (bones[i].Dad != static_cast<unsigned short>(i) && bones[i].Dad < n) {
        SkeletonBoneSegment segment;
        segment.boneIndex = bones[i].Dad;
        segment.endpointBoneIndex = i;
        segment.vertexOffset = vertCount;
        m_skelSegments.push_back(segment);
        AppendOctahedralBoneIndices(lineIdx, vertCount);
        vertCount += kSkeletonBoneVertexCount;
      }
    }

    if (lineIdx.empty()) return;

    m_skelIB = LineRenderer::CreateIndexBuffer16(lineIdx.data(), (unsigned)lineIdx.size());
    m_skelIndexCount = (unsigned)lineIdx.size();
    m_skelPositions.resize(vertCount * 4, 0.0f);

    // Pre-allocate skeleton VB (DYNAMIC — updated each frame)
    m_skelVB = LineRenderer::CreatePositionVB(m_skelPositions.data(), vertCount,
                                              BufferUsage::DINAMIC);
  }


  void RenderSkinnedMesh::UpdateSkeletonPositions() {
    const xF::xSkeleton* skel = m_animController.GetAnimSkeleton();
    if (!skel) return;
    const auto& bones = skel->Bones;
    int n = (int)bones.size();

    for (const SkeletonBoneSegment& segment : m_skelSegments) {
      const int boneIndex = segment.boneIndex;
      if (boneIndex < 0 || boneIndex >= n) {
        continue;
      }
      const int endpointBoneIndex = segment.endpointBoneIndex;
      if (endpointBoneIndex < 0 || endpointBoneIndex >= n) {
        continue;
      }
      const XVECTOR3 root = SkeletonJointPositionLH(bones[boneIndex]);
      const XVECTOR3 tip = SkeletonJointPositionLH(bones[endpointBoneIndex]);
      WriteOctahedralBone(m_skelPositions, segment.vertexOffset, root, tip);
    }
  }

  bool RenderSkinnedMesh::GetCurrentPoseLocalAABB(RenderMesh::AABB& outBounds) const {
    outBounds.Reset();
    if (!m_hasSkin || !xFile || xFile->XMeshDataBase.empty()) {
      return false;
    }

    int numBones = m_snapshotPoseActive
        ? static_cast<int>(m_snapshotBoneMatrices.size())
        : m_animController.GetNumBones();
    numBones = (std::min)(numBones, kMaxBones);
    const XMATRIX44* bones = m_snapshotPoseActive
        ? m_snapshotBoneMatrices.data()
        : m_animController.GetBoneMatrices();
    if (numBones <= 0 || !bones) {
      return false;
    }

    const xF::xMeshContainer* meshContainer = xFile->XMeshDataBase[0];
    bool anyVertex = false;
    const std::size_t geometryCount = (std::min)(meshContainer->Geometry.size(), xFile->MeshInfo.size());
    for (std::size_t geometryIndex = 0; geometryIndex < geometryCount; ++geometryIndex) {
      if (geometryIndex < Info.size() && !Info[geometryIndex].visible) continue;
      const xF::xMeshGeometry& sourceGeometry = meshContainer->Geometry[geometryIndex];
      const xF::xFinalGeometry& finalGeometry = xFile->MeshInfo[geometryIndex];
      const unsigned int stride = finalGeometry.VertexSize / sizeof(float);
      if (stride < 3 || !finalGeometry.pData) {
        continue;
      }

      const unsigned int vertexCount = (std::min)(static_cast<unsigned int>(finalGeometry.NumVertex),
                                                 static_cast<unsigned int>(sourceGeometry.NumVertices));
      for (unsigned int vertexIndex = 0; vertexIndex < vertexCount; ++vertexIndex) {
        const float* vertex = &finalGeometry.pData[static_cast<std::size_t>(vertexIndex) * stride];
        const XVECTOR3 bindPosition(vertex[0], vertex[1], vertex[2], 1.0f);
        XVECTOR3 posedPosition = bindPosition;

        if (vertexIndex < sourceGeometry.SkinWeights.size() &&
            vertexIndex < sourceGeometry.SkinIndices.size()) {
          const XVECTOR3& weights = sourceGeometry.SkinWeights[vertexIndex];
          const XVECTOR3& indices = sourceGeometry.SkinIndices[vertexIndex];
          const float weightValues[4] = { weights.x, weights.y, weights.z, weights.w };
          const float indexValues[4] = { indices.x, indices.y, indices.z, indices.w };
          XVECTOR3 blended(0.0f, 0.0f, 0.0f, 1.0f);
          float totalWeight = 0.0f;
          for (int influence = 0; influence < 4; ++influence) {
            const float weight = weightValues[influence];
            if (weight <= 0.0f || !std::isfinite(weight)) {
              continue;
            }
            const int boneIndex = ClampBoneIndexForAABB(indexValues[influence], numBones);
            if (boneIndex < 0) {
              continue;
            }
            const XVECTOR3 bonePosition = TransformPositionRowVector(bindPosition, bones[boneIndex]);
            blended.x += bonePosition.x * weight;
            blended.y += bonePosition.y * weight;
            blended.z += bonePosition.z * weight;
            totalWeight += weight;
          }
          if (totalWeight > 0.000001f) {
            if (totalWeight < 0.999f || totalWeight > 1.001f) {
              blended.x /= totalWeight;
              blended.y /= totalWeight;
              blended.z /= totalWeight;
            }
            posedPosition = blended;
          }
        }

        outBounds.Expand(posedPosition.x, posedPosition.y, posedPosition.z);
        anyVertex = true;
      }
    }

    return anyVertex &&
           outBounds.min.x <= outBounds.max.x &&
           outBounds.min.y <= outBounds.max.y &&
           outBounds.min.z <= outBounds.max.z;
  }

  bool RenderSkinnedMesh::GetSkeletonLocalAABB(RenderMesh::AABB& outBounds) const {
    outBounds.Reset();
    if (!m_hasSkin) {
      return false;
    }

    const xF::xSkeleton* skel = m_animController.GetAnimSkeleton();
    if (!skel) {
      skel = m_animController.GetBindSkeleton();
    }
    if (!skel) {
      return false;
    }

    for (const xF::xBone& bone : skel->Bones) {
      const XVECTOR3 p = SkeletonJointPositionLH(bone);
      outBounds.Expand(p.x, p.y, p.z);
    }

    return outBounds.min.x <= outBounds.max.x &&
           outBounds.min.y <= outBounds.max.y &&
           outBounds.min.z <= outBounds.max.z;
  }

  bool RenderSkinnedMesh::UpdateHighlightedSkeletonPositions(const std::vector<int>& boneIndices) {
    if (boneIndices.empty()) {
      return false;
    }

    const xF::xSkeleton* skel = m_animController.GetAnimSkeleton();
    if (!skel) return false;
    const auto& bones = skel->Bones;
    const int n = static_cast<int>(bones.size());

    const unsigned maxVertexCapacity = static_cast<unsigned>(m_skelSegments.size()) * kSkeletonBoneVertexCount;
    const unsigned maxIndexCapacity = static_cast<unsigned>(m_skelSegments.size()) * kSkeletonBoneIndexCount;
    if (maxVertexCapacity == 0 || maxIndexCapacity == 0) {
      return false;
    }

    m_skelSelectedPositions.assign(static_cast<std::size_t>(maxVertexCapacity) * 4, 0.0f);
    std::vector<unsigned short> selectedIndices;
    selectedIndices.reserve(maxIndexCapacity);
    unsigned vertexCount = 0;
    auto isHighlighted = [&boneIndices, n](int boneIndex) {
      return boneIndex >= 0 &&
             boneIndex < n &&
             std::find(boneIndices.begin(), boneIndices.end(), boneIndex) != boneIndices.end();
    };
    for (const SkeletonBoneSegment& segment : m_skelSegments) {
      const int boneIndex = segment.boneIndex;
      if (boneIndex < 0 || boneIndex >= n) {
        continue;
      }
      const int endpointBoneIndex = segment.endpointBoneIndex;
      if (endpointBoneIndex < 0 || endpointBoneIndex >= n) {
        continue;
      }
      if (!isHighlighted(endpointBoneIndex)) {
        continue;
      }

      const unsigned vertexOffset = vertexCount;
      WriteOctahedralBone(m_skelSelectedPositions,
                           vertexOffset,
                           SkeletonJointPositionLH(bones[boneIndex]),
                           SkeletonJointPositionLH(bones[endpointBoneIndex]));
      AppendOctahedralBoneIndices(selectedIndices, vertexOffset);
      vertexCount += kSkeletonBoneVertexCount;
    }

    const unsigned indexCount = static_cast<unsigned>(selectedIndices.size());
    if (vertexCount == 0 || indexCount == 0) {
      m_skelSelectedIndexCount = 0;
      return false;
    }

    if (!m_skelSelectedVB || !m_skelSelectedIB ||
        vertexCount > m_skelSelectedVertexCapacity ||
        indexCount > m_skelSelectedIndexCapacity) {
      if (m_skelSelectedVB) { m_skelSelectedVB->release(); m_skelSelectedVB = nullptr; }
      if (m_skelSelectedIB) { m_skelSelectedIB->release(); m_skelSelectedIB = nullptr; }

      std::vector<unsigned short> fullHighlightIndices;
      fullHighlightIndices.reserve(maxIndexCapacity);
      for (unsigned vertexOffset = 0; vertexOffset < maxVertexCapacity; vertexOffset += kSkeletonBoneVertexCount) {
        AppendOctahedralBoneIndices(fullHighlightIndices, vertexOffset);
      }

      m_skelSelectedVB = LineRenderer::CreatePositionVB(m_skelSelectedPositions.data(), maxVertexCapacity, BufferUsage::DINAMIC);
      m_skelSelectedIB = LineRenderer::CreateIndexBuffer16(fullHighlightIndices.data(), static_cast<unsigned>(fullHighlightIndices.size()));
      if (!m_skelSelectedVB || !m_skelSelectedIB) {
        if (m_skelSelectedVB) { m_skelSelectedVB->release(); m_skelSelectedVB = nullptr; }
        if (m_skelSelectedIB) { m_skelSelectedIB->release(); m_skelSelectedIB = nullptr; }
        m_skelSelectedVertexCapacity = 0;
        m_skelSelectedIndexCapacity = 0;
        m_skelSelectedIndexCount = 0;
        return false;
      }
      m_skelSelectedVertexCapacity = maxVertexCapacity;
      m_skelSelectedIndexCapacity = static_cast<unsigned>(fullHighlightIndices.size());
    }

    if (!T8DeviceContext || !m_skelSelectedVB || !m_skelSelectedIB) {
      return false;
    }
    m_skelSelectedVB->UpdateFromBuffer(*T8DeviceContext, m_skelSelectedPositions.data());
    m_skelSelectedIndexCount = indexCount;
    return true;
  }

  bool RenderSkinnedMesh::UpdateSelectedSkeletonPositions(int selectedBone) {
    if (selectedBone < 0) {
      return false;
    }
    std::vector<int> selectedBones{selectedBone};
    return UpdateHighlightedSkeletonPositions(selectedBones);
  }

  // ── Debug wireframe draw (GPU-skinned) ─────────────────

  void RenderSkinnedMesh::DrawWireframe(const XVECTOR3& color) {
    if (!m_hasSkin || !m_wireShader || m_wireGeo.empty()) return;
    if (!pScProp || !pScProp->GetPrimaryCamera()) return;

    Camera* cam = pScProp->GetPrimaryCamera();
    XMATRIX44 WVP = transform * cam->VP;
    XMATRIX44 WorldView = transform * cam->View;
    // CameraInfo: .x=near, .y=far, .z=viewportW, .w=viewportH
    XVECTOR3 infoCam = XVECTOR3(cam->NPlane, cam->FPlane,
                                 (float)m_wireViewW, (float)m_wireViewH);
    XVECTOR3 wireColor = color;

    // Base CBuffer (no bone data — bones come from texture)
    RenderMesh::CBuffer wireCB;
    wireCB.WVP = WVP;
    wireCB.World = transform;
    wireCB.WorldView = WorldView;
    wireCB.CameraInfo = infoCam;
    wireCB.DiffuseColor = wireColor;
    // The water fields are OpenGL-only and unused here, but the merged CBuffer is a stack
    // object, so they must not be left holding garbage.
    wireCB.TimeParams = XVECTOR3(0.0f, 0.0f, 0.0f, 0.0f);
    wireCB.CameraVP = XMATRIX44();
    wireCB.WaterParams = WaterGpuParams{};
    RenderMesh::MeshInstanceCBuffer wireInstanceCB;
    ExtractMeshInstanceCB(wireInstanceCB, wireCB);

    for (std::size_t i = 0; i < Info.size() && i < m_wireGeo.size(); i++) {
      if (!Info[i].visible) continue;
      if (!m_wireGeo[i].HasIndexBuffer()) continue;

      MeshInfo* mi = &Info[i];
      VertexBuffer* vbToBind = mi->VB;
      unsigned int baseVertex = 0;
      if (mi->vbPoolAlloc.IsValid()) {
        if (VertexPool* vpool = MeshAssetCache::Get().GetVertexPool(mi->vbPoolAlloc.poolId)) {
          if (VertexBuffer* gpu = vpool->GetGPUBuffer()) {
            vbToBind = gpu;
            baseVertex = mi->vbPoolAlloc.offsetElems;
          }
        }
      }
      if (!vbToBind) {
        T8_LOG_ERROR("[SkinnedMesh] Wireframe skipped geometry %zu: no vertex buffer", i);
        continue;
      }
      MeshDrawStateTracker& tracker = MeshDrawStateTracker::Get();
      tracker.BindIndexedGeometry(*T8DeviceContext,
                                  vbToBind,
                                  mi->VertexSize,
                                  0,
                                  m_wireGeo[i].GetIndexBuffer(),
                                  m_wireGeo[i].GetIndexFormat(),
                                  Topology::LINE_LIST);

      m_wireShader->Set(*T8DeviceContext);
      tracker.OnShaderChanged(m_wireShader);
      mi->CB->UpdateFromBuffer(*T8DeviceContext, &wireCB.WVP[0]);
      mi->CB->Set(*T8DeviceContext, 0);
      if (!g_pBaseDriver->UsesGLSL()) {
        mi->InstanceCBGPU->UpdateFromBuffer(*T8DeviceContext, &wireInstanceCB);
        mi->InstanceCBGPU->Set(*T8DeviceContext, 1);
      }

      // Bind bone texture to a slot that cannot alias mesh pixel textures.
      if (m_boneTexture)
        m_boneTexture->SetVS(*T8DeviceContext, BoneTextureSlot, "u_BoneTex");

      // Bind GBuffer depth texture for manual depth comparison in FS
      if (m_wireDepthTex || m_wireDepthTex2) {
        Texture* primaryDepth = m_wireDepthTex ? m_wireDepthTex : m_wireDepthTex2;
        Texture* secondaryDepth = m_wireDepthTex2 ? m_wireDepthTex2 : primaryDepth;
        primaryDepth->Set(*T8DeviceContext, 0, "depthTex");
        secondaryDepth->Set(*T8DeviceContext, 1, "depthTex2");
      }

      T8DeviceContext->DrawIndexed(m_wireGeo[i].GetIndexCount(), 0, baseVertex);
    }
  }

  void RenderSkinnedMesh::DrawSkeleton(int selectedBone,
                                       const std::vector<int>* controlledBones,
                                       const std::vector<int>* previewBones,
                                       const std::vector<int>* pendingBones) {
    if (!m_hasSkin || !m_skelIB || !m_skelVB || !m_lineRenderer.IsReady() || m_skelIndexCount == 0)
      return;

    if (!pScProp || !pScProp->GetPrimaryCamera()) return;
    Camera* cam = pScProp->GetPrimaryCamera();

    UpdateSkeletonPositions();
    m_skelVB->UpdateFromBuffer(*T8DeviceContext, m_skelPositions.data());

    m_lineRenderer.SetDepthTestEnabled(false);
    m_lineRenderer.SetDepthTexture(nullptr);
    m_lineRenderer.SetViewport(m_wireViewW, m_wireViewH);
    m_lineRenderer.SetFarPlane(cam->FPlane);
    m_lineRenderer.DrawLines(transform,
                             cam->VP,
                             XVECTOR3(0.46f, 0.46f, 0.46f, 1.0f),
                             m_skelVB,
                             m_skelIB,
                             m_skelIndexCount,
                             sizeof(float) * 4,
                             IndexBufferFormat::R16);

    if (controlledBones && UpdateHighlightedSkeletonPositions(*controlledBones)) {
      m_lineRenderer.DrawLines(transform,
                               cam->VP,
                               XVECTOR3(1.0f, 0.0f, 0.0f, 1.0f),
                               m_skelSelectedVB,
                               m_skelSelectedIB,
                               m_skelSelectedIndexCount,
                               sizeof(float) * 4,
                               IndexBufferFormat::R16);
    }

    if (previewBones && UpdateHighlightedSkeletonPositions(*previewBones)) {
      m_lineRenderer.DrawLines(transform,
                               cam->VP,
                               XVECTOR3(0.0f, 0.35f, 1.0f, 1.0f),
                               m_skelSelectedVB,
                               m_skelSelectedIB,
                               m_skelSelectedIndexCount,
                               sizeof(float) * 4,
                               IndexBufferFormat::R16);
    }

    if (pendingBones && UpdateHighlightedSkeletonPositions(*pendingBones)) {
      m_lineRenderer.DrawLines(transform,
                               cam->VP,
                               XVECTOR3(1.0f, 0.0f, 1.0f, 1.0f),
                               m_skelSelectedVB,
                               m_skelSelectedIB,
                               m_skelSelectedIndexCount,
                               sizeof(float) * 4,
                               IndexBufferFormat::R16);
    }

    if (UpdateSelectedSkeletonPositions(selectedBone)) {
      m_lineRenderer.DrawLines(transform,
                               cam->VP,
                               XVECTOR3(1.0f, 1.0f, 1.0f, 1.0f),
                               m_skelSelectedVB,
                               m_skelSelectedIB,
                               m_skelSelectedIndexCount,
                               sizeof(float) * 4,
                               IndexBufferFormat::R16);
    }
  }

  // ── Animation update + bone texture upload (call BEFORE render passes) ──

  void RenderSkinnedMesh::UpdateAnimationPose() {
    T8_CPU_WORK("animation.pose_update");
    T8_TELEMETRY_ADD("animation.pose_update.calls", 1);
    if (!m_hasSkin) return;

    // Dump matrices on first frame for debugging
    static bool sDumped = false;
    if (!sDumped && !m_snapshotPoseActive) {
      m_animController.Update(0.0f);
      m_animController.DumpMatrices("anim_debug_bindpose.txt");
      sDumped = true;
    }

    // Update animation
    if (!m_snapshotPoseActive && m_playing && !m_animController.GetKeyframeMode()) {
      m_animController.SetUseSlerp(m_useSlerp);
      float deltaTime = pScProp ? pScProp->FrameDeltaSec : (1.0f / 60.0f);
      m_animController.Update(deltaTime);
    }
  }

  void RenderSkinnedMesh::UploadBoneTexture() {
    T8_CPU_WORK("animation.bone_texture_upload");
    T8_TELEMETRY_ADD("animation.bone_texture_upload.calls", 1);
    if (!m_hasSkin || !m_boneTexture) return;
    if (!T8DeviceContext) {
      T8_LOG_ERROR("[SkinnedMesh] Bone texture upload skipped: device context is unavailable");
      return;
    }
    if (m_boneTexWidth <= 0 || m_boneTexData.empty()) {
      T8_LOG_ERROR("[SkinnedMesh] Bone texture upload skipped: invalid texture backing store (%dx%d, %zu floats)",
                   m_boneTexWidth, m_boneTexWidth, m_boneTexData.size());
      return;
    }

    const std::size_t expectedFloats =
        static_cast<std::size_t>(m_boneTexWidth) * static_cast<std::size_t>(m_boneTexWidth) * 4u;
    if (m_boneTexData.size() < expectedFloats) {
      T8_LOG_ERROR("[SkinnedMesh] Bone texture upload skipped: backing store has %zu floats, expected at least %zu",
                   m_boneTexData.size(), expectedFloats);
      return;
    }

    // Upload bone matrices to texture
    int numBones = m_snapshotPoseActive
      ? static_cast<int>(m_snapshotBoneMatrices.size())
      : m_animController.GetNumBones();
    const XMATRIX44* bones = m_snapshotPoseActive
      ? m_snapshotBoneMatrices.data()
      : m_animController.GetBoneMatrices();
    if (numBones <= 0 || !bones) {
      T8_LOG_ERROR("[SkinnedMesh] Bone texture upload skipped: no bone matrices are available");
      return;
    }

    const int textureBoneCapacity = static_cast<int>(m_boneTexData.size() / 16u);
    int count = (std::min)((std::min)(numBones, kMaxBones), textureBoneCapacity);
    T8_TELEMETRY_ADD("animation.bonesUploaded", static_cast<double>(count));
    if (count <= 0) {
      T8_LOG_ERROR("[SkinnedMesh] Bone texture upload skipped: texture cannot hold any bone matrices");
      return;
    }
    if (numBones > textureBoneCapacity) {
      T8_LOG_ERROR("[SkinnedMesh] Bone matrix count %d exceeds bone texture capacity %d; clamping upload",
                   numBones, textureBoneCapacity);
    }

    std::fill(m_boneTexData.begin(), m_boneTexData.end(), 0.0f);
    for (int b = 0; b < count; b++) {
      int texelBase = b * 4 * 4;
      memcpy(&m_boneTexData[texelBase],      &bones[b].m[0][0], sizeof(float) * 4u);
      memcpy(&m_boneTexData[texelBase + 4],  &bones[b].m[1][0], sizeof(float) * 4u);
      memcpy(&m_boneTexData[texelBase + 8],  &bones[b].m[2][0], sizeof(float) * 4u);
      memcpy(&m_boneTexData[texelBase + 12], &bones[b].m[3][0], sizeof(float) * 4u);
    }
    m_boneTexture->UpdateFloatData(*T8DeviceContext, m_boneTexWidth, m_boneTexWidth,
                                    m_boneTexData.data());
  }

  void RenderSkinnedMesh::UpdateAnimationAndBones() {
    T8_CPU_WORK("animation.update_and_upload");
    T8_TELEMETRY_ADD("animation.update_and_upload.calls", 1);
    UpdateAnimationPose();
    UploadBoneTexture();
  }

  void RenderSkinnedMesh::ExportBoneMatrices(std::vector<XMATRIX44>& out) const {
    out.clear();
    if (!m_hasSkin) return;
    int numBones = m_snapshotPoseActive
      ? static_cast<int>(m_snapshotBoneMatrices.size())
      : m_animController.GetNumBones();
    int count = (numBones < kMaxBones) ? numBones : kMaxBones;
    if (count <= 0) return;
    if (m_snapshotPoseActive) {
      out.assign(m_snapshotBoneMatrices.begin(), m_snapshotBoneMatrices.begin() + count);
      return;
    }
    const XMATRIX44* bones = m_animController.GetBoneMatrices();
    out.assign(bones, bones + count);
  }

  void RenderSkinnedMesh::ApplySnapshotBoneMatrices(const std::vector<XMATRIX44>& matrices) {
    m_snapshotBoneMatrices = matrices;
    if (static_cast<int>(m_snapshotBoneMatrices.size()) > kMaxBones)
      m_snapshotBoneMatrices.resize(kMaxBones);
    m_snapshotPoseActive = !m_snapshotBoneMatrices.empty();
  }

  void RenderSkinnedMesh::ClearSnapshotBoneMatrices() {
    m_snapshotPoseActive = false;
    m_snapshotBoneMatrices.clear();
  }

  // ── Main draw ──────────────────────────────────────────

  void RenderSkinnedMesh::Draw(float *t, float *vp) {
    T8_TELEMETRY_ADD("render.skinned_mesh.draw.calls", 1);
    if (t) transform = t;  // Accept world transform from PrimitiveInstance

    if (!m_hasSkin) {
      // Fall back to static rendering
      RenderMesh::Draw(t, vp);
      return;
    }

    // Now do the actual draw using base CBuffer + bone texture
    // (animation update + texture upload already done in UpdateAnimationAndBones)
    if (!pScProp || !pScProp->GetPrimaryCamera()) {
      T8_LOG_ERROR("[SkinnedMesh] Draw skipped: missing scene camera");
      return;
    }
    Camera *pActualCamera = pScProp->GetPrimaryCamera();
    XMATRIX44 VP = pActualCamera->VP;

    m_totalSubsets = m_drawnSubsets = m_culledMeshes = 0;

    uint8_t currentPass = gKey.getPass();
    const bool forwardDrawsAll = m_forwardPassDrawsAll && currentPass == PassType::FORWARD;
    MeshDrawStateTracker& tracker = MeshDrawStateTracker::Get();
    const bool ownsScope = !tracker.InScope();
    if (ownsScope) tracker.Begin();
    const bool usesGLSL = g_pBaseDriver->UsesGLSL();
    const float parallaxSettings[8] = {
        m_fParallaxLowSamples, m_fParallaxHighSamples, m_fParallaxHeight, m_fParallaxEnabled,
        m_fParallaxShadowMinLayers, m_fParallaxShadowMaxLayers, m_fParallaxShadowSoftness,
        m_fParallaxShadowStrength};
    RenderMesh::SharedFrameConstants* sharedFrame = nullptr;
    bool sharedFrameResolved = false;

    std::vector<std::size_t> geometryOrder(Info.size());
    for (std::size_t i = 0; i < Info.size(); i++) geometryOrder[i] = i;
    if (currentPass == PassType::FORWARD) {
      std::stable_sort(geometryOrder.begin(), geometryOrder.end(),
        [&](std::size_t a, std::size_t b) {
          int groupA = GeometryForwardGroup(Info[a], forwardDrawsAll);
          int groupB = GeometryForwardGroup(Info[b], forwardDrawsAll);
          if (groupA != groupB)
            return groupA < groupB;
          float da = GeometryForwardDistanceSq(Info[a], transform, pActualCamera->Eye, forwardDrawsAll);
          float db = GeometryForwardDistanceSq(Info[b], transform, pActualCamera->Eye, forwardDrawsAll);
          return da > db;
        });
      } else if (currentPass == PassType::GBUFFER || currentPass == PassType::SHADOW_MAP || currentPass == PassType::RADIAL_DEPTH) {
        std::stable_sort(geometryOrder.begin(), geometryOrder.end(),
          [&](std::size_t a, std::size_t b) {
            return GeometryNonForwardGroup(Info[a], currentPass) < GeometryNonForwardGroup(Info[b], currentPass);
          });
    }

    for (std::size_t oi = 0; oi < geometryOrder.size(); oi++) {
      std::size_t i = geometryOrder[oi];
      MeshInfo *it_MeshInfo = &Info[i];
      if (!it_MeshInfo->visible) continue;

      // Frame constants are shared per view/pass; the per-mesh instance and material blocks
      // carry the geometry and material values.
      RenderMesh::MeshInstanceCBuffer& instanceCB = it_MeshInfo->InstanceCB;
      instanceCB.WVP = transform * VP;
      instanceCB.World = transform;
      instanceCB.WorldView = transform * pActualCamera->View;
      instanceCB.TimeParams = XVECTOR3(pScProp->TimeSeconds,
                                       pScProp->Water.vertexWaveScale,
                                       pScProp->Water.displacementScale,
                                       pScProp->Water.fakeRipplesEnabled ? 1.0f : 0.0f);

      if (!usesGLSL && !sharedFrameResolved) {
        bool fill = false;
        sharedFrame = RenderMesh::SharedFrameConstants::Acquire(
            T8Device, RenderMesh::SharedFrameConstants::Kind::Static,
            *pActualCamera, *pScProp, parallaxSettings, fill);
        if (sharedFrame && fill) {
          RenderMesh::FillSharedFrameConstants(RenderMesh::SharedFrameConstants::Kind::Static,
                                               *pActualCamera, *pScProp, parallaxSettings, sharedFrame->data);
          sharedFrame->Commit(*T8DeviceContext);
        }
        sharedFrameResolved = true;
      }
      if (usesGLSL || !sharedFrame) {
        RenderMesh::FillSharedFrameConstants(RenderMesh::SharedFrameConstants::Kind::Static,
                                             *pActualCamera, *pScProp, parallaxSettings, it_MeshInfo->FrameCB);
      }

      unsigned int stride = it_MeshInfo->VertexSize;
      unsigned int offset = 0;

      ShaderBase *s = nullptr;

      // Phase A.5 step 3: bind shared VB pool. Falls back to legacy
      // per-asset VB if the asset wasn't pool-populated (shouldn't
      // happen post step 1 but kept defensive).
      VertexBuffer* vbToBind = it_MeshInfo->VB;
      if (it_MeshInfo->vbPoolAlloc.IsValid()) {
        if (VertexPool* vpool = MeshAssetCache::Get().GetVertexPool(it_MeshInfo->vbPoolAlloc.poolId)) {
          if (VertexBuffer* gpu = vpool->GetGPUBuffer()) {
            vbToBind = gpu;
          }
        }
      }
      if (!vbToBind) {
        T8_LOG_ERROR("[SkinnedMesh] Skipped geometry %zu: no uploaded vertex buffer", i);
        continue;
      }

      std::size_t numSubsets = it_MeshInfo->SubSets.size();
      std::vector<std::size_t> drawOrder(numSubsets);
      for (std::size_t k = 0; k < numSubsets; k++) drawOrder[k] = k;
      std::stable_sort(drawOrder.begin(), drawOrder.end(),
        [&](std::size_t a, std::size_t b) {
          if (currentPass == PassType::FORWARD) {
            int groupA = ForwardSubsetGroup(it_MeshInfo->SubSets[a], forwardDrawsAll);
            int groupB = ForwardSubsetGroup(it_MeshInfo->SubSets[b], forwardDrawsAll);
            if (groupA != groupB)
              return groupA < groupB;
            float da = SubsetDistanceSqToCamera(it_MeshInfo->SubSets[a], transform, pActualCamera->Eye);
            float db = SubsetDistanceSqToCamera(it_MeshInfo->SubSets[b], transform, pActualCamera->Eye);
            return da > db;
          }
          if (currentPass == PassType::GBUFFER || currentPass == PassType::SHADOW_MAP || currentPass == PassType::RADIAL_DEPTH) {
            int groupA = NonForwardSubsetGroup(it_MeshInfo->SubSets[a]);
            int groupB = NonForwardSubsetGroup(it_MeshInfo->SubSets[b]);
            if (groupA != groupB)
              return groupA < groupB;
          }
          ShaderKey ka(it_MeshInfo->SubSets[a].key.bits); ka.setPass(currentPass);
          ShaderKey kb(it_MeshInfo->SubSets[b].key.bits); kb.setPass(currentPass);
          return ka.bits < kb.bits;
        });

      for (std::size_t ki = 0; ki < numSubsets; ki++) {
        std::size_t k = drawOrder[ki];
        m_totalSubsets++;
        SubSetInfo *sub_info = &it_MeshInfo->SubSets[k];

        if (!ShouldDrawSubsetInPass(*sub_info, currentPass, forwardDrawsAll))
          continue;

        // Bind-pose CPU AABBs are not conservative for GPU-skinned vertices.
        // Draw all skinned subsets until we have animation-aware bounds.

        // Phase B step 2: read material data via the deduplicated
        // MaterialAsset. Mirrors RenderMesh::Draw.
        const MaterialAsset* mat = sub_info->matAsset;
        const MaterialParams* mp = mat ? &mat->params : nullptr;
        RenderMesh::MeshMaterialCBuffer& materialCB = sub_info->MaterialCB;
        if (mp) {
          FillCBufferFromMaterial(materialCB, *mp);
          materialCB.Intensities.w = (float)sub_info->MatID;
        } else {
          materialCB.AmbientColor = sub_info->AmbientColor;
          materialCB.DiffuseColor = sub_info->DiffuseColor;
          materialCB.SpecularColor = sub_info->SpecularColor;
          materialCB.PBRParams = sub_info->PBRParams;
          materialCB.Intensities = sub_info->Intensities;
          materialCB.Intensities.w = (float)sub_info->MatID;
          materialCB.EmissiveColor = sub_info->EmissiveColor;
          materialCB.AlphaParams = XVECTOR3((float)sub_info->AlphaMode, sub_info->AlphaCutoff, sub_info->DoubleSided ? 1.0f : 0.0f, sub_info->TransmissionFactor);
          materialCB.TexCoordSets = XVECTOR3((float)sub_info->DiffuseTexCoord, (float)sub_info->NormalTexCoord, (float)sub_info->MetallicTexCoord, (float)sub_info->EmissiveTexCoord);
          materialCB.MaterialParams9 = XVECTOR3((float)sub_info->SpecularColorTexCoord, sub_info->NormalScale, (float)sub_info->LightmapTexCoord, sub_info->LightmapIntensity);
          materialCB.LightmapUVTransform0 = sub_info->LightmapUVTransform0;
          materialCB.LightmapUVTransform1 = sub_info->LightmapUVTransform1;
        }
        materialCB.ForwardParams = XVECTOR3((float)g_pBaseDriver->width, (float)g_pBaseDriver->height, Textures[7] ? 1.0f : 0.0f, mp ? mp->ior : sub_info->IOR);
        float emissiveMul = pScProp ? pScProp->MaterialEmissiveIntensity : 1.0f;
        float transmissionMul = pScProp ? pScProp->MaterialTransmissionMultiplier : 1.0f;
        float refractionStrength = pScProp ? pScProp->MaterialRefractionStrength : 0.03f;
        float lightmapMul = pScProp ? (std::max)(0.0f, pScProp->LightmapIntensity) : 1.0f;
        float iblFactor = pScProp ? pScProp->IBLFactor : 1.0f;
        float iblMipCount = pScProp ? pScProp->IBLMipCount : 4.0f;
        float iblDiffuseMipLevel = pScProp ? pScProp->IBLDiffuseMipLevel : 4.0f;
        float iblBrdfLutEnabled = pScProp ? pScProp->IBLBRDFLUTEnabled : 0.0f;
        if (mp) {
          materialCB.MaterialParams  = XVECTOR3(mp->clearcoatFactor, mp->clearcoatRoughness, mp->unlit ? 1.0f : 0.0f, emissiveMul);
          materialCB.MaterialParams5 = XVECTOR3(mat->textures[(int)MatTexSlot::SheenColor]     ? 1.0f : 0.0f,
                                             mat->textures[(int)MatTexSlot::SheenRoughness] ? 1.0f : 0.0f,
                                             static_cast<float>(mp->sheenColorTexCoord),
                                             static_cast<float>(mp->sheenRoughTexCoord));
          materialCB.MaterialParams6 = XVECTOR3(mat->textures[(int)MatTexSlot::Clearcoat]          ? 1.0f : 0.0f,
                                             mat->textures[(int)MatTexSlot::ClearcoatRoughness] ? 1.0f : 0.0f,
                                             static_cast<float>(mp->clearcoatTexCoord),
                                             static_cast<float>(mp->clearcoatRoughTexCoord));
          materialCB.MaterialParams7 = XVECTOR3(mat->textures[(int)MatTexSlot::Occlusion] ? 1.0f : 0.0f,
                                             mp->occlusionStrength,
                                             static_cast<float>(mp->occlusionTexCoord),
                                             mat->textures[(int)MatTexSlot::Transmission] ? 1.0f : 0.0f);
          materialCB.MaterialParams8 = XVECTOR3(static_cast<float>(mp->transmissionTexCoord),
                                             mat->textures[(int)MatTexSlot::SpecularFactor] ? 1.0f : 0.0f,
                                             static_cast<float>(mp->specFactorTexCoord),
                                             mat->textures[(int)MatTexSlot::SpecularColor]  ? 1.0f : 0.0f);
        } else {
          materialCB.MaterialParams = XVECTOR3(sub_info->ClearcoatFactor, sub_info->ClearcoatRoughness, sub_info->Unlit ? 1.0f : 0.0f, emissiveMul);
          materialCB.MaterialParams5 = XVECTOR3(sub_info->SheenColorTex ? 1.0f : 0.0f, sub_info->SheenRoughnessTex ? 1.0f : 0.0f, (float)sub_info->SheenColorTexCoord, (float)sub_info->SheenRoughnessTexCoord);
          materialCB.MaterialParams6 = XVECTOR3(sub_info->ClearcoatTex ? 1.0f : 0.0f, sub_info->ClearcoatRoughnessTex ? 1.0f : 0.0f, (float)sub_info->ClearcoatTexCoord, (float)sub_info->ClearcoatRoughnessTexCoord);
          materialCB.MaterialParams7 = XVECTOR3(sub_info->OcclusionTex ? 1.0f : 0.0f, sub_info->OcclusionStrength, (float)sub_info->OcclusionTexCoord, sub_info->TransmissionTex ? 1.0f : 0.0f);
          materialCB.MaterialParams8 = XVECTOR3((float)sub_info->TransmissionTexCoord, sub_info->SpecularFactorTex ? 1.0f : 0.0f, (float)sub_info->SpecularFactorTexCoord, sub_info->SpecularColorTex ? 1.0f : 0.0f);
        }
        materialCB.MaterialParams9.w *= lightmapMul;
        materialCB.MaterialParams2 = XVECTOR3(transmissionMul, refractionStrength, Textures[9] ? 1.0f : 0.0f, iblFactor);
        materialCB.MaterialParams3 = XVECTOR3(iblMipCount, iblBrdfLutEnabled, iblDiffuseMipLevel, 0.0f);

        // Phase A.5 step 3: bind shared IB pool.
        IndexBuffer* ibToBind = sub_info->IB;
        if (sub_info->ibPoolAlloc.IsValid()) {
          if (IndexPool* ipool = MeshAssetCache::Get().GetIndexPool(sub_info->ibPoolAlloc.poolId)) {
            if (IndexBuffer* gpu = ipool->GetGPUBuffer()) {
              ibToBind = gpu;
            }
          }
        }
        if (!ibToBind) {
          T8_LOG_ERROR("[SkinnedMesh] Skipped subset %zu: no uploaded index buffer", k);
          continue;
        }
        tracker.BindIndexedGeometry(*T8DeviceContext,
                                    vbToBind,
                                    stride,
                                    offset,
                                    ibToBind,
                                    sub_info->IB32Bit ? IndexBufferFormat::R32 : IndexBufferFormat::R16,
                                    Topology::TRIANLE_LIST);

        ShaderKey finalKey(sub_info->key.bits);
        finalKey.setPass(gKey.getPass());
        constexpr uint64_t featureMask = (1ull << ShaderKey::PASS_SHIFT) - 1ull;
        finalKey.bits |= (gKey.bits & featureMask);
        if (finalKey.has(ShaderKey::HEIGHT_MAP) && m_fParallaxEnabled > 0.5f) {
          uint8_t pass = finalKey.getPass();
          if (pass == PassType::GBUFFER || pass == PassType::FORWARD) {
            finalKey.bits |= ShaderKey::PARALLAX;
          }
        }

        s = g_pBaseDriver->GetShader(finalKey, m_shaderFamily);
        if (!s) continue;

        // Match RenderMesh's one-pass forward fallback blend selection.
        if (forwardDrawsAll) {
          g_pBaseDriver->SetBlendState(IsForwardOnlySubset(*sub_info)
              ? BaseDriver::ALPHA_BLEND : BaseDriver::BLEND_OPAQUE);
        }

        BaseDriver::FaceCulling prevCull = g_pBaseDriver->m_FaceCulling;
        bool changedCull = sub_info->DoubleSided && prevCull != BaseDriver::FRONT_AND_BACK;
        if (changedCull) {
          g_pBaseDriver->SetCullFace(BaseDriver::FRONT_AND_BACK);
        }

        s->Set(*T8DeviceContext);
        tracker.OnShaderChanged(s);
        if (usesGLSL) {
          RenderMesh::CBuffer combined;
          CopyInstanceToCombined(combined, it_MeshInfo->InstanceCB);
          CopyFrameToCombined(combined, it_MeshInfo->FrameCB);
          CopyMaterialToCombined(combined, sub_info->MaterialCB);
          tracker.UpdateAndBindConstantBuffer(*T8DeviceContext, it_MeshInfo->CB, 0,
                                              &combined, sizeof(RenderMesh::CBuffer));
        } else {
          if (sharedFrame) {
            tracker.BindConstantBuffer(*T8DeviceContext, sharedFrame->gpu, 0);
          } else {
            tracker.UpdateAndBindConstantBuffer(*T8DeviceContext, it_MeshInfo->FrameCBGPU, 0,
                                                &it_MeshInfo->FrameCB,
                                                sizeof(RenderMesh::MeshFrameCBuffer));
          }
          tracker.UpdateAndBindConstantBuffer(*T8DeviceContext, it_MeshInfo->InstanceCBGPU, 1,
                                              &it_MeshInfo->InstanceCB,
                                              sizeof(RenderMesh::MeshInstanceCBuffer));
          tracker.UpdateAndBindConstantBuffer(*T8DeviceContext, it_MeshInfo->MaterialCBGPU, 2,
                                              &sub_info->MaterialCB,
                                              sizeof(RenderMesh::MeshMaterialCBuffer));
        }

        // Bind bone texture to a slot that cannot alias mesh pixel textures.
        if (m_boneTexture)
          m_boneTexture->SetVS(*T8DeviceContext, BoneTextureSlot, "u_BoneTex");

        if (s->key.has(ShaderKey::DIFFUSE_MAP) && sub_info->DiffuseTex) {
          sub_info->DiffuseTex->Set(*T8DeviceContext, 0, "DiffuseTex");
          sub_info->DiffuseTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::SPECULAR_MAP) && sub_info->SpecularTex) {
          sub_info->SpecularTex->Set(*T8DeviceContext, 1, "SpecularTex");
          sub_info->SpecularTex->SetSampler(*T8DeviceContext, 1);
        }
        if (s->key.has(ShaderKey::GLOSS_MAP) && sub_info->GlossfTex) {
          sub_info->GlossfTex->Set(*T8DeviceContext, 2, "GlossTex");
          sub_info->GlossfTex->SetSampler(*T8DeviceContext, 2);
        }
        if (s->key.has(ShaderKey::NORMAL_MAP) && sub_info->NormalTex) {
          sub_info->NormalTex->Set(*T8DeviceContext, 3, "NormalTex");
          sub_info->NormalTex->SetSampler(*T8DeviceContext, 3);
        }
        if (EnvMap) {
          EnvMap->Set(*T8DeviceContext, 4, "texEnv");
          EnvMap->SetSampler(*T8DeviceContext, EnvSamplerSlot);
        }
        if (s->key.has(ShaderKey::HEIGHT_MAP) && sub_info->ParalaxTex) {
          sub_info->ParalaxTex->Set(*T8DeviceContext, 5, "HeightTex");
          sub_info->ParalaxTex->SetSampler(*T8DeviceContext, 5);
        }
        if (s->key.has(ShaderKey::METALLIC_MAP) && sub_info->MetallicTex) {
          sub_info->MetallicTex->Set(*T8DeviceContext, 6, "MetallicTex");
          sub_info->MetallicTex->SetSampler(*T8DeviceContext, 6);
        }
        if (Textures[7]) {
          Textures[7]->Set(*T8DeviceContext, 7, "SceneDepthTex");
          Textures[7]->SetSampler(*T8DeviceContext, 7);
        }
        if (s->key.has(ShaderKey::EMISSIVE_MAP) && sub_info->EmissiveTex) {
          sub_info->EmissiveTex->Set(*T8DeviceContext, 8, "EmissiveTex");
          sub_info->EmissiveTex->SetSampler(*T8DeviceContext, 8);
        }
        if (Textures[9]) {
          Textures[9]->Set(*T8DeviceContext, 9, "SceneColorTex");
          Textures[9]->SetSampler(*T8DeviceContext, 9);
        }
        if (Textures[EnvironmentTextureSlot::DiffuseIBL]) {
          Textures[EnvironmentTextureSlot::DiffuseIBL]->Set(*T8DeviceContext, EnvironmentTextureSlot::DiffuseIBL, "texIBLDiffuse");
          Textures[EnvironmentTextureSlot::DiffuseIBL]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::DiffuseIBL);
        }
        if (Textures[EnvironmentTextureSlot::SpecularIBL]) {
          Textures[EnvironmentTextureSlot::SpecularIBL]->Set(*T8DeviceContext, EnvironmentTextureSlot::SpecularIBL, "texIBLSpecular");
          Textures[EnvironmentTextureSlot::SpecularIBL]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::SpecularIBL);
        }
        if (Textures[EnvironmentTextureSlot::BrdfLUT]) {
          Textures[EnvironmentTextureSlot::BrdfLUT]->Set(*T8DeviceContext, EnvironmentTextureSlot::BrdfLUT, "texIBLBRDF");
          Textures[EnvironmentTextureSlot::BrdfLUT]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::BrdfLUT);
        }
        if (Textures[EnvironmentTextureSlot::CharlieIBL]) {
          Textures[EnvironmentTextureSlot::CharlieIBL]->Set(*T8DeviceContext, EnvironmentTextureSlot::CharlieIBL, "texIBLCharlie");
          Textures[EnvironmentTextureSlot::CharlieIBL]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::CharlieIBL);
        }
        if (Textures[EnvironmentTextureSlot::CharlieLUT]) {
          Textures[EnvironmentTextureSlot::CharlieLUT]->Set(*T8DeviceContext, EnvironmentTextureSlot::CharlieLUT, "texIBLCharlieLUT");
          Textures[EnvironmentTextureSlot::CharlieLUT]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::CharlieLUT);
        }
        if (Textures[EnvironmentTextureSlot::SheenELUT]) {
          Textures[EnvironmentTextureSlot::SheenELUT]->Set(*T8DeviceContext, EnvironmentTextureSlot::SheenELUT, "texIBLSheenELUT");
          Textures[EnvironmentTextureSlot::SheenELUT]->SetSampler(*T8DeviceContext, EnvironmentTextureSlot::SheenELUT);
        }
        if (s->key.has(ShaderKey::SHEEN_COLOR_MAP) && sub_info->SheenColorTex) {
          sub_info->SheenColorTex->Set(*T8DeviceContext, MaterialTextureSlot::SheenColor, "SheenColorTex");
          sub_info->SheenColorTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::SHEEN_ROUGHNESS_MAP) && sub_info->SheenRoughnessTex) {
          sub_info->SheenRoughnessTex->Set(*T8DeviceContext, MaterialTextureSlot::SheenRoughness, "SheenRoughnessTex");
          sub_info->SheenRoughnessTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::CLEARCOAT_MAP) && sub_info->ClearcoatTex) {
          sub_info->ClearcoatTex->Set(*T8DeviceContext, MaterialTextureSlot::Clearcoat, "ClearcoatTex");
          sub_info->ClearcoatTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::CLEARCOAT_ROUGHNESS_MAP) && sub_info->ClearcoatRoughnessTex) {
          sub_info->ClearcoatRoughnessTex->Set(*T8DeviceContext, MaterialTextureSlot::ClearcoatRoughness, "ClearcoatRoughnessTex");
          sub_info->ClearcoatRoughnessTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::OCCLUSION_MAP) && sub_info->OcclusionTex) {
          sub_info->OcclusionTex->Set(*T8DeviceContext, MaterialTextureSlot::Occlusion, "OcclusionTex");
          sub_info->OcclusionTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::SPECULAR_FACTOR_MAP) && sub_info->SpecularFactorTex) {
          sub_info->SpecularFactorTex->Set(*T8DeviceContext, MaterialTextureSlot::SpecularFactor, "SpecularFactorTex");
          sub_info->SpecularFactorTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::SPECULAR_COLOR_MAP) && sub_info->SpecularColorTex) {
          sub_info->SpecularColorTex->Set(*T8DeviceContext, MaterialTextureSlot::SpecularColor, "SpecularColorTex");
          sub_info->SpecularColorTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::TRANSMISSION_MAP) && sub_info->TransmissionTex) {
          sub_info->TransmissionTex->Set(*T8DeviceContext, MaterialTextureSlot::Transmission, "TransmissionTex");
          sub_info->TransmissionTex->SetSampler(*T8DeviceContext, MaterialSamplerSlot);
        }
        if (s->key.has(ShaderKey::LIGHTMAP_MAP) && sub_info->LightmapTex) {
          sub_info->LightmapTex->Set(*T8DeviceContext, MaterialTextureSlot::Lightmap, "LightmapTex");
          sub_info->LightmapTex->SetSampler(*T8DeviceContext, LightmapSamplerSlot);
        }

        // Phase A.5 step 3: pool offsets steer the draw to this
        // submesh's allocation.
        if (sub_info->ibPoolAlloc.IsValid() && it_MeshInfo->vbPoolAlloc.IsValid()) {
          T8DeviceContext->DrawIndexed(sub_info->ibPoolAlloc.count,
                                       sub_info->ibPoolAlloc.offsetElems,
                                       it_MeshInfo->vbPoolAlloc.offsetElems);
        } else {
          T8DeviceContext->DrawIndexed(sub_info->NumVertex, 0, 0);
        }
        if (changedCull) {
          g_pBaseDriver->SetCullFace(prevCull);
        }
        m_drawnSubsets++;
      }
    }

    if (ownsScope) tracker.End();
  }

  void RenderSkinnedMesh::Destroy() {
    if (m_boneTexture) { m_boneTexture->release(); m_boneTexture = nullptr; }
    m_boneTexData.clear();
    m_boneTexWidth = 0;
    m_snapshotBoneMatrices.clear();
    m_snapshotPoseActive = false;

    m_lineRenderer.Destroy();
    for (auto& wg : m_wireGeo)
      wg.Destroy();
    m_wireGeo.clear();
    m_wireShader = nullptr;
    if (m_skelVB) { m_skelVB->release(); m_skelVB = nullptr; }
    if (m_skelIB) { m_skelIB->release(); m_skelIB = nullptr; }
    if (m_skelSelectedVB) { m_skelSelectedVB->release(); m_skelSelectedVB = nullptr; }
    if (m_skelSelectedIB) { m_skelSelectedIB->release(); m_skelSelectedIB = nullptr; }
    m_skelIndexCount = 0;
    m_skelPositions.clear();
    m_skelSegments.clear();
    m_skelSelectedVertexCapacity = 0;
    m_skelSelectedIndexCapacity = 0;
    m_skelSelectedIndexCount = 0;
    m_skelSelectedPositions.clear();
    m_wireDepthTex = nullptr;
    m_wireDepthTex2 = nullptr;

    RenderMesh::Destroy();
    m_skinnedCBuffers.clear();
    m_skinnedQTBuffers.clear();
    m_hasSkin = false;
  }

} // namespace t850
