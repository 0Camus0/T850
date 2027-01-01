/*********************************************************
* Copyright (C) 2017 Daniel Enriquez (camus_mm@hotmail.com)
* All Rights Reserved
*
* You may use, distribute and modify this code under the
* following terms:
* ** Do not claim that you wrote this software
* ** A mention would be appreciated but not needed
* ** I do not and will not provide support, this software is "as is"
* ** Enjoy, learn and share.
*********************************************************/

// T8ditor entry point. Mirrors DayScene/App.cpp's main() pattern so the
// editor reuses the existing Win32Framework / LinuxFramework loop instead
// of forking it. See EDITOR.md (Phase 1) for the design.

#include <Config.h>
#if defined(OS_LINUX) || defined(OS_MAC)
    #include <core/LinuxFramework.h>
#elif defined(OS_WINDOWS)
    #include <core/windows/Win32Framework.h>
#endif

#include <Descriptors.h>
#include <core/Config.h>
#include <debug/CrashDiagnostics.h>
#include <utils/ConfigRuntime.h>
#include <utils/Log.h>
#include <utils/ResourceLocator.h>

#include <cctype>
#include <cstdio>
#include <string>
#include <vector>
#include <filesystem>

#include "EditorApp.h"

// Global expected by Framework (RenderMesh.cpp uses extern reference).
t850::AppBase* pApp = nullptr;
std::vector<std::string> g_args;

namespace t8ditor {
  // Defined in EditorApp.cpp.
  void SetStartupMeshPath(const std::string& p);
  void SetStartupSceneFilePath(const std::string& p);
  void SetStartupDumpFrame(int frame);
}

static t850::AppBase*       g_pApp       = nullptr;
static t850::RootFramework* g_pFramework = nullptr;

int t8ditor::RunEditor(int argc, char** argv, EditorHostDesc host) {
  g_args.clear();
  for (int i = 0; i < argc; ++i) {
    g_args.emplace_back(argv[i]);
  }

  t850::ApplicationDesc desc;
#if defined(OS_MAC)
  desc.api       = t850::GraphicsApi::METAL;
#else
  desc.api       = t850::GraphicsApi::D3D12;
#endif
  desc.height    = 720;
  desc.width     = 1280;
  desc.videoMode = t850::VideoMode::WINDOWED;
  desc.title     = host.title.c_str();

  // Minimal CLI: --api {d3d12|d3d11|vulkan|gl|metal (Apple only)}, --width N, --height N,
  // --logFile PATH, --logLevel {error|info|debug|verbose|trace|0..4}, --mesh PATH,
  // --dump-frame N, --offscreen (macOS uses a hidden window at the requested size).
  // Default API is D3D12 (Metal on Apple).
  int   logLevel = 3;
  std::string logFile;
  std::string meshPath;
  std::string sceneFilePath = host.startupScene;
  int dumpFrame = -1;
  bool terrainSelfTest = false;
  bool extensionSelfTest = false;
  std::string tutorialStep;

  for (int i = 1; i < argc; ++i) {
    std::string a = argv[i];
    if (a == "--api" && i + 1 < argc) {
      std::string v = argv[++i];
      if      (v == "d3d12" || v == "D3D12" || v == "dx12")   desc.api = t850::GraphicsApi::D3D12;
      else if (v == "d3d11" || v == "D3D11" || v == "dx11")   desc.api = t850::GraphicsApi::D3D11;
      else if (v == "vulkan" || v == "Vulkan" || v == "vk")   desc.api = t850::GraphicsApi::VULKAN;
      else if (v == "gl" || v == "GL" || v == "opengl")       desc.api = t850::GraphicsApi::OPENGL;
#if defined(OS_MAC)
      // Metal exists only on Apple hosts; elsewhere --api metal is ignored
      // so the default (D3D12) survives instead of the Windows factory throw.
      else if (v == "metal" || v == "Metal")                  desc.api = t850::GraphicsApi::METAL;
#endif
    }
    else if (a == "--width"  && i + 1 < argc) desc.width  = std::stoi(argv[++i]);
    else if (a == "--height" && i + 1 < argc) desc.height = std::stoi(argv[++i]);
    else if (a == "--mesh"   && i + 1 < argc) meshPath = argv[++i];
    else if ((a == "--sceneFile" || a == "--t8scene") && i + 1 < argc) sceneFilePath = argv[++i];
    else if ((a == "--dump-frame" || a == "--dumpFrame") && i + 1 < argc) dumpFrame = std::stoi(argv[++i]);
    else if (a == "--offscreen") t850::g_config.flags.offscreen = true;
    else if (a == "--logFile" && i + 1 < argc) logFile = argv[++i];
    else if (a == "--d3d12debug") t850::g_config.flags.d3d12Debug = true;
    else if (a == "--postProcessMode" && i + 1 < argc) {
      t850::g_config.postProcessMode = t850::config::ParsePostProcessMode(argv[++i]);
    }
    else if (a == "--shaderFlow") {
      if (i + 1 >= argc || argv[i + 1][0] == '-') {
        std::fprintf(stderr, "--shaderFlow requires auto, metal, wgsl, spirv or legacyHLSL\n");
        return 2;
      }
      std::string v = argv[++i];
      for (auto& c : v) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
      if (v != "auto" && v != "metal" && v != "wgsl" && v != "spirv" && v != "legacyhlsl") {
        std::fprintf(stderr, "Invalid shader flow '%s'; expected auto, metal, wgsl, spirv or legacyHLSL\n", v.c_str());
        return 2;
      }
      // Same mapping as ConfigRuntime::ApplyCommandLine: auto/spirv set both flows,
      // metal sets only the Metal flow, wgsl/legacyHLSL only the WebGPU flow.
      if (v == "auto" || v == "spirv") {
        t850::g_config.metalShaderFlow = v;
        t850::g_config.webgpuShaderFlow = v;
      } else if (v == "metal") {
        t850::g_config.metalShaderFlow = v;
      } else {
        t850::g_config.webgpuShaderFlow = v;
      }
    }
    else if (a == "--terrain-editor-selftest") terrainSelfTest = true;
    else if (a == "--editor-extension-selftest") extensionSelfTest = true;
    else if (a == "--tutorial-step" && i + 1 < argc) tutorialStep = argv[++i];
    else if (a == "--unattended") t850::g_config.unattended = true;
    else if (a == "--logLevel" && i + 1 < argc) {
      std::string v = argv[++i];
      if      (v == "error"   || v == "0") logLevel = 0;
      else if (v == "info"    || v == "1") logLevel = 1;
      else if (v == "debug"   || v == "2") logLevel = 2;
      else if (v == "verbose" || v == "3") logLevel = 3;
      else if (v == "trace"   || v == "4") logLevel = 4;
      else {
        const char* fallbackName = logLevel == 0 ? "error" : logLevel == 1 ? "info"
          : logLevel == 2 ? "debug" : logLevel == 3 ? "verbose" : "trace";
        std::fprintf(stderr,
                     "[config] Unknown logLevel '%s'; expected error, info, debug, verbose, trace or 0..4; using %s.\n",
                     v.c_str(), fallbackName);
      }
    }
  }

  // Automatic editor modes never present an interactive session; keep them out of the
  // foreground and off the Dock on macOS unless the caller explicitly launches a normal
  // editor window. --unattended is also accepted explicitly above.
  if (dumpFrame >= 0 || terrainSelfTest || extensionSelfTest || !tutorialStep.empty())
    t850::g_config.unattended = true;

  // Install only after --unattended and the automatic editor modes above.
  t850::InstallUnattendedCrtReportHook();

  if (!logFile.empty()) {
    t850::g_config.logFile = logFile;
    auto parent = std::filesystem::path(logFile).parent_path();
    if (!parent.empty())
      std::filesystem::create_directories(parent);
  }

  uint32_t logBackends = t850::Log::T8_LOG_BACKEND_CONSOLE;
#ifdef OS_WINDOWS
  logBackends |= t850::Log::T8_LOG_BACKEND_DEBUG_OUTPUT;
#endif
  if (!logFile.empty())
    logBackends |= t850::Log::T8_LOG_BACKEND_FILE;

  t850::Log::Init(
    static_cast<t850::Log::Level>(logLevel),
    logBackends,
    logFile.empty() ? nullptr : logFile.c_str()
  );
  t850::Log::SetSessionTag("t8ditor");

  if (!host.projectRoot.empty()) {
    const auto root = std::filesystem::absolute(host.projectRoot);
    std::filesystem::current_path(root);
    t850::ResourceLocator::Instance().SetBasePath(root.string());
  }
  if (!host.cacheRoot.empty()) {
    t850::ResourceLocator::Instance().SetCachePath(std::filesystem::absolute(host.cacheRoot).string());
  }

  // Default to a sample model if the user didn't pick one — Models/SkyBox.glb
  // ships with the repo and is loaded by DayScene, so it's known-good.
  if (meshPath.empty() && sceneFilePath.empty()) {
    if (std::filesystem::exists("Models/SkyBox.glb")) {
      meshPath = "Models/SkyBox.glb";
    }
  }
  t8ditor::SetStartupMeshPath(meshPath);
  t8ditor::SetStartupSceneFilePath(sceneFilePath);
  t8ditor::SetStartupDumpFrame(dumpFrame);

  g_pApp = new t8ditor::EditorApp(std::move(host));
  if (!tutorialStep.empty()) static_cast<t8ditor::EditorApp*>(g_pApp)->ConfigureTutorialCapture(tutorialStep);
  if (terrainSelfTest) static_cast<t8ditor::EditorApp*>(g_pApp)->EnableTerrainSelfTest();
  if (extensionSelfTest) static_cast<t8ditor::EditorApp*>(g_pApp)->EnableExtensionSelfTest();
  pApp   = g_pApp;  // RenderMesh::Load() uses this global

  bool deviceInitFailed = false;
#if defined(OS_LINUX) || defined(OS_MAC)
  g_pFramework = new t850::LinuxFramework(g_pApp);
  g_pFramework->InitGlobalVars();
  g_pFramework->OnCreateApplication(desc);
  if (g_pFramework->aplicationDescriptor.api == t850::GraphicsApi::METAL &&
      g_pFramework->pVideoDriver) {
    std::string deviceFailure;
    if (g_pFramework->pVideoDriver->GetDeviceFailure(deviceFailure)) {
      T8_LOG_ERROR("[T8ditor] Metal device initialization failed: %s", deviceFailure.c_str());
      deviceInitFailed = true;
    }
  }
  if (!deviceInitFailed) g_pFramework->UpdateApplication();
  g_pFramework->OnDestroyApplication();
#elif defined(OS_WINDOWS)
  g_pFramework = new t850::Win32Framework(g_pApp);
  g_pFramework->InitGlobalVars();
  g_pFramework->OnCreateApplication(desc);
  g_pFramework->UpdateApplication();
  g_pFramework->OnDestroyApplication();
#endif

  const auto* editor = static_cast<t8ditor::EditorApp*>(g_pApp);
  const int result = deviceInitFailed || editor->TerrainSelfTestResult() || editor->ExtensionSelfTestResult() ? 1 : 0;
  delete g_pFramework;
  delete g_pApp;

  t850::Log::Shutdown();
  return result;
}
