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

#ifndef LINUXFRAMEWORK_H_INCLUDED
#define LINUXFRAMEWORK_H_INCLUDED


#include <Config.h>

#include <core/Core.h>
#include <video/BaseDriver.h>

struct SDL_Window;
union SDL_Event;

#include <memory>
#include <string>
#include <vector>
namespace t850 {
#if defined(OS_IOS)
// iOS launch arguments: SDL3's SDL_RunApp forwards the process argc/argv to SDL_main;
// if a launch path delivers no arguments, fill them from NSProcessInfo instead.
std::vector<std::string> GetIOSLaunchArguments(int argc, char** argv);
#endif
class LinuxFramework : public RootFramework {
public:
	LinuxFramework(AppBase *pBaseApp);
  ~LinuxFramework() override;
	void InitGlobalVars();
	void OnCreateApplication(ApplicationDesc desc);
	void OnDestroyApplication();
	void OnInterruptApplication();
	void OnResumeApplication();
	void UpdateApplication();
	void ProcessInput();
	void ResetApplication();
  void ChangeAPI(GraphicsApi::E api);
  void RequestQuit() override { m_alive = false; }

	bool	m_alive;
  SDL_Window* m_pWindow;

	static LinuxFramework* thiz;
private:
  void UpdateMouseMode();
  void ReleaseMouseMode();
  void ResetMouseDeltaBaseline();
  void ResetInputAfterWindowStateChange();
  void InitializeGamepads();
  void ShutdownGamepads();
  void OpenGamepad(int instanceId);
  void CloseGamepad(int instanceId);
  void RefreshGamepadState();

  bool m_assetsCreated = false;  // App::CreateAssets ran; DestroyAssets must run even if quit arrives during it
  bool m_relativeMouseMode = false;
#if defined(OS_IOS)
  // Set between WILL_ENTER_BACKGROUND and WILL_ENTER_FOREGROUND: skip rendering while the
  // app is backgrounded (iOS suspends it shortly after) and keep pumping events.
  bool m_backgrounded = false;
#endif
  // Sub-pixel remainder. Mouse events can arrive with fractional xrel at high polling
  // rates; truncating every event to int drops a fraction each time and makes the camera
  // sensitivity depend on the event rate. Accumulate in float and round once per frame.
  float m_pendingMouseX = 0.0f;
  float m_pendingMouseY = 0.0f;
  void* m_gamepad = nullptr;
  int m_gamepadInstanceId = 0;
  bool m_handheldDetected = false;
  std::string m_handheldReason;
 };
}


#endif // LINUXFRAMEWORK_H_INCLUDED
