#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace t850 {
  struct SandboxProfileDesc;

  struct RuntimeProfileInfo {
    std::string platform;
    std::string architecture;
    std::string gpuName;
    std::string gpuVendor;
    std::string gpuFamily;
    std::string deviceModel;
    std::string recommendedProfile;
  };

  enum class ProfileCompressedTexturePolicy : uint8_t {
    BcWhenSupported = 0,       // use BC1/2/3 directly if device.supportsBCTextureCompression
    DecompressToRGBA8 = 1      // always CPU-decompress to RGBA8
  };

  enum class ProfileFloatCubePolicy : uint8_t {
    Rgba16FWhenNotFilterable = 0, // RGBA32F iff device.supports32BitFloatFiltering, else RGBA16F
    AlwaysRgba16F = 1
  };

  enum class ProfileBorderColorPolicy : uint8_t {
    WhiteWhenSupported = 0, // ClampToBorder+OpaqueWhite iff family Apple7+, else ClampToEdge (Simulator/A12/A13 safe)
    ClampToEdge = 1         // force edge mode (forced for a test override)
  };

  struct ProfileTextureFormatPolicy {
    ProfileCompressedTexturePolicy compressedTextures = ProfileCompressedTexturePolicy::BcWhenSupported;
    ProfileFloatCubePolicy floatCubeMaps = ProfileFloatCubePolicy::Rgba16FWhenNotFilterable;
    ProfileBorderColorPolicy depthBorderColor = ProfileBorderColorPolicy::WhiteWhenSupported;
  };

  struct ProfileGpuLimits {
    // Required minimums for a target; Metal supplies the available values from the Apple family table
    // and device properties. 0 = no requirement.
    uint32_t argumentBufferTier = 0;        // 1 or 2 (Metal argument buffer tier)
    uint32_t maxColorAttachments = 0;       // colour targets per pass
    uint32_t maxColorBytesPerPixel = 0;     // sum over all colour attachments of one target
    uint32_t maxSamplersPerStage = 0;       // argument-buffer samplers in one shader stage
    uint32_t maxTexturesPerStage = 0;       // argument-buffer textures in one shader stage
    uint32_t maxBuffersPerStage = 0;        // argument-buffer buffers in one shader stage
    uint32_t maxThreadgroupMemoryBytes = 0; // compute threadgroup memory
    uint64_t maxBufferLengthBytes = 0;      // MTLBuffer maximum length
  };

  struct ProfileRenderTargetLayoutDesc {
    std::string name;                       // semantic name scenes use, e.g. "gbuffer"
    std::vector<std::string> colorFormats;  // BaseRT format names (RenderGraph::ResolveColorFormat names)
  };

  struct ProfileTargetDesc {
    // Existing fields (unchanged, used by the sandbox profile UI/matching):
    std::string label;
    std::string name;        // target id: "macos", "ios", "pc/x64", ...
    std::string platform;
    std::string architecture;
    std::string gpuFamily;
    // Target architecture fields (defaults keep existing rows unchanged):
    std::vector<ProfileRenderTargetLayoutDesc> layouts; // target-owned named layouts; empty => default table
    ProfileTextureFormatPolicy textureFormatPolicy;
    std::vector<std::string> targetShaders; // stems that have targets/<target>/<stem>.metal files
    std::string backend;                    // required backend id ("" = any; "metal" only for ios; macos is "")
    std::vector<std::string> shaderFlows;   // permitted Metal shader flows (empty = any); target states its set
    ProfileGpuLimits requiredLimits;
  };

  void SetAndroidBuildInfo(std::string manufacturer, std::string model, std::string hardware, std::string board, std::string socModel);
  void SetRuntimeGpuInfo(std::string name, uint32_t vendorId, uint32_t deviceId);
  const RuntimeProfileInfo& GetRuntimeProfileInfo();
  void RefreshRuntimeProfileInfo();

  const std::vector<ProfileTargetDesc>& GetProfileTargets();
  int DefaultProfileTargetIndex();
  int ProfileTargetIndexByName(const std::string& name);
  int FindProfileTargetIndexByName(const std::string& name); // -1 on miss
  std::string ActiveProfileName();
  void ApplyProfileTarget(SandboxProfileDesc& profile, int targetIndex);

  const ProfileTargetDesc& GetActiveProfileTarget();
  bool ValidateProfileTargetForBackend(const ProfileTargetDesc& target,
                                       const std::string& hostPlatform,
                                       const std::string& backend,
                                       const std::string& shaderFlow,
                                       std::string* diagnostic = nullptr);
  const std::vector<ProfileRenderTargetLayoutDesc>& GetDefaultRenderTargetLayouts();
  bool ResolveProfileRenderTargetLayout(const ProfileTargetDesc& target,
                                        const std::string& layoutName,
                                        ProfileRenderTargetLayoutDesc& out,
                                        std::string* diagnostic = nullptr);
  bool ResolveProfileRenderTargetLayout(const std::string& layoutName,
                                        ProfileRenderTargetLayoutDesc& out,
                                        std::string* diagnostic = nullptr);
  std::string CheckProfileGpuLimits(const ProfileGpuLimits& required,
                                    const ProfileGpuLimits& available);

  int ScoreSceneProfileMatch(const SandboxProfileDesc& profile, const std::string& modelKey = {}, bool* usedFallback = nullptr);
  int ScoreSceneProfileMatchForRuntime(const SandboxProfileDesc& profile,
                                       const RuntimeProfileInfo& runtime,
                                       const std::string& modelKey = {},
                                       bool* usedFallback = nullptr);
}
