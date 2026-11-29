#pragma once

#include <Descriptors.h>
#include <core/Config.h>

#include <filesystem>
#include <optional>
#include <string>

namespace t850::config {

struct ReplaySnapshotJson {
  std::optional<bool> enabled;
  std::optional<std::string> path;
};

struct DumpJson {
  std::optional<bool> enabled;
  std::optional<std::string> trigger;
  std::optional<int> frame;
  std::optional<float> seconds;
};

struct DisplayJson {
  std::optional<int> width;
  std::optional<int> height;
  std::optional<bool> fullscreen;
  std::optional<int> scene;
  std::optional<std::string> model;
  std::optional<std::string> sceneFile;
  std::optional<std::string> sceneProfile;
  std::optional<std::string> title;
};

struct DevToolsJson {
  std::optional<bool> gui;
  std::optional<std::string> logLevel;
  std::optional<int> logLevelValue;
  std::optional<bool> logToFile;
  std::optional<std::string> logFile;
  std::optional<bool> d3d12Debug;
  std::optional<bool> profile;
  std::optional<int> profileFrames;
  std::optional<bool> profileCpuOnly;
  std::optional<bool> profileGpu;
  std::optional<int> profileGpuFrames;
  std::optional<std::string> profileGpuOutputPath;
  std::optional<std::string> profileGpuPasses;
  std::optional<bool> autoStartRagdoll;
  std::optional<bool> dumpMatrices;
  std::optional<int> dumpMatricesFrames;
  std::optional<bool> benchmark;
  std::optional<bool> benchmarkMatrix;
  std::optional<bool> cullDisabled;
  std::optional<std::string> cullingMode;
  std::optional<std::string> benchmarkOutputPath;
  std::optional<std::string> benchmarkReportPath;
  std::optional<bool> benchmarkFinalFrameDump;
  std::optional<std::string> benchmarkFinalFrameDir;
  std::optional<int> benchmarkSeconds;
  std::optional<int> benchmarkDurationSeconds;
  std::optional<int> benchmarkFrameLimit;
  std::optional<float> benchmarkFixedDt;
  std::optional<bool> offscreen;
  std::optional<bool> offscreenDebug;
  std::optional<std::string> glOffscreenFlushMode;
  std::optional<bool> dumpShaderPermutations;
  std::optional<std::string> shaderPermutationOutput;
};

struct RuntimeTelemetryJson {
  std::optional<bool> enabled;
  std::optional<int> frequencyFrames;
  std::optional<std::string> outputPath;
  std::optional<std::string> output;
};

struct RuntimeConfigJson {
  std::optional<std::string> api;
  std::optional<std::string> webgpuShaderFlow;
  std::optional<int> webgpuDeviceRecoveryAttempts;
  std::optional<int> width;
  std::optional<int> height;
  std::optional<bool> fullscreen;
  std::optional<int> scene;
  std::optional<std::string> title;
  std::optional<std::string> model;
  std::optional<std::string> sceneFile;
  std::optional<bool> debugFrames;
  std::optional<bool> keepRunning;
  std::optional<std::string> replaySnapshotPath;
  std::optional<bool> dumpEnabled;
  std::optional<bool> dumpByFrame;
  std::optional<int> dumpFrame;
  std::optional<float> dumpSeconds;
  std::optional<bool> gui;
  std::optional<std::string> logLevel;
  std::optional<int> logLevelValue;
  std::optional<std::string> logFile;
  std::optional<bool> d3d12Debug;
  std::optional<bool> profile;
  std::optional<int> profileFrames;
  std::optional<bool> profileCpuOnly;
  std::optional<bool> profileGpu;
  std::optional<int> profileGpuFrames;
  std::optional<std::string> profileGpuOutputPath;
  std::optional<std::string> profileGpuPasses;
  std::optional<int> telemetryUploadBudgetMB;
  std::optional<bool> autoStartRagdoll;
  std::optional<bool> dumpMatrices;
  std::optional<int> dumpMatricesFrames;
  std::optional<bool> benchmark;
  std::optional<bool> benchmarkMatrix;
  std::optional<bool> cullDisabled;
  std::optional<std::string> cullingMode;
  std::optional<std::string> benchmarkOutputPath;
  std::optional<std::string> benchmarkReportPath;
  std::optional<bool> benchmarkFinalFrameDump;
  std::optional<std::string> benchmarkFinalFrameDir;
  std::optional<int> benchmarkSeconds;
  std::optional<int> benchmarkDurationSeconds;
  std::optional<int> benchmarkFrameLimit;
  std::optional<float> benchmarkFixedDt;
  std::optional<bool> offscreen;
  std::optional<bool> offscreenDebug;
  std::optional<std::string> glOffscreenFlushMode;
  std::optional<bool> dumpShaderPermutations;
  std::optional<std::string> shaderPermutationOutput;
  std::optional<bool> runtimeTelemetry;
  std::optional<int> runtimeTelemetryFrequencyFrames;
  std::optional<std::string> runtimeTelemetryOutputPath;
  std::optional<float> orbitYaw;
  std::optional<std::string> sceneProfile;
  std::optional<std::string> postProcessMode;

  // Launcher metadata. scripts/Launcher.ps1, steamdeck/T850DeckLauncher.py and the packaged
  // steamdeck/T850.sh entry write these beside the runtime settings and hand the same file to
  // --config, so the runtime must accept them; nothing here changes the running configuration.
  // They stay declared as named fields so unknown-key rejection still catches real typos.
  std::optional<std::string> targetPlatform;
  std::optional<std::string> architecture;
  std::optional<std::string> configuration;
  std::optional<std::string> androidDeviceSerial;
  std::optional<std::string> webBrowser;

  std::optional<DisplayJson> display;
  std::optional<ReplaySnapshotJson> replaySnapshot;
  std::optional<DumpJson> dump;
  std::optional<DevToolsJson> devTools;
  std::optional<RuntimeTelemetryJson> telemetry;
};

std::string StripQuotes(std::string value);
int ParseLogLevel(const std::string& value, int fallback);
Config::GLOffscreenFlushMode ParseGLOffscreenFlushMode(const std::string& value, Config::GLOffscreenFlushMode fallback);
Config::CullingLoadMode ParseCullingLoadMode(const std::string& value, Config::CullingLoadMode fallback);
Config::PostProcessMode ParsePostProcessMode(const std::string& value);
Config::GpuProfileGranularity ParseGpuProfileGranularity(const std::string& value);
GraphicsApi::E ParseGraphicsApi(const std::string& value, GraphicsApi::E fallback);
const char* ApiTag(GraphicsApi::E api);
const char* CullingLoadModeTag(Config::CullingLoadMode mode);

void ApplyConfigJson(const RuntimeConfigJson& json, Config& cfg);
bool LoadRuntimeConfig(const std::filesystem::path& path, Config& cfg);
bool ValidateConfig(Config& cfg);
std::optional<std::filesystem::path> FindConfigArgument(int argc, char** argv);
bool HasHelpArgument(int argc, char** argv);
void ApplyCommandLine(int argc, char** argv, Config& cfg);
void ConfigureApplicationDesc(const Config& cfg, ApplicationDesc& desc);
void PrintHelp();

} // namespace t850::config
