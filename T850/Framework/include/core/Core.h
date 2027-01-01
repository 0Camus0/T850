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

#ifndef T800_CORE_H
#define T800_CORE_H

#include <Config.h>

#include <video/BaseDriver.h>
#include <utils/InputManager.h>
#include <utils/ResourceManager.h>
#include <scene/SceneProp.h>

#ifdef OS_ANDROID
struct AInputEvent;
struct ANativeWindow;
#endif

namespace t850 {
  class DevGuiContext; // forward
  struct EngineContext;
  class RootFramework;
  class AppBase {
  public:
    AppBase() : bInited(false), bPaused(false), pFramework(0) {}
    virtual ~AppBase() = default;
    virtual void InitVars() = 0;
    virtual void CreateAssets() = 0;
    virtual void LoadAssets() = 0;
    virtual void DestroyAssets() = 0;
    virtual void OnUpdate() = 0;
    virtual void OnDraw() = 0;
    virtual void OnInput() = 0;
    virtual void OnPause() = 0;
    virtual void OnResume() = 0;
    virtual void OnReset() = 0;

    virtual void LoadScene(int id) = 0;

    // Return true if the app is currently showing a modal UI (e.g. a line-edit popup).
    // Frameworks use this to suppress global keys like Escape-to-quit while modal.
    virtual bool IsModalActive() const { return false; }
    virtual bool AllowsMouseCapture() const { return true; }
    virtual bool WantsRelativeMouseMode() const { return false; }
#ifdef OS_ANDROID
    virtual bool HandleAndroidInputEvent(AInputEvent* /*event*/) { return false; }
    virtual void OnAndroidNativeWindowChanged(ANativeWindow* /*window*/) {}
#endif

    void	SetParentFramework(RootFramework* pParentFramework) {
      pFramework = pParentFramework;
    }
    bool			bInited;
    bool			bPaused;
    RootFramework	*pFramework;
    InputManager	IManager;
    ResourceManager resourceManager;
  };
  class SceneBase {
  public:
    SceneBase() : pFramework(nullptr), pEngineContext(nullptr) {}
    virtual ~SceneBase(){}
    virtual void OnUpdate(float _DtSecs) = 0;
    virtual void OnDraw() = 0;
    virtual void OnInput(InputManager* IManager) = 0;
    virtual void OnLoadScene() = 0;
    virtual void OnDestoryScene() = 0;
    virtual void InitVars() = 0;
    virtual void CreateAssets() = 0;
    virtual void DestroyAssets() = 0;

    virtual void DrawDevGui(DevGuiContext& /*gui*/) {}
    virtual void DrawGameplayGui(DevGuiContext& /*gui*/) {}

    // Dump current scene state back to its JSON file
    virtual void SaveSceneState() {}

    // Request a frame dump (spacebar snapshot)
    virtual void RequestDump() {}

    virtual void ResetViewInput() {}
    virtual bool AllowsInputWhenRuntimeGuiVisible() const { return false; }
    virtual bool AllowsMouseCapture() const { return SceneProp.MouseCaptureAllowed; }

    void SetEngineContext(EngineContext* context) { pEngineContext = context; }
    EngineContext* GetEngineContext() const { return pEngineContext; }

    SceneProps		SceneProp;
    RootFramework	*pFramework;
    EngineContext* pEngineContext;
  };
  class RootFramework {
  public:
    RootFramework(AppBase *pApp) : pVideoDriver(nullptr), pBaseApp(pApp), m_inited(false) {}
    virtual ~RootFramework() = default;
    virtual void InitGlobalVars() = 0;
    virtual void OnCreateApplication(ApplicationDesc desc) = 0;
    virtual void OnDestroyApplication() = 0;
    virtual void OnInterruptApplication() = 0;
    virtual void OnResumeApplication() = 0;
    virtual void UpdateApplication() = 0;
    virtual void ProcessInput() = 0;
    virtual void ResetApplication() = 0;
    virtual void ChangeAPI(GraphicsApi::E api) = 0;
    // Ask the framework loop to stop after the frame currently being processed
    // completes its normal submit/swap. Unlike exit(), this keeps OnDestroyApplication
    // and DestroyAssets running before main() returns.
    virtual void RequestQuit() {}

    // True when UpdateApplication() stopped because of a user quit request
    // (window close, Escape, gamepad back or SIGINT/SIGTERM) rather than normal
    // completion. Self-tests that use the framework loop use this to report the
    // interrupted exit code (130) and log the reason.
    virtual bool WasInterrupted() const { return false; }
    virtual const char* InterruptReason() const { return nullptr; }

    void UnloadScene(SceneBase& scene) {
      if (pVideoDriver) pVideoDriver->FlushGPUResources();
      scene.OnDestoryScene();
    }

    BaseDriver		*pVideoDriver;
    AppBase			*pBaseApp;
    bool m_inited;
    ApplicationDesc aplicationDescriptor;
  };
}

#endif
