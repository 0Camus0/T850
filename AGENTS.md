# T850 Engine — Agent Instructions

## How to work with this codebase

This is a **C++23 rendering/game engine** with two primary desktop executables (`DayScene` and `T8ditor`) built on shared Framework libraries, plus Android and Steam Deck targets. Code lives under `T850/` (subdirectory of the git root). Documentation under `documentation/` is authoritative and up-to-date.

---

## Project layout (`T850/`)

| Directory | Purpose |
|---|---|
| `Framework/src/` | Core engine: rendering, resources, gameplay, physics, navigation, scenes, shaders, animation, input |
| `FrameworkImGui/` | ImGui wrapper — Dear ImGui context init, platform/renderer backends (D3D11/12, GL, Vulkan) |
| `DayScene/` | Runtime demo scene — main entry point for shipping builds |
| `T8ditor/` | Editor executable — authors `.t8scene` files, hosted viewports, undo/redo |
| `T8ditor/include/t8ditor/` | Public static editor SDK; T8ditorCore owns implementation |
| `Shaders/` | HLSL/GLSL shader sources; compiled to `.t8shadercache` |
| `Assets/`, `Models/`, `Textures/` | Source assets (GLTF/X/DDS, textures, IBL) |
| `Navigation/` | Baked navmesh assets (`.t8nav`) |

---

## Key subsystems

1. **Architecture** — Platform event loop, RootFramework/AppBase lifecycle, ResourceLocator (path + cache abstraction)
2. **Geometry loading** — glTF/.x → XDataBase → RenderMesh/XFinalGeometry → PrimitiveManager → GPU meshes
3. **Shader management** — ShaderKey bitfield → feature permutation compilation → `.t8shadercache`; compute metadata comes from strict `Assets/Shaders/compute_kernels.json`
4. **Render graph** — JSON-driven render passes (render targets, inputs, draws). No hardcoded pass order.
5. **Geometry rendering flow** — RenderMesh/RenderSkinnedMesh draw, MeshDrawStateTracker skip-redundant-binds, PSO management
6. **Textures & IBL** — CIL loader, slots 10-15 (IBL), extended material slots 16-23/25, bone texture t24
7. **Animation** — AnimationController → CPU pose/ragdoll → RenderGraph pre-pass bone texture upload (t24) → skinned draw
8. **Physics (Jolt)** — JoltPhysicsSystem wrapper, static triangle meshes from render geometry, ragdolls, `.t8jolt` caches
9. **Navigation** — Recast build + Detour query, NavMeshGeometry, off-mesh links, `.t8nav` baked assets
10. **Gameplay** — schema v2, GameLogicSystem fixed tick, components/events/state, physics/nav facades, examples
11. **Editor (T8ditor)** — EditorWorld, authoring/validation/overlays, hosted Fidelity Play, UndoStack
12. **ImGui system** — ImGuiSystem owns context/backends; DevGuiContext for runtime UI; platform windows for hosted viewports
13. **Scenes** — `.t8scene` JSON → EditorSceneFile schema → SceneTemplate runtime loads and plays

---

## Building the project

**Build system: Visual Studio Solution + MSBuild.** The CMake build exists but is secondary; the primary and supported build path is the `.sln` / `.vcxproj` route via MSBuild.

### Prerequisites

- **Visual Studio with the v143 C++ toolset** (VS 2022 normally; VS 2026 is accepted for ARM64 CI only with its v143 compatibility component)
- **Windows SDK** (auto-included with VS)
- **PowerShell 5+** (ships with Windows)

### Build commands (PowerShell)

From `T850/` (the directory that contains `T850.sln`):

```powershell
# Build all targets (x64 Release)
.\scripts\build.ps1 -Config Release -Platform x64

# Build x64 Debug
.\scripts\build.ps1 -Config Debug -Platform x64

# Incremental build (same action as GitHub Actions)
.\scripts\build.ps1 -Config Release -Platform x64 -Action Build

# Rebuild (clean + build; default action)
.\scripts\build.ps1 -Config Release -Platform x64

# Exact local Windows PR/CI matrix: six builds + Win32/x64 self-tests
.\scripts\RunWindowsBuildMatrix.ps1
```

The build script (`scripts/build.ps1`) auto-discovers MSBuild, sets parallel workers to `cores - 1`, and colors errors/warnings in the output. `-Action` accepts `Build` or `Rebuild` and defaults to `Rebuild`. Override worker count with `$env:T850_BUILD_WORKERS`.

### macOS and iOS builds

macOS and iOS use CMake + Ninja (arm64). From the repository root:

```bash
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release
bash T850/scripts/ios/BuildIOS.sh --configuration Release
```

Use the `t850-macos-build-run` skill for macOS and the
`t850-ios-build-run` skill for iOS.

### GUI launcher

```powershell
.\scripts\Launcher.ps1
```

WPF-based launcher that lets you pick target (Windows/Android), architecture, configuration, graphics API, scene, model, and more. Buttons: **BUILD**, **REBUILD**, **RUN** (DayScene), **EDITOR** (T8ditor). The launcher calls MSBuild under the hood with the same arguments as `build.ps1`.

### Tests and visual gates

```powershell
# Gameplay tests
.\bin\x64\Release\DayScene.exe --game-selftest

# Full deterministic candidate and comparison
.\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Force -ContinueOnError
.\scripts\CompareVisualBaselines.ps1 -Tolerance 2 -OutputPath .\VisualBaselines\final-comparison.json
```

Current expected gameplay result: 78 PASS lines and exit code 0.

Automated runs must not touch the user's desktop. Pass `--unattended` to every DayScene run
you start: the window is not activated (no focus stealing), on macOS it also stays out of the
Dock (`SDL_HINT_MAC_BACKGROUND_APP=1`), and the app never grabs, hides or warps the mouse.
Never move or click the real cursor or send keystrokes to test input; drive input in-process
instead (for example `--backyard-pick-test`, which feeds a synthetic `InputManager`).

Use the focused workspace skills for exact procedures. They live in `.github/skills/<name>/SKILL.md`;
OpenCode reads them through the `.opencode/skills` link and Claude Code through the `.claude/skills`
link. Both links point at `.github/skills`, so there is one source. Read the matching skill before
you start:

- `t850-engine` (router: which skill/doc to load for a subsystem)
- `t850-build-run` (Windows/MSBuild build, run, test, configure)
- `t850-macos-build-run` (macOS toolchain, Debug/Release/editor builds, scenes, Metal/MoltenVK, self-tests)
- `t850-ios-build-run` (iOS Simulator and device builds, signing, rotation, smoke test)
- `t850-metal-backend` (native Metal backend internals: frames/rings, readback, binding caches, shader-flow internals)
- `t850-metal-shaders` (HLSL to GLSL/Metal twins for macos and ios, limits, picture gates)
- `t850-apple-release` (macOS/iOS packages, VerifyMacRelease, GitHub jobs, signing, Gatekeeper)
- `t850-apple-performance` (Mac/Simulator frame and GPU timing, frames in flight, `--profileGpu`, Instruments)
- `t850-editor-extensions` (external/private editor hosts and static tools)
- `t850-crash-debugging`
- `t850-voxel-terrain`
- `t850-visual-regression`
- `t850-profiling` (profiler scopes, telemetry counters, upload instrumentation, external tooling)
- `t850-compute-kernel` (new compute kernels, `compute_kernels.json`, render-graph compute passes, `compute_buffers`)
- `t850-arm64-gpu-benchmark` (Windows x64/ARM64 GPU, CPU, shader-cost capture and reporting)
- `t850-platform-deploy` (Android, Steam Deck, Linux/SteamRT, Windows artifacts)
- `t850-error-triage` (find the code behind an `[ERROR]`, a compute fallback, a Dawn/MSBuild or link failure before fixing or rebuilding)
- `t850-change-self-check` (before every commit: `check_change.py`, gates per changed path, claims, repository rules)
- `t850-windows-remote-host` (D3D11/D3D12/GL/WebGPU build, run and parity on a Windows machine from Linux)
- `t850-api-frame-comparison` (same frame across D3D11/D3D12/Vulkan/OpenGL/WebGPU)
- `t850-deck-performance` (Steam Deck build/deploy and PresentMon performance)
- `t850-github-ci-validation` (PR/branch GitHub Actions health)
- `t850-gpu-resource-lifetime` (uploads, staging, fences, retirement, memory)
- `t850-local-build-validation` (full local build matrix)
- `t850-scene-runtime-controls` (runtime ImGui controls and scene JSON settings)

`check_change.py` (`.github/skills/t850-change-self-check/scripts/check_change.py`)
requires every skill to have a valid header, to be listed here and in the
`t850-engine` router, and to have resolving relative links, and requires
both skill links to resolve to `.github/skills`.

On Windows, Git creates a real symlink only with `core.symlinks=true` and
Developer Mode or administrator rights. Without that, `.opencode/skills`
and `.claude/skills` check out as plain text files containing
`../.github/skills` and no skill is found. Repair it in that checkout:

```powershell
git config core.symlinks true
Remove-Item .opencode/skills, .claude/skills
git checkout -- .opencode/skills .claude/skills
```

Then confirm both are links (for example `Get-Item .claude/skills` shows
`LinkType SymbolicLink`). `.claude/settings.local.json` is local and
ignored in `.gitignore`.

Tested with Claude Code 2.1.352 on macOS.

### Solution structure (`T850.sln`)

| Project | vcxproj | Output |
|---|---|---|
| Framework | `Framework/Framework.vcxproj` | `Lib/<config>/<arch>/Framework.lib` |
| FrameworkImGui | `FrameworkImGui/FrameworkImGui.vcxproj` | `Lib/<config>/<arch>/FrameworkImGui.lib` |
| DayScene | `DayScene/DayScene.vcxproj` | `bin/<arch>/<config>/DayScene.exe` |
| T8ditor | `T8ditor/T8ditor.vcxproj` | `bin/<arch>/<config>/T8ditor.exe` |
| T8ditorCore | `T8ditor/T8ditorCore.vcxproj` | `Lib/<config>/<arch>/T8ditorCore.lib` |

Platform mapping in MSBuild: `x64` → `x64`, `x86` → `Win32`, `ARM64` → `ARM64`.

### Running the editor

```powershell
# After building, the editor is at:
.\bin\x64\Release\T8ditor.exe

# Or launch via the Launcher.ps1 "EDITOR" button
```

### Important

- **Never modify CMakeLists.txt files as a hack to fix linker errors.** The `.vcxproj` files are the source of truth. If something doesn't link, check the vcxproj file references and link settings.
- Keep the source lists in parity: the desktop `CMakeLists.txt` files feed Steam Deck, and Android builds from its own list in `cmake/AndroidBuild.cmake`. `ValidateBuildRegistration.ps1` checks only a fixed subset; `check_change.py` (`t850-change-self-check`) checks every new `.cpp`.
- Post-build steps in the vcxproj files create **directory junctions** (symlinks) from the output directory to `Assets/` subdirectories (Shaders, Models, Fonts, Textures, Scenes, Layouts), so the running executable can find assets via relative paths.

---

## Workflow rules

- **Read docs before code.** When a user asks about a feature, first search `documentation/` for that subsystem doc (`grep` or MCP `search_docs`).
- **Prove the premise before acting on an error.** Find the code that emits the message and check its inputs before fixing, rebuilding or changing another machine (`t850-error-triage`).
- **Run `t850-change-self-check` before every commit.** Commit with pathspecs; never stash, reset or switch branches in a shared checkout; no Copilot co-author trailer; no host details.
- **Use the dependency map** (`documentation/dependency-map.md`) to find what else changes. Every row tells you "read first" and "then read".
- **Use ResourceLocator**, never raw filesystem paths (must work on Android packaged assets).
- T850-owned config/scene/render-graph/compute-manifest JSON rejects unknown keys; preserve permissive parsing only for external extension formats and opaque component payloads.
- GPU drivers, API resources, registries and `ShaderProgramCache` are render-thread-affine. Workers return CPU-owned results for render-thread commit.
- Tagged release assets must pass `T850/scripts/ValidateReleasePackages.ps1` before publication.
- **Use operational docs/skills for commands.** Build/run, visual capture, and deployment have separate verified procedures.
- **Distinguish pass, skip, and environment block.** Never report an unavailable platform toolchain as a passing source gate.
- **AGENTS.md is your cheat sheet.** Full docs are in `documentation/` — use MCP tools or targeted reads when you need detail.
