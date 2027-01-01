# Platform Event Loop and Window Management

Status: verified against source and PR CI on 2026-08-30.

This document describes how T850 runs on Windows, Linux/Steam Deck, macOS, iOS, and Android: event loops, window/surface ownership, graphics API creation, resize handling, and frame lifecycle.

For the high-level application/scene architecture, see [main-architecture.md](main-architecture.md). For input and camera routing details, see [Input, camera, and controls](../input/camera-and-controls.md). For runtime/editor ImGui backend details, see [FrameworkImGui runtime UI](../editor/imgui-system.md). For cross-subsystem ownership, see [dependency-map.md](../dependency-map.md).

## Purpose

The Framework hides platform differences behind `RootFramework`. Each platform implementation must:

- create and destroy native windows/surfaces;
- select or force a graphics API;
- create the correct `BaseDriver` backend;
- feed input into `AppBase::IManager`;
- run the application update loop;
- handle resize/surface loss/pause/resume;
- call app lifecycle methods at the right time.

## Platform implementations

| Platform | File | Class | Window/surface |
|---|---|---|---|
| Windows | `T850/Framework/src/core/windows/Win32Framework.cpp` | `t850::Win32Framework` | `SDL_Window*`, optional `SDL_GLContext`, HWND for icon/mouse confinement |
| Linux / Steam Deck | `T850/Framework/src/core/LinuxFramework.cpp` | `t850::LinuxFramework` | `SDL_Window*` with `SDL_WINDOW_VULKAN` |
| macOS | `T850/Framework/src/core/LinuxFramework.cpp` (ObjC++) | `t850::LinuxFramework` | `SDL_Window*` with `SDL_WINDOW_METAL` (native Metal) or `SDL_WINDOW_VULKAN` (MoltenVK fallback) |
| iOS | `T850/Framework/src/core/LinuxFramework.cpp` (ObjC++) | `t850::LinuxFramework` | `SDL_Window*` with `SDL_WINDOW_METAL \| SDL_WINDOW_FULLSCREEN \| SDL_WINDOW_HIGH_PIXEL_DENSITY \| SDL_WINDOW_RESIZABLE` |
| Android | `T850/Framework/src/core/android/AndroidFramework.cpp` | `t850::AndroidFramework` | `ANativeWindow*` from native activity glue |

## Window and API ownership

```mermaid
flowchart TD
  Root["RootFramework"] --> Window["Platform window/surface"]
  Root --> Driver["BaseDriver backend"]
  Driver --> Device["Device"]
  Driver --> Context["DeviceContext"]
  Driver --> Swapchain["Swapchain / backbuffer"]
  Window --> Driver
  Driver --> EngineContext["EngineContext"]
```

`RootFramework` owns the driver pointer. The driver owns API-specific objects such as device, swapchain, render passes, descriptor heaps, or GL context integration. `EngineContext` is refreshed after the driver is initialized.

## Windows lifecycle

`Win32Framework` is the most flexible platform implementation. DayScene supports D3D11, D3D12, OpenGL, Vulkan, and native Dawn/WebGPU. T8ditor intentionally excludes WebGPU.

### Creation flow

```mermaid
sequenceDiagram
  participant Main as main()
  participant FW as Win32Framework
  participant App as AppBase
  participant SDL as SDL
  participant Driver as BaseDriver

  Main->>FW: OnCreateApplication(desc)
  FW->>FW: InitGlobalThreadPool()
  FW->>FW: RuntimeTelemetry::InitializeFromConfig()
  FW->>SDL: SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD)
  FW->>App: InitVars()
  FW->>FW: InitializeGamepads()
  FW->>FW: ChangeAPI(desc.api)
  FW->>SDL: SDL_CreateWindow(...)
  FW->>Driver: new D3D11/D3D12/GL/Vulkan/WebGPU driver
  FW->>Driver: InitDriver()
  FW->>FW: RefreshEngineContextFromGlobals()
  FW->>App: CreateAssets()
  FW->>Driver: BuildPipelineObjects()
```

### Update loop

`Win32Framework::UpdateApplication()` is simple:

```mermaid
flowchart TD
  Loop["while m_alive"] --> Wait["pVideoDriver->WaitForFrameSlot()"]
  Wait --> Input["ProcessInput"]
  Input --> Update["AppBase::OnUpdate"]
  Update --> Loop
  Loop -->|exit| ReleaseMouse["ReleaseMouseMode"]
```

`LinuxFramework::UpdateApplication()` uses the same order: `WaitForFrameSlot()`
before `ProcessInput()` (the Win32 and Linux loops are the only early callers;
`AndroidFramework` and `WebFramework` have none, so Android Vulkan waits in
`BeginFrame()` after input and WebGPU uses the no-op default). The early wait
(D3D12, Vulkan, Metal) keeps the CPU wait for the GPU out of input latency;
`BaseDriver::BeginFrame()` calls the same function when the platform did not, so
a frame waits at most once. Its telemetry is `gpu.frame_slot_wait` (buffered by
the driver and published at the next `BeginFrame` with an active telemetry
frame; a sample with no active frame stays pending).

The app itself usually calls draw from inside `OnUpdate()`. Runtime `App::OnUpdate()` calls `OnDraw()` after update/input. Editor `EditorApp::OnUpdate()` also calls `OnDraw()` at the end.

### Input processing

`Win32Framework::ProcessInput()` polls SDL events and writes into `AppBase::IManager`.

Input sources:

- keyboard down/up events;
- text input;
- mouse motion/buttons/wheel;
- window resize/pixel-size changes;
- gamepad add/remove and axis/button polling.

Escape closes the application unless `AppBase::IsModalActive()` returns true.

### Mouse modes

`Win32Framework` supports:

- relative mouse mode when `AppBase::WantsRelativeMouseMode()` is true;
- no capture at all while `AppBase::AllowsMouseCapture()` is false (scene policy, Backyard's
  Ctrl modifier, or `--unattended`);
- windows created without activation under `--unattended`;
- cursor hide/show;
- cursor confinement for modal UI;
- mouse delta reset on window state changes.

This matters for editor hosted windows, fullscreen, gameplay camera control, and ImGui modals.

### API switching

`Win32Framework::ChangeAPI()` handles:

1. Flush old GPU work.
2. Destroy app assets.
3. Clear mesh/material/resource caches.
4. Destroy old driver.
5. Destroy old SDL window/context.
6. Create new SDL window with API-specific flags.
7. Create backend driver.
8. Initialize driver.
9. Refresh `EngineContext`.
10. Recreate app assets.
11. Build pipeline objects.

```mermaid
flowchart LR
  D3D11 --> ChangeAPI
  D3D12 --> ChangeAPI
  GL --> ChangeAPI
  Vulkan --> ChangeAPI
  WebGPU --> ChangeAPI
  ChangeAPI --> DestroyOld["Destroy old API resources"]
  DestroyOld --> CreateNew["Create new window + driver"]
  CreateNew --> RecreateAssets["AppBase::CreateAssets"]
```

Confirmed WebGPU device loss follows the same composition boundary. Windows and
browser hosts end active telemetry/profiler frames, recreate the driver and app
assets, and validate the next frame. `webgpuDeviceRecoveryAttempts` defaults to
three consecutive attempts (valid range 1-10); one successful frame resets the
count and exhaustion shuts down cleanly.

```mermaid
flowchart LR
  Failure["Confirmed WebGPU device failure"] --> Budget{"Recovery budget left?"}
  Budget -->|yes| ChangeAPI["Recreate driver + app assets"]
  ChangeAPI --> NextFrame["Validate next frame"]
  NextFrame -->|success| Reset["Reset consecutive count"]
  NextFrame -->|failure| Budget
  Budget -->|no| Stop["Clean shutdown + exhausted telemetry"]
```

## Linux / Steam Deck, macOS and iOS lifecycle

`LinuxFramework` is the shared SDL3 loop. It is Vulkan-only on Linux/Steam Deck, chooses
native Metal or the MoltenVK Vulkan fallback on macOS (`--api metal` is the default,
`--api vulkan` selects MoltenVK; a `T850_METAL_NATIVE_ONLY` build forces Metal), and forces
Metal and fullscreen on iOS (the iOS build is translator-free). On Apple hosts it is compiled
as Objective-C++ and each frame runs inside an `@autoreleasepool`; iOS takes its asset base path
from the bundle and its writable cache path from Application Support, and pauses rendering while
backgrounded. See [macOS build and run](../platform/macos.md) and
[iOS build and run](../platform/ios.md).

Important behavior:

- forces `ApplicationDesc.api = GraphicsApi::VULKAN` on Linux/Steam Deck (Metal on macOS
  default / Metal forced on iOS as above);
- initializes SDL video/gamepad;
- detects Steam Deck-like hardware through DMI strings;
- creates an SDL Vulkan or Metal window;
- creates `VulkanDriver` or `MetalDriver`;
- refreshes `EngineContext`;
- calls `AppBase::CreateAssets()`;
- returns to `main()`, which runs `UpdateApplication()` (or a self-test such as
  `--backyard-selftest`) and then `OnDestroyApplication()`, as on Windows;
- logs why it closes (`[LinuxFramework] Escape pressed; closing` or
  `[LinuxFramework] SDL_EVENT_QUIT received; closing`).

Until 2026-11-02 `OnCreateApplication` ran the whole loop and tore the app down before returning,
so every `main()` self-test flag on Linux silently ran the interactive scene instead.

```mermaid
flowchart TD
  Create["LinuxFramework::OnCreateApplication"] --> ForceVK["Force Vulkan"]
  ForceVK --> SDL["SDL_Init"]
  SDL --> AppVars["AppBase::InitVars"]
  AppVars --> ChangeAPI["ChangeAPI(VULKAN)"]
  ChangeAPI --> Window["SDL Vulkan window"]
  Window --> Driver["VulkanDriver"]
  Driver --> Context["RefreshEngineContextFromGlobals"]
  Context --> Assets["AppBase::CreateAssets"]
  Assets --> Main["main(): self-test or UpdateApplication loop"]
  Main --> Destroy["OnDestroyApplication"]
```

`LinuxFramework::ProcessInput()` uses SDL key/mouse/gamepad/window events and feeds `InputManager`.
A quit request during `AppBase::CreateAssets()` cancels the loading loop through
`LoadingProgress::RequestCancel()` / `LoadingCancelled` (see
[Debug and diagnostics](../debug/diagnostics.md)); `LinuxFramework` records
`m_assetsCreated` so `OnDestroyApplication()` still runs `DestroyAssets()` and
shuts ImGui down while the driver is alive, before `DestroyDriver()`, even when
`m_inited` became false during the load.

Self-tests that bypass `UpdateApplication()` (`--compute-selftest`, `--fluid-selftest`,
`--backyard-selftest`) create their window hidden (`SDL_WINDOW_HIDDEN`, set from
`ApplicationDesc::hiddenWindow`) and use `t850::SelfTestEvents`
(`Framework/include/utils/SelfTestEvents.h`, `Framework/src/utils/SelfTestEvents.cpp`; see
[Diagnostics](../debug/diagnostics.md#selftestevents)) to drain SDL window-close events and
SIGTERM/SIGINT every few steps, log progress about every 5 s at info and stop cleanly with a
`<tag> interrupted (...)` line, exit 130 when no gate failed (1 after a failure) and no `PASS`
line. `--webgpu-recovery-selftest` stays in the framework loop; `RootFramework::WasInterrupted()`
and `InterruptReason()` (overridden by `Win32Framework`) expose the quit reason, and on Win32 its
quit events/signals log `[WebGPURecoverySelfTest] interrupted (...)` and exit 130 (stress budget
exhaustion stays 0). The same hidden flag is applied by `Win32Framework::ChangeAPI()` and
`WebFramework` (not Android's native window); `ApplicationDesc` defaults it to false so normal
runs keep a visible window.

Resize handling:

- `SDL_EVENT_WINDOW_RESIZED`
- `SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED`
- calls `BaseDriver::ResizeSwapchain`.

## Android lifecycle

`AndroidFramework` is also Vulkan-only.

Important behavior:

- uses `android_native_app_glue`;
- stores `android_app*`;
- receives `ANativeWindow*` from app commands;
- creates/destroys/suspends/resumes Vulkan runtime as native window changes;
- forwards Android input events to `AppBase::HandleAndroidInputEvent` first;
- maps touch input to mouse-like input in `InputManager`;
- maps Android back key to Escape/close behavior.

### Android creation and surface flow

```mermaid
sequenceDiagram
  participant Glue as android_native_app_glue
  participant FW as AndroidFramework
  participant App as AppBase
  participant Driver as VulkanDriver

  Glue->>FW: OnCreateApplication(desc)
  FW->>App: InitVars()
  Glue->>FW: APP_CMD_INIT_WINDOW
  FW->>FW: OnNativeWindowCreated(ANativeWindow)
  FW->>Driver: CreateVulkanRuntime()
  Driver->>Driver: InitDriver()
  FW->>App: CreateAssets()
  FW->>Driver: BuildPipelineObjects()
  FW->>FW: UpdateApplication loop
```

### Android pause/resume

```mermaid
flowchart TD
  Pause["APP_CMD_PAUSE / LOST_FOCUS"] --> Interrupt["OnInterruptApplication"]
  Interrupt --> AppPause["AppBase::OnPause"]
  Interrupt --> ClearTouch["ClearTouchState"]

  Resume["APP_CMD_RESUME / GAINED_FOCUS"] --> ResumeApp["OnResumeApplication"]
  ResumeApp --> AppResume["AppBase::OnResume"]

  Term["APP_CMD_TERM_WINDOW"] --> Suspend["SuspendVulkanWindow"]
  Init["APP_CMD_INIT_WINDOW"] --> ResumeSurface["ResumeVulkanWindow or CreateVulkanRuntime"]
```

### Android input

Android input uses:

- `AInputEvent` motion events for touch;
- one-finger touch mapped to mouse position/button;
- two-finger pinch mapped to scroll delta;
- back key mapped to Escape/close;
- app-specific input gets first chance through `AppBase::HandleAndroidInputEvent`.

## BaseDriver frame lifecycle

`BaseDriver` defines common frame methods:

- `WaitForFrameSlot()` — early slot wait before input (no-op default; D3D12, Vulkan, Metal implement it; `BeginFrame` reuses it)
- `BeginFrame(FrameTargetMode)`
- `EndFrame()`
- `CompleteFrame(FrameCompletionMode)`
- `Clear()`
- `SwapBuffers()`
- `ResizeSwapchain()`
- `WaitForGPU()`
- `FlushGPUResources()`

Explicit APIs override these:

- D3D12: `T850/Framework/src/video/d3d12/D3D12Driver.cpp`
- Vulkan: `T850/Framework/src/video/vulkan/VulkanDriver.cpp`

Default/simple APIs can rely on `SwapBuffers()`.

## Frame ownership by executable

### Runtime application

Runtime `App::OnUpdate()` and `App::OnDraw()` control most frame logic.

```mermaid
flowchart TD
  FrameworkLoop["RootFramework::UpdateApplication"] --> AppUpdate["App::OnUpdate"]
  AppUpdate --> SceneUpdate["DevLayer.Update / Scene.OnUpdate"]
  SceneUpdate --> Physics["Physics update"]
  Physics --> AppInput["App::OnInput"]
  AppInput --> AppDraw["App::OnDraw"]
  AppDraw --> DriverClear["Driver::Clear"]
  DriverClear --> SceneDraw["DevLayer.Draw / Scene.OnDraw"]
  SceneDraw --> RuntimeGui["Runtime GUI"]
  RuntimeGui --> Present["Present/Swap"]
```

Every frame that records scene or ImGui commands must call `CompleteFrame()`. The runtime no longer leaves the first rendered frame open across the next logical update; this keeps command-buffer/fence and ImGui frame-resource rotation aligned on explicit APIs. The opt-in Vulkan GPU timestamp profiler ends its frame in `CompleteFrame`, immediately before `vkEndCommandBuffer` in both the present and `SubmitNoPresent` branches (after the pre-present overlay callback), not in `ClearWithColor`; overlay GPU work is therefore inside `gpu.frame`, and scenes without `ClearWithColor` complete `--profileGpu`.

#### Scene reload lifetime

`App::LoadScene()` fades out by running updates and submitting frames, then calls
`FlushGPUResources()` before `OnDestoryScene()`. The flush must follow the fade:
the last fade frame still references the old scene's buffers and render targets.
The default flush waits for the GPU; Vulkan also resets command buffers and
descriptor pools to release their references. Only then may the scene destroy
its assets, load the replacement, and fade back in.

Without this ordering, DayScene's automatic tour restart released a quad vertex
buffer while it was still in flight. D3D12 validation reported error 921,
`OBJECT_DELETED_WHILE_STILL_IN_USE`, and exception `0x87d`; Vulkan reported
`VK_ERROR_DEVICE_LOST` on subsequent submissions. Transition begin, GPU-drained,
and completion logs now identify these boundaries.

Validation on Windows x64: Debug and Release D3D12 with `--d3d12debug` each
completed two automatic tour restarts and clean shutdown with zero validation
errors. Vulkan Debug confirmed validation layers enabled and passed the same
two-restart check. D3D11, D3D12, Vulkan, and GL finite startup captures each
produced 18 render targets and exited successfully without engine errors.
D3D12 still reports the separate initial-buffer-state warning 1328.

### Editor application

`EditorApp::OnUpdate()` owns editor timing, input, scene loading, and drawing.

```mermaid
flowchart TD
  FrameworkLoop["RootFramework::UpdateApplication"] --> EditorUpdate["EditorApp::OnUpdate"]
  EditorUpdate --> LoadPending["LoadPendingScene"]
  LoadPending --> Resize["CheckResize"]
  Resize --> EditorInput["EditorApp::OnInput"]
  EditorInput --> EditorDraw["EditorApp::OnDraw"]
  EditorDraw --> Begin["Driver::BeginFrame"]
  Begin --> RenderScene["RenderEditorSceneFrame"]
  RenderScene --> UI["DrawEditorUI"]
  UI --> Dumps["Frame dump"]
  Dumps --> Swap["SwapBuffers + EndFrame"]
```

## Resize handling

Platform resize enters through window events and ends at the driver.

```mermaid
flowchart LR
  WindowResize["SDL resize / pixel-size event"] --> Framework["RootFramework::ProcessInput"]
  Framework --> Desc["Update ApplicationDesc width/height"]
  Desc --> ResetInput["Reset input deltas/baseline"]
  ResetInput --> Driver["BaseDriver::ResizeSwapchain"]
  Driver --> Backbuffers["Swapchain/backbuffer/depth recreation"]
```

The editor also has its own `CheckResize()` and hosted viewport/render-target management for editor windows and embedded scenes.

## API/platform constraints

| Platform | API behavior |
|---|---|
| Windows | DayScene can select D3D11, D3D12, OpenGL, Vulkan, or WebGPU. T8ditor selects D3D11/D3D12/OpenGL/Vulkan. Runtime scenes also expose API switching hotkeys in some scenes. |
| Linux/Steam Deck | Vulkan-only. Non-Vulkan requests are forced to Vulkan. |
| Android | Vulkan-only. Native window controls surface creation/suspend/resume. |

Android calls virtual `BaseDriver::SuspendWindowSurface()` and `ResumeWindowSurface()` hooks. `VulkanDriver` implements them; platform code does not downcast the active driver. Pre-present UI/debug overlays and late-present render-target copies use `BaseDriver` virtual hooks for the same reason.

## Troubleshooting

### App starts but graphics pointers are null

Check:

- Did platform framework call `ChangeAPI()`?
- Did driver `InitDriver()` set `T8Device` and `T8DeviceContext`?
- Did framework call `RefreshEngineContextFromGlobals()`?

### Resources disappear after API switch

Expected if they were GPU resources. They must be recreated in `AppBase::CreateAssets()` and released in `DestroyAssets()`.

### Input sticks after alt-tab/resize/modal

Check platform reset paths:

- `Win32Framework::ResetInputAfterWindowStateChange`
- Linux resize handling
- Android `ClearTouchState`

### Android renders black after resume

Check:

- `OnNativeWindowCreated`
- `ResumeVulkanWindow`
- `CreateVulkanRuntime`
- `AppBase::OnAndroidNativeWindowChanged`

### Steam Deck uses wrong API

It should not. `LinuxFramework::ChangeAPI()` forces Vulkan.

## Related documents

- [Main Architecture](main-architecture.md)
- [Shader Management](../rendering/shader-management.md)
- [Render Graph](../rendering/render-graph.md)
- [Editor Overview](../editor/editor-overview.md)
- [Scene Format and Runtime](../scenes/scene-format-and-runtime.md)
