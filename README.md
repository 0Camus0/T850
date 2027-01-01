# T850

Current engine/README audit: 2026-12-31. Dated evidence sections retain
their original benchmark or release revision and are not silently rebased onto
the current implementation.

<div align="center">

[![Build](https://github.com/0Camus0/T850/actions/workflows/build.yml/badge.svg)](https://github.com/0Camus0/T850/actions/workflows/build.yml)
&nbsp;&nbsp;![Platforms](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20iOS%20%7C%20Android%20%7C%20Steam%20Deck%20%7C%20Browser-blue)
&nbsp;&nbsp;![APIs](https://img.shields.io/badge/APIs-D3D11%20%7C%20D3D12%20%7C%20Vulkan%20%7C%20OpenGL%20%7C%20WebGPU%20%7C%20Metal-green)
&nbsp;&nbsp;[![License: MITNC-1.0](https://img.shields.io/badge/license-MITNC--1.0-yellow)](LICENSE)

**A C++23 rendering/game engine with D3D11, D3D12, Vulkan, OpenGL, WebGPU (Dawn) and native Metal backends, JSON render graphs, glTF/PBR, animation, Jolt physics, Recast/Detour navigation, gameplay simulation, and a built-in scene editor.** It targets Windows (Win32, x64, ARM64), macOS (Apple Silicon), iOS and iOS Simulator, Android, Steam Deck/Linux, and the browser.

<img src="T850/Resources/Screens/Sponza1.png" alt="T850 Sponza deferred renderer" width="100%">

</div>

## Supported Platforms

| Platform | Graphics APIs | How to build | Package | Tested on |
|---|---|---|---|---|
| Windows x64 | D3D11, D3D12, Vulkan, OpenGL 4.3+, WebGPU (Dawn) | [Quick Start: Windows](#quick-start-windows) | `T850-x64-Release.zip` | Windows CI; 2026-11-12 verification passed |
| Windows Win32 (x86) | D3D11, D3D12 (`--shaderFlow legacyHLSL`), Vulkan, OpenGL 4.3+ | [Quick Start: Windows](#quick-start-windows) | `T850-Win32-Release.zip` | Windows x64 CI runner; 2026-11-12 verification passed |
| Windows ARM64 | D3D11, D3D12, Vulkan, OpenGL 4.3+, WebGPU (Dawn) | [Quick Start: Windows](#quick-start-windows) | `T850-ARM64-Release.zip` | Windows 11 ARM64 CI; 2026-11-12 verification built only |
| macOS (Apple Silicon arm64) | Metal (default), Vulkan (MoltenVK) | [macOS](#macos) | `T850-macOS-arm64-Release.zip` | Apple M5, macOS 27.3.1: build, 78 self-tests, Metal and Vulkan runs |
| iPhone/iPad (iOS, arm64) | Metal (native) | [iPhone and iOS Simulator](#iphone-and-ios-simulator) | `T850-iOS-Device-Release-unsigned.zip` | Not tested on a phone or iPad |
| iOS Simulator (arm64) | Metal (native) | [iPhone and iOS Simulator](#iphone-and-ios-simulator) | `T850-iOS-Simulator-Release.zip` | iPhone 17 Simulator (scenes 0–8) |
| Android (arm64-v8a, x86_64) | Vulkan | [Android](#android) | Release APKs: `T850-Android-arm64-v8a.apk`, `T850-Android-x86_64.apk` | Phone Adreno 840; tablet Mali-G720; CI builds both ABIs |
| Steam Deck / Linux (x86_64) | Vulkan | [Steam Deck](#steam-deck) | `T850-SteamDeck-Release.tar.gz` | Steam Deck OLED: build, 78 self-tests, Backyard water |
| Browser (WebAssembly) | WebGPU (Dawn) | [Browser / Emscripten](#browser--emscripten) | `T850-Web-Release.zip` | Edge x64/ARM64 CI (software WebGPU); hardware browsers not tested here |

Processor support: Windows x64, Win32 (x86) and ARM64; macOS arm64 (Apple Silicon) only; iOS and iOS Simulator arm64 only; Android arm64-v8a and x86_64; Steam Deck/Linux x86_64; browser WebAssembly is architecture-neutral. The macOS CMake branch rejects non-arm64 hosts (`macOS builds require arm64 Apple Silicon`), and iOS builds require `-DCMAKE_OSX_ARCHITECTURES=arm64`.

## What Is Implemented

### Rendering

- D3D11, D3D12, OpenGL, Vulkan, and native Dawn/WebGPU peer DayScene backends on Windows (WebGPU on x64 and ARM64; Win32 D3D12 requires `--shaderFlow legacyHLSL`). T8ditor supports D3D11, D3D12, OpenGL, and Vulkan on Windows, Metal (default) and Vulkan on macOS, and Vulkan on Steam Deck/Linux with `--with-editor`; it does not use WebGPU and is not built for iOS.
- Vulkan on Android and Steam Deck/Linux, plus a MoltenVK fallback on macOS. Native Metal is the default on macOS and the only backend on iOS; macOS Metal/MoltenVK and the iPhone 17 Simulator have run scenes 0–8, including scene 8 PBF water.
- Architecture-neutral Emscripten/WebGPU runtime with a lightweight eight-scene browser launcher (scenes 0–7), prepared shaders, loopback COOP/COEP server, and allowlisted cloud asset routes.
- JSON-driven render graph with deferred shading and post processing.
- PBR metallic/roughness materials, IBL, shadows, SSAO, HDR/tone mapping, bloom, depth of field, God Rays, parallax/self-shadowing, lens flare, and vignette.
- Cross-backend compute on D3D11, D3D12, Vulkan, Dawn/WebGPU, native Metal, and desktop OpenGL 4.3+, including structured-buffer and storage-image kernels plus compute/raster render-graph alternatives.
- Shader permutations, strict manifest-backed compute kernels, disk caches, reflection, backend pipeline caches, D3D12 ShaderCacheSession/PipelineLibrary persistence, and native Dawn BlobCache persistence.
- Deterministic render-target/frame dumps and same-API visual regression comparison.
- Nested CPU telemetry and completion-qualified D3D12/Vulkan/WebGPU/Metal GPU timestamps, pass-level reports, upload/compile counters, and no-present profiling modes.

### Assets and Animation

- `.gltf` and `.glb`, including Draco compression and supported material extensions.
- Legacy `.x` loading remains available in the engine.
- Parallel image/geometry work, MikkTSpace tangents, mesh/material pools and caches.
- Managed texture atlases with stable IDs, immutable rectangular mappings, half-texel UVs, explicit pixelation, and the file-backed Minecraft `terrain.png` atlas.
- Skeletal animation with GPU RGBA32F bone textures, snapshots, wireframe, and skeleton visualization.
- Environment/IBL loading and generated caches.
- Manifest-driven cloud models/textures with size/SHA-256 validation and atomic local replacement; release packages keep heavyweight payloads out of GitHub artifacts.

### Simulation and Gameplay

- Jolt static/dynamic/kinematic bodies, triangle mesh cooking/cache, gameplay collision layers, filtered casts/overlap, characters, and ragdolls.
- Recast NavMesh build/cache/bake, Detour path queries, volumes, area costs, and authored/generated traversal links.
- Scene-owned fixed-tick gameplay system with stable IDs, components, controllers, movement intents, queued events, state machines, physics/navigation facades, path following, groups/formations/flocking, and RTS/FPS examples.
- Mutable voxel terrain with streamed chunks, atlas-aware meshing, collision, persistence and block edits; Minecraft adds an authored world, voxel A* navigation, enemies, health/HUD and browser controls.
- 78 CLI self-tests for schema, validation, lifecycle, events, tick semantics, state machines, physics, render-graph lifetimes, mutable meshes, voxel terrain, navigation cancellation, and fallback behavior.

### Fluid Simulation

The Backyard host (scene 7) runs a real 3D free-surface water simulation on the GPU, entirely in compute shaders:

- Navier–Stokes on a staggered (MAC) grid, 100 x 22 x 50 cells of 9 cm by default: advection, gravity and wind forcing, and a red-black Gauss–Seidel/SOR pressure projection with a ghost-fluid free surface and an open ceiling.
- Conservative volume-of-fluid transport (R32F, van Leer face values, interface compression) with GPU volume correction and rising entrained air, so the pool keeps its mass over long runs without CPU readbacks.
- Adaptive substeps sized from the measured flow (CFL, through asynchronous GPU readbacks) instead of a fixed worst-case step, with a per-frame budget so slower devices do not fall into a spiral.
- Any number of rigid balls that float or sink by density: buoyancy from the simulated surface, water current and wind drag, wall-mask stamping on the GPU, and two-way splashes. Balls can be dropped and grabbed with mouse, touch or gamepad.
- The solved surface becomes a height texture that displaces and shades the pool mesh: absorption, refraction, caustics, Fresnel, screen-space reflections and foam.
- Same solver on D3D11, D3D12, Vulkan, OpenGL 4.3, WebGPU (native Dawn and browser), native Metal on macOS/iOS, Android and Steam Deck. Desktop and iOS run 120 pressure sweeps; Android, the Steam Deck and phone/tablet browsers run 60.
- 3D compute storage textures on every backend, JSON tunables (`Scenes/BackyardWater.json`) with a live dev GUI, an on-screen quick bar (drop balls, wind, reset), and a 13-gate `--backyard-selftest`.

Scene 8 (`Backyard8Scene`) is the particle-based PBF water host with a screen-space particle renderer; see [screen-space fluid rendering in scene 8](documentation/scenes/backyard8-screen-space-fluid.md).

Design record: [Backyard water simulation](documentation/scenes/backyard-water-simulation.md).

### T8ditor

- Multi-object scene authoring, cameras, lights, transforms, splines, physics, navigation, ragdolls, profiles, and render controls.
- Game entity/group hierarchy and inspectors for identity, control, links, components, behavior, formation/flock settings, and simulation settings.
- Validation panel with jump-to-entity/group and validation before Play.
- Editor overlays for game labels/state, health, sensor/combat radii, and groups.
- Whole-scene undo/redo plus transform/group commands.
- Fidelity Play exports a temporary `.t8scene` and loads it through the real SceneTemplate serializer/runtime path.
- Native 16-bit heightmap import, sculpt/material brushes, terrain LOD and persistence.
- Tagged scene regions plus square-grid placement with occupancy, flatness checks, colored blockouts, optional fitted GLB visuals, per-part visibility and animation selection.
- Direct CLI supports D3D11, D3D12, OpenGL, and Vulkan on Windows, and Metal (default) or Vulkan on macOS. The WPF launcher maps editor launches to D3D12/Vulkan on x64 and ARM64, and D3D11/Vulkan on Win32.

## Quick Start: Windows

Prerequisites:

- Visual Studio 2022 with Desktop development with C++ and v143 (VS 2026 is accepted for ARM64 CI only with its v143 compatibility component);
- Windows SDK;
- CMake 3.21+ on PATH for the x64/ARM64 Dawn package probes;
- Git and PowerShell;
- internet access for first-time vcpkg and cloud assets.

From the repository root:

```powershell
.\LaunchSolution.bat --setup-only
Set-Location .\T850
.\scripts\build.ps1 -Config Release -Platform x64
```

Run DayScene:

```powershell
Set-Location .\bin\x64\Release
.\DayScene.exe --api d3d11 --scene 1
```

Run an authored scene:

```powershell
.\DayScene.exe --api d3d12 --scene 4 --sceneFile Scenes/DayScene.t8scene
```

Run T8ditor:

```powershell
.\T8ditor.exe --api d3d12 --sceneFile Scenes/DayScene.t8scene
```

Open the developer launcher:

```powershell
Set-Location ..\..\..
.\scripts\Launcher.ps1
```

Full guide: [Windows setup, build, and run](documentation/development/windows-build-and-run.md).

## Custom Editors

For a private/custom editor, reuse T8ditorCore through the
[static editor SDK](documentation/editor/editor-sdk.md). The first slice provides
external panels, commands, component inspectors/validators, undoable gameplay edits,
and shared component registration in default Play. See the
[external consumer sample](examples/EditorExtension/main.cpp); no editor source copy
is required. Replaceable Play sessions and full-world transactions remain follow-up work.

## Runtime Hosts

`DayScene` (`DayScene.exe` on Windows) contains nine selectable hosts:

| Index | Host | Typical use |
|---:|---|---|
| 0 | SandboxScene | isolated model/material/animation inspection |
| 1 | DayScene | Sponza demo, full renderer, benchmarks |
| 2 | Quake3Mock | authored `q3dm6_mod_3.t8scene`, Q3 collision/navigation experiments |
| 3 | RagdollEditor | animated model and runtime ragdoll work |
| 4 | SceneTemplate | authored `.t8scene`, gameplay, physics, navigation |
| 5 | VoxelScene | generated mutable chunks, grounded FPS, streaming and block edits |
| 6 | MinecraftScene | authored atlas-backed block world, enemies, voxel navigation/collision and browser demo |
| 7 | BackyardScene | GPU fluid-simulated pool with floating balls, wind, touch/gamepad controls and browser water demo |
| 8 | Backyard8Scene | particle-based PBF water simulation with screen-space water rendering |

Use the `--help` option for the current CLI. See [Runtime hosts](documentation/runtime/runtime-hosts.md) and [Runtime configuration](documentation/development/runtime-configuration.md).

### Scene Gallery

Scenes 0–8 are 1280x720 captures from the nine runtime hosts: scenes 0 and 2–6 are D3D12 captures, and scenes 1, 7 and 8 were captured with Metal on macOS. Scene 1's camera, sun direction, sunlight, exposure and god ray strength were set for the picture, with depth of field off; they are not the scene defaults. The iPhone picture below shows the Simulator: scene 8 in the iPhone 17 Simulator with Metal (1280x588):

<table>
  <tr>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/Sandbox.png" alt="SandboxScene inspecting a PBR helmet"><br><b>0 · SandboxScene</b> — focused model, material and animation inspection.</td>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/DayScene.png" alt="Sponza courtyard from the floor, looking up, with volumetric god rays"><br><b>1 · DayScene</b> — Sponza courtyard from the floor, looking up, with volumetric god rays.</td>
  </tr>
  <tr>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/Quake3Mock.png" alt="Quake3Mock authored q3dm6 scene"><br><b>2 · Quake3Mock</b> — authored q3dm6 scene with Q3 runtime behavior.</td>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/RagdollEditor.png" alt="RagdollEditor animated Doom Slayer"><br><b>3 · RagdollEditor</b> — skinned animation and runtime ragdoll tooling.</td>
  </tr>
  <tr>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/SceneTemplate.png" alt="SceneTemplate authored Q3 Jolt scene"><br><b>4 · SceneTemplate</b> — authored scene runtime, Jolt, navigation and gameplay.</td>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/VoxelScene.png" alt="VoxelScene streamed mutable terrain"><br><b>5 · VoxelScene</b> — generated streamed chunks and mutable block terrain.</td>
  </tr>
  <tr>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/MinecraftScene.png" alt="MinecraftScene authored block world"><br><b>6 · MinecraftScene</b> — authored atlas-backed world, enemies and browser controls.</td>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/Backyard.png" alt="BackyardScene GPU fluid pool with 14 extra balls"><br><b>7 · BackyardScene</b> — GPU free-surface water with floating balls, wind and splashes; 14 extra balls hitting the pool (Metal on macOS).</td>
  </tr>
  <tr>
    <td width="50%"><img src="T850/Resources/Screens/Scenes/Backyard8.png" alt="Backyard8Scene water sphere splashing into the pool"><br><b>8 · Backyard8Scene</b> — PBF particle water: a water sphere splashing into the pool (Metal on macOS).</td>
    <td width="50%"><img src="T850/Resources/Screens/iPhoneSimulator.png" alt="Scene 8 in the iPhone 17 Simulator" width="640"><br><b>iPhone 17 Simulator</b> — scene 8 on the Simulator with Metal.</td>
  </tr>
</table>

The same host catalog is available from the native launcher and the packaged browser launcher (the browser catalog lists scenes 0–7). SceneTemplate remains the primary authored `.t8scene` runtime.

## Build Matrix

Primary Windows commands, from `T850/`:

```powershell
.\scripts\build.ps1 -Config Debug   -Platform x64
.\scripts\build.ps1 -Config Release -Platform x64
.\scripts\build.ps1 -Config Debug   -Platform ARM64
.\scripts\build.ps1 -Config Release -Platform ARM64
```

Run the exact local Windows PR/CI matrix, including full-solution builds and all runnable self-tests:

```powershell
.\scripts\RunWindowsBuildMatrix.ps1
```

Outputs:

```text
T850/Lib/<Config>/<Platform>/Framework.lib
T850/Lib/<Config>/<Platform>/FrameworkImGui.lib
T850/Lib/<Config>/<Platform>/T8ditorCore.lib
T850/bin/<Platform>/<Config>/DayScene.exe
T850/bin/<Platform>/<Config>/T8ditor.exe
```

macOS and iOS Release builds, from the repository root:

```bash
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release
bash T850/scripts/ios/BuildIOS.sh --configuration Release
```

macOS outputs `T850/bin/macOS/Release/DayScene`, `T850/bin/macOS/Release/T8ditor`, and `T850/Lib/Release/macOS/libFramework.a`, `libFrameworkImGui.a`, `libT8ditorCore.a`. iOS outputs the device app `T850/bin/iOS/Release/DayScene.app`, the Simulator app `T850/bin/iOS-Simulator/Release/DayScene.app`, their static libraries under `T850/Lib/Release/iOS/` and `T850/Lib/Release/iOS-Simulator/`, and the two zips in `T850/artifacts/ios/`.

Other platform outputs:

- Android Release APKs: `T850-Android-arm64-v8a.apk` and `T850-Android-x86_64.apk` (see [Android](#android)).
- Steam Deck/Linux: `T850/bin/SteamDeck/Release/DayScene`, `T8ditor`, `libc++.so.1`, `libc++abi.so.1`, `libunwind.so.1` (see [Steam Deck](#steam-deck)).
- Browser: `T850/build/web/site`, `T850/build/web/WebShaders`, `T850/build/web/CloudAssets` (see [Browser / Emscripten](#browser--emscripten)).

MSBuild/`.vcxproj` is primary on Windows. Android, Steam Deck/Linux, macOS and iOS use CMake; new Framework sources must be registered in both systems.

## Tests and Visual Regression

Gameplay self-tests:

```powershell
Set-Location T850
& .\bin\x64\Release\DayScene.exe --game-selftest
```

Expected: 78 `PASS` lines and exit code 0.

Cross-backend compute/readback smoke test:

```powershell
& .\bin\x64\Debug\DayScene.exe --compute-selftest --api d3d12 --d3d12debug
```

Equivalent implementations exist for `d3d11`, `vulkan`, `webgpu`, `metal`, and desktop `gl` 4.3+. The browser CI separately runs WebGPU compute and device-loss recovery in native x64 and ARM64 Edge.

Full deterministic candidate capture and comparison:

```powershell
.\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Force -ContinueOnError
.\scripts\CompareVisualBaselines.ps1 -Tolerance 2 -OutputPath .\VisualBaselines\final-comparison.json
```

The accepted 2026-08-19 matrix has 26 comparable 1280x720 captures and zero failures. Hardware/missing-asset skips remain explicit in manifests.

See [Verification gates](documentation/testing/verification.md) and [Visual regression](documentation/debug/visual-regression.md).

## Android

One-time setup from the repository root:

```powershell
.\SetupAndroidToolchain.bat
```

Build/install/launch ARM64 Debug:

```powershell
.\T850\scripts\android\BuildAndroid.bat Debug --abi arm64-v8a --install --launch
```

The Android build is Vulkan only and uses JDK 17+, compile/target SDK 35, minimum SDK 28, build-tools 35.0.0, NDK 27.2.12479018 and CMake 3.22.1. Local Release builds require signing by default unless `--allow-unsigned-release` is passed. The fast APK script repacks a previously built APK and debug-keystore signs it; it is a development path, not production publishing. CI stages production Release APKs and signs them from secrets when present; tagged releases reject unsigned APKs.

Tested on a phone with Adreno 840 and a tablet with Mali-G720. CI builds `arm64-v8a` and `x86_64` Release APKs. The APK can also be built on a Mac; see [Building the APK on a Mac](documentation/platform/android.md#building-the-apk-on-a-mac).

See [Android build and deployment](documentation/platform/android.md).

## Browser / Emscripten

Build the architecture-neutral browser runtime with heavyweight assets left in the public cloud stores:

```powershell
Set-Location .\T850
.\scripts\BuildWeb.ps1 -Configuration Release -AssetMode Cloud -Clean
node .\web\server.mjs --open --launcher
```

The local server binds only to `127.0.0.1`, supplies the isolation headers required by threaded Wasm, serves tracked scene/shader metadata, and proxies allowlisted model/texture/IBL requests. Opening the HTML directly with `file://` is unsupported.

Tagged releases include a standalone `T850-Web-Release.zip` with `Start-T850-Web.cmd` and `Start-T850-Web.sh`. The same validated `web/` tree is embedded in every Windows ZIP, so **WebGPU + Browser (Emscripten)** works directly from `T850Launcher.exe`. Node.js 20+ and a WebGPU-capable browser are required. The browser scene catalog has eight scenes (0–7); scene 8 is not listed. Browser CI runs headless Edge with `--software-webgpu` (SwiftShader), which validates Wasm startup and compute correctness rather than hardware GPU performance; physical phone and tablet browser runs are not covered by that gate.

The Backyard water scene is also published as a standalone browser demo at <https://water-simulation-2026.pages.dev/>, with phone, tablet and PC controls.

See [Browser runtime and packaging](documentation/platform/browser.md).

## Steam Deck

On a Podman-capable Linux/Deck host:

```bash
cd T850
./steamdeck/BuildSteamRuntime.sh --configuration Release
./steamdeck/T850.sh --game-mode --scene 1
./steamdeck/PackageSteamDeckRelease.sh --configuration Release --skip-build
```

The official build uses Valve SteamRT `sniper`, Clang 16, and libc++. A Windows SSH orchestrator can prepare/build/deploy/run on a remote Deck.

Tested on a Steam Deck OLED: the SteamRT Release build and 78/78 wrapper self-tests completed on 2026-09-28, and Backyard water runs in real time. Add `--with-editor` to build and package T8ditor; the default package is `T850/steamdeck/package/T850-SteamDeck-Release.tar.gz` (CI uses `artifacts/steamdeck/`). CI builds and packages the SteamRT release, including T8ditor.

See [Steam Deck build and deployment](documentation/platform/steam-deck.md).

For a local Windows-to-Deck development update, configure ignored `deckConfig.json` and run `./UpdateSteamDeck.ps1`. Add `-Run` to launch the updated Minecraft scene after the SteamRT build.

## macOS

The macOS build targets arm64 (Apple Silicon) only and macOS 14.0 or newer. Native Metal (`--api metal`) is the default backend; Vulkan runs through the MoltenVK fallback (`--api vulkan`).

A full Xcode is needed (from the App Store or developer.apple.com, installed in `/Applications`); the Command Line Tools alone are not enough, because `BuildMacRelease.sh` selects Xcode through `t850_select_xcode` and stops if none is found. Agree to the Xcode licence once:

```bash
sudo xcodebuild -license accept
```

From the repository root, install the user-level tools and put them on `PATH`:

```bash
bash T850/scripts/macos/SetupMacToolchain.sh
export PATH="$HOME/.local/bin:$PATH"
```

The script installs CMake, Ninja, pkgconf and MoltenVK under `~/.local`, and initialises the pinned vcpkg checkout. Add the `PATH` line to your shell profile to keep it in new shells.

From the repository root, download the models and textures:

```bash
python3 T850/steamdeck/DownloadCloudAssets.py
```

Without this download, the self-tests and scene 5 (`VoxelScene`, generated chunks) work, while scenes that use cloud assets log missing models or textures (for example scene 0 needs `Models/DamagedHelmet.glb` and scene 1 needs `Models/SponzaEsc.glb`).

From the repository root, build DayScene and T8ditor:

```bash
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release
```

Build the native macOS launcher (`T850Launcher.app`, SwiftUI):

```bash
bash T850/scripts/macos/BuildMacLauncher.sh
```

Inside the source tree the app runs and builds: it starts `DayScene`/`T8ditor` from `T850/bin/macOS/<Config>/`, builds with `BuildMacRelease.sh` or `BuildIOS.sh --simulator-only` (macOS or iPhone Simulator, Release or Debug), runs the Simulator through `scripts/ios/RunIOSSimulator.sh` (uses an already booted Simulator, never a second), and downloads cloud assets. In the Release zip it sits next to `T850.sh` and runs only: it starts `T850.sh` for RUN, EDITOR and Download Assets, with Metal/Vulkan, Metal shader flow, scenes 0–8 from the shared `scripts/scenes.json` catalog (scene 4 defaults to `Scenes/Q3/q3dm6_mod_3_jolt.t8scene`, `HeightmapExample.t8scene` stays selectable), snapshot, logging, and the exact command line with Copy. Its settings live in its own preferences, never in `config.json`, and it works from read-only folders, offline and without models. Headless checks:

```bash
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --selftest
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --print-command
```

From the repository root, start DayScene in a window:

```bash
cd T850/bin/macOS/Release
./DayScene --scene 8
```

For the MoltenVK fallback from `T850/bin/macOS/Release`, export the ICD path installed by the setup script and start the same scene (add the export to your shell profile to keep it):

```bash
export VK_DRIVER_FILES="$HOME/.local/opt/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
./DayScene --api vulkan --scene 8
```

The setup script installs MoltenVK under `~/.local/opt` but does not export this variable; without it, `--api vulkan` fails with `SDL window creation failed: Installed Vulkan Portability library doesn't implement the VK_KHR_surface extension`.

Start the editor from `T850/bin/macOS/Release`:

```bash
./T8ditor --sceneFile Scenes/DayScene.t8scene
```

Return to the repository root and run the Release self-tests and shader audits:

```bash
cd ../../../..
bash T850/scripts/macos/TestMacRelease.sh --configuration Release --expected-pass 78
```

The Release zip is `T850-macOS-arm64-Release.zip`; it is ad-hoc signed, not notarised, and contains `T850Launcher.app` plus `T850.sh` (which copies assets into a writable data directory). A browser-downloaded zip is quarantine-marked: allow the blocked item in **System Settings → Privacy & Security** with **Open Anyway** (or `xattr -dr com.apple.quarantine T850-macOS-arm64-Release`), then open `T850Launcher.app` or run `./T850.sh`. macOS may start the app from a temporary read-only copy (translocation); the launcher resolves the original folder and uses `T850.sh` from there, and if it cannot find it shows those same steps. `DayScene`/`T8ditor` are marked too; if macOS blocks one, the launcher shows those steps with the exit code and last output. See [macOS build and run](documentation/platform/macos.md) and the [macOS build/run skill](.github/skills/t850-macos-build-run/SKILL.md).

## iPhone and iOS Simulator

DayScene on iOS uses native Metal only (translator-free, arm64, minimum iOS 17.0); T8ditor is not built for iOS.

You need a full Xcode install with the iOS SDK and a Simulator runtime, not only the Command Line Tools. Check that both SDKs are present:

```bash
xcrun --sdk iphoneos --show-sdk-path
xcrun --sdk iphonesimulator --show-sdk-path
```

Build the device and Simulator Release apps and their zips from the repository root:

```bash
bash T850/scripts/ios/BuildIOS.sh --configuration Release
```

Outputs: `T850/bin/iOS/Release/DayScene.app` (device), `T850/bin/iOS-Simulator/Release/DayScene.app` (Simulator), `T850/artifacts/ios/T850-iOS-Simulator-Release.zip`, and `T850/artifacts/ios/T850-iOS-Device-Release-unsigned.zip`.

Open the Simulator window and boot an iPhone there if none is running. In Xcode 27 the Simulator window belongs to the app DeviceHub; open it with `open -a DeviceHub`. The commands below address the booted Simulator. From the repository root:

```bash
open -a DeviceHub
xcrun simctl install booted T850/bin/iOS-Simulator/Release/DayScene.app
xcrun simctl launch booted com.t850.dayscene --scene 8
```

The launch starts scene 8 and stays open so you can look at it. Run the bounded Simulator smoke test from the repository root:

```bash
bash T850/scripts/ios/SmokeTestIOS.sh --app T850/bin/iOS-Simulator/Release/DayScene.app --timeout 120
```

The smoke test runs the 78 self-tests and the scene 4 dump. It uses an already-booted Simulator, boots one only if none is running, and shuts down only a device it booted. It removes the app from the Simulator before installing it and again at the end (terminate and uninstall), so install `T850/bin/iOS-Simulator/Release/DayScene.app` again before starting a scene by hand.

The device bundle is ad-hoc signed and packaged as `T850-iOS-Device-Release-unsigned.zip`; putting it on your own iPhone also needs a provisioning profile for the bundle ID made by Xcode for your Apple ID (the bundle ID is `com.t850.dayscene` from `MACOSX_BUNDLE_GUI_IDENTIFIER` in `T850/CMakeLists.txt`; change it there if another team already uses it), Developer Mode on at the iPhone, and re-signing with your Apple Development identity before installing with `devicectl` — see [Signing and installing](documentation/platform/ios.md#signing-and-installing); no physical iPhone or iPad has been tried yet. Simulator runs cover the iPhone 17 Simulator (scenes 0–8). See [iOS build and run](documentation/platform/ios.md) and the [iOS build/run skill](.github/skills/t850-ios-build-run/SKILL.md).

## Cloud Assets

Download runtime assets:

```powershell
.\LaunchSolution.bat --assets-only
```

Download all cloud models:

```powershell
.\LaunchSolution.bat --all-models --assets-only
```

Downloads validate size/SHA-256 when present and atomically replace missing/invalid files. On macOS, the packaged `T850.sh` runs the Steam Deck cloud downloader automatically; a source build can use the same downloader. iOS copies all asset directories into the bundle and has no cloud downloader. See [Cloud asset workflow](documentation/development/cloud-assets.md).

## CI and Releases

`.github/workflows/build.yml` runs build-registration, launcher-routing and Minecraft atlas checks, then builds:

- Windows Win32/x64/ARM64 crossed with Debug/Release;
- Android arm64-v8a and x86_64 Release APKs;
- Steam Deck SteamRT Release (DayScene and T8ditor) and tarball package;
- Emscripten Release/Wasm, prepared WebGPU shaders, cloud catalog and portable web ZIP;
- WebGPU compute and device-loss recovery in native x64 and ARM64 Edge;
- macOS arm64 Release (DayScene and T8ditor), native `T850Launcher.app` build/selftest/print-command, `TestMacScripts.sh` (including the shared scene catalog check), 78-PASS self-test, shader audits, `T850-macOS-arm64-Release.zip`, and package verification;
- iOS device and Simulator Release apps, bundle validation, `T850-iOS-Simulator-Release.zip`, `T850-iOS-Device-Release-unsigned.zip`, and the bounded Simulator smoke test.

A `v*` tag creates a GitHub Release containing three Windows ZIPs (each includes
`T850Launcher.exe` and the browser `web/` tree), Android APKs, the Steam Deck
tarball, standalone browser ZIP, macOS ZIP, the two iOS zips, and `SHA256SUMS.txt`. Before
publication, `ValidateReleasePackages.ps1` opens every archive, verifies required
executables/native libraries/assets/browser entries, validates credential-free HTTPS
cloud routes, rejects bundled heavyweight web payloads, checks the macOS and iOS
package layouts (including the iOS device zip's `unsigned` name), and rejects
unsigned tagged APKs.

## Known Limits

- T8ditor does not use WebGPU; it supports D3D11, D3D12, OpenGL and Vulkan on Windows, Metal or Vulkan on macOS, and Vulkan on Steam Deck/Linux with `--with-editor`. T8ditor is not built for iOS.
- Browser packages require HTTP serving, Node.js 20+, WebGPU, and internet access for cloud-hosted heavyweight assets. The browser launcher lists eight scenes (0–7); scene 8 is not in its catalog. Physical phone/tablet browser runs and hardware GPU browser validation are not covered by CI.
- Android and Steam Deck builds/package checks run in CI. Android device runs cover a phone with Adreno 840 and a tablet with Mali-G720; Steam Deck OLED runs cover the SteamRT build, 78/78 wrapper self-tests and Backyard water. Other Android devices and GPUs are not tested.
- macOS builds are arm64 (Apple Silicon) only and target macOS 14.0 or newer; Intel Macs are not supported. The macOS package is ad-hoc signed and not notarised; allow it with **Open Anyway** or `xattr -dr com.apple.quarantine T850-macOS-arm64-Release` (do not disable Gatekeeper).
- iOS builds are arm64 only and target iOS 17.0 or newer. The device bundle is ad-hoc signed as `...-unsigned.zip` and has never run on a physical iPhone or iPad; Simulator runs cover the iPhone 17 Simulator. iPad Split View is not supported, and the bundle copies all asset directories.
- Fast in-memory Play, gameplay hot reload, visual state-machine graph authoring, and cross-scene persistent gameplay entities are not implemented.
- Minecraft water currently uses a static atlas frame; transparent sorting and voxel lighting propagation remain future work. Fluid simulation exists in the Backyard hosts only.
- Backyard scene 7 water resolves 9 cm cells, so splashes are coarse next to small balls; surface tension and sub-cell solid coverage are not implemented.
- Heavy Q3 Vulkan captures can exceed a 2 GiB audit GPU; hardware-limit skips are not counted as passes.

## Repository Layout

```text
documentation/                 Current authoritative documentation
.github/workflows/             CI build, test and release workflow
.github/skills/                Workspace skills (also linked at .opencode/skills and .claude/skills)
T850/
  T850.sln                     Windows solution
  Framework/                   Core rendering/game/physics/navigation library
  FrameworkImGui/              Reusable ImGui layer
  DayScene/                    Runtime executable and scene hosts
  T8ditor/                     Editor executable
  Assets/                      Authored and downloaded runtime resources
  scripts/                     Build, launcher, asset, dump, comparison tools
  scripts/macos/               macOS build, test, package and launcher build scripts
  scripts/ios/                 iOS device/Simulator build, run and smoke-test scripts
  macos/launcher/              Native macOS launcher sources (SwiftUI + Info.plist)
  web/                         Browser launcher, loopback server and deployment tools
  android/                     Gradle/NativeActivity project
  steamdeck/                   SteamRT build/run/package/launcher scripts
```

## Documentation

Start with [Documentation index](documentation/README.md) and [Current status](documentation/current-status-and-roadmap.md). For local agents, the workspace skills cover build/run, visual regression, platform deployment, and Apple build, release and performance procedures.

## License

T850 is licensed under the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE).
Third-party components retain their own licenses and notices. Copies previously
released under the MIT License remain licensed under those terms.
