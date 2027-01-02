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

#include <Application.h>
#include <video/BaseDriver.h>
#include <thread>
#include <utils/InputManager.h>
#include <utils/HandheldControllerOverlay.h>
#ifndef OS_ANDROID
#include <SDL3/SDL.h>
#endif
#include <utils/Log.h>
#include <utils/ResourceLocator.h>
#include <utils/Utils.h>
#include <debug/Profiler.h>
#include <debug/GpuTimestampProfiler.h>
#include <debug/RenderTrace.h>
#include <debug/LoadingProgress.h>
#include <debug/RuntimeTelemetry.h>
#include <core/Config.h>
#include <core/EngineContext.h>
#include <scene/MeshAssetCache.h>
#include <scene/MaterialAsset.h>
#include <scene/IBLResources.h>
#include <utils/PlatformMemory.h>
#include <imgui/DevGuiContext.h>
#include <imgui.h>
#if defined(OS_LINUX) || defined(OS_MAC) || defined(OS_WEB)
#include <unistd.h>
#endif
#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#endif
#ifndef OS_ANDROID

#endif
#ifdef OS_ANDROID
#  include <android/input.h>
#  include <core/android/AndroidFramework.h>
#  include <unistd.h>
#endif

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cmath>
#include <fstream>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#if defined(OS_LINUX) || defined(OS_MAC)
#include <sys/time.h>
#endif

#include <iostream>
#include <string>
#include <system_error>
#include <vector>

using namespace t850;
extern std::vector<std::string> g_args;

namespace t850 {
  extern Device*       T8Device;
}

namespace {
  constexpr const char* kRuntimeImGuiLayoutFile = "imgui_runtime_layout.ini";
  constexpr const char* kPackagedRuntimeImGuiLayoutFile = "Layouts/imgui_runtime_layout.ini";

  void EnsureRuntimeImGuiLayoutSeed() {
    const std::filesystem::path runtimeLayout(kRuntimeImGuiLayoutFile);
    std::error_code ec;
    if (std::filesystem::exists(runtimeLayout, ec)) {
      return;
    }

#ifdef OS_ANDROID
    std::string layoutText;
    if (t850::ResourceLocator::Instance().ReadText(kPackagedRuntimeImGuiLayoutFile, layoutText) &&
        t850::ResourceLocator::Instance().WriteText(kRuntimeImGuiLayoutFile, layoutText)) {
      T8_LOG_INFO("[App] Seeded Android runtime ImGui layout from '%s'", kPackagedRuntimeImGuiLayoutFile);
      return;
    }
    T8_LOG_ERROR("[App] Failed to seed Android runtime ImGui layout from '%s'", kPackagedRuntimeImGuiLayoutFile);
#else
    const std::filesystem::path candidates[] = {
      std::filesystem::path(kPackagedRuntimeImGuiLayoutFile),
      std::filesystem::path("Assets") / kPackagedRuntimeImGuiLayoutFile
    };
    for (const std::filesystem::path& candidate : candidates) {
      ec.clear();
      if (!std::filesystem::exists(candidate, ec)) {
        continue;
      }
      ec.clear();
      std::filesystem::copy_file(candidate, runtimeLayout, std::filesystem::copy_options::none, ec);
      if (!ec) {
        T8_LOG_INFO("[App] Seeded runtime ImGui layout from '%s'", candidate.string().c_str());
        return;
      }
      T8_LOG_ERROR("[App] Failed to seed runtime ImGui layout from '%s': %s",
                   candidate.string().c_str(),
                   ec.message().c_str());
    }
#endif
  }
}

#ifndef OS_ANDROID
namespace {
  struct DebugRTEntry {
    std::string key;
    std::string label;
    t850::BaseDriver* driver = nullptr;
    t850::Texture* texture = nullptr;
    ImTextureID image = (ImTextureID)nullptr;
    bool flipV = false;
    bool opaqueBlend = false;
  };

  float TextureAspect(t850::Texture* texture) {
    if (!texture || texture->x == 0 || texture->y == 0) return 16.0f / 9.0f;
    float aspect = (float)texture->x / (float)texture->y;
    return (std::max)(0.25f, (std::min)(aspect, 4.0f));
  }

  ImVec2 FitImageSize(t850::Texture* texture, ImVec2 available, float maxHeight) {
    float aspect = TextureAspect(texture);
    ImVec2 size((std::max)(1.0f, available.x), (std::max)(1.0f, available.x / aspect));
    if (maxHeight > 0.0f && size.y > maxHeight) {
      size.y = maxHeight;
      size.x = size.y * aspect;
    }
    if (size.x > available.x) {
      size.x = available.x;
      size.y = size.x / aspect;
    }
    return size;
  }

  std::vector<DebugRTEntry> BuildDebugRTEntries(t850::BaseDriver* driver,
                                                t850::ImGuiSystem& imguiSystem) {
    std::vector<DebugRTEntry> entries;
    if (!driver) return entries;

    for (int rtIndex = 0; rtIndex < (int)driver->RTs.size(); ++rtIndex) {
      t850::BaseRT* rt = driver->RTs[rtIndex];
      if (!rt) continue;

      for (int colorIndex = 0; colorIndex < (int)rt->vColorTextures.size(); ++colorIndex) {
        t850::Texture* texture = rt->vColorTextures[colorIndex];
        if (!texture) continue;

        char key[64];
        char label[160];
        snprintf(key, sizeof(key), "rt%d_color%d", rtIndex, colorIndex);
        snprintf(label, sizeof(label), "RT %d Color %d  %ux%u", rtIndex, colorIndex, texture->x, texture->y);
        ImTextureID image = imguiSystem.GetTextureID(
          texture, t850::ImGuiTextureMode::OpaquePreview);
        bool opaqueBlend = imguiSystem.RequiresOpaquePreviewBlend();
        entries.push_back({ key, label, driver, texture, image, driver->NeedsVFlip(), opaqueBlend });
      }

      if (rt->pDepthTexture) {
        t850::Texture* texture = rt->pDepthTexture;
        char key[64];
        char label[160];
        snprintf(key, sizeof(key), "rt%d_depth", rtIndex);
        snprintf(label, sizeof(label), "RT %d Depth  %ux%u", rtIndex, texture->x, texture->y);
        ImTextureID image = imguiSystem.GetTextureID(
          texture, t850::ImGuiTextureMode::OpaquePreview);
        bool opaqueBlend = imguiSystem.RequiresOpaquePreviewBlend();
        entries.push_back({ key, label, driver, texture, image, driver->NeedsVFlip(), opaqueBlend });
      }
    }

    return entries;
  }

  void PruneDebugTextureDescriptors(t850::ImGuiSystem& imguiSystem,
                                    const std::vector<DebugRTEntry>& entries) {
    std::unordered_set<t850::Texture*> liveTextures;
    for (const DebugRTEntry& entry : entries) {
      liveTextures.insert(entry.texture);
    }
    imguiSystem.PruneTextureIDs(liveTextures);
  }

  void BeginOpaquePreviewCallback(const ImDrawList*, const ImDrawCmd* command) {
    auto* driver = static_cast<t850::BaseDriver*>(command->UserCallbackData);
    if (driver) driver->SetBlendState(t850::BaseDriver::BLEND_DEFAULT);
  }

  void DrawDebugImage(const DebugRTEntry& entry, ImVec2 min, ImVec2 max, ImVec2 uv0, ImVec2 uv1) {
    ImDrawList* drawList = ImGui::GetWindowDrawList();
    if (entry.opaqueBlend) {
      drawList->AddCallback(BeginOpaquePreviewCallback, entry.driver);
    }
    drawList->AddImage(entry.image, min, max, uv0, uv1);
    if (entry.opaqueBlend) {
      drawList->AddCallback(ImDrawCallback_ResetRenderState, nullptr);
    }
  }

  bool DrawDebugTextureTile(const DebugRTEntry& entry, ImVec2 size) {
    ImGui::PushID(entry.key.c_str());
    ImGui::BeginGroup();

    bool clicked = ImGui::InvisibleButton("preview", size);
    ImVec2 min = ImGui::GetItemRectMin();
    ImVec2 max = ImGui::GetItemRectMax();
    ImDrawList* drawList = ImGui::GetWindowDrawList();
    ImU32 bg = ImGui::GetColorU32(ImGuiCol_FrameBg);
    ImU32 border = ImGui::GetColorU32(ImGui::IsItemHovered() ? ImGuiCol_ButtonHovered : ImGuiCol_Border);
    drawList->AddRectFilled(min, max, bg, 3.0f);
    if (entry.image) {
      ImVec2 uv0(0.0f, entry.flipV ? 1.0f : 0.0f);
      ImVec2 uv1(1.0f, entry.flipV ? 0.0f : 1.0f);
      DrawDebugImage(entry, min, max, uv0, uv1);
    } else {
      const char* text = "Preview unavailable";
      ImVec2 textSize = ImGui::CalcTextSize(text);
      ImVec2 pos(min.x + (size.x - textSize.x) * 0.5f, min.y + (size.y - textSize.y) * 0.5f);
      drawList->AddText(pos, ImGui::GetColorU32(ImGuiCol_TextDisabled), text);
    }
    drawList->AddRect(min, max, border, 3.0f);

    ImGui::PushTextWrapPos(ImGui::GetCursorPosX() + size.x);
    ImGui::TextUnformatted(entry.label.c_str());
    ImGui::PopTextWrapPos();

    ImGui::EndGroup();
    ImGui::PopID();
    return clicked;
  }

  void DrawDebugRenderTargetPanel(const std::vector<DebugRTEntry>& entries,
                                  std::unordered_set<std::string>& openTargets,
                                  bool* panelOpen) {
    if (!panelOpen || !*panelOpen) return;

    ImGui::SetNextWindowSize(ImVec2(520.0f, 520.0f), ImGuiCond_FirstUseEver);
    ImGuiWindowFlags flags = t850::DevGuiContext::PanelAllowsNavigationFocus("DEBUG")
        ? 0
        : (ImGuiWindowFlags_NoNavFocus | ImGuiWindowFlags_NoNavInputs);
    if (!ImGui::Begin("DEBUG", panelOpen, flags)) {
      ImGui::End();
      return;
    }

    if (entries.empty()) {
      ImGui::TextDisabled("No render targets are currently registered.");
      ImGui::End();
      return;
    }

    float contentWidth = (std::max)(1.0f, ImGui::GetContentRegionAvail().x);
    float spacing = ImGui::GetStyle().ItemSpacing.x;
    const float minTileWidth = 150.0f;
    int columns = (std::max)(1, (int)((contentWidth + spacing) / (minTileWidth + spacing)));
    float tileWidth = (contentWidth - spacing * (float)(columns - 1)) / (float)columns;
    tileWidth = (std::max)(96.0f, tileWidth);
    ImVec2 tileSize(tileWidth, tileWidth * 0.56f);

    for (int index = 0; index < (int)entries.size(); ++index) {
      const DebugRTEntry& entry = entries[index];
      if (DrawDebugTextureTile(entry, tileSize)) {
        openTargets.insert(entry.key);
      }
      if ((index + 1) % columns != 0) {
        ImGui::SameLine();
      }
    }

    ImGui::End();
  }

  void DrawDebugPreviewWindows(const std::vector<DebugRTEntry>& entries,
                               std::unordered_set<std::string>& openTargets) {
    std::vector<std::string> closeKeys;
    std::unordered_set<std::string> liveKeys;

    for (const DebugRTEntry& entry : entries) {
      liveKeys.insert(entry.key);
      if (openTargets.find(entry.key) == openTargets.end()) continue;

      bool open = true;
      std::string title = "DEBUG - " + entry.label + "###" + entry.key;
      ImGui::SetNextWindowSize(ImVec2(760.0f, 480.0f), ImGuiCond_FirstUseEver);
      ImGuiWindowFlags flags = t850::DevGuiContext::PanelAllowsNavigationFocus("DEBUG")
          ? 0
          : (ImGuiWindowFlags_NoNavFocus | ImGuiWindowFlags_NoNavInputs);
      if (ImGui::Begin(title.c_str(), &open, flags)) {
        ImGui::TextUnformatted(entry.label.c_str());
        ImGui::Separator();
        ImVec2 available = ImGui::GetContentRegionAvail();
        if (entry.image) {
          ImVec2 imageSize = FitImageSize(entry.texture, available, available.y);
          ImVec2 uv0(0.0f, entry.flipV ? 1.0f : 0.0f);
          ImVec2 uv1(1.0f, entry.flipV ? 0.0f : 1.0f);
          ImGui::InvisibleButton("preview", imageSize);
          DrawDebugImage(entry, ImGui::GetItemRectMin(), ImGui::GetItemRectMax(), uv0, uv1);
        } else {
          ImGui::TextDisabled("Live preview is not available for the current graphics backend.");
        }
      }
      ImGui::End();

      if (!open) {
        closeKeys.push_back(entry.key);
      }
    }

    for (const std::string& key : openTargets) {
      if (liveKeys.find(key) == liveKeys.end()) {
        closeKeys.push_back(key);
      }
    }
    for (const std::string& key : closeKeys) {
      openTargets.erase(key);
    }
  }
}
#endif // !OS_ANDROID

#ifdef T850_RENDER_TRACE
namespace {
  t850::BaseDriver* s_traceDriver = nullptr;

  void EnsureRenderTracer(t850::BaseDriver* driver) {
    if (!driver) return;
    if (!t850::g_renderTracer) {
      t850::g_renderTracer = new t850::RenderTracer();
      s_traceDriver = nullptr;
    }
    if (s_traceDriver != driver) {
      t850::g_renderTracer->Init(driver);
      s_traceDriver = driver;
      T8_LOG_INFO("[RenderTracer] initialized for active driver");
    }
  }
}
#endif



#include <DayScene.h>
#include <SandboxScene.h>
#include <Quake3Mock.h>
#include <SceneTemplate.h>
#include <RagdollEditor.h>
#include <VoxelScene.h>
#include <MinecraftScene.h>
#include <BackyardScene.h>
#include <Backyard8Scene.h>

#ifdef OS_ANDROID
namespace {
  constexpr int kAndroidGuiPanelControls = 0;
  constexpr int kAndroidGuiPanelPhysics = 1;
  constexpr int kAndroidTapSideLeft = 0;
  constexpr int kAndroidTapSideRight = 1;
}
#endif

void App::InitVars() {
  //t850::Technique tech("Techniques/test_technique.xml");
	DtTimer.Init();
	DtTimer.Update();
  const unsigned int randomSeed = g_config.regressionFixedDt > 0.0f
    ? 0u
    : static_cast<unsigned int>(DtTimer.GetDTSecs());
  srand(randomSeed);
  FirstFrame = true;

  m_scenes.emplace_back(std::make_unique<SandboxScene>());
  m_scenes.emplace_back(std::make_unique<DayScene>());
  m_scenes.emplace_back(std::make_unique<Quake3Mock>());
  m_scenes.emplace_back(std::make_unique<RagdollEditor>());
  m_scenes.emplace_back(std::make_unique<SceneTemplate>());
  m_scenes.emplace_back(std::make_unique<VoxelScene>());
  m_scenes.emplace_back(std::make_unique<MinecraftScene>());
  m_scenes.emplace_back(std::make_unique<BackyardScene>());   // 7: VOF water
  m_scenes.emplace_back(std::make_unique<Backyard8Scene>());  // 8: particle water (PBF)
  t850::EngineContext& engineContext = t850::GetEngineContext();
  engineContext.physics = &m_physics;
  if (!m_physics.Initialize() && m_physics.IsAvailable()) {
    T8_LOG_ERROR("[Physics] Failed to initialize Jolt physics system");
  }
  for (auto &it : m_scenes) {
    it->pFramework = pFramework;
    it->SetEngineContext(&engineContext);
    //it->InitVars();
  }
  int sceneIdx = (g_config.startScene >= 0 && g_config.startScene < (int)m_scenes.size()) ? g_config.startScene : 0;
  if (!g_config.sceneFilePath.empty() && g_config.startScene < 0) {
    sceneIdx = 0;
  }
  m_reloadTestFrames = g_config.sceneReloadTestFrames;
  m_reloadTestTotal = g_config.sceneReloadTestCount;
  m_reloadTestActive = m_reloadTestTotal > 0 && m_reloadTestFrames > 0;
  m_reloadTestArmedLogged = false;
  m_reloadTestCompleted = 0;
  m_reloadTestFrameCounter = 0;
  m_reloadTestInReload = false;
  m_reloadTestBaselineValid = false;
  m_reloadTestProcessBaselineValid = false;
  m_reloadTestProcessBytesAtReload2 = 0;
  m_tourTestFrames = g_config.sceneTourTestFrames;
  m_tourTestScenes = g_config.sceneTourTestScenes;
  m_tourTestActive = m_tourTestFrames > 0 && !m_tourTestScenes.empty();
  m_tourTestArmedLogged = false;
  m_tourTestInReload = false;
  m_tourTestMismatch = false;
  m_tourTestFrameCounter = 0;
  m_tourTestStep = 0;
  m_tourTestFirstVisits.clear();
  // Benchmark defaults to the DayScene benchmark scene, but an explicit
  // --scene <index> on the command line must win over that default.
  if (g_config.flags.benchmark && m_scenes.size() > 1 && !g_config.startSceneExplicit) {
    sceneIdx = 1;
  }
  m_currentSceneId = sceneIdx;
  m_actualScene = m_scenes[sceneIdx].get();
  m_actualScene->InitVars();

#ifndef OS_ANDROID
  m_devLayer.Init(pFramework);
  m_devLayer.SetActiveScene(m_actualScene);
#endif

#if defined(OS_IOS)
  const float initialViewportAspect =
      (g_config.width > 0 && g_config.height > 0)
          ? static_cast<float>(g_config.width) / static_cast<float>(g_config.height)
          : 1280.0f / 720.0f;
#else
  const float initialViewportAspect = 1280.0f / 720.0f;
#endif
  Cam.InitPerspective(XVECTOR3(0.0f, 1.0f, 10.0f), Deg2Rad(46.8f), initialViewportAspect, 2.0f, 12000.0f);
  Cam.Speed = 10.0f;
  Cam.Eye = XVECTOR3(0.0f, 9.75f, -31.0f);
  Cam.Pitch = 0.14f;
  Cam.Roll = 0.0f;
  Cam.Yaw = 0.020f;
  Cam.Update(0.0f);
  SceneProp.AddCamera(&Cam);
  fading = false;
}

void App::LoadScene(int id) {
  if (id < 0 || id >= static_cast<int>(m_scenes.size())) {
    T8_LOG_ERROR("[App] Ignoring invalid scene id %d (available scenes=%zu)", id, m_scenes.size());
    return;
  }
  m_currentSceneId = id;

  if (m_actualScene != nullptr) {
    T8_LOG_INFO("[App] Scene transition begin: target=%d api=%s", id,
                pFramework->pVideoDriver->ApiTag());
    FadeFX(0.5, true);
    pFramework->UnloadScene(*m_actualScene);
    // Scene transitions replace every scene-owned render target; clear any
    // per-handle null slots left by DestroyRenderTargets so the next scene's
    // render-target slot count is identical regardless of visited scenes.
    if (pFramework && pFramework->pVideoDriver) {
      pFramework->pVideoDriver->DestroyRTs();
    }
  }

  m_actualScene = m_scenes[id].get();
  m_actualScene->SetEngineContext(&t850::GetEngineContext());
  m_actualScene->OnLoadScene();
#ifndef OS_ANDROID
  m_devLayer.SetActiveScene(m_actualScene);
#endif
  FadeFX(0.5,false);
  FinishSceneLoad("scene transition");
  T8_LOG_INFO("[App] Scene transition complete: target=%d api=%s", id,
              pFramework->pVideoDriver->ApiTag());
}

void App::FinishSceneLoad(const char* reason) {
  t850::MeshAssetCache::Get().SealPools();
  const size_t liveBefore = t850::platform::GetLiveMallocBytes();
  const size_t processBefore = t850::Log::GetProcessRAM_MB();
  const auto reliefStart = std::chrono::steady_clock::now();
  const size_t reclaimed = t850::platform::ReleaseFreeMemory();
  const auto reliefEnd = std::chrono::steady_clock::now();
  const double reliefMs = std::chrono::duration<double, std::milli>(reliefEnd - reliefStart).count();
  const size_t liveAfter = t850::platform::GetLiveMallocBytes();
  const size_t processAfter = t850::Log::GetProcessRAM_MB();
  T8_LOG_INFO("[Memory] scene load end (%s): pressure relief %.3fms reclaimed=%.2fMB liveMalloc=%.2fMB->%.2fMB process=%zuMB->%zuMB",
              reason ? reason : "scene", reliefMs,
              static_cast<double>(reclaimed) / (1024.0 * 1024.0),
              static_cast<double>(liveBefore) / (1024.0 * 1024.0),
              static_cast<double>(liveAfter) / (1024.0 * 1024.0),
              processBefore, processAfter);
  t850::PurgeUnusedGeneratedIBLCubeMaps(pFramework && pFramework->pVideoDriver ? pFramework->pVideoDriver : nullptr);
}

void App::RunSceneReloadTestStep() {
  if (!m_reloadTestActive || m_creatingAssets || fading || m_reloadTestInReload) return;
  if (!m_actualScene || m_reloadTestCompleted >= m_reloadTestTotal) return;
  ++m_reloadTestFrameCounter;
  if (m_reloadTestFrameCounter < m_reloadTestFrames) return;
  m_reloadTestFrameCounter = 0;
  m_reloadTestInReload = true;
  ++m_reloadTestCompleted;
  const int reloadIndex = m_reloadTestCompleted;
  const int sceneId = m_currentSceneId;
  LoadScene(sceneId);
  m_reloadTestInReload = false;

  const t850::MeshAssetCacheStats poolStats = t850::MeshAssetCache::Get().GetStats();
  const std::size_t meshAssets = t850::MeshAssetCache::Get().Size();
  const std::size_t materialAssets = t850::MaterialAssetCache::Get().Size();
  const std::size_t physicsBodies = m_physics.GetLiveBodyCount();
  const std::size_t ragdolls = m_physics.GetLiveRagdollCount();
  const std::size_t processMB = t850::Log::GetProcessRAM_MB();
  const std::size_t processBytes = t850::platform::GetProcessMemoryBytes();
  const double mallocLiveMB = static_cast<double>(t850::platform::GetLiveMallocBytes()) / (1024.0 * 1024.0);
  const uint64_t poolBytes = poolStats.TotalPoolBytes();
  const uint64_t poolLiveBytes = poolStats.TotalLivePoolBytes();
  const uint64_t poolStagingBytes = poolStats.TotalStagingBytes();
  const uint64_t poolGpuBytes = poolStats.TotalGpuBytes();
  const t850::ResourceTableStats resourceStats = (pFramework && pFramework->pVideoDriver)
      ? pFramework->pVideoDriver->GetResourceTableStats() : t850::ResourceTableStats{};
  const char* apiTag = (pFramework && pFramework->pVideoDriver) ? pFramework->pVideoDriver->ApiTag() : "?";
  if (reloadIndex == 2 && !m_reloadTestProcessBaselineValid) {
    m_reloadTestProcessBytesAtReload2 = processBytes;
    m_reloadTestProcessBaselineValid = true;
  }
  const double processGrowthFromReload2MB = m_reloadTestProcessBaselineValid
      ? (static_cast<double>(processBytes) - static_cast<double>(m_reloadTestProcessBytesAtReload2)) / (1024.0 * 1024.0)
      : 0.0;
  T8_LOG_INFO("[SceneReloadTest] reload=%d/%d scene=%d api=%s processMB=%zu mallocLiveMB=%.2f poolBytes=%llu poolLiveBytes=%llu poolStagingBytes=%llu poolGpuBytes=%llu vPools=%zu iPools=%zu assets=%zu materialAssets=%zu physicsBodies=%zu ragdolls=%zu textures=%zu textureSlots=%zu shaders=%zu shaderSlots=%zu renderTargets=%zu renderTargetSlots=%zu processGrowthFromReload2MB=%.1f",
              reloadIndex, m_reloadTestTotal, sceneId, apiTag,
              processMB, mallocLiveMB,
              static_cast<unsigned long long>(poolBytes),
              static_cast<unsigned long long>(poolLiveBytes),
              static_cast<unsigned long long>(poolStagingBytes),
              static_cast<unsigned long long>(poolGpuBytes),
              poolStats.vertexPoolCount, poolStats.indexPoolCount,
              meshAssets, materialAssets, physicsBodies, ragdolls,
              resourceStats.liveTextures, resourceStats.textureSlots,
              resourceStats.liveShaders, resourceStats.shaderSlots,
              resourceStats.liveRenderTargets, resourceStats.renderTargetSlots,
              processGrowthFromReload2MB);

  bool matchesBaseline = true;
  if (!m_reloadTestBaselineValid) {
    m_reloadTestBaselinePoolBytes = poolBytes;
    m_reloadTestBaselinePoolLiveBytes = poolLiveBytes;
    m_reloadTestBaselinePoolStagingBytes = poolStagingBytes;
    m_reloadTestBaselinePoolGpuBytes = poolGpuBytes;
    m_reloadTestBaselineMeshAssets = meshAssets;
    m_reloadTestBaselineMaterialAssets = materialAssets;
    m_reloadTestBaselineBodies = physicsBodies;
    m_reloadTestBaselineRagdolls = ragdolls;
    m_reloadTestBaselineLiveTextures = resourceStats.liveTextures;
    m_reloadTestBaselineTextureSlots = resourceStats.textureSlots;
    m_reloadTestBaselineLiveShaders = resourceStats.liveShaders;
    m_reloadTestBaselineShaderSlots = resourceStats.shaderSlots;
    m_reloadTestBaselineLiveRenderTargets = resourceStats.liveRenderTargets;
    m_reloadTestBaselineRenderTargetSlots = resourceStats.renderTargetSlots;
    m_reloadTestBaselineValid = true;
  } else {
    matchesBaseline =
        poolBytes == m_reloadTestBaselinePoolBytes &&
        poolLiveBytes == m_reloadTestBaselinePoolLiveBytes &&
        poolStagingBytes == m_reloadTestBaselinePoolStagingBytes &&
        poolGpuBytes == m_reloadTestBaselinePoolGpuBytes &&
        meshAssets == m_reloadTestBaselineMeshAssets &&
        materialAssets == m_reloadTestBaselineMaterialAssets &&
        physicsBodies == m_reloadTestBaselineBodies &&
        ragdolls == m_reloadTestBaselineRagdolls &&
        resourceStats.liveTextures == m_reloadTestBaselineLiveTextures &&
        resourceStats.textureSlots == m_reloadTestBaselineTextureSlots &&
        resourceStats.liveShaders == m_reloadTestBaselineLiveShaders &&
        resourceStats.shaderSlots == m_reloadTestBaselineShaderSlots &&
        resourceStats.liveRenderTargets == m_reloadTestBaselineLiveRenderTargets &&
        resourceStats.renderTargetSlots == m_reloadTestBaselineRenderTargetSlots;
  }

  if (reloadIndex >= m_reloadTestTotal) {
    if (matchesBaseline) {
      T8_LOG_INFO("[SceneReloadTest] PASS reloads=%d scene=%d poolBytes=%llu assets=%zu materialAssets=%zu physicsBodies=%zu ragdolls=%zu textures=%zu textureSlots=%zu shaders=%zu shaderSlots=%zu renderTargets=%zu renderTargetSlots=%zu processGrowthFromReload2MB=%.1f",
                  reloadIndex, sceneId,
                  static_cast<unsigned long long>(poolBytes), meshAssets, materialAssets,
                  physicsBodies, ragdolls,
                  resourceStats.liveTextures, resourceStats.textureSlots,
                  resourceStats.liveShaders, resourceStats.shaderSlots,
                  resourceStats.liveRenderTargets, resourceStats.renderTargetSlots,
                  processGrowthFromReload2MB);
    } else {
      T8_LOG_ERROR("[SceneReloadTest] FAIL last reload differs from first: poolBytes=%llu (first=%llu) poolLiveBytes=%llu (first=%llu) poolStagingBytes=%llu (first=%llu) poolGpuBytes=%llu (first=%llu) assets=%zu (first=%zu) materialAssets=%zu (first=%zu) physicsBodies=%zu (first=%zu) ragdolls=%zu (first=%zu) textures=%zu (first=%zu) textureSlots=%zu (first=%zu) shaders=%zu (first=%zu) shaderSlots=%zu (first=%zu) renderTargets=%zu (first=%zu) renderTargetSlots=%zu (first=%zu) processGrowthFromReload2MB=%.1f",
                   static_cast<unsigned long long>(poolBytes),
                   static_cast<unsigned long long>(m_reloadTestBaselinePoolBytes),
                   static_cast<unsigned long long>(poolLiveBytes),
                   static_cast<unsigned long long>(m_reloadTestBaselinePoolLiveBytes),
                   static_cast<unsigned long long>(poolStagingBytes),
                   static_cast<unsigned long long>(m_reloadTestBaselinePoolStagingBytes),
                   static_cast<unsigned long long>(poolGpuBytes),
                   static_cast<unsigned long long>(m_reloadTestBaselinePoolGpuBytes),
                   meshAssets, m_reloadTestBaselineMeshAssets,
                   materialAssets, m_reloadTestBaselineMaterialAssets,
                   physicsBodies, m_reloadTestBaselineBodies,
                   ragdolls, m_reloadTestBaselineRagdolls,
                   resourceStats.liveTextures, m_reloadTestBaselineLiveTextures,
                   resourceStats.textureSlots, m_reloadTestBaselineTextureSlots,
                   resourceStats.liveShaders, m_reloadTestBaselineLiveShaders,
                   resourceStats.shaderSlots, m_reloadTestBaselineShaderSlots,
                   resourceStats.liveRenderTargets, m_reloadTestBaselineLiveRenderTargets,
                   resourceStats.renderTargetSlots, m_reloadTestBaselineRenderTargetSlots,
                   processGrowthFromReload2MB);
    }
    const int exitCode = matchesBaseline ? 0 : 1;
    // Flush stdout now so the PASS/FAIL line is not split by driver teardown
    // messages (MoltenVK prints to stderr while DestroyDriver runs).
    std::fflush(nullptr);
    pFramework->pVideoDriver->FlushGPUResources();
    DestroyAssets();
    pFramework->pVideoDriver->DestroyDriver();
    t850::Log::Shutdown();
    std::fflush(nullptr);
    _exit(exitCode);
  }
}

void App::RunSceneTourTestStep() {
  if (!m_tourTestActive || m_creatingAssets || fading || m_tourTestInReload) return;
  if (m_tourTestStep >= m_tourTestScenes.size()) return;
  ++m_tourTestFrameCounter;
  if (m_tourTestFrameCounter < m_tourTestFrames) return;
  m_tourTestFrameCounter = 0;
  m_tourTestInReload = true;
  const int sceneId = m_tourTestScenes[m_tourTestStep];
  if (sceneId < 0 || sceneId >= static_cast<int>(m_scenes.size())) {
    T8_LOG_ERROR("[SceneTourTest] invalid scene id %d", sceneId);
    m_tourTestInReload = false;
    m_tourTestMismatch = true;
    LoadScene(m_currentSceneId);
    std::fflush(nullptr);
    DestroyAssets();
    pFramework->pVideoDriver->DestroyDriver();
    t850::Log::Shutdown();
    std::fflush(nullptr);
    _exit(1);
  }
  LoadScene(sceneId);
  m_tourTestInReload = false;

  const t850::MeshAssetCacheStats poolStats = t850::MeshAssetCache::Get().GetStats();
  const t850::ResourceTableStats resourceStats = (pFramework && pFramework->pVideoDriver)
      ? pFramework->pVideoDriver->GetResourceTableStats() : t850::ResourceTableStats{};
  SceneTourCounters counters;
  counters.sceneId = sceneId;
  counters.poolBytes = poolStats.TotalPoolBytes();
  counters.poolLiveBytes = poolStats.TotalLivePoolBytes();
  counters.poolStagingBytes = poolStats.TotalStagingBytes();
  counters.poolGpuBytes = poolStats.TotalGpuBytes();
  counters.meshAssets = t850::MeshAssetCache::Get().Size();
  counters.materialAssets = t850::MaterialAssetCache::Get().Size();
  counters.physicsBodies = m_physics.GetLiveBodyCount();
  counters.ragdolls = m_physics.GetLiveRagdollCount();
  counters.liveTextures = resourceStats.liveTextures;
  counters.textureSlots = resourceStats.textureSlots;
  counters.liveShaders = resourceStats.liveShaders;
  counters.shaderSlots = resourceStats.shaderSlots;
  counters.liveRenderTargets = resourceStats.liveRenderTargets;
  counters.renderTargetSlots = resourceStats.renderTargetSlots;
  const std::size_t processMB = t850::Log::GetProcessRAM_MB();
  const double mallocLiveMB = static_cast<double>(t850::platform::GetLiveMallocBytes()) / (1024.0 * 1024.0);
  const char* apiTag = (pFramework && pFramework->pVideoDriver) ? pFramework->pVideoDriver->ApiTag() : "?";
  bool matchedFirst = true;
  bool repeated = false;
  for (const SceneTourCounters& first : m_tourTestFirstVisits) {
    if (first.sceneId != sceneId) continue;
    repeated = true;
    matchedFirst = (first == counters);
    break;
  }
  if (!repeated) {
    m_tourTestFirstVisits.push_back(counters);
  } else if (!matchedFirst) {
    m_tourTestMismatch = true;
  }
  T8_LOG_INFO("[SceneTourTest] step=%zu/%zu scene=%d api=%s repeated=%d match=%d processMB=%zu mallocLiveMB=%.2f poolBytes=%llu poolLiveBytes=%llu poolStagingBytes=%llu poolGpuBytes=%llu assets=%zu materialAssets=%zu physicsBodies=%zu ragdolls=%zu textures=%zu textureSlots=%zu shaders=%zu shaderSlots=%zu renderTargets=%zu renderTargetSlots=%zu",
              m_tourTestStep + 1, m_tourTestScenes.size(), sceneId, apiTag,
              repeated ? 1 : 0, matchedFirst ? 1 : 0,
              processMB, mallocLiveMB,
              static_cast<unsigned long long>(counters.poolBytes),
              static_cast<unsigned long long>(counters.poolLiveBytes),
              static_cast<unsigned long long>(counters.poolStagingBytes),
              static_cast<unsigned long long>(counters.poolGpuBytes),
              counters.meshAssets, counters.materialAssets, counters.physicsBodies, counters.ragdolls,
              counters.liveTextures, counters.textureSlots,
              counters.liveShaders, counters.shaderSlots,
              counters.liveRenderTargets, counters.renderTargetSlots);

  ++m_tourTestStep;
  if (m_tourTestStep >= m_tourTestScenes.size()) {
    const bool passed = !m_tourTestMismatch;
    if (passed) {
      T8_LOG_INFO("[SceneTourTest] PASS steps=%zu scenes=%zu", m_tourTestStep, m_tourTestScenes.size());
    } else {
      T8_LOG_ERROR("[SceneTourTest] FAIL repeated scene counters differ from first visit");
    }
    std::fflush(nullptr);
    pFramework->pVideoDriver->FlushGPUResources();
    DestroyAssets();
    pFramework->pVideoDriver->DestroyDriver();
    t850::Log::Shutdown();
    std::fflush(nullptr);
    _exit(passed ? 0 : 1);
  }
}

void App::LoadAssets()
{
  if (g_config.flags.profile && !t850::g_profiler) {
    t850::g_profiler = new t850::Profiler();
    t850::g_profiler->Init(pFramework->pVideoDriver);
  }
#ifdef T850_RENDER_TRACE
  EnsureRenderTracer(pFramework->pVideoDriver);
#endif
}

void App::CreateAssets() {
  m_creatingAssets = true;
  t850::LoadingProgress::SetQuitAtProgress(g_config.loadingQuitAtProgress);
  if (g_config.flags.profile && !t850::g_profiler) {
    t850::g_profiler = new t850::Profiler();
    t850::g_profiler->Init(pFramework->pVideoDriver);
  }
#ifdef T850_RENDER_TRACE
  EnsureRenderTracer(pFramework->pVideoDriver);
#endif
  if (!m_actualScene) {
    T8_LOG_ERROR("[App] CreateAssets skipped: active scene is null");
    return;
  }
  if (m_reloadTestActive && !m_reloadTestArmedLogged) {
    T8_LOG_INFO("[SceneReloadTest] armed scene=%d frames=%d count=%d api=%s",
                m_currentSceneId, m_reloadTestFrames, m_reloadTestTotal,
                pFramework && pFramework->pVideoDriver ? pFramework->pVideoDriver->ApiTag() : "?");
    m_reloadTestArmedLogged = true;
  }
  if (m_tourTestActive && !m_tourTestArmedLogged) {
    T8_LOG_INFO("[SceneTourTest] armed frames=%d scenes=%zu api=%s",
                m_tourTestFrames, m_tourTestScenes.size(),
                pFramework && pFramework->pVideoDriver ? pFramework->pVideoDriver->ApiTag() : "?");
    m_tourTestArmedLogged = true;
  }
  m_imguiVisible = g_config.flags.guiOnStart;
  if (g_config.flags.benchmarkMatrix) {
    m_actualScene->InitVars();
  }
  bool loadingCancelled = false;
  try {
    if (!g_config.flags.benchmark || g_config.flags.benchmarkMatrix) {
      t850::LoadingProgress::Reset(160.0f, "Starting", "Preparing renderer");
      EnsureRuntimeImGuiLayoutSeed();
      m_imguiReady = m_imgui.Init(pFramework, kRuntimeImGuiLayoutFile, true);
      if (!m_imguiReady) {
        T8_LOG_ERROR("[App] Runtime ImGui init failed");
        t850::LoadingProgress::Clear();
      } else {
        m_imgui.InstallLoadingProgressRenderer();
        // This first loading frame pumps ProcessInput too; a quit here can throw LoadingCancelled.
        t850::LoadingProgress::RequestFrame(true);
      }
    }

    t850::LoadingProgress::Advance(5.0f);
    {
      t850::LoadingProgress::ScopedStep sceneStep("Loading scene", "Creating scene assets", 35.0f);
      m_actualScene->CreateAssets();
    }
    if (t850::T8Device) {
      t850::LoadingProgress::ScopedStep fontStep("Loading font", "Fonts/Martius-LV9L4.ttf", 4.0f);
      m_textRender.LoadFromFile(36,"Fonts/Martius-LV9L4.ttf",512.0f);
    }
    if (t850::T8Device) {
      t850::LoadingProgress::ScopedStep primitiveStep("Preparing primitives", "Runtime draw helpers", 6.0f);
      PrimitiveMgr.SetEngineContext(&t850::GetEngineContext());
      PrimitiveMgr.Init();
      PrimitiveMgr.SetVP(&VP);
      PrimitiveMgr.SetSceneProps(&SceneProp);
      Quads[0].CreateInstance(PrimitiveMgr.GetPrimitive(PrimitiveManager::QUAD), &VP);
    }
#ifdef OS_ANDROID
    {
      t850::LoadingProgress::ScopedStep androidGuiStep("Loading UI settings", "Android GUI profile", 2.0f);
      LoadAndroidGuiSettings();
    }
#endif

    if ((!g_config.flags.benchmark || g_config.flags.benchmarkMatrix) && m_imguiReady) {
      t850::LoadingProgress::Complete("Ready", "Starting renderer");
      m_imgui.ClearLoadingProgressRenderer();
      t850::LoadingProgress::Clear();
    }
  } catch (const t850::LoadingCancelled&) {
    loadingCancelled = true;
    T8_LOG_INFO("[App] Loading cancelled by quit request");
    if (m_imguiReady) m_imgui.ClearLoadingProgressRenderer();
    t850::LoadingProgress::Clear();
  }

  if (!loadingCancelled && !g_config.flags.dumpShaderPermutations && !g_config.flags.benchmark) {
    FadeFX(0.5, false);
  }

  // Initialize profiler if requested (after driver is fully set up)
  if (g_config.flags.profile && !t850::g_profiler) {
    t850::g_profiler = new t850::Profiler();
    t850::g_profiler->Init(pFramework->pVideoDriver);
  }
#if T850_ENABLE_GPU_PROFILING
  if (g_config.benchmarkHoldFrame <= 0) EnsureGpuTimestampProfiler(0);
#endif
  m_creatingAssets = false;
  if (!loadingCancelled) FinishSceneLoad("initial");
}

#if T850_ENABLE_GPU_PROFILING
void App::EnsureGpuTimestampProfiler(uint64_t workloadFrame) {
  if (!g_config.profileGpu || t850::g_gpuTimestampProfiler) return;
  t850::g_gpuTimestampProfiler = new t850::GpuTimestampProfiler();
  if (!t850::g_gpuTimestampProfiler->Init(
        pFramework->pVideoDriver, static_cast<uint64_t>(g_config.profileGpuFrames),
      g_config.profileGpuOutputPath, 8,
      g_config.profileGpuGranularity == t850::Config::GpuProfileGranularity::RenderGraphPasses)) {
    delete t850::g_gpuTimestampProfiler;
    t850::g_gpuTimestampProfiler = nullptr;
    throw std::runtime_error(std::string("GPU timestamp backend unavailable for API ") +
                             pFramework->pVideoDriver->ApiTag());
  }
  T8_LOG_INFO("[GpuTimestamp] armed workloadFrame=%llu samples=%d",
              static_cast<unsigned long long>(workloadFrame), g_config.profileGpuFrames);
}
#endif

void App::DestroyAssets() {
   if (t850::g_gpuTimestampProfiler) {
     if (t850::g_gpuTimestampProfiler->SubmittedFrames() > 0)
       t850::g_gpuTimestampProfiler->Finish();
     delete t850::g_gpuTimestampProfiler;
     t850::g_gpuTimestampProfiler = nullptr;
   }
   if (t850::g_profiler) {
     delete t850::g_profiler;
     t850::g_profiler = nullptr;
   }
#ifdef T850_RENDER_TRACE
   if (t850::g_renderTracer) {
     t850::g_renderTracer->Destroy();
     delete t850::g_renderTracer;
     t850::g_renderTracer = nullptr;
     s_traceDriver = nullptr;
   }
#endif
#ifndef OS_ANDROID
   m_devLayer.Destroy();
#endif
   if (m_imguiReady) {
#ifndef OS_ANDROID
    m_imgui.ReleaseTextureIDs();
#endif
     m_imgui.Shutdown();
     m_imguiReady = false;
   }
   m_textRender.Destroy();
   PrimitiveMgr.DestroyPrimitives();
   if (m_actualScene) {
     m_actualScene->DestroyAssets();
   }
   t850::MeshAssetCache::Get().Clear();
   t850::MaterialAssetCache::Get().Clear();
   m_physics.Shutdown();
   t850::GetEngineContext().physics = nullptr;
}

void App::UpdateViewportCameras() {
#if defined(OS_IOS)
  if (!pFramework || !pFramework->pVideoDriver) {
    return;
  }
  const int width = pFramework->pVideoDriver->width;
  const int height = pFramework->pVideoDriver->height;
  if (width <= 0 || height <= 0) {
    return;
  }
  ApplyViewportToSceneCameras(SceneProp, width, height);
  if (m_actualScene) {
    ApplyViewportToSceneCameras(m_actualScene->SceneProp, width, height);
  }
  Cam.SetPortraitHorizontalFov(true);
  Cam.SetViewportSize(width, height);
#endif
}

void App::OnUpdate() {
   UpdateViewportCameras();
#if T850_ENABLE_GPU_PROFILING
   if (t850::g_gpuTimestampProfiler) {
     t850::g_gpuTimestampProfiler->Poll();
     if (t850::g_gpuTimestampProfiler->IsComplete()) {
       if (!t850::g_gpuTimestampProfiler->Finish())
         throw std::runtime_error("Failed to write GPU timestamp report");
       delete t850::g_gpuTimestampProfiler;
       t850::g_gpuTimestampProfiler = nullptr;
#ifdef __EMSCRIPTEN__
       bPaused = true;
       EM_ASM({
         try {
           const text = Module.FS.readFile('/persistent/gpu-profile.json', { encoding: 'utf8' });
           window.t850 = window.t850 || {};
           window.t850.gpuProfile = JSON.parse(text);
           window.dispatchEvent(new CustomEvent('t850-gpu-profile-ready'));
         } catch (error) {
           window.dispatchEvent(new CustomEvent('t850-gpu-profile-error', { detail: String(error) }));
         }
       });
#else
       DestroyAssets();
       pFramework->pVideoDriver->DestroyDriver();
       t850::Log::Shutdown();
       std::fflush(nullptr);
       _exit(0);
#endif
     }
   }
#endif
   const bool benchmarkFrameHeld = !m_creatingAssets && !fading &&
       g_config.benchmarkHoldFrame > 0 &&
       m_runtimeFrameIndex >= static_cast<uint64_t>(g_config.benchmarkHoldFrame);
#if T850_ENABLE_GPU_PROFILING
  if (benchmarkFrameHeld) EnsureGpuTimestampProfiler(m_runtimeFrameIndex);
#endif
   if (g_config.regressionFixedDt > 0.0f) {
     using Clock = std::chrono::steady_clock;
     static Clock::time_point nextRegressionFrame = Clock::now();
     const auto frameDuration = std::chrono::duration_cast<Clock::duration>(
         std::chrono::duration<float>(g_config.regressionFixedDt));
     if (!benchmarkFrameHeld) {
       nextRegressionFrame += frameDuration;
       const auto now = Clock::now();
       if (nextRegressionFrame > now) {
         std::this_thread::sleep_until(nextRegressionFrame);
       } else if (now - nextRegressionFrame > frameDuration * 4) {
         nextRegressionFrame = now;
       }
     }
     DtTimer.Update();
     DtSecs = g_config.regressionFixedDt;
   } else {
     DtTimer.Update();
     DtSecs = DtTimer.GetDTSecs();
   }
   if (FirstFrame) {
     DtSecs = 1.0f / 60.0f;
   }
   if (RunOffscreenBenchmarkFastPath(DtSecs)) {
     return;
   }
   const auto benchmarkFrameStart = std::chrono::steady_clock::now();
   static uint64_t telemetryFrameIndex = 0;
  const bool runtimeFrame = !m_creatingAssets && !fading;
  if (benchmarkFrameHeld) {
    DtSecs = 0.0f;
    if (!m_benchmarkHoldLogged) {
      const double qpcMs = std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now().time_since_epoch()).count();
      T8_LOG_INFO("[BenchmarkHold] runtimeFrame=%llu simulationDt=0 rendering continues uncapped=1 qpcMs=%.4f",
                  static_cast<unsigned long long>(m_runtimeFrameIndex), qpcMs);
      m_benchmarkHoldLogged = true;
    }
  }
  if (runtimeFrame) t850::RuntimeTelemetry::BeginFrame(telemetryFrameIndex++, DtSecs);
   {
    T8_TELEMETRY_SCOPE("frame.total");
    {
      T8_TELEMETRY_SCOPE("frame.update");
      static float timeAccum = 0;
      timeAccum += DtSecs;

      if (timeAccum > 1.0) {
        T8_TELEMETRY_SCOPE("frame.fps_text_update");
        m_fpsString = "FPS " + std::to_string((int)(1.0 / DtSecs));
        m_fpsCol = XVECTOR3(0.2, 0.8, 0.2);
        timeAccum = 0;
      }

#ifndef OS_ANDROID
      const bool guiToggledInUpdate = HandleRuntimeGuiToggle("update");
      const bool sceneAllowsGuiInput =
          m_actualScene && m_actualScene->AllowsInputWhenRuntimeGuiVisible();
      if (m_actualScene &&
          ((m_imguiVisible && !sceneAllowsGuiInput) ||
           guiToggledInUpdate ||
           m_runtimeGuiInputBlockThisFrame)) {
        IManager.xDelta = 0;
        IManager.yDelta = 0;
        m_actualScene->ResetViewInput();
      }
      {
        T8_TELEMETRY_SCOPE("scene.update");
        m_devLayer.Update(DtSecs);
      }
#else
      if (m_actualScene && !bPaused) {
        T8_TELEMETRY_SCOPE("scene.update");
        m_actualScene->OnUpdate(DtSecs);
      }
#endif
      if (t850::GetEngineContext().physics && t850::GetEngineContext().physics->IsInitialized()) {
        T8_TELEMETRY_SCOPE("physics.update");
        t850::GetEngineContext().physics->Update(DtSecs);
      }

      {
        T8_TELEMETRY_SCOPE("input.update");
        OnInput();
      }
    }
    OnDraw();
    if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
      if (t850::g_config.flags.benchmark) {
        const double frameMs = std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - benchmarkFrameStart).count();
        dayScene->RecordBenchmarkRenderedFrame(frameMs);
      }
    }
   }
  if (runtimeFrame) {
   t850::RuntimeTelemetry::EndFrame();
   ++m_runtimeFrameIndex;
  }
     if (runtimeFrame && t850::g_profiler && t850::g_profiler->GetFrameCount() >= g_config.profileFrames) {
    pFramework->pVideoDriver->FlushGPUResources();
    t850::g_profiler->Report();
    t850::RuntimeTelemetry::Shutdown();
  #ifdef __EMSCRIPTEN__
    bPaused = true;
  #else
    DestroyAssets();
    pFramework->pVideoDriver->DestroyDriver();
    t850::Log::Shutdown();
    std::fflush(nullptr);
    _exit(0);
  #endif
     }
  if (m_reloadTestActive) RunSceneReloadTestStep();
  if (m_tourTestActive) RunSceneTourTestStep();
}

bool App::RunOffscreenBenchmarkFastPath(float initialDtSecs) {
  auto* dayScene = dynamic_cast<DayScene*>(m_actualScene);
  if (!dayScene || !g_config.flags.benchmark || !dayScene->IsBenchmarkRenderingOffscreen()) {
    return false;
  }
  if (!pFramework || !pFramework->pVideoDriver) {
    return false;
  }
  if (g_config.benchmarkNoPresent && m_offlineBenchmarkComplete) {
    std::this_thread::sleep_for(std::chrono::milliseconds(10));
    return true;
  }

  constexpr float kProgressPresentIntervalSec = 0.1f;
  constexpr int kMaxOffscreenFramesPerPresent = 512;
  const auto batchStart = std::chrono::steady_clock::now();
  float frameDt = g_config.benchmarkFixedDt > 0.0f
    ? g_config.benchmarkFixedDt
    : (initialDtSecs > 0.0f ? initialDtSecs : 1.0f / 1000000.0f);
  int batchFrames = 0;

  while (batchFrames < kMaxOffscreenFramesPerPresent) {
    UpdateViewportCameras();
    const auto benchmarkFrameStart = std::chrono::steady_clock::now();
    dayScene = dynamic_cast<DayScene*>(m_actualScene);
    if (dayScene && dayScene->IsBenchmarkSimulationHeld()) {
      frameDt = 0.0f;
    #if T850_ENABLE_GPU_PROFILING
      EnsureGpuTimestampProfiler(static_cast<uint64_t>(g_config.benchmarkHoldFrame));
    #endif
      if (g_config.benchmarkNoPresent && !m_offlineBenchmarkTiming) {
        m_offlineBenchmarkTiming = true;
        m_offlineBenchmarkStart = benchmarkFrameStart;
        const double qpcMs = std::chrono::duration<double, std::milli>(
            benchmarkFrameStart.time_since_epoch()).count();
        T8_LOG_INFO("[BenchmarkOffline] start simulationFrame=%d qpcMs=%.4f",
                    g_config.benchmarkHoldFrame, qpcMs);
      }
    } else if (g_config.benchmarkFixedDt > 0.0f) {
      frameDt = g_config.benchmarkFixedDt;
    }
    DtSecs = frameDt;

#ifndef OS_ANDROID
    m_devLayer.Update(DtSecs);
#else
    if (m_actualScene && !bPaused) {
      m_actualScene->OnUpdate(DtSecs);
    }
#endif
    dayScene = dynamic_cast<DayScene*>(m_actualScene);
    if (!g_config.flags.benchmark || !dayScene || !dayScene->IsBenchmarkRenderingOffscreen()) {
      break;
    }

    if (t850::GetEngineContext().physics && t850::GetEngineContext().physics->IsInitialized()) {
      t850::GetEngineContext().physics->Update(DtSecs);
    }

    pFramework->pVideoDriver->BeginFrame(t850::BaseDriver::FrameTargetMode::Offscreen);
#ifndef OS_ANDROID
    m_devLayer.Draw();
#else
    if (m_actualScene) {
      m_actualScene->OnDraw();
    }
#endif
    pFramework->pVideoDriver->CompleteFrame(t850::BaseDriver::FrameCompletionMode::SubmitNoPresent);
  #if T850_ENABLE_GPU_PROFILING
    if (t850::g_gpuTimestampProfiler) t850::g_gpuTimestampProfiler->Poll();
  #endif
    dayScene = dynamic_cast<DayScene*>(m_actualScene);
    if (dayScene && t850::g_config.flags.benchmark) {
      const double frameMs = std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - benchmarkFrameStart).count();
      dayScene->RecordBenchmarkRenderedFrame(frameMs);
    }
    if (g_config.benchmarkNoPresent && dayScene && dayScene->IsBenchmarkFinishPending() &&
        m_offlineBenchmarkTiming && !m_offlineBenchmarkComplete) {
      pFramework->pVideoDriver->WaitForGPU();
      const auto completed = std::chrono::steady_clock::now();
      const double elapsedMs = std::chrono::duration<double, std::milli>(
          completed - m_offlineBenchmarkStart).count();
      const std::size_t frames = dayScene->GetBenchmarkMeasuredFrameCount();
      const double completedFps = elapsedMs > 0.0
        ? 1000.0 * static_cast<double>(frames) / elapsedMs : 0.0;
      const double qpcMs = std::chrono::duration<double, std::milli>(
          completed.time_since_epoch()).count();
      T8_LOG_INFO("[BenchmarkOffline] completed frames=%zu elapsedMs=%.4f completedFps=%.4f qpcMs=%.4f presents=0",
                  frames, elapsedMs, completedFps, qpcMs);
#ifdef __EMSCRIPTEN__
      MAIN_THREAD_EM_ASM({
        window.t850 = window.t850 || {};
        window.t850.offlineBenchmark = {};
        window.t850.offlineBenchmark.frames = $0;
        window.t850.offlineBenchmark.elapsedMs = $1;
        window.t850.offlineBenchmark.completedFps = $2;
        window.t850.offlineBenchmark.presents = 0;
        window.dispatchEvent(new CustomEvent('t850-offline-benchmark-ready'));
      }, static_cast<int>(frames), elapsedMs, completedFps);
#endif
      m_offlineBenchmarkComplete = true;
      break;
    }
    FirstFrame = false;
    ++batchFrames;

    const auto elapsed = std::chrono::duration<float>(std::chrono::steady_clock::now() - batchStart).count();
    dayScene = dynamic_cast<DayScene*>(m_actualScene);
    if (elapsed >= kProgressPresentIntervalSec ||
        !g_config.flags.benchmark ||
        !dayScene ||
        !dayScene->IsBenchmarkRenderingOffscreen() ||
        dayScene->IsBenchmarkFinishPending()) {
      break;
    }

    if (g_config.benchmarkFixedDt <= 0.0f) {
      DtTimer.Update();
      frameDt = DtTimer.GetDTSecs();
      if (frameDt <= 0.0f) frameDt = 1.0f / 1000000.0f;
    }
  }

  dayScene = dynamic_cast<DayScene*>(m_actualScene);
  const bool stillOffscreenBenchmark =
      g_config.flags.benchmark && dayScene && dayScene->IsBenchmarkRenderingOffscreen();
  if (!stillOffscreenBenchmark && pFramework && pFramework->pVideoDriver) {
    pFramework->pVideoDriver->WaitForGPU();
    pFramework->pVideoDriver->DestroyOffscreenTargets();
  }
  if (batchFrames > 0) {
    m_fpsString = "FPS " + std::to_string((int)(1.0f / (DtSecs > 0.0f ? DtSecs : 1.0f)));
  }

  if (g_config.benchmarkNoPresent) {
    return true;
  }

  OnInput();
  pFramework->pVideoDriver->ClearBackbufferWithColor(0.0f, 0.0f, 0.0f, 1.0f);
  DrawRuntimeGui();
  pFramework->pVideoDriver->CompleteFrame(t850::BaseDriver::FrameCompletionMode::Present);
  return true;
}

void App::OnDraw() {
  T8_TELEMETRY_SCOPE("frame.draw");
  const bool profileFrame = t850::g_profiler && !m_creatingAssets && !fading;
  if (profileFrame) t850::g_profiler->BeginFrame();
  static int frameCount = 0;
  {
  T8_TELEMETRY_SCOPE("gpu.encode");
#ifdef T850_RENDER_TRACE
  EnsureRenderTracer(pFramework->pVideoDriver);
  if (t850::g_renderTracer) t850::g_renderTracer->ResetFrame(frameCount);
#endif
  T8_LOG_TRACE("[Frame %d] === OnDraw BEGIN ===", frameCount);
  pFramework->pVideoDriver->Clear();
  FirstFrame = false;

#ifndef OS_ANDROID
  m_devLayer.Draw();
#else
  if (m_actualScene) m_actualScene->OnDraw();
#endif
  if (fading) {
    T8_DRAW_WORK("render.effects.fade");
    T8_LOG_TRACE("[Frame %d] Fade quad draw", frameCount);
    pFramework->pVideoDriver->SetBlendState(BaseDriver::ALPHA_BLEND);
    pFramework->pVideoDriver->SetDepthStencilState(BaseDriver::READ);
    //Fade
    ShaderKey fadeKey(0); fadeKey.setPass(PassType::FADE); fadeKey.bits |= ShaderKey::HAS_TEXCOORD0;
    Quads[0].SetGlobalKey(fadeKey);
    if (fadeOut)
      Quads[0].SetBrightness(totalFadeTime / _fadeTime);
    else
      Quads[0].SetBrightness(1.0f-totalFadeTime / _fadeTime);
    Quads[0].Draw();
    pFramework->pVideoDriver->SetBlendState(BaseDriver::BLEND_DEFAULT);
    pFramework->pVideoDriver->SetDepthStencilState(BaseDriver::DEPTH_DEFAULT);
  }

  DrawRuntimeGui();

  }
  frameCount++;

  if (profileFrame) {
    t850::g_profiler->EndFrame();
  }

  T8_LOG_TRACE("[Frame %d] === SwapBuffers ===" , frameCount);
  {
    T8_TELEMETRY_SCOPE("frame.swap_buffers");
    pFramework->pVideoDriver->CompleteFrame(t850::BaseDriver::FrameCompletionMode::Present);
#if T850_ENABLE_GPU_PROFILING
    if (t850::g_gpuTimestampProfiler) t850::g_gpuTimestampProfiler->Poll();
#endif
  }
}

bool App::HandleRuntimeGuiToggle(const char* phase) {
#ifdef OS_ANDROID
  (void)phase;
  return false;
#else
  if (!m_imguiReady) {
    return false;
  }

  const bool imguiConsumesKeyboard =
      m_imguiVisible && (m_imgui.WantsKeyboard() || m_imgui.WantsTextInput());
  const bool keyboardToggle = !imguiConsumesKeyboard && IManager.PressedOnceKey(T800K_g);
  const bool gamepadStartToggle = IManager.ConsumeGamepadStartPress();
#if defined(OS_LINUX) || defined(OS_MAC)
  const bool gamepadDeckMenuToggle = IManager.Gamepad.backPressed || IManager.Gamepad.guidePressed;
  IManager.Gamepad.backPressed = false;
  IManager.Gamepad.guidePressed = false;
#else
  const bool gamepadDeckMenuToggle = false;
#endif
  const bool gamepadToggle = gamepadStartToggle || gamepadDeckMenuToggle;
  const bool gamepadClose = m_imguiVisible && IManager.ConsumeGamepadEastPress();
  if (!keyboardToggle && !gamepadToggle && !gamepadClose) {
    return false;
  }

  const bool oldVisible = m_imguiVisible;
  if (gamepadClose) {
    m_imguiVisible = false;
  } else if (keyboardToggle) {
    m_imguiVisible = !m_imguiVisible;
  } else if (gamepadToggle) {
    m_imguiVisible = true;
  }
  m_runtimeGuiGamepadFocusPending = m_imguiVisible && !oldVisible;
  if (m_runtimeGuiGamepadFocusPending) {
    m_runtimeGuiFocusedPanelIndex = 1; // Scene Controls / rendering panel
  }
  m_runtimeGuiInputBlockThisFrame = true;
  IManager.xDelta = 0;
  IManager.yDelta = 0;
  if (m_actualScene) {
    m_actualScene->ResetViewInput();
  }
  T8_LOG_VERBOSE("[MouseMode] G toggle phase=%s gui %d->%d mouse=(%d,%d) delta reset",
                 phase ? phase : "",
                 oldVisible ? 1 : 0,
                 m_imguiVisible ? 1 : 0,
                 IManager.mouseX,
                 IManager.mouseY);
  return true;
#endif
}

#ifndef OS_ANDROID
void App::SubmitRuntimeGamepadGuiInput() {
  if (!m_imguiReady) {
    return;
  }

  m_imgui.SetGamepadNavigationInput(IManager.Gamepad, m_imguiVisible, IManager.touchCursorVisible);
}

namespace {
  constexpr const char* kRuntimeGuiFocusPanels[] = {
    "Ragdoll Physics Simulation",
    "Scene Controls",
    "Sandbox Console",
    "DEBUG"
  };

  constexpr int kRuntimeGuiFocusPanelCount =
      static_cast<int>(sizeof(kRuntimeGuiFocusPanels) / sizeof(kRuntimeGuiFocusPanels[0]));
}

void App::HandleRuntimeGuiPanelFocusSwitch() {
  if (!m_imguiReady || !m_imguiVisible || !IManager.Gamepad.connected || !IManager.Gamepad.enabled) {
    return;
  }

  int direction = 0;
  if (IManager.Gamepad.leftShoulderPressed) {
    direction = -1;
  } else if (IManager.Gamepad.rightShoulderPressed) {
    direction = 1;
  }
  if (direction == 0) {
    return;
  }

  m_runtimeGuiFocusedPanelIndex =
      (m_runtimeGuiFocusedPanelIndex + direction + kRuntimeGuiFocusPanelCount) % kRuntimeGuiFocusPanelCount;
  const char* panelName = kRuntimeGuiFocusPanels[m_runtimeGuiFocusedPanelIndex];
  ImGui::SetWindowFocus(panelName);
  ImGui::SetNavCursorVisible(true);
  T8_LOG_INFO("[App] Runtime GUI controller focus -> %s", panelName);
}
#endif

void App::OnInput() {
	if (FirstFrame)
		return;
  if (g_config.regressionFixedDt > 0.0f) {
    IManager.xDelta = 0;
    IManager.yDelta = 0;
    IManager.scrollDelta = 0.0f;
    return;
  }
#ifndef OS_ANDROID
  const bool imguiConsumesKeyboard =
      m_imguiReady && m_imguiVisible && (m_imgui.WantsKeyboard() || m_imgui.WantsTextInput());
  const bool sceneAllowsGuiInput =
      m_actualScene && m_actualScene->AllowsInputWhenRuntimeGuiVisible();
  const bool imguiBlocksSceneInput =
      sceneAllowsGuiInput
          ? (m_imguiReady && m_imguiVisible && m_imgui.WantsTextInput())
          : imguiConsumesKeyboard;
  const bool runtimeGuiBlockedThisFrame = m_runtimeGuiInputBlockThisFrame;
  const bool guiToggled = HandleRuntimeGuiToggle("input");
  if (m_imguiVisible && m_actualScene && !sceneAllowsGuiInput) {
    IManager.xDelta = 0;
    IManager.yDelta = 0;
    m_actualScene->ResetViewInput();
  }
  m_devLayer.SetSceneInputBlocked(runtimeGuiBlockedThisFrame ||
                                  guiToggled ||
                                  (m_imguiVisible && !sceneAllowsGuiInput) ||
                                  imguiBlocksSceneInput);
  m_devLayer.ProcessInput(&IManager);
  m_runtimeGuiInputBlockThisFrame = false;
#else
  UpdateAndroidGuiHoldToggle();
  if (m_imguiVisible) {
    if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
      dayScene->ResetAndroidVirtualControls();
    }
    if (auto* sandboxScene = dynamic_cast<SandboxScene*>(m_actualScene)) {
      sandboxScene->ResetAndroidVirtualControls();
    }
    if (auto* quake3Mock = dynamic_cast<Quake3Mock*>(m_actualScene)) {
      quake3Mock->ResetAndroidVirtualControls();
    }
    if (auto* sceneTemplate = dynamic_cast<SceneTemplate*>(m_actualScene)) {
      sceneTemplate->ResetAndroidVirtualControls();
    }
    if (auto* ragdollEditor = dynamic_cast<RagdollEditor*>(m_actualScene)) {
      ragdollEditor->ResetAndroidVirtualControls();
    }
    if (auto* backyard = dynamic_cast<BackyardScene*>(m_actualScene)) {
      backyard->ResetAndroidVirtualControls();
    }
  }
  if (m_imguiVisible && m_imgui.WantsMouse()) return;
  if (m_actualScene && !bPaused) m_actualScene->OnInput(&IManager);
#endif
}

void App::OnPause() {
#ifdef OS_ANDROID
  if (m_imguiReady) {
    m_imgui.SetAndroidNativeWindow(nullptr);
  }
#endif
}

void App::OnResume() {
#ifdef OS_ANDROID
  if (m_imguiReady && pFramework) {
    auto* androidFramework = static_cast<t850::AndroidFramework*>(pFramework);
    m_imgui.SetAndroidNativeWindow(androidFramework ? androidFramework->GetNativeWindow() : nullptr);
  }
#endif
}

void App::OnReset() {

}

bool App::IsModalActive() const {
#ifdef OS_ANDROID
  return false;
#else
  return m_imguiVisible && (m_imgui.WantsKeyboard() || m_imgui.WantsTextInput());
#endif
}

bool App::AllowsMouseCapture() const {
  return !g_config.unattended && m_actualScene && m_actualScene->AllowsMouseCapture();
}

bool App::WantsRelativeMouseMode() const {
#ifdef OS_ANDROID
  return false;
#else
  return AllowsMouseCapture() && g_config.regressionFixedDt <= 0.0f &&
      m_imguiReady && !m_imguiVisible && !IsModalActive();
#endif
}

void App::DrawRuntimeGui() {
  T8_TELEMETRY_SCOPE("ui.runtime_gui");
  if (!m_imguiReady) return;

#ifdef OS_ANDROID
  ImGui::GetIO().FontGlobalScale = m_androidGuiScale;
#else
  SubmitRuntimeGamepadGuiInput();
#endif
  if (!m_imgui.NewFrame(m_imguiVisible)) return;

  t850::DevGuiContext gui;
  gui.DrawFrameStatsOverlay(m_fpsString.c_str());
  if (m_actualScene) m_actualScene->DrawGameplayGui(gui);
  if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
    dayScene->DrawBenchmarkMatrixGui(gui);
  }

  if (m_imguiVisible) {
#ifndef OS_ANDROID
    t850::DevGuiContext::SetNavigationFocusPanel(kRuntimeGuiFocusPanels[m_runtimeGuiFocusedPanelIndex]);
#endif
#ifdef OS_ANDROID
    const bool androidUndockThisFrame = m_androidGuiUndockRequested;
    const bool androidPhysicsPanel = m_androidGuiPanelMode == kAndroidGuiPanelPhysics;
    const ImGuiIO& io = ImGui::GetIO();
    constexpr float kPanelMargin = 24.0f;
    const float availableW = (std::max)(1.0f, io.DisplaySize.x - kPanelMargin * 2.0f);
    const float availableH = (std::max)(1.0f, io.DisplaySize.y - kPanelMargin * 2.0f);
    const float panelW = (std::min)((std::max)(420.0f, 620.0f * m_androidGuiScale), availableW);
    const float panelH = (std::min)((std::max)(560.0f, 760.0f * m_androidGuiScale), availableH);
    const ImVec2 panelPos(
        androidPhysicsPanel ? kPanelMargin : (std::max)(kPanelMargin, io.DisplaySize.x - panelW - kPanelMargin),
        kPanelMargin);
    const ImVec2 panelSize(panelW, panelH);
    if (androidUndockThisFrame) {
      ImGui::SetNextWindowDockID(0, ImGuiCond_Always);
      ImGui::SetNextWindowPos(panelPos, ImGuiCond_Always);
      ImGui::SetNextWindowSize(panelSize, ImGuiCond_Always);
    } else {
      ImGui::SetNextWindowPos(panelPos, ImGuiCond_FirstUseEver);
      ImGui::SetNextWindowSize(panelSize, ImGuiCond_FirstUseEver);
    }
    const char* panelTitle = androidPhysicsPanel ? "Physics##Android" : "Scene Controls##Android";
#else
    ImGuiViewport* viewport = ImGui::GetMainViewport();
    const float panelW = (std::min)(420.0f, (std::max)(320.0f, viewport->WorkSize.x - 48.0f));
    const float panelH = (std::min)(680.0f, (std::max)(320.0f, viewport->WorkSize.y - 48.0f));
    const ImVec2 panelPos(
        (std::max)(viewport->WorkPos.x + 24.0f, viewport->WorkPos.x + viewport->WorkSize.x - panelW - 24.0f),
        viewport->WorkPos.y + 24.0f);
    ImGui::SetNextWindowPos(panelPos, ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(panelW, panelH), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowCollapsed(false, ImGuiCond_FirstUseEver);
    if (m_runtimeGuiGamepadFocusPending) {
      ImGui::SetNextWindowFocus();
    }
    const char* panelTitle = "Scene Controls";
#endif
    const bool panelBegun = gui.BeginPanel(panelTitle, &m_imguiVisible);
#ifdef OS_ANDROID
    if (androidUndockThisFrame) {
      m_androidGuiUndockRequested = false;
      T8_LOG_INFO("[App] Android ImGui panel undocked");
    }
#endif
    if (panelBegun) {
#ifndef OS_ANDROID
      if (m_runtimeGuiGamepadFocusPending) {
        ImGui::SetWindowFocus();
        ImGui::SetKeyboardFocusHere();
        ImGui::SetNavCursorVisible(true);
        m_runtimeGuiGamepadFocusPending = false;
      }
#endif
#ifdef OS_ANDROID
      if (ImGui::Button(bPaused ? "Resume Scene" : "Pause Scene")) {
        bPaused = !bPaused;
        T8_LOG_INFO("[App] Android GUI %s", bPaused ? "paused" : "resumed");
      }
      ImGui::SameLine();
      if (ImGui::Button("Close GUI")) {
        m_imguiVisible = false;
        SaveAndroidGuiSettings();
        T8_LOG_INFO("[App] Android close button closed ImGui overlay");
      }
      ImGui::SameLine();
      if (ImGui::Button("Undock")) {
        m_androidGuiUndockRequested = true;
      }
      ImGui::SameLine();
      ImGui::TextUnformatted("Left triple-tap: Physics | Right: Controls");
      float scale = m_androidGuiScale;
      if (ImGui::SliderFloat("GUI scale", &scale, 1.0f, 2.5f, "%.2f")) {
        m_androidGuiScale = (std::max)(1.0f, (std::min)(2.5f, scale));
        SaveAndroidGuiSettings();
      }
      ImGui::Separator();
#endif
      if (m_actualScene) {
        T8_TELEMETRY_SCOPE("ui.scene_dev_gui");
#ifdef OS_ANDROID
        if (androidPhysicsPanel) {
          DrawAndroidPhysicsGui(gui);
        } else
#endif
        {
          m_actualScene->DrawDevGui(gui);
        }
      }
#ifndef OS_ANDROID
      ImGui::Separator();
      ImGui::Checkbox("DEBUG Render Targets", &m_debugPanelVisible);
#endif
    }
    gui.EndPanel();

#ifndef OS_ANDROID
    if (m_debugPanelVisible || !m_debugOpenTargets.empty()) {
      T8_TELEMETRY_SCOPE("ui.debug_rt_panel");
      t850::BaseDriver* driver = pFramework ? pFramework->pVideoDriver : nullptr;
      std::vector<DebugRTEntry> debugRTs = BuildDebugRTEntries(driver, m_imgui);
      PruneDebugTextureDescriptors(m_imgui, debugRTs);
      DrawDebugRenderTargetPanel(debugRTs, m_debugOpenTargets, &m_debugPanelVisible);
      DrawDebugPreviewWindows(debugRTs, m_debugOpenTargets);
    }
#endif
  }

#ifndef OS_ANDROID
  if (m_imguiVisible) {
    HandleRuntimeGuiPanelFocusSwitch();
    t850::DrawHandheldGuiFooter(IManager.Gamepad);
  }
  t850::DrawHandheldControllerHelpOverlay(IManager.Gamepad);
#endif

#ifdef OS_ANDROID
  if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
    dayScene->DrawAndroidVirtualControls(m_imguiVisible);
  } else if (auto* sandboxScene = dynamic_cast<SandboxScene*>(m_actualScene)) {
    sandboxScene->DrawAndroidVirtualControls(m_imguiVisible);
  } else if (auto* quake3Mock = dynamic_cast<Quake3Mock*>(m_actualScene)) {
    quake3Mock->DrawAndroidVirtualControls(m_imguiVisible);
  } else if (auto* sceneTemplate = dynamic_cast<SceneTemplate*>(m_actualScene)) {
    sceneTemplate->DrawAndroidVirtualControls(m_imguiVisible);
  } else if (auto* ragdollEditor = dynamic_cast<RagdollEditor*>(m_actualScene)) {
    ragdollEditor->DrawAndroidVirtualControls(m_imguiVisible);
  }

  m_imgui.BuildDrawData();
  if (auto* driver = pFramework ? pFramework->pVideoDriver : nullptr) {
    driver->SetPrePresentOverlayCallback([this]() {
      m_imgui.RenderDrawData();
    });
  }
#else
  t850::DevGuiContext::SetNavigationFocusPanel(nullptr);
  T8_TELEMETRY_SCOPE("ui.imgui_render");
  m_imgui.Render();
#endif
}

#ifdef OS_ANDROID
bool App::HandleAndroidInputEvent(AInputEvent* event) {
  if (event && AInputEvent_getType(event) == AINPUT_EVENT_TYPE_KEY) {
    const int32_t key = AKeyEvent_getKeyCode(event);
    const int32_t action = AKeyEvent_getAction(event);
    if (key == AKEYCODE_BACK) {
      if (!m_imguiReady || !m_imguiVisible) return false;
      if (action == AKEY_EVENT_ACTION_UP) {
        m_imguiVisible = false;
        SaveAndroidGuiSettings();
        T8_LOG_INFO("[App] Android back closed ImGui overlay");
      }
      return true;
    }
  }

  bool sceneHandled = false;
  bool sceneControlsActiveBefore = false;
  if (!m_imguiVisible && event && AInputEvent_getType(event) == AINPUT_EVENT_TYPE_MOTION) {
    if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
      sceneControlsActiveBefore = dayScene->AndroidVirtualControlsActive();
      sceneHandled = dayScene->HandleAndroidVirtualControls(event);
    } else if (auto* sandboxScene = dynamic_cast<SandboxScene*>(m_actualScene)) {
      sceneControlsActiveBefore = sandboxScene->AndroidVirtualControlsActive();
      sceneHandled = sandboxScene->HandleAndroidVirtualControls(event);
    } else if (auto* quake3Mock = dynamic_cast<Quake3Mock*>(m_actualScene)) {
      sceneControlsActiveBefore = quake3Mock->AndroidVirtualControlsActive();
      sceneHandled = quake3Mock->HandleAndroidVirtualControls(event);
    } else if (auto* sceneTemplate = dynamic_cast<SceneTemplate*>(m_actualScene)) {
      sceneControlsActiveBefore = sceneTemplate->AndroidVirtualControlsActive();
      sceneHandled = sceneTemplate->HandleAndroidVirtualControls(event);
    } else if (auto* ragdollEditor = dynamic_cast<RagdollEditor*>(m_actualScene)) {
      sceneControlsActiveBefore = ragdollEditor->AndroidVirtualControlsActive();
      sceneHandled = ragdollEditor->HandleAndroidVirtualControls(event);
    } else if (auto* backyard = dynamic_cast<BackyardScene*>(m_actualScene)) {
      // Backyard draws its own sticks, jump button and quick bar, and picks a ball up when a
      // touch starts on one.
      sceneControlsActiveBefore = backyard->AndroidVirtualControlsActive();
      sceneHandled = backyard->HandleAndroidVirtualControls(event);
    }
  }

  if ((!sceneHandled || !sceneControlsActiveBefore) && m_imguiReady && !m_imguiVisible && event &&
      AInputEvent_getType(event) == AINPUT_EVENT_TYPE_MOTION) {
    const int32_t rawAction = AMotionEvent_getAction(event);
    const int32_t action = rawAction & AMOTION_EVENT_ACTION_MASK;
    if (action == AMOTION_EVENT_ACTION_UP && AMotionEvent_getPointerCount(event) > 0) {
      RegisterAndroidGuiTap(AMotionEvent_getX(event, 0), AMotionEvent_getY(event, 0));
    }
  }
  const bool imguiHandled = m_imguiReady && m_imguiVisible && m_imgui.HandleAndroidInputEvent(event);
  return sceneHandled || imguiHandled;
}

void App::OnAndroidNativeWindowChanged(ANativeWindow* window) {
  if (m_imguiReady) {
    m_imgui.SetAndroidNativeWindow(window);
  }
}

void App::RegisterAndroidGuiTap(float x, float y) {
  constexpr float kTapWindowSeconds = 0.75f;
  constexpr int kRequiredTapCount = 3;

  if (!m_imguiReady || m_imguiVisible) return;

  const ImGuiIO& io = ImGui::GetIO();
  float displayWidth = io.DisplaySize.x;
  if (displayWidth <= 1.0f && pFramework && pFramework->pVideoDriver) {
    displayWidth = static_cast<float>(pFramework->pVideoDriver->width);
  }
  if (displayWidth <= 1.0f) {
    displayWidth = (std::max)(1.0f, x * 2.0f);
  }
  const int tapSide = x < displayWidth * 0.5f ? kAndroidTapSideLeft : kAndroidTapSideRight;

  const bool startsNewSequence = (m_androidGuiTapCount == 0 || m_androidGuiTapWindowSecs <= 0.0f);
  if (startsNewSequence) {
    m_androidGuiTapCount = 1;
    m_androidGuiTapSide = tapSide;
    m_androidGuiTapStartX = x;
    m_androidGuiTapStartY = y;
    m_androidGuiTapWindowSecs = kTapWindowSeconds;
    return;
  }

  if (tapSide != m_androidGuiTapSide) {
    m_androidGuiTapCount = 1;
    m_androidGuiTapSide = tapSide;
    m_androidGuiTapStartX = x;
    m_androidGuiTapStartY = y;
    m_androidGuiTapWindowSecs = kTapWindowSeconds;
    return;
  }

  ++m_androidGuiTapCount;
  m_androidGuiTapWindowSecs = kTapWindowSeconds;
  if (m_androidGuiTapCount >= kRequiredTapCount) {
    m_androidGuiPanelMode = tapSide == kAndroidTapSideLeft ? kAndroidGuiPanelPhysics : kAndroidGuiPanelControls;
    m_imguiVisible = true;
    m_androidGuiTapCount = 0;
    m_androidGuiTapSide = -1;
    m_androidGuiTapWindowSecs = 0.0f;
    m_androidGuiHoldSecs = 0.0f;
    m_androidGuiHoldActive = false;
    m_androidGuiHoldSuppressed = true;
    T8_LOG_INFO("[App] Android triple tap opened %s overlay",
                m_androidGuiPanelMode == kAndroidGuiPanelPhysics ? "physics" : "controls");
  }
}

void App::DrawAndroidPhysicsGui(t850::DevGuiContext& gui) {
  if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
    dayScene->DrawAndroidPhysicsPanel(gui);
    return;
  }
  if (auto* sandboxScene = dynamic_cast<SandboxScene*>(m_actualScene)) {
    sandboxScene->DrawAndroidPhysicsPanel(gui);
    return;
  }
  if (auto* quake3Mock = dynamic_cast<Quake3Mock*>(m_actualScene)) {
    quake3Mock->DrawAndroidPhysicsPanel(gui);
    return;
  }
  if (auto* sceneTemplate = dynamic_cast<SceneTemplate*>(m_actualScene)) {
    sceneTemplate->DrawAndroidPhysicsPanel(gui);
    return;
  }
  if (auto* ragdollEditor = dynamic_cast<RagdollEditor*>(m_actualScene)) {
    ragdollEditor->DrawAndroidPhysicsPanel(gui);
    return;
  }
  if (m_actualScene) {
    m_actualScene->DrawDevGui(gui);
  }
}

void App::LoadAndroidGuiSettings() {
  const std::filesystem::path path = t850::ResourceLocator::Instance().ResolveCachePath("android_gui_settings.txt");
  std::ifstream file(path);
  if (!file.is_open()) return;

  float scale = m_androidGuiScale;
  file >> scale;
  if (file && std::isfinite(scale)) {
    m_androidGuiScale = (std::max)(1.0f, (std::min)(2.5f, scale));
    T8_LOG_INFO("[App] Android GUI scale loaded: %.2f", m_androidGuiScale);
  }
}

void App::SaveAndroidGuiSettings() const {
  const std::filesystem::path path = t850::ResourceLocator::Instance().ResolveCachePath("android_gui_settings.txt");
  std::error_code ec;
  std::filesystem::create_directories(path.parent_path(), ec);
  if (ec) {
    T8_LOG_ERROR("[App] Failed to create Android GUI settings directory '%s': %s",
                 path.parent_path().string().c_str(), ec.message().c_str());
    return;
  }

  std::ofstream file(path, std::ios::out | std::ios::trunc);
  if (!file.is_open()) {
    T8_LOG_ERROR("[App] Failed to save Android GUI settings '%s'", path.string().c_str());
    return;
  }
  file << m_androidGuiScale << '\n';
}

void App::UpdateAndroidGuiHoldToggle() {
  constexpr float kHoldSeconds = 3.0f;
  constexpr float kMoveTolerancePixels = 72.0f;

  if (m_androidGuiTapWindowSecs > 0.0f) {
    m_androidGuiTapWindowSecs -= DtSecs;
    if (m_androidGuiTapWindowSecs <= 0.0f) {
      m_androidGuiTapCount = 0;
      m_androidGuiTapWindowSecs = 0.0f;
      m_androidGuiTapSide = -1;
    }
  }

  if (auto* dayScene = dynamic_cast<DayScene*>(m_actualScene)) {
    if (dayScene->AndroidVirtualControlsActive()) {
      m_androidGuiHoldSecs = 0.0f;
      m_androidGuiHoldActive = false;
      m_androidGuiHoldSuppressed = true;
      return;
    }
  }
  if (auto* sandboxScene = dynamic_cast<SandboxScene*>(m_actualScene)) {
    if (sandboxScene->AndroidVirtualControlsActive()) {
      m_androidGuiHoldSecs = 0.0f;
      m_androidGuiHoldActive = false;
      m_androidGuiHoldSuppressed = true;
      return;
    }
  }
  if (auto* quake3Mock = dynamic_cast<Quake3Mock*>(m_actualScene)) {
    if (quake3Mock->AndroidVirtualControlsActive()) {
      m_androidGuiHoldSecs = 0.0f;
      m_androidGuiHoldActive = false;
      m_androidGuiHoldSuppressed = true;
      return;
    }
  }
  if (auto* sceneTemplate = dynamic_cast<SceneTemplate*>(m_actualScene)) {
    if (sceneTemplate->AndroidVirtualControlsActive()) {
      m_androidGuiHoldSecs = 0.0f;
      m_androidGuiHoldActive = false;
      m_androidGuiHoldSuppressed = true;
      return;
    }
  }
  if (auto* ragdollEditor = dynamic_cast<RagdollEditor*>(m_actualScene)) {
    if (ragdollEditor->AndroidVirtualControlsActive()) {
      m_androidGuiHoldSecs = 0.0f;
      m_androidGuiHoldActive = false;
      m_androidGuiHoldSuppressed = true;
      return;
    }
  }

  if (!m_imguiReady || m_imguiVisible || !IManager.PressedMouseButton(0)) {
    m_androidGuiHoldSecs = 0.0f;
    m_androidGuiHoldActive = false;
    m_androidGuiHoldSuppressed = false;
    return;
  }

  const float x = static_cast<float>(IManager.mouseX);
  const float y = static_cast<float>(IManager.mouseY);
  if (!m_androidGuiHoldActive && !m_androidGuiHoldSuppressed) {
    m_androidGuiHoldActive = true;
    m_androidGuiHoldStartX = x;
    m_androidGuiHoldStartY = y;
    m_androidGuiHoldSecs = 0.0f;
  }

  if (!m_androidGuiHoldActive) return;

  const float dx = x - m_androidGuiHoldStartX;
  const float dy = y - m_androidGuiHoldStartY;
  if ((dx * dx + dy * dy) > (kMoveTolerancePixels * kMoveTolerancePixels)) {
    m_androidGuiHoldSecs = 0.0f;
    m_androidGuiHoldActive = false;
    m_androidGuiHoldSuppressed = true;
    return;
  }

  m_androidGuiHoldSecs += DtSecs;
  if (m_androidGuiHoldSecs >= kHoldSeconds) {
    m_androidGuiPanelMode = kAndroidGuiPanelControls;
    m_imguiVisible = true;
    m_androidGuiTapCount = 0;
    m_androidGuiTapSide = -1;
    m_androidGuiTapWindowSecs = 0.0f;
    m_androidGuiHoldSecs = 0.0f;
    m_androidGuiHoldActive = false;
    m_androidGuiHoldSuppressed = true;
    T8_LOG_INFO("[App] Android long press opened ImGui overlay");
  }
}
#endif
