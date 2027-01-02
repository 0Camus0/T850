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

#include <core/Core.h>
#ifndef OS_ANDROID
#include <core/DevLayer.h>
#endif
#include <imgui/ImGuiSystem.h>

#include <physics/JoltPhysicsSystem.h>
#include <scene/PrimitiveManager.h>
#include <core/Config.h>
#include <scene/PrimitiveInstance.h>
#include <scene/SceneProp.h>
#include <scene/TextRenderer.h>

#include <utils/xMaths.h>
#include <utils/Camera.h>
#include <utils/Timer.h>

#include <string>
#include <chrono>
#include <memory>
#include <unordered_set>
#include <vector>

struct SceneTourCounters {
  int sceneId = -1;
  uint64_t poolBytes = 0;
  uint64_t poolLiveBytes = 0;
  uint64_t poolStagingBytes = 0;
  uint64_t poolGpuBytes = 0;
  std::size_t meshAssets = 0;
  std::size_t materialAssets = 0;
  std::size_t physicsBodies = 0;
  std::size_t ragdolls = 0;
  std::size_t liveTextures = 0;
  std::size_t textureSlots = 0;
  std::size_t liveShaders = 0;
  std::size_t shaderSlots = 0;
  std::size_t liveRenderTargets = 0;
  std::size_t renderTargetSlots = 0;
  bool operator==(const SceneTourCounters&) const = default;
};

class App : public t850::AppBase {
public:
	App() : AppBase() {}
  void InitVars() override;
  void LoadAssets() override;
  void CreateAssets() override;
  void DestroyAssets() override;

  void OnUpdate() override;
  void OnDraw() override;
  void OnInput() override;

  void OnPause() override;
  void OnResume() override;
  void OnReset() override;

  void LoadScene(int id) override;
  void FinishSceneLoad(const char* reason);
  void RunSceneReloadTestStep();
  void RunSceneTourTestStep();
  void DrawRuntimeGui();
  void UpdateViewportCameras();
  bool RunOffscreenBenchmarkFastPath(float initialDtSecs);
  bool HandleRuntimeGuiToggle(const char* phase);
#if T850_ENABLE_GPU_PROFILING
  void EnsureGpuTimestampProfiler(uint64_t workloadFrame);
#endif
#ifndef OS_ANDROID
  void SubmitRuntimeGamepadGuiInput();
  void HandleRuntimeGuiPanelFocusSwitch();
#endif
#ifdef OS_ANDROID
  bool HandleAndroidInputEvent(AInputEvent* event) override;
  void OnAndroidNativeWindowChanged(ANativeWindow* window) override;
  void RegisterAndroidGuiTap(float x, float y);
  void UpdateAndroidGuiHoldToggle();
  void LoadAndroidGuiSettings();
  void SaveAndroidGuiSettings() const;
  void DrawAndroidPhysicsGui(t850::DevGuiContext& gui);
#endif

  // Modal UI state queried by the framework to block Esc-to-quit.
  bool IsModalActive() const override;
  bool AllowsMouseCapture() const override;
  bool WantsRelativeMouseMode() const override;


  Timer			DtTimer;
  float			DtSecs;

  Timer			FadeTimer;
  bool			FirstFrame;
  std::string m_fpsString;
  XVECTOR3 m_fpsCol = XVECTOR3(0.2f, 0.8f, 0.2f);
  t850::TextRenderer m_textRender;
  std::vector<std::unique_ptr<t850::SceneBase>> m_scenes;
  t850::SceneBase* m_actualScene = nullptr;
  t850::JoltPhysicsSystem m_physics;
  t850::ImGuiSystem m_imgui;
  bool m_imguiReady = false;
  bool m_imguiVisible = false;
#ifndef OS_ANDROID
  t850::DevLayer m_devLayer;
  bool m_debugPanelVisible = false;
  bool m_runtimeGuiGamepadFocusPending = false;
  bool m_runtimeGuiInputBlockThisFrame = false;
  int m_runtimeGuiFocusedPanelIndex = 1;
  std::unordered_set<std::string> m_debugOpenTargets;
#else
  float m_androidGuiScale = 1.6f;
  int m_androidGuiPanelMode = 0;
  int m_androidGuiTapSide = -1;
  int m_androidGuiTapCount = 0;
  float m_androidGuiTapWindowSecs = 0.0f;
  float m_androidGuiTapStartX = 0.0f;
  float m_androidGuiTapStartY = 0.0f;
  float m_androidGuiHoldSecs = 0.0f;
  float m_androidGuiHoldStartX = 0.0f;
  float m_androidGuiHoldStartY = 0.0f;
  bool m_androidGuiHoldActive = false;
  bool m_androidGuiHoldSuppressed = false;
  bool m_androidGuiUndockRequested = false;
#endif
  t850::PrimitiveInst	Quads[10];
  t850::PrimitiveManager PrimitiveMgr;
  XMATRIX44 VP;
  SceneProps		SceneProp;
  Camera			Cam;

  bool m_creatingAssets = true;
  int m_currentSceneId = 0;
  int m_reloadTestFrames = 0;
  int m_reloadTestTotal = 0;
  int m_reloadTestCompleted = 0;
  int m_reloadTestFrameCounter = 0;
  bool m_reloadTestActive = false;
  bool m_reloadTestArmedLogged = false;
  bool m_reloadTestInReload = false;
  bool m_reloadTestBaselineValid = false;
  uint64_t m_reloadTestBaselinePoolBytes = 0;
  uint64_t m_reloadTestBaselinePoolLiveBytes = 0;
  uint64_t m_reloadTestBaselinePoolStagingBytes = 0;
  uint64_t m_reloadTestBaselinePoolGpuBytes = 0;
  std::size_t m_reloadTestBaselineMeshAssets = 0;
  std::size_t m_reloadTestBaselineMaterialAssets = 0;
  std::size_t m_reloadTestBaselineBodies = 0;
  std::size_t m_reloadTestBaselineRagdolls = 0;
  std::size_t m_reloadTestBaselineLiveTextures = 0;
  std::size_t m_reloadTestBaselineTextureSlots = 0;
  std::size_t m_reloadTestBaselineLiveShaders = 0;
  std::size_t m_reloadTestBaselineShaderSlots = 0;
  std::size_t m_reloadTestBaselineLiveRenderTargets = 0;
  std::size_t m_reloadTestBaselineRenderTargetSlots = 0;
  bool m_reloadTestProcessBaselineValid = false;
  std::size_t m_reloadTestProcessBytesAtReload2 = 0;
  bool m_tourTestActive = false;
  bool m_tourTestArmedLogged = false;
  bool m_tourTestInReload = false;
  bool m_tourTestMismatch = false;
  int m_tourTestFrames = 0;
  int m_tourTestFrameCounter = 0;
  std::size_t m_tourTestStep = 0;
  std::vector<int> m_tourTestScenes;
  std::vector<SceneTourCounters> m_tourTestFirstVisits;
  uint64_t m_runtimeFrameIndex = 0;
  bool m_benchmarkHoldLogged = false;
  bool m_offlineBenchmarkTiming = false;
  bool m_offlineBenchmarkComplete = false;
  std::chrono::steady_clock::time_point m_offlineBenchmarkStart;
  bool fading;
  bool fadeOut;
  float totalFadeTime;

  float _fadeTime = 0.5f;
  inline void FadeFX(float time, bool out) {
    FadeTimer.Init();
    fading = true;
    fadeOut = out;
    totalFadeTime = 0;
    _fadeTime = time;
    while (totalFadeTime <= _fadeTime) {
      FadeTimer.Update();
        float fadeSecsElapsed = t850::g_config.regressionFixedDt > 0.0f
          ? t850::g_config.regressionFixedDt : FadeTimer.GetDTSecs();
      totalFadeTime += fadeSecsElapsed;
      OnUpdate();
    }
    fading = false;
    Quads[0].SetBrightness(1.0);
  }
};
