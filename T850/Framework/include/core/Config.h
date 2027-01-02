#pragma once

#include <string>
#include <vector>

namespace t850 {

class Config {
public:
  enum class GLOffscreenFlushMode {
    Frame,
    Wait,
    None
  };

  enum class CullingLoadMode {
    FullOnLoad,
    Lazy,
    Disabled
  };

  enum class PostProcessMode {
    Compute,
    Raster
  };

  enum class GpuProfileGranularity {
    WholeFrame,
    RenderGraphPasses
  };

  struct BooleanFlags {
    bool dumpEnabled : 1 = false;
    bool dumpByFrame : 1 = false;
    bool debugFrames : 1 = false;
    bool debugDumpRequested : 1 = false;
    bool keepRunning : 1 = false;
    bool fullscreen : 1 = false;
    bool guiOnStart : 1 = false;
    bool d3d12Debug : 1 = false;
    bool profile : 1 = false;
    bool dumpMatrices : 1 = false;
    bool benchmark : 1 = false;
    bool benchmarkMatrix : 1 = false;
    bool cullDisabled : 1 = false;
    bool offscreen : 1 = false;
    bool offscreenDebug : 1 = false;
    bool benchmarkFinalFrameDump : 1 = false;
    bool dumpShaderPermutations : 1 = false;
    bool recordShaderPermutations : 1 = false;
    bool compileShaders : 1 = false;
    bool autoStartRagdoll : 1 = false;
    bool runtimeTelemetry : 1 = false;
  } flags;

#ifdef __EMSCRIPTEN__
  std::string api = "webgpu";
#elif defined(__APPLE__)
  // Native Metal is the default macOS backend; pass --api vulkan for the MoltenVK fallback.
  std::string api = "metal";
#else
  std::string api = "d3d11";
#endif
  std::string webgpuShaderFlow = "auto";
  // Metal backend shader source flow: "auto" (native .metal then translator fallback),
  // "metal" (strict native) or "spirv" (strict HLSL->SPIR-V->MSL translator).
  std::string metalShaderFlow = "auto";
  // Pipeline target id ("macos", "ios", "pc/x64", ...); empty = platform default.
  std::string target;
  int webgpuDeviceRecoveryAttempts = 3;
  int width = 1280;
  int height = 720;
  std::string title = "T850 Project";

  int dumpFrame = -1;
  float dumpSeconds = -1.0f;
  std::string replaySnapshotPath;
  int startScene = 0;
  // True when startScene was set explicitly (config JSON "scene" or --scene),
  // so defaults like the benchmark scene override can detect user intent.
  bool startSceneExplicit = false;

  int logLevel = 3;
  std::string logFile;

  int profileFrames = 300;
  bool profileCpuOnly = false;
  bool profileGpu = false;
  // Hidden loading test hook (--loadingQuitAt N; see LoadingProgress): >0 quit at the Nth
  // loading progress call, 0 count progress calls only, -1 disabled.
  int loadingQuitAtProgress = -1;
  int profileGpuFrames = 600;
  std::string profileGpuOutputPath = "logs/gpu_profile.json";
  GpuProfileGranularity profileGpuGranularity = GpuProfileGranularity::WholeFrame;
  int telemetryUploadBudgetMB = 64;
  int dumpMatricesFrames = 0;
  GLOffscreenFlushMode glOffscreenFlushMode = GLOffscreenFlushMode::Frame;
  CullingLoadMode cullingLoadMode = CullingLoadMode::FullOnLoad;
  PostProcessMode postProcessMode = PostProcessMode::Raster;
  std::string benchmarkOutputPath;
  std::string benchmarkReportPath;
  std::string benchmarkFinalFrameDir;
  int benchmarkDurationSeconds = 0;
  int benchmarkFrameLimit = 0;
  bool benchmarkPaired = false;
  bool benchmarkNoPresent = false;
  float benchmarkFixedDt = 0.0f;
  int benchmarkHoldFrame = 0;
  float regressionFixedDt = 0.0f;
  // Automated runs on a machine someone is using: never capture the mouse, never take focus.
  bool unattended = false;
  std::string modelPath = "Models/DamagedHelmet.glb";
  std::string sceneFilePath;
  std::string sceneProfile;
  // --scene-reload-test <frames between reloads> <count> (0 = disabled).
  int sceneReloadTestFrames = 0;
  int sceneReloadTestCount = 0;
  // --scene-tour-test <frames between scene loads> <scene,scene,...>.
  int sceneTourTestFrames = 0;
  std::vector<int> sceneTourTestScenes;
  std::string shaderPermutationOutputPath = "shader_permutations.json";
  std::string shaderPermutationInputPath = "Shaders/shader_permutations.json";
  std::string shaderCompileCancelFile;
  std::string webShaderOutput;
  std::string webAssetBaseUrl;
  // Browser only: "phone", "tablet" or "pc", as web/touch-controls.js classified the device.
  std::string webDevice;
  int runtimeTelemetryFrequencyFrames = 60;
  std::string runtimeTelemetryOutputPath = "logs/perf_telemetry.json";
  bool orbitYawOverride = false;
  float orbitYaw = 0.0f;
  int ragdollSimulationSpeedIndex = -1;
  int minecraftDrawDistance = 0;
  int minecraftEnemyCount = -1;
  float minecraftEnemySpeed = 0.0f;
};

extern Config g_config;

} // namespace t850
