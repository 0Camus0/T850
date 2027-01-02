# Camera and Controls

Status: verified against source on 2026-08-19.

2026-09-07 Play correction: SceneTemplate defaults to `FreeFly` for authored
scenes without a player, preserving the initial overview without gravity. Authored
player entities and explicit camera-profile overrides retain their own behavior.
The terrain editor regression now requests Play through the toolbar handler and
checks automatic runtime loading, idle-camera stability, and forwarded movement.

This document explains T850's input state, platform input translation, gamepad and handheld paths, runtime camera profiles, editor camera routing, hosted window input behavior, and Android virtual controls.

2026-09-17 FPS grounding correction: the compute merge's jump fix skipped the
post-movement ground probe whenever collision-resolved vertical velocity was
positive. Collision overclip can produce a small positive velocity even at rest,
causing repeated loss of ground contact and camera-height jitter. `UpdateFps`
now distinguishes pre-collision ascent from that correction and clears vertical
velocity after confirming ground contact. Genuine upward jumps remain airborne.
`T-CTRL-JUMP-01` covers idle stability at 30/60/144 Hz as well as jumping/landing.
The browser harness's `--camera-stability` checks idle height over 600 frames;
Chrome Compute and Firefox Raster measured zero height drift after the fix.

Related documents:

- [Main architecture](../architecture/main-architecture.md)
- [Platform event loop](../architecture/platform-event-loop.md)
- [FrameworkImGui runtime UI](../editor/imgui-system.md)
- [Dependency map](../dependency-map.md)
- [Scene format and runtime](../scenes/scene-format-and-runtime.md)
- [Editor overview](../editor/editor-overview.md)
- [Jolt physics](../physics/jolt-physics.md)

## Purpose and responsibilities

Input and camera control are split into three layers:

1. Platform code translates SDL or Android events into `AppBase::IManager`.
2. Scene/editor code converts `InputManager` into intent such as `CameraInputState`, editor selection, UI navigation, or hosted scene input.
3. `CameraController` applies the active camera profile to a `Camera`.

```mermaid
flowchart LR
  Platform["Win32 / Linux / Android platform events"] --> Input["InputManager"]
  Input --> App["AppBase / active scene / T8ditor"]
  App --> CameraInput["CameraInputState"]
  CameraInput --> Controller["CameraController"]
  Controller --> Profile["active CameraProfile"]
  Profile --> Camera["Camera"]
  Input --> ImGui["ImGui / DevGuiContext"]
  Input --> EditorTools["T8ditor selection, gizmos, hosted windows"]
```

## Key files and classes

| File/class | Role |
|---|---|
| `Framework/include/utils/InputManager.h` | Shared keyboard, mouse, text, touch-cursor, and gamepad state. |
| `Framework/src/utils/InputManager.cpp` | One-shot key/button helpers, gamepad activity detection, and press consumption. |
| `Framework/src/core/windows/Win32Framework.cpp` | SDL3 keyboard/mouse/text/wheel/gamepad/touch events, Windows handheld detection, relative mouse mode. |
| `Framework/src/core/LinuxFramework.cpp` | SDL3 keyboard/mouse/text/wheel/gamepad events, Steam Deck detection, Vulkan-only Linux loop. |
| `Framework/src/core/android/AndroidFramework.cpp` | NativeActivity motion/key input, app-first Android event routing, touch-to-mouse fallback, pinch-to-scroll, back-key behavior. |
| `Framework/include/utils/Camera.h` / `Framework/src/utils/Camera.cpp` | `Camera` projection/viewport helpers: `ProjectionFov()`, `SetViewportSize()`, `SetPortraitHorizontalFov()` and `PortraitHorizontalFov`. |
| `Framework/include/utils/CameraProfiles.h` | `CameraProfileType`, `CameraInputState`, profile classes, and `CameraController`. |
| `Framework/src/utils/CameraProfiles.cpp` | Runtime profile behavior, gamepad-to-camera mapping, collision fly, FPS controller updates. |
| `Framework/include/physics/CharacterController.h` / `Framework/src/physics/CharacterController.cpp` | Kinematic FPS and Quake 3-style movement implementation used by camera profiles. |
| `Framework/include/utils/HandheldControllerOverlay.h` | ImGui gamepad navigation submission and handheld footer/help overlay drawing. |
| `DayScene/Application.cpp` | Runtime GUI visibility, relative mouse requests, handheld overlay drawing, Android input dispatch to scenes. |
| `DayScene/SceneTemplate.cpp` | `CameraController` use, camera profile UI/F9 cycling, Android virtual controls, scene-state profile persistence. |
| `DayScene/Quake3Mock.cpp` and `DayScene/SandboxScene.cpp` | Older scene variants with the same camera controller/input shape as SceneTemplate. |
| `T8ditor/EditorCamera.*` | Editor orbit/pan/zoom camera for the main viewport. |
| `T8ditor/EditorApp.cpp` | Editor input routing, orbit/free camera mode, hosted Play/Mesh scene input forwarding. |
| `T8ditor/HostedViewportPanel.*` | Hosted viewport image rect and input-active tracking for Play Scene, Mesh Edit, and Ragdoll Edit windows. |

## InputManager state model

`InputManager` is owned by `AppBase` as `IManager`. Platform frameworks write into it once per frame; apps, scenes, editor tools, and ImGui integration read from it.

Important fields:

| Field | Meaning |
|---|---|
| `KeyStates[2][MAXKEYS]` | Current keyboard state plus one-shot latch state. |
| `MouseButtonStates[2][MAXMOUSEBUTTONS]` | Current mouse button state plus one-shot latch state. SDL button 1 maps to index 0. |
| `Gamepad` | Current normalized gamepad state and edge-triggered button presses. |
| `xDelta`, `yDelta` | Mouse/look delta accumulated for the current frame. |
| `mouseX`, `mouseY` | Window/client or viewport-local mouse coordinates, depending on caller routing. |
| `scrollDelta` | Mouse wheel or pinch scroll amount for the current frame. |
| `touchCursorVisible` | Set when touch events should make the cursor visible. |
| `textInput` | UTF-8 text collected from SDL text input during the last frame. |

Helper behavior:

- `PressedKey(key)` and `PressedMouseButton(button)` read current state.
- `PressedOnceKey(key)` and `PressedOnceMouseButton(button)` return true only once while held by setting the latch array.
- Key/button release clears both current and one-shot latch state.
- `HasGamepadInput()` returns true only when a connected/enabled gamepad has active sticks, triggers, buttons, shoulders, or d-pad input.
- `ConsumeGamepadStartPress()` and `ConsumeGamepadEastPress()` clear the corresponding edge-trigger flag after use.

The key enum is named `STDKEYS`. SDL3 ASCII keycodes map directly for values below 128; extended keys use `SDL3KeyToSTDKEY()`.

## GamepadInputState

`GamepadInputState` stores normalized state, not raw SDL values.

| Group | Fields |
|---|---|
| Device | `connected`, `enabled`, `handheldDevice`, `name`, `handheldReason` |
| Axes | `leftX`, `leftY`, `rightX`, `rightY` in `[-1, 1]` after deadzone |
| Triggers | `leftTrigger`, `rightTrigger` in `[0, 1]` after deadzone |
| Held buttons | south/east/west/north, back, guide, start, stick clicks, shoulders, d-pad |
| Pressed edges | `*Pressed` variants computed from current vs previous frame |

Button naming follows Xbox-style SDL gamepad layout:

- south = A,
- east = B,
- west = X,
- north = Y,
- back = View,
- start = Menu/Start.

## Platform translation

### Windows

`Win32Framework` uses SDL3 for keyboard, mouse, text, wheel, window, and gamepad events. It also uses Win32 APIs for HWND lookup, cursor confinement, global cursor position, and registry-based handheld detection.

```mermaid
flowchart TD
  SDL["SDL_PollEvent"] --> Keys["SDL_EVENT_KEY_* -> KeyStates"]
  SDL --> MouseButtons["SDL_EVENT_MOUSE_BUTTON_* -> MouseButtonStates"]
  SDL --> Wheel["SDL_EVENT_MOUSE_WHEEL -> scrollDelta"]
  SDL --> Text["SDL_EVENT_TEXT_INPUT -> textInput"]
  SDL --> Touch["finger/touch mouse events -> touchCursorVisible + cursor pos"]
  SDL --> GamepadHotplug["GAMEPAD_ADDED/REMOVED"]
  GamepadHotplug --> OpenClose["OpenGamepad / CloseGamepad"]
  OpenClose --> Refresh["RefreshGamepadState"]
  Refresh --> Input["InputManager.Gamepad"]
```

Important Windows behavior:

- `SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD)` enables gamepads.
- `DetectWindowsHandheldReason()` checks BIOS/board registry strings for ROG Ally, Legion Go, Steam Deck, MSI Claw, AYANEO, ONEXPLAYER, GPD, and AOKZOE-style devices.
- `RefreshGamepadState()` normalizes axes with deadzones, triggers with trigger deadzones, and updates held/pressed flags.
- Pressing gamepad View/Back requests app close in the framework.
- Window focus/resize events reset mouse deltas and button state to avoid stale drags.
- `UpdateMouseMode()` releases relative mode and cursor confinement when the app's `AllowsMouseCapture()` policy is false, including while a modal UI is active. Modal keyboard handling is unchanged.
- `UpdateMouseMode()` enables SDL relative mouse mode and hides the cursor when `AppBase::WantsRelativeMouseMode()` is true.
- In relative mode, `xDelta`/`yDelta` come from `SDL_GetRelativeMouseState()`.
- Outside relative mode, deltas are computed from absolute cursor movement.

### Linux and Steam Deck

`LinuxFramework` is Vulkan-only and uses SDL3 for the same key/mouse/text/wheel/gamepad event categories.

Linux-specific behavior:

- Steam Deck detection reads DMI product/board/vendor strings from `/sys/devices/virtual/dmi/id/*`.
- `SDL_EVENT_MOUSE_MOTION` contributes `xrel`/`yrel` to `xDelta`/`yDelta`.
- `SDL_GetMouseState()` refreshes `mouseX`/`mouseY` after the event loop.
- Window resize/pixel-size events update the app dimensions, reset input, and resize the Vulkan swapchain.
- Gamepad add/remove/open/refresh mirrors the Windows path.
- Pressing gamepad View/Back is logged; app close behavior is not currently forced here.

### Android

`AndroidFramework` is Vulkan-only and receives native activity input events.

Input routing is app-first:

1. `AndroidFramework::OnInputEvent()` calls `AppBase::HandleAndroidInputEvent(event)`.
2. If the app/scene handles a motion event, the framework clears generic touch state and stops.
3. Otherwise the framework maps touch input to mouse-like state.
4. Back key maps to Escape/close behavior unless the app consumed it.

Generic Android touch fallback:

- one finger down sets left mouse button and position;
- one finger move updates `xDelta`/`yDelta`;
- two fingers activate pinch mode;
- pinch distance changes become `scrollDelta`;
- pointer up/cancel clears touch state and left mouse button.

`ResetTransientInput()` clears mouse delta and scroll after each rendered frame. `ClearTouchState()` also clears left mouse button state.

## Runtime app and ImGui routing

`DayScene/Application.cpp` owns runtime ImGui visibility and high-level input policy.

Desktop runtime behavior:

- `App::AllowsMouseCapture()` follows the active scene's policy. `SceneBase` allows capture by default; DayScene and Sandbox override it to false, keeping the cursor visible and free to leave the window. Other scenes, including Quake and Minecraft, retain their existing capture policy. Backyard captures by default but releases the mouse while Ctrl is held or a ball is being dragged (see "Backyard" below).
- `--unattended` makes `App::AllowsMouseCapture()` return false for the whole run and creates the window without activating it (`SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN=0`, and on macOS `SDL_HINT_MAC_BACKGROUND_APP=1` so there is no Dock icon), so automated runs on a machine someone is using never grab the cursor or take keyboard focus. Every test script should pass it.
- `WantsRelativeMouseMode()` returns true only when the scene allows capture, regression fixed-step mode is disabled, ImGui is ready, the runtime GUI is hidden, and no modal text/keyboard input is active.
- Runtime GUI calls `SubmitRuntimeGamepadGuiInput()` before drawing panels.
- When GUI is visible, `DrawHandheldGuiFooter()` draws controller hints.
- `DrawHandheldControllerHelpOverlay()` draws the hold-R3 mapping overlay whenever a gamepad is connected and enabled.

Android runtime behavior:

- Back closes the ImGui overlay first when the overlay is visible.
- When ImGui is hidden, Android motion events are offered to the active scene's virtual controls.
- If a scene did not handle the touch as virtual controls, the app can register a tap to reopen the Android GUI.
- Android virtual controls are drawn by the active scene before ImGui draw data is rendered as a pre-present overlay.

## Handheld controller overlay and ImGui navigation

`HandheldControllerOverlay.h` is header-only and provides three groups of helpers:

| Helper | Role |
|---|---|
| `SubmitGamepadGuiNavigation(gamepad, guiVisible)` | Submits full ImGui gamepad key/analog events: start/back/face buttons/triggers/sticks/d-pad. |
| `SubmitGamepadGuiDirectionalNavigation(gamepad, guiVisible)` | Submits a smaller navigation set: A, d-pad, and left-stick direction. |
| `DrawHandheldControllerHelpOverlay(gamepad)` | Draws a centered controller mapping overlay while R3 is held. |
| `DrawHandheldGuiFooter(gamepad)` | Draws footer hints while runtime GUI is visible. |

Both submit helpers set `ImGuiConfigFlags_NavEnableGamepad`. They set or clear `ImGuiBackendFlags_HasGamepad` based on whether the gamepad is connected and enabled. They only submit active input when `guiVisible` is true.

## Camera projection and viewport

`Camera::ProjectionFov()` returns the authored vertical `Fov`. The portrait horizontal-FOV rule
is opt-in (`PortraitHorizontalFov`, default false; `SetPortraitHorizontalFov(bool)` toggles it and
rebuilds the projection/VP when it changes): when enabled and `AspectRatio` is in (0, 1), the
authored `Fov` is treated as horizontal and `ProjectionFov()` returns
`2 * atan(tan(Fov / 2) / AspectRatio)`; `Fov` itself is never rewritten. Projection matrices,
shader camera constants, shadow fitting, frustum culling and editor picking
(`EditorCamera::FrameBounds`/ray, `T8ditor::EditorApp`, `DevLayer`, `RenderQuad`, `RenderMesh`)
all call `ProjectionFov()`.

`SetViewportSize(width, height)` rejects non-positive sizes, updates `AspectRatio`, derives an
orthographic camera's height from its width when that is width-driven, rebuilds `Projection`/`VP`
only when the aspect changed, and returns whether anything changed. `Reset()` clears
`PortraitHorizontalFov`. `ApplyViewportToSceneCameras(SceneProps&, width, height)`
(`SceneProp.cpp`) enables the portrait rule and calls `SetViewportSize` for every scene camera
and the culling camera (deduplicated). Only the iOS path turns the rule on: `App::UpdateViewportCameras()`
(called from `OnUpdate()` and the offscreen benchmark fast path, `OS_IOS`) applies it to the
drawable size at startup and on rotation/resize; desktop and editor cameras keep vertical FOV at
every aspect ratio.

## Camera input state

Scenes and editor free-fly mode convert `InputManager` into `CameraInputState`.

| Field group | Meaning |
|---|---|
| Movement booleans | `moveForward`, `moveBackward`, `moveLeft`, `moveRight`, `moveUp`, `moveDown` |
| Movement analogs | `moveForwardAmount`, `moveRightAmount` |
| Character actions | `jump`, `crouch`, `sprint` |
| Look/orbit modes | `mouseLook`, `orbitRotate`, `orbitPan`, `orbitZoom` |
| Deltas | `mouseDeltaX`, `mouseDeltaY`, `scrollDelta` |

`ApplyGamepadToCameraInput()` maps gamepad state into this structure:

- left stick controls forward/right movement;
- A/south sets `jump`;
- B/east sets `crouch`;
- left stick click sets `sprint`;
- right stick becomes look deltas when look is allowed.

The grounded FPS controller only acquires ground support while vertical velocity is
non-positive. A downward ground probe must not reclassify an ascending jump as grounded;
otherwise scene-level ground stabilization can snap the character back to the floor during
the first jump frame. `T-CTRL-JUMP-01` covers jump launch, held-key ascent, and landing.

The right-stick look mapping is expressed as mouse-like deltas scaled by frame time, so existing mouse look paths are reused.

### Minecraft gamepad controls

Minecraft consumes the normalized `InputManager::Gamepad` state directly for its voxel-specific actions:

| Control | Action |
|---|---|
| left stick | analog movement |
| right stick | camera look |
| A / south button | jump |
| left-stick click | sprint |
| right trigger | remove targeted block |
| left trigger | place the selected block |
| D-pad left/right | previous/next hotbar block |
| left/right shoulder | previous/next hotbar block |
| right-stick click | show the handheld control overlay |
| Start or Steam menu button | open runtime ImGui |
| B / east button | close runtime ImGui |

When runtime ImGui is visible, application-level input routing blocks Minecraft gameplay input. The same D-pad, sticks, shoulders, and face buttons can therefore navigate the panel without moving the player or editing blocks.

## CameraController and profiles

`CameraController` owns one instance of each profile and applies the active profile to an attached `Camera`.

```mermaid
classDiagram
  class CameraController {
    +AttachCamera(Camera*)
    +SetActiveProfile(CameraProfileType)
    +HandleInput(CameraInputState)
    +Update(deltaSeconds, CameraUpdateContext)
  }
  class CameraProfile {
    +OnActivated(Camera)
    +HandleInput(CameraInputState)
    +Update(Camera, deltaSeconds, context)
  }
  class OrbitCameraProfile
  class FreeFlyCameraProfile
  class CollidingFlyCameraProfile
  class KinematicFpsCameraProfile
  class GroundedFpsCameraProfile
  class CodFpsCameraProfile
  class Quake3FpsCameraProfile

  CameraController --> CameraProfile
  CameraProfile <|-- OrbitCameraProfile
  CameraProfile <|-- FreeFlyCameraProfile
  FreeFlyCameraProfile <|-- CollidingFlyCameraProfile
  CameraProfile <|-- KinematicFpsCameraProfile
  KinematicFpsCameraProfile <|-- GroundedFpsCameraProfile
  KinematicFpsCameraProfile <|-- CodFpsCameraProfile
  KinematicFpsCameraProfile <|-- Quake3FpsCameraProfile
```

Available profile names:

| Type | Name | Behavior |
|---|---|---|
| `Orbit` | `Orbit` | Spherical camera around a target with pan, zoom, yaw, pitch, distance, and model radius. |
| `FreeFly` | `Free Fly` | Mouse-look camera with free XYZ movement. |
| `CollidingFly` | `Colliding Fly` | Free-fly movement clipped by capsule sweeps against `CameraCollisionWorld`. |
| `GroundedFps` | `Grounded FPS` | Kinematic character FPS movement with default T850 settings. |
| `CodFps` | `COD FPS` | Kinematic FPS tuned for faster grounded movement, higher acceleration, stronger friction, and lower jump speed. |
| `Quake3Fps` | `Quake 3 FPS` | Quake 3-style kinematic movement using box collision and Quake-scaled speed/gravity/jump values. |

## Profile behavior details

### Orbit

`OrbitCameraProfile` stores `OrbitCameraState`:

- `target`,
- `panOffset`,
- `yaw`,
- `pitch`,
- `distance`,
- `modelRadius`.

Runtime input conventions from `SceneTemplate::BuildCameraInputState()`:

- left mouse drag rotates;
- middle mouse drag pans;
- right mouse drag zooms by vertical mouse delta;
- scroll wheel zooms;
- F9 can cycle out of Orbit to another profile.

T8ditor's main `EditorCamera` has a separate orbit implementation and different editor-oriented conventions:

- middle drag pans;
- right drag or Alt+left drag orbits;
- wheel and `+`/`-` zoom;
- arrow keys orbit;
- `F` frames the target.

### Free Fly and Colliding Fly

`FreeFlyCameraProfile` applies mouse look, then moves along camera look/right/up:

- W/S and analog forward control forward/back;
- A/D and analog right control strafe;
- Q/E control up/down;
- Shift/left stick click selects sprint speed;
- default walk/sprint speeds are 10/20.

`CollidingFlyCameraProfile` reuses free fly but enables capsule sliding through `CameraUpdateContext::collisionWorld`; its walk/sprint speeds are 8/16 and capsule radius/half-height are 0.35/0.55.

### Grounded FPS, COD FPS, and Quake 3 FPS

`KinematicFpsCameraProfile` wraps `KinematicCharacterController`.

Shared behavior:

- mouse look updates camera yaw/pitch;
- input is flattened onto camera forward/right vectors;
- collision uses `CharacterCollisionWorld` sweeps when supplied;
- no collision world means movement is allowed and the controller treats itself as grounded.

`GroundedFpsCameraProfile` uses default `KinematicCharacterSettings`:

- capsule collision,
- walk speed 8,
- sprint speed 10,
- gravity 18,
- jump speed 5,
- eye height 1.6.

`CodFpsCameraProfile` customizes the defaults:

- walk speed 7,
- sprint speed 11,
- ground acceleration 45,
- air acceleration 1.5,
- friction 12,
- stop speed 2.5,
- jump speed 4.3,
- gravity 20.

`Quake3FpsCameraProfile` uses `MakeQuake3CharacterSettings()`:

- box collision,
- Quake units scaled by `1 / 32`,
- walk speed 320 Quake units,
- gravity 800 Quake units,
- jump speed 270 Quake units,
- no sprint,
- Quake-style update path through `UpdateQuake3()`.

## SceneTemplate runtime flow

`SceneTemplate` is the long-term runtime target for editor-authored `.t8scene` files and is the cleanest current camera-profile integration point.

Initialization:

1. `m_cameraController.AttachCamera(&Cam)`.
2. Default profile selection is Orbit.
3. Android virtual controls are reset.
4. Orbit state is synced from legacy sandbox orbit variables.
5. `SetCameraProfile(Orbit)` activates the profile.

Scene-load behavior:

- If the loaded scene has authored cameras, SceneTemplate applies the selected camera pose.
- If no scene camera is available in the Quake/SceneTemplate fallback path, it switches to `Quake3Fps`.
- Runtime profile settings can be overridden from scene profile/player settings before `SetCameraProfile(profileType)`.

Update/input behavior:

```mermaid
flowchart TD
  OnInput["SceneTemplate::OnInput"] --> F9["F9 cycles CameraProfileType"]
  OnInput --> Build["BuildCameraInputState"]
  Build --> ControllerInput["CameraController::HandleInput"]
  OnUpdate["OnUpdate"] --> OrbitSyncIn["sync orbit legacy state into profile when active"]
  OrbitSyncIn --> Update["CameraController::Update"]
  Update --> Collision["CameraUpdateContext.collisionWorld = SceneTemplate"]
  Update --> OrbitSyncOut["sync profile orbit state back to legacy fields"]
```

`BuildCameraInputState()` maps:

- W/S/A/D to move,
- Q/E to vertical move for fly profiles,
- Space to jump,
- Ctrl to crouch,
- Shift to sprint,
- mouse deltas and scroll,
- ImGui mouse capture gates,
- gamepad through `ApplyGamepadToCameraInput()`,
- Android virtual sticks/buttons when visible.

Profile selection is exposed in the runtime dev GUI through a `SelectorDesc` named `camera_profile`, and the UI text explicitly says F9 cycles profiles.

SceneTemplate saves the active camera profile index into sandbox save state as `SandboxCameraDesc::profile`, along with camera pose and orbit state. `.t8scene` camera entries (`SceneCameraDesc`) currently store camera pose/projection data, not a camera profile field.

## Quake3Mock and SandboxScene

`Quake3Mock` and `SandboxScene` still carry older copies of the same camera-profile pattern:

- default Orbit setup;
- Quake/default model paths can switch to `Quake3Fps` or `FreeFly`;
- F9 profile cycling;
- dev-GUI camera profile selector;
- `BuildCameraInputState()` mapping similar to SceneTemplate;
- save-state persistence of active profile/pose/orbit state.

When changing camera profile behavior, update SceneTemplate first and audit these older scene variants for duplicated logic.

## Backyard (scene 7)

`BackyardScene` uses the Free Fly profile with its own input mapping in
`BackyardScene::ProcessSceneInput()`:

- W/S/A/D move, Space or Q rises, E sinks, Shift sprints; Ctrl is **not** crouch here. Free Fly
  reads only `moveUp`/`moveDown`, so the scene sets them from `jump` (Space, pad A, the touch Up
  buttons) or Q and from `crouch` (pad B, the browser's Down button) or E. Before 2026-11-06
  nothing set them and none of those inputs moved the camera vertically.
- The projection follows the render target's aspect every frame (`OnUpdate`), as in
  MinecraftScene; the authored camera is 16:9, which stretched a resized window or an upright
  phone.
- Holding a mouse button (left or right) looks around; the GUI and a held ball block the look.
- **Ctrl frees the mouse**: while Ctrl is held the scene's `AllowsMouseCapture()` override
  returns false, so relative mode is released and the cursor is visible even with the GUI
  hidden.
- **Ctrl + left click on a ball picks it** (ray from the cursor through the inverse view-
  projection, nearest sphere hit). It stays held, and the cursor free, until the left button is
  released, even if Ctrl is let go. The wheel moves it nearer or farther; release throws it with
  its last velocity. A held `FluidSphere` has `held = true`: the scene steers its velocity
  toward the cursor (capped at 6 m/s), gravity, buoyancy and drag are skipped, and contacts
  treat it as infinitely heavy, so it shoves other balls.
- A plain left click without Ctrl is a camera gesture on desktop. On Android and in the browser
  there is no Ctrl: a press that starts on a ball grabs it, any other press is the camera's.

**Quick bar** (`DrawQuickBar`, drawn every frame through `DrawGameplayGui`, bottom centre; top
centre while the browser touch overlay is active, because its sticks and buttons own the bottom
edge; the wind controls wrap to a second row below 720 px wide): +10
balls, Reset (two presses within 4 s, because it clears the spawned balls), wind speed −/+
(0.5 m/s), heading << / >> (15°) and the wind-arrow toggle. There is no ball cap (owner decision,
`dc4f06e6`, re-confirmed 2026-11-06). The same actions exist without the bar:

| Action | Keyboard | Pad |
|---|---|---|
| +10 balls | K | X (west) |
| Reset (twice) | R | Y (north) |
| Wind speed −/+ | Down / Up | LB / RB |
| Heading −/+ | Left / Right | d-pad left / right |
| Wind arrow | V | d-pad up |

The keys are ignored only while an ImGui text field has the keyboard (`WantTextInput`). The pad
quick actions stand down while the runtime GUI is open, because LB/RB switch its panels there and
the d-pad moves its focus; the scene notices through `DrawDevGui`, which only runs while that GUI is
visible.

**Pad grab:**

- Hold RT to show a crosshair and pick the ball on the camera axis. While RT is held, the left stick
  pans the ball over the ground (relative to the view), LT lifts it, and releasing RT throws it.
- While a ball is held, the left stick does **not** move the camera; the right stick still looks.

**Android touch** (`HandleAndroidVirtualControls`):

- A move stick (left) and a look stick (right), a Jump button, and the quick bar, hit-tested by the
  scene because ImGui gets no touches while the overlay is hidden.
- A touch that starts on a ball grabs it; a second finger pushes or pulls it.
- Quick-bar touches are tracked, so three fast taps on a button never count as the triple-tap that
  opens the GUI.
- Opening the GUI releases a held ball (`ResetAndroidVirtualControls`).

**Browser touch** (`web/shell.html`, `web/touch-controls.js`, `WebFramework::ReadTouchInput`):

- The shell's Backyard set (`.touch-actions[data-scene="Backyard"]`) has Fly up (held bit 1 =
  pad A), Fly down (held 64 = pad B), Fly faster (held 2 = left-stick click), +10 (edge 128 = X)
  and Reset (edge 256 = Y), next to the shared move/look sticks. Minecraft keeps its own set; the
  panel's `data-scene` picks one, and the Minecraft-only View/InvertY buttons stay hidden.
- The page classifies the device as phone, tablet or PC (`document.body.dataset.device`): Windows
  and ChromeOS are PCs even with a touch screen; a touch-first device is a tablet when its
  shortest screen side is at least 600 CSS px. Phones and tablets get the overlay by default.
- A touch on the canvas is a mouse press, so a press that starts on a ball grabs it. There is no
  second-finger push/pull in the browser.

`scripts/validation/input_test.ps1` runs `--backyard-pick-test` and `--backyard-pad-test`, which
drive these paths with a synthetic `InputManager` (no OS input). Both select scene 7 automatically
and exit 0 on PASS/SKIP or 1 on FAIL after writing their dump. The pick test defaults
`--backyard-spawn` to 6 and `--backyard-spawn-seed` to 1, with explicit values winning; the pad
test defaults `--backyard-spawn` to 2 and raises an explicit value below 2 to 2. The pad test also
checks that the
camera stays still while the stick steers a held ball, and that A raises and B lowers it (0.945 m
each on D3D12 and Vulkan; 0.000 m with the `moveUp`/`moveDown` lines removed). See
`documentation/scenes/backyard-water-simulation.md`, section 12.

## Android virtual controls

Runtime scene virtual controls are implemented in SceneTemplate, SandboxScene, Quake3Mock, DayScene, and RagdollEditor variants.

SceneTemplate behavior:

- controls are visible only when an active camera exists and the active profile is not Orbit;
- motion events are handled only when runtime ImGui is hidden;
- a left virtual stick drives `m_androidMoveAxis`;
- a right virtual stick drives `m_androidLookAxis`;
- `JMP` drives jump, or upward movement for fly profiles;
- `RUN` drives sprint;
- controls draw as foreground ImGui circles over the rendered scene.

The Android app dispatch path calls the active scene's `HandleAndroidVirtualControls()` before generic framework touch handling. This prevents scene-control touches from also becoming mouse drags.

## T8ditor main viewport input

T8ditor has two main camera modes selected from the toolbar:

| Mode | Implementation | Behavior |
|---|---|---|
| Orbit | `EditorCamera` and active camera orbit helpers | Main authoring camera, framing, object selection, gizmos, active scene-camera orbit. |
| Free | `m_editorCameraController` forced to `FreeFly` | WASD/QE/Shift movement plus right-mouse look; can control the editor camera or selected authored camera/light camera. |

`EditorApp::OnInput()` reads ImGui capture flags first:

- `io.WantCaptureMouse` gates mouse orbit/pick/look;
- `io.WantCaptureKeyboard` gates toolbar camera hotkeys and selection input;
- `io.WantTextInput` gates text-sensitive shortcuts and free-fly movement.

Undo/redo shortcuts are still allowed after hierarchy selection as long as text input is not active. Delete works while panels have focus, but not while text input is active.

In free mode, the editor forces `m_editorCameraController` to `FreeFly`, attaches either the editor camera or the active authored camera/light camera, applies input, then syncs the authored camera/light camera back from the runtime camera.

## Hosted window routing

T8ditor hosted windows are modal from the application perspective:

- `IsModalActive()` returns true while Mesh Edit, Play Scene, or Ragdoll Edit is open/closing.
- Escape closes the active hosted window and clears mouse deltas.
- `WantsRelativeMouseMode()` returns true only for loaded Play Scene when its GUI is hidden.

`HostedRenderViewport` records the ImGui image rect and whether the viewport image is active. This is used to distinguish scene viewport input from panel input.

| Hosted window | Input behavior |
|---|---|
| Play Scene | Press `G` to show/hide runtime controls. When loaded, editor remaps mouse coordinates into the Play Scene viewport and calls `m_playScene->OnInput(&IManager)`. It sets `SetIgnoreImGuiMouseCaptureForInput()` when the mouse is over or actively interacting with the viewport. |
| Mesh Edit | Press `G` to show/hide controls. The editor remaps mouse coordinates into the Mesh Edit viewport and calls `m_meshEditorScene->OnInput(&IManager)`. |
| Ragdoll Edit | Modal hosted tool window. The viewport tracks active/hovered state through `HostedRenderViewport::InputActive()`, then the panel uses ImGui/tool interactions for ragdoll body/joint/bone editing rather than forwarding a whole runtime scene `OnInput()` path. |

This split matters because Play Scene and Mesh Edit host runtime scene controllers, while Ragdoll Edit is an editor tool surface with its own manipulation code.

## Extension rules

When adding a new platform input path:

1. Write only normalized state into `InputManager`.
2. Clear one-shot latch state on release.
3. Reset deltas/buttons on focus loss, resize, pause, or surface loss.
4. Keep text input separate from key state.
5. Preserve ImGui capture gates in app/editor code instead of hiding raw state from `InputManager`.

When adding a new camera profile:

1. Add the enum value before `Count`.
2. Update `CameraProfileName()`, `CameraProfileNames()`, and `CameraController` construction.
3. Define activation/reset behavior in `OnActivated()`.
4. Decide whether it needs `CameraUpdateContext::collisionWorld`.
5. Update SceneTemplate, duplicated scene variants, dev-GUI selectors, save-state profile handling, and this document.

When adding a hosted editor viewport:

1. Store the image rect through `HostedRenderViewport`.
2. Convert global/main viewport mouse coordinates to local scene coordinates before forwarding.
3. Set an explicit ImGui-capture override only when the mouse is over or actively dragging the scene viewport.
4. Clear input deltas when toggling GUI visibility or closing.

## Known limitations and gotchas

- SceneTemplate, SandboxScene, and Quake3Mock still duplicate substantial camera input/profile code.
- `.t8scene` camera descriptors do not directly store camera profile type; profile persistence currently lives in sandbox/runtime save state.
- Android virtual controls are per-scene duplicated and only appear for non-Orbit profiles.
- Windows uses relative mouse mode for runtime/play-scene style capture; Linux currently uses SDL motion deltas without the same app-level relative-mode branch.
- T8ditor has both `EditorCamera` orbit controls and Framework `CameraController` free-fly controls; changes to one do not automatically affect the other.
- Gamepad GUI navigation is submitted only by call sites that explicitly invoke the handheld helpers.

## Debugging checklist

1. If a key shortcut fires repeatedly, check whether the release path clears both `KeyStates[0]` and `KeyStates[1]`.
2. If mouse look jumps after resize/focus change, check `ResetInputAfterWindowStateChange()` or `ResetMouseDeltaBaseline()`.
3. If desktop runtime mouse look does not work, check `WantsRelativeMouseMode()` and whether the runtime GUI is visible.
4. If gamepad input is ignored, check `Gamepad.connected`, `Gamepad.enabled`, deadzone thresholds, and whether a gamepad was opened by SDL.
5. If handheld hints do not appear, check `DrawHandheldControllerHelpOverlay()` and `Gamepad.rightStick`.
6. If Android touch controls also move the mouse/camera, verify the app consumed the scene virtual-control event before framework fallback handling.
7. If a camera profile does not collide, confirm `CameraUpdateContext.collisionWorld` is supplied and the scene implements the sweep functions.
8. If hosted Play Scene/Mesh Edit input uses wrong coordinates, inspect `HostedRenderViewport` image rect and local coordinate conversion.
