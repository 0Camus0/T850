# Open work for PR 58

This file is for exchanging work between machines that are not on the same network. It is not part of the pull request and must not be merged.

Base for everything: `mac-metal-port` at `69da10ed`.

## Rules

- One branch per topic: `handoff/<topic>`. Start from the newest `mac-metal-port`. No force-push. Nothing goes to `mac-metal-port` directly; it is tested on the Mac first.
- Each change has an author and a different reviewer. Put what was tested, what was not tested and why into the commit message.
- The repository is public: no addresses, user names, machine names, local paths, keys or passwords in files, commit messages or branch names.
- Run `t850-change-self-check` before each commit. Every automated DayScene run uses `--unattended`. Do not change `config.json`, reference pictures or tolerances.
- Scenes 7 and 8 in the editor are being changed by a person. Keep changes small in `EditorApp.cpp`, `SceneTemplate.cpp`, `EditorSceneFile`, `RenderMesh`, `BaseDriver` and the project files; never reformat or move code there.

## Who works on what

- Windows computer: section 1 (branch `handoff/vulkan-minimize`), reload test on Windows.
- Mac: tests on Metal, Vulkan through MoltenVK, macOS and iOS. Sections 2 to 4 and the review points below are free until somebody is named here.

## Unfinished work on other branches

- `handoff/scene-reload-memory` (`a3851fc4`): memory no longer grows when a scene is loaded again. Tested on the Mac with Metal and Vulkan: Release, scenes 0 to 8, eight reloads each, all pass; Debug, scenes 1, 4, 6, 7 and 8, no validation errors and no unfreed buffers; self-test 78; pictures of scenes 1, 3, 4, 6 and 7 equal before and after (single runs of scenes 3, 6 and 7 vary with and without the change). Missing: review, Steam Deck, Windows. It changes code for every graphics API. Points for the review, all read from the code:
  - `App::LoadScene` now calls `DestroyRTs()`, which removes every render target of the driver. Check that the GPU has finished with them, and check `--offscreen`.
  - Shaders without a key are now shared, but there is no use count. `TechniqueProfile::release()` destroys its shader, so a second user of the same sources would lose it. Nothing creates a `Technique` at the moment; make it safe or explain it.
  - `VertexPool::Suballocate` and `IndexPool::Suballocate` log an error for a sealed pool or a wrong size but still return an offset. The caller goes on with a wrong range. Report the failure to the caller.
  - Document `--scene-tour-test`, and list everything that the reload test compares (textures, shaders and render targets are missing).
  - Scene 6 still keeps about 0.34 MB per reload, on Metal and Vulkan (20 reloads, a straight line). Two memory graphs ten reloads apart show the cause: `MinecraftScene.cpp` lines 1501, 1717, 1931 and 2136 do `mesh->xFile = new xF::XDataBase(...)` for 11 meshes, and nobody deletes it. `RenderMesh::LoadGenerated()` takes ownership and frees the data in `Destroy()`; use it there. The fault is older than this pull request.
  - The reload test must see such a leak: compare `mallocLiveMB` too, with a small limit per reload instead of only a large one for the whole process.
  - The reload test can fail without a fault in scene 6: after 10 frames the block world is still loading, and `materialAssets` differs (8, 10, 9, 10). With 240 frames the number no longer changes. Wait until streaming is idle before measuring, or use a minimum number of frames for this scene.
  - `Framework.vcxproj` has five lines that only change their line ending: take them out.
- `handoff/script-leftovers` (`3eabedfd`): corrections for the PowerShell scripts. Two faults in `CaptureVisualBaselines.ps1` are still open:
  - With `-Force`, the folder of a finished capture is deleted before the script checks whether the replay snapshot exists (line 461 before 490). The capture is lost and its record is replaced with `replay_missing`. Check first, delete afterwards, and keep the old record.
  - "Capture already exists" (line 458) stops in the middle of a run. Captures already made in that run never reach `manifest.json`. Check all cases before the first capture, or write the manifest before stopping.
  - Lines 426 and 444 delete an existing capture even without `-Force` when a case is skipped. Decide whether that is wanted and document it.
  - `SetupDawn.ps1` changed (only a comment), so Windows builds report "Dawn setup changed" until it runs again. Take the comment change out or say so in the commit message.
  - Missing: review, tests in PowerShell 5.1 and 7.

## 1. Vulkan: crash when the window is minimized (first)

**What happens.** On Windows, T8ditor and DayScene end with 0xC0000005 every time the window is minimized with `--api vulkan`, Release and Debug. The fault is older than this pull request's latest changes (`426dc352` has it). D3D11, D3D12 and OpenGL are fine.

    T8ditor.exe --api vulkan --sceneFile Scenes/DayScene.t8scene --width 1280 --height 720 --unattended
    DayScene.exe --api vulkan --scene 1 --width 1280 --height 720 --unattended

**Cause, read from the code.** The surface is 0x0, so `VulkanDriver::BeginFrame` (VulkanDriver.cpp:1631) skips the frame and leaves `m_frameStarted` false. `Clear()` (1939) and `ClearWithColor()` (1977) then do `if (!m_frameStarted) { BeginFrame(); m_frameStarted = true; }`. So the frame counts as open, and a render pass is recorded into a command buffer that was never begun. `BeginFrame` returns nothing, so the callers do not know that there is no frame.

Stack: `EndRenderPassIfActive` (VulkanDriver.h:250), `VulkanRT::SetInternal` (VulkanRT.cpp:412), `BaseDriver::PushRT` (BaseDriver.cpp:993), `RenderGraph::ExecutePass` (RenderGraph.cpp:2567), `RenderGraph::Execute`, `EditorApp::RenderEditorSceneFrame` (EditorApp.cpp:10944) or `DayScene::OnDraw` (DayScene.cpp:2506).

**Wanted.**

1. Only `BeginFrame` sets `m_frameStarted`, and only after `vkBeginCommandBuffer` has worked. All four early returns (1648, 1681, 1698, 1704) must be safe, not only the minimized case. Nothing may record into the old command buffer that `m_commandBuffer` still points to.
2. The frame loop knows that there is no frame and skips drawing, UI, capture and present, while events, input and quit go on. No check at every draw call. Explain the choice in the commit message.
3. These still work: frame slots, fences, retired buffers (no growth while minimized), readbacks that somebody waits for, profiler scopes, no large time step after restoring, loading a scene while minimized, starting minimized, quitting while minimized, the editor's separate ImGui windows. `--dump-frame` and `--dump-seconds` must not wait for ever.
4. No busy loop while nothing can be drawn.
5. Check the other drivers for the same fault: D3D12 (988, 1039, 1062), D3D11, WebGPU, Metal without a drawable, Android without a surface, iOS in the background.
6. A repeatable test without mouse or keyboard: an option that minimizes the program's own window at one frame and restores it at another, several times, and then checks that frames are drawn again. It can also force each of the four early returns in the Vulkan driver, because a minimized window on the Mac may keep its size.
7. T8ditor ignores the close request when its window is only about 160x40. Fix it here if it is small.

**Proof.** Debug with the Vulkan validation layer and Release; T8ditor and DayScene scenes 1, 6, 7 and 8; ten rounds of minimize and restore; quit while minimized; no errors, no unfreed memory, self-test 78, equal pictures before and after.

## 2. OpenGL view of the editor

The view is no longer empty, but without the render graph:

1. All helper lines are missing (grid, camera, light, wireframe). `FS_EditorLine.glsl` reads `depthTex` and `depthTex2`, and no depth texture is bound. Without a depth texture the normal depth test must decide.
2. The sky shows the textures inside `SkyBox.glb` instead of the chosen cube map.
3. Objects are far too dark. Guess, not tested: the environment light is not bound.

`Launcher.ps1` also starts the editor with Vulkan when OpenGL is chosen.

## 3. Editor tests

- `TestTerrainEditor.ps1` fails on OpenGL with "terrain shadow cache regression timed out": report this API as skipped, with the reason.
- `--terrain-editor-selftest --dump-frame 30` ends with exit code 1 and no message: print the frame number that is needed.

## 4. iOS smoke test on GitHub

Twice `simctl launch` for scene 4 hung until the limit, and the app's own log had no line from that launch, so the app never started. Wanted: in exactly that case stop the app, restart the Simulator if it does not answer, and try once more. Say in the summary that a retry was needed. Never retry when the app has written a line. Make the 600 second limit hard (it took up to 3542 seconds) and stay within the 95 minutes of the step. Test it with stand-in programs in `TestIOSScripts.sh`.
