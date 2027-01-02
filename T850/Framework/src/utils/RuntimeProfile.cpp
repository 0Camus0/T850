#include <pch.h>

#include <utils/RuntimeProfile.h>
#include <utils/Log.h>
#include <Config.h>
#include <core/Config.h>
#include <scene/SceneDescriptor.h>

#include <algorithm>
#include <cctype>
#include <mutex>
#include <sstream>

#if defined(OS_WINDOWS)
#include <dxgi1_6.h>
#include <wrl/client.h>
#endif

namespace t850 {
  namespace {
    RuntimeProfileInfo g_runtimeProfile;
    bool g_runtimeProfileDirty = true;
    std::string g_androidManufacturer;
    std::string g_androidModel;
    std::string g_androidHardware;
    std::string g_androidBoard;
    std::string g_androidSocModel;
    std::string g_gpuNameOverride;
    uint32_t g_gpuVendorId = 0;
    uint32_t g_gpuDeviceId = 0;

    std::string Lower(std::string value) {
      std::transform(value.begin(), value.end(), value.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
      });
      return value;
    }

    bool Contains(const std::string& haystack, const std::string& needle) {
      return Lower(haystack).find(Lower(needle)) != std::string::npos;
    }

    std::string DetectPlatform() {
#if defined(OS_ANDROID)
      return "android";
#elif defined(OS_WINDOWS)
      return "windows";
#elif defined(OS_IOS)
      return "ios";
#elif defined(OS_MAC)
      return "macos";
#elif defined(OS_LINUX)
      return "linux";
#else
      return "unknown";
#endif
    }

    std::string DetectArchitecture() {
#if defined(_M_X64) || defined(__x86_64__) || defined(__amd64__)
      return "x64";
#elif defined(_M_ARM64) || defined(__aarch64__)
      return "arm64";
#elif defined(_M_IX86) || defined(__i386__)
      return "x86";
#else
      return "unknown";
#endif
    }

#if defined(OS_WINDOWS)
    std::string WideToUtf8(const wchar_t* wide) {
      if (!wide || !*wide) return {};
      int needed = WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
      if (needed <= 1) return {};
      std::string out((size_t)needed - 1, '\0');
      WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), needed, nullptr, nullptr);
      return out;
    }

    bool DetectWindowsDxgiGpu(std::string& name, uint32_t& vendorId, uint32_t& deviceId) {
      using Microsoft::WRL::ComPtr;
      ComPtr<IDXGIFactory6> factory6;
      if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory6)))) {
        ComPtr<IDXGIAdapter1> adapter;
        for (UINT index = 0; factory6->EnumAdapterByGpuPreference(index, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, IID_PPV_ARGS(&adapter)) != DXGI_ERROR_NOT_FOUND; ++index) {
          DXGI_ADAPTER_DESC1 desc = {};
          if (FAILED(adapter->GetDesc1(&desc)) || (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) continue;
          name = WideToUtf8(desc.Description);
          vendorId = desc.VendorId;
          deviceId = desc.DeviceId;
          return true;
        }
      }

      ComPtr<IDXGIFactory1> factory;
      if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return false;
      ComPtr<IDXGIAdapter1> adapter;
      for (UINT index = 0; factory->EnumAdapters1(index, &adapter) != DXGI_ERROR_NOT_FOUND; ++index) {
        DXGI_ADAPTER_DESC1 desc = {};
        if (FAILED(adapter->GetDesc1(&desc)) || (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) continue;
        name = WideToUtf8(desc.Description);
        vendorId = desc.VendorId;
        deviceId = desc.DeviceId;
        return true;
      }
      return false;
    }
#endif

    std::string VendorName(uint32_t vendorId, const std::string& gpuName) {
      if (vendorId == 0x5143) return "qualcomm";
      if (vendorId == 0x13b5) return "arm";
      if (vendorId == 0x1010) return "imagination";
      if (vendorId == 0x10de) return "nvidia";
      if (vendorId == 0x1002 || vendorId == 0x1022) return "amd";
      if (vendorId == 0x8086) return "intel";
      if (Contains(gpuName, "adreno") || Contains(gpuName, "qualcomm")) return "qualcomm";
      if (Contains(gpuName, "mali") || Contains(gpuName, "immortalis")) return "arm";
      if (Contains(gpuName, "powervr")) return "imagination";
      if (Contains(gpuName, "nvidia") || Contains(gpuName, "geforce") || Contains(gpuName, "rtx")) return "nvidia";
      if (Contains(gpuName, "radeon") || Contains(gpuName, "amd")) return "amd";
      if (Contains(gpuName, "intel") || Contains(gpuName, "arc")) return "intel";
      return {};
    }

    int FirstDigitAfterAdreno(const std::string& gpuName) {
      std::string lower = Lower(gpuName);
      size_t pos = lower.find("adreno");
      if (pos == std::string::npos) return -1;
      for (size_t i = pos + 6; i < lower.size(); ++i) {
        if (std::isdigit((unsigned char)lower[i])) return lower[i] - '0';
      }
      return -1;
    }

    std::string GpuFamily(const std::string& gpuName, uint32_t vendorId) {
      const std::string vendor = VendorName(vendorId, gpuName);
      if (vendor == "qualcomm" || Contains(gpuName, "adreno")) {
        int series = FirstDigitAfterAdreno(gpuName);
        if (series >= 8) return "adreno-800";
        if (series == 7) return "adreno-700";
        if (series > 0) return "adreno-" + std::to_string(series) + "00";
        return "adreno";
      }
      if (Contains(gpuName, "mali-g7") || Contains(gpuName, "immortalis-g7")) return "mali-g700";
      if (Contains(gpuName, "mali-g6") || Contains(gpuName, "immortalis-g6")) return "mali-g600";
      if (Contains(gpuName, "mali") || Contains(gpuName, "immortalis")) return "mali";
      if (Contains(gpuName, "powervr")) return "powervr";
      return vendor;
    }

    std::string RecommendedProfile(const RuntimeProfileInfo& info) {
      if (g_config.sceneProfile.size()) return g_config.sceneProfile;
      if (info.platform == "macos") return "macos";
      if (info.platform == "ios") return "ios";
      if (info.platform == "android") {
        if (info.gpuFamily == "mali-g700") return "android/mali-g700";
        if (info.gpuFamily == "mali-g600") return "android/mali-g600";
        if (info.gpuFamily == "adreno-800") return "android/adreno-800";
        if (info.gpuFamily == "adreno-700") return "android/adreno-700";
        return "android/default";
      }
      if (info.architecture == "arm64") return "pc/arm64";
      if (info.architecture == "x64") return "pc/x64";
      return "pc/base";
    }

    // Platform default target name used when g_config.target is empty; deliberately ignores
    // g_config.sceneProfile so --sceneProfile never changes the pipeline target.
    std::string DefaultProfileTargetName(const RuntimeProfileInfo& info) {
      const std::string platform = Lower(info.platform);
      if (platform == "macos") return "macos";
      if (platform == "ios") return "ios";
      if (platform == "android") {
        if (info.gpuFamily == "mali-g700") return "android/mali-g700";
        if (info.gpuFamily == "mali-g600") return "android/mali-g600";
        if (info.gpuFamily == "adreno-800") return "android/adreno-800";
        if (info.gpuFamily == "adreno-700") return "android/adreno-700";
        return "android/default";
      }
      if (info.architecture == "arm64") return "pc/arm64";
      if (info.architecture == "x64") return "pc/x64";
      return "pc/base";
    }

    // Running platform -> fallback scene-profile platform. Keyed on the runtime platform,
    // not on RecommendedProfile()'s target row. Empty means no fallback.
    std::string SceneProfileFallbackPlatform(const std::string& runtimePlatform) {
      struct FallbackEntry { const char* platform; const char* fallback; };
      static const FallbackEntry kFallbacks[] = {
        {"macos", "windows"},
        {"ios", "windows"},
        {"linux", "windows"},
      };
      const std::string platform = Lower(runtimePlatform);
      for (const auto& entry : kFallbacks) {
        if (platform == entry.platform) return entry.fallback;
      }
      return {};
    }

    uint32_t ColorFormatBytesPerPixel(const std::string& formatName) {
      const std::string format = Lower(formatName);
      if (format == "rgba8" || format == "rgb8" || format == "bgra8") return 4;
      if (format == "rgba16f") return 8;
      if (format == "rgba32f") return 16;
      if (format == "r8") return 1;
      if (format == "f16") return 2;
      if (format == "f32") return 4;
      if (format == "rg11b10f" || format == "rg11b10float" ||
          format == "rgb9e5" || format == "rgb9e5float" ||
          format == "rgb10a2" || format == "rgb10a2unorm") return 8;
      return 0;
    }

    ProfileGpuLimits AppleTargetLimits(uint32_t maxColorBytesPerPixel) {
      ProfileGpuLimits limits;
      limits.argumentBufferTier = 1;
      limits.maxColorAttachments = 7;
      limits.maxColorBytesPerPixel = maxColorBytesPerPixel;
      limits.maxSamplersPerStage = 16;
      limits.maxTexturesPerStage = 31;
      limits.maxBuffersPerStage = 31;
      limits.maxThreadgroupMemoryBytes = 16384;
      limits.maxBufferLengthBytes = 64ull * 1024ull * 1024ull;
      return limits;
    }

    std::string JoinValues(const std::vector<std::string>& values, const char* separator) {
      std::string out;
      for (const auto& value : values) {
        if (!out.empty()) out += separator;
        out += value;
      }
      return out;
    }

    std::string FormatRequiredLimits(const ProfileGpuLimits& limits) {
      std::ostringstream out;
      bool any = false;
      auto append = [&](const char* name, uint64_t value) {
        if (value == 0) return;
        if (any) out << ' ';
        out << name << ">=" << value;
        any = true;
      };
      // Keep the Apple target summary fields in a stable order.
      append("maxColorAttachments", limits.maxColorAttachments);
      append("maxColorBytesPerPixel", limits.maxColorBytesPerPixel);
      append("maxSamplersPerStage", limits.maxSamplersPerStage);
      append("maxTexturesPerStage", limits.maxTexturesPerStage);
      append("maxBuffersPerStage", limits.maxBuffersPerStage);
      append("maxThreadgroupMemoryBytes", limits.maxThreadgroupMemoryBytes);
      append("maxBufferLengthBytes", limits.maxBufferLengthBytes);
      append("argumentBufferTier", limits.argumentBufferTier);
      return any ? out.str() : std::string("none");
    }

    bool StringFieldMatches(const std::string& required, const std::string& actual) {
      return required.empty() || Lower(required) == Lower(actual);
    }

    bool MatchesProfileTarget(const SandboxProfileDesc& profile, const ProfileTargetDesc& target) {
      return Lower(profile.name) == Lower(target.name) &&
             Lower(profile.platform) == Lower(target.platform) &&
             Lower(profile.architecture) == Lower(target.architecture) &&
             Lower(profile.gpu_family) == Lower(target.gpuFamily);
    }

    int ExactProfileTargetBonus(const SandboxProfileDesc& profile) {
      if (profile.name.empty()) return 0;
      const int targetIndex = ProfileTargetIndexByName(profile.name);
      const auto& targets = GetProfileTargets();
      if (targetIndex < 0 || targetIndex >= (int)targets.size()) return 0;
      return MatchesProfileTarget(profile, targets[targetIndex]) ? 128 : 0;
    }
  }

  void SetAndroidBuildInfo(std::string manufacturer, std::string model, std::string hardware, std::string board, std::string socModel) {
    g_androidManufacturer = std::move(manufacturer);
    g_androidModel = std::move(model);
    g_androidHardware = std::move(hardware);
    g_androidBoard = std::move(board);
    g_androidSocModel = std::move(socModel);
    g_runtimeProfileDirty = true;
  }

  void SetRuntimeGpuInfo(std::string name, uint32_t vendorId, uint32_t deviceId) {
    g_gpuNameOverride = std::move(name);
    g_gpuVendorId = vendorId;
    g_gpuDeviceId = deviceId;
    g_runtimeProfileDirty = true;
  }

  void RefreshRuntimeProfileInfo() {
    RuntimeProfileInfo info;
    info.platform = DetectPlatform();
    info.architecture = DetectArchitecture();

    uint32_t vendorId = g_gpuVendorId;
    info.gpuName = g_gpuNameOverride;

#if defined(OS_WINDOWS)
    uint32_t deviceId = g_gpuDeviceId;
    DetectWindowsDxgiGpu(info.gpuName, vendorId, deviceId);
#endif

    info.gpuVendor = VendorName(vendorId, info.gpuName);
    info.gpuFamily = GpuFamily(info.gpuName, vendorId);
    if (info.platform == "android") {
      std::ostringstream device;
      bool hasDeviceText = false;
      auto appendDeviceText = [&](const std::string& text, const char* separator) {
        if (text.empty()) return;
        if (hasDeviceText) device << separator;
        device << text;
        hasDeviceText = true;
      };
      appendDeviceText(g_androidManufacturer, "");
      appendDeviceText(g_androidModel, " ");
      if (!g_androidSocModel.empty()) appendDeviceText(g_androidSocModel, " / ");
      else appendDeviceText(g_androidHardware, " / ");
      info.deviceModel = device.str();
    }
    info.recommendedProfile = RecommendedProfile(info);
    g_runtimeProfile = std::move(info);
    g_runtimeProfileDirty = false;
  }

  const RuntimeProfileInfo& GetRuntimeProfileInfo() {
    if (g_runtimeProfileDirty) RefreshRuntimeProfileInfo();
    return g_runtimeProfile;
  }

  const std::vector<ProfileTargetDesc>& GetProfileTargets() {
    static const std::vector<ProfileTargetDesc> targets = {
      {"PC base", "pc/base", "", "", ""},
      {"PC x64", "pc/x64", "windows", "x64", ""},
      {"PC ARM64", "pc/arm64", "windows", "arm64", ""},
      {"Android Default", "android/default", "android", "", ""},
      {"Android Adreno 700", "android/adreno-700", "android", "", "adreno-700"},
      {"Android Adreno 800", "android/adreno-800", "android", "", "adreno-800"},
      {"Android Mali G600", "android/mali-g600", "android", "", "mali-g600"},
      {"Android Mali G700", "android/mali-g700", "android", "", "mali-g700"},
      {"macOS", "macos", "macos", "", "",
       {}, // layouts: default fallback (the shared 36 B/px gbuffer)
       {}, // default texture format policy
       {"FS_Mesh", "FS_Quad"}, // target shaders under Shaders/targets/macos/
       "", // any backend
       {"auto", "metal", "spirv"},
       AppleTargetLimits(36)},
      {"iOS", "ios", "ios", "", "",
       {{"gbuffer", {"RGBA8", "RGBA16F", "RGBA8", "RGBA8", "RGBA8", "RGBA8", "RGBA8"}}},
       {}, // default texture format policy
       {"FS_Mesh", "FS_Quad"}, // target shaders under Shaders/targets/ios/
       "metal",
       {"auto", "metal"},
       AppleTargetLimits(32)},
    };
    return targets;
  }

  int ProfileTargetIndexByName(const std::string& name) {
    const auto& targets = GetProfileTargets();
    for (int i = 0; i < (int)targets.size(); ++i) {
      if (targets[i].name == name) return i;
    }
    return 0;
  }

  int FindProfileTargetIndexByName(const std::string& name) {
    const auto& targets = GetProfileTargets();
    const std::string lowered = Lower(name);
    for (int i = 0; i < (int)targets.size(); ++i) {
      if (Lower(targets[i].name) == lowered) return i;
    }
    return -1;
  }

  const std::vector<ProfileRenderTargetLayoutDesc>& GetDefaultRenderTargetLayouts() {
    static const std::vector<ProfileRenderTargetLayoutDesc> layouts = {
      {"gbuffer", {"RGBA8", "RGBA16F", "RGBA8", "RGBA8", "RGBA16F", "RGBA8", "RGBA8"}},
    };
    return layouts;
  }

  bool ResolveProfileRenderTargetLayout(const ProfileTargetDesc& target,
                                        const std::string& layoutName,
                                        ProfileRenderTargetLayoutDesc& out,
                                        std::string* diagnostic) {
    const std::string lowered = Lower(layoutName);
    for (const auto& layout : target.layouts) {
      if (Lower(layout.name) == lowered) {
        out = layout;
        if (diagnostic) diagnostic->clear();
        return true;
      }
    }
    for (const auto& layout : GetDefaultRenderTargetLayouts()) {
      if (Lower(layout.name) == lowered) {
        out = layout;
        if (diagnostic) diagnostic->clear();
        return true;
      }
    }
    out = {};
    if (diagnostic) {
      *diagnostic = "Unknown render target layout '" + layoutName + "' for target '" +
                    (target.name.empty() ? std::string("<unnamed>") : target.name) + "'";
    }
    return false;
  }

  bool ResolveProfileRenderTargetLayout(const std::string& layoutName,
                                        ProfileRenderTargetLayoutDesc& out,
                                        std::string* diagnostic) {
    return ResolveProfileRenderTargetLayout(GetActiveProfileTarget(), layoutName, out, diagnostic);
  }

  std::string CheckProfileGpuLimits(const ProfileGpuLimits& required, const ProfileGpuLimits& available) {
    std::ostringstream failures;
    bool any = false;
    auto check = [&](const char* field, uint64_t needed, uint64_t have) {
      if (needed == 0 || have >= needed) return;
      if (any) failures << "; ";
      failures << "limit=" << field << " needed=" << needed << " available=" << have;
      any = true;
    };
    check("argumentBufferTier", required.argumentBufferTier, available.argumentBufferTier);
    check("maxColorAttachments", required.maxColorAttachments, available.maxColorAttachments);
    check("maxColorBytesPerPixel", required.maxColorBytesPerPixel, available.maxColorBytesPerPixel);
    check("maxSamplersPerStage", required.maxSamplersPerStage, available.maxSamplersPerStage);
    check("maxTexturesPerStage", required.maxTexturesPerStage, available.maxTexturesPerStage);
    check("maxBuffersPerStage", required.maxBuffersPerStage, available.maxBuffersPerStage);
    check("maxThreadgroupMemoryBytes", required.maxThreadgroupMemoryBytes, available.maxThreadgroupMemoryBytes);
    check("maxBufferLengthBytes", required.maxBufferLengthBytes, available.maxBufferLengthBytes);
    return failures.str();
  }

  bool ValidateProfileTargetForBackend(const ProfileTargetDesc& target,
                                       const std::string& hostPlatform,
                                       const std::string& backend,
                                       const std::string& shaderFlow,
                                       std::string* diagnostic) {
    const std::string targetName = target.name.empty() ? target.platform : target.name;
    const std::string targetPlatform = Lower(target.platform.empty() ? target.name : target.platform);
    const std::string host = Lower(hostPlatform);
    const std::string backendName = Lower(backend);
    const std::string flowRaw = Lower(shaderFlow);
    const std::string flow = flowRaw.empty() ? std::string("auto") : flowRaw;

    auto fail = [&](const std::string& message) {
      if (diagnostic) *diagnostic = message;
      return false;
    };

    if ((targetPlatform == "macos" || targetPlatform == "ios") && host != "macos" && host != "ios") {
      return fail("target='" + targetName + "' backend='" + backendName + "' flow='" + flow +
                  "' is not supported on platform '" + host + "' (Apple target)");
    }
    if (!target.backend.empty() && backendName != Lower(target.backend)) {
      return fail("target='" + targetName + "' backend='" + backendName + "' flow='" + flow +
                  "' requires backend '" + target.backend + "'");
    }
    if (!target.shaderFlows.empty()) {
      bool allowed = false;
      for (const auto& candidate : target.shaderFlows) {
        if (Lower(candidate) == flow) {
          allowed = true;
          break;
        }
      }
      if (!allowed) {
        std::string allowedList;
        for (const auto& candidate : target.shaderFlows) {
          if (!allowedList.empty()) allowedList += ", ";
          allowedList += Lower(candidate);
        }
        std::string message = "target='" + targetName + "' backend='" + backendName + "' flow='" + flow +
                              "' is not supported by target '" + targetName + "' (allowed: " + allowedList;
        if (targetPlatform == "ios") message += "; HLSL does not pack emissive";
        message += ")";
        return fail(message);
      }
    }
    if (diagnostic) diagnostic->clear();
    return true;
  }

  const ProfileTargetDesc& GetActiveProfileTarget() {
    const auto& targets = GetProfileTargets();
    const RuntimeProfileInfo& runtime = GetRuntimeProfileInfo();
    const std::string requested = g_config.target.empty() ? std::string("auto") : g_config.target;
    int index = -1;
    if (!g_config.target.empty()) {
      index = FindProfileTargetIndexByName(Lower(g_config.target));
    } else {
      index = FindProfileTargetIndexByName(DefaultProfileTargetName(runtime));
    }
    if (index < 0 || index >= (int)targets.size()) index = 0;
    const ProfileTargetDesc& target = targets[(size_t)index];

    static std::once_flag s_selectionLogOnce;
    std::call_once(s_selectionLogOnce, [&]() {
      ProfileRenderTargetLayoutDesc layout;
      ResolveProfileRenderTargetLayout(target, "gbuffer", layout, nullptr);
      uint32_t bytesPerPixel = 0;
      for (const auto& format : layout.colorFormats) bytesPerPixel += ColorFormatBytesPerPixel(format);
      const std::string flows = target.shaderFlows.empty() ? std::string("any") : JoinValues(target.shaderFlows, ",");
      const std::string limits = FormatRequiredLimits(target.requiredLimits);
      T8_LOG_INFO("[Profile] target='%s' requested='%s' platform=%s arch=%s gbuffer='%s'(%zu colors, %u B/px) "
                  "shaders=%s backend=%s flows=%s limits=%s",
                  target.name.c_str(),
                  requested.c_str(),
                  runtime.platform.c_str(),
                  runtime.architecture.c_str(),
                  layout.name.c_str(),
                  layout.colorFormats.size(),
                  (unsigned)bytesPerPixel,
                  target.targetShaders.empty() ? "shared" : "target",
                  target.backend.empty() ? "any" : target.backend.c_str(),
                  flows.c_str(),
                  limits.c_str());
    });
    return target;
  }

  int DefaultProfileTargetIndex() {
    return ProfileTargetIndexByName(ActiveProfileName());
  }

  std::string ActiveProfileName() {
    return GetRuntimeProfileInfo().recommendedProfile;
  }

  void ApplyProfileTarget(SandboxProfileDesc& profile, int targetIndex) {
    const auto& targets = GetProfileTargets();
    if (targetIndex < 0 || targetIndex >= (int)targets.size()) targetIndex = 0;
    const auto& target = targets[targetIndex];
    profile.name = target.name == "pc/base" ? std::string{} : target.name;
    profile.platform = target.platform;
    profile.architecture = target.architecture;
    profile.gpu_family = target.gpuFamily;
  }

  namespace {
    int ScoreSceneProfileMatchWithRuntime(const SandboxProfileDesc& profile,
                                          const RuntimeProfileInfo& runtime,
                                          const std::string& modelKey,
                                          bool* usedFallback) {
      if (usedFallback) *usedFallback = false;
      if (!profile.model.empty()) {
        std::string profileModel = Lower(profile.model);
        std::replace(profileModel.begin(), profileModel.end(), '\\', '/');
        size_t slash = profileModel.find_last_of('/');
        if (slash != std::string::npos) profileModel = profileModel.substr(slash + 1);
        if (!modelKey.empty() && profileModel != Lower(modelKey)) return -1;
      }

      if (!g_config.sceneProfile.empty()) {
        if (Lower(profile.name) != Lower(g_config.sceneProfile)) return -1;
        int score = 100000;
        if (!profile.model.empty()) score += 4;
        if (!profile.platform.empty()) score += 16;
        if (!profile.architecture.empty()) score += 8;
        if (!profile.gpu_family.empty()) score += 32;
        if (!profile.gpu_name_contains.empty()) score += 24;
        score += ExactProfileTargetBonus(profile);
        return score;
      }

      const std::string runtimePlatform = Lower(runtime.platform);
      const std::string fallbackPlatform = SceneProfileFallbackPlatform(runtimePlatform);
      const bool platformSpecified = !profile.platform.empty();
      const std::string profilePlatform = Lower(profile.platform);
      bool viaFallback = false;

      if (platformSpecified && profilePlatform != runtimePlatform) {
        // Fallback acceptance: platform-only Windows profile on macOS/iOS/Linux. Its
        // architecture is ignored (e.g. pc/x64 runs on an arm64 Mac) and GPU selectors
        // must be absent.
        if (fallbackPlatform.empty() || profilePlatform != fallbackPlatform) return -1;
        if (!profile.gpu_family.empty() || !profile.gpu_name_contains.empty()) return -1;
        viaFallback = true;
      } else {
        if (!StringFieldMatches(profile.architecture, runtime.architecture)) return -1;
        if (!StringFieldMatches(profile.gpu_family, runtime.gpuFamily)) return -1;
        if (!profile.gpu_name_contains.empty() && !Contains(runtime.gpuName, profile.gpu_name_contains)) return -1;
      }

      int score = profile.model.empty() ? 0 : 4;
      if (!profile.platform.empty()) score += 16;
      if (!profile.architecture.empty()) score += 8;
      if (!profile.gpu_family.empty()) score += 32;
      if (!profile.gpu_name_contains.empty()) score += 24;
      if (!profile.name.empty()) {
        if (profile.name == runtime.recommendedProfile) score += 64;
        else score += 2;
        score += ExactProfileTargetBonus(profile);
      }
      if (viaFallback) {
        score += 500000;
        if (usedFallback) *usedFallback = true;
      } else if (platformSpecified && !fallbackPlatform.empty()) {
        // Only tier platforms that have a fallback platform; Windows/Android/Web keep
        // their exact existing scores and ordering.
        score += 1000000;
      }
      return score;
    }
  }

  int ScoreSceneProfileMatchForRuntime(const SandboxProfileDesc& profile,
                                       const RuntimeProfileInfo& runtime,
                                       const std::string& modelKey,
                                       bool* usedFallback) {
    return ScoreSceneProfileMatchWithRuntime(profile, runtime, modelKey, usedFallback);
  }

  int ScoreSceneProfileMatch(const SandboxProfileDesc& profile, const std::string& modelKey, bool* usedFallback) {
    return ScoreSceneProfileMatchForRuntime(profile, GetRuntimeProfileInfo(), modelKey, usedFallback);
  }
}