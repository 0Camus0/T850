---
name: t850-engine
description: "Use when working on T850 engine code, gameplay, rendering, scenes, T8ditor, assets, documentation, debugging, or when deciding which T850 build/deploy/visual workflow to run."
argument-hint: "Describe the subsystem, bug, feature, scene, backend, or workflow."
---

# T850 Engine Router

Use this skill to choose the smallest authoritative context and gate. Do not load the entire repository documentation.

## Roots

First determine roots from Git, not from the current terminal directory:

```powershell
$RepoRoot = git rev-parse --show-toplevel
$SourceRoot = Join-Path $RepoRoot 'T850'
```

Repository root contains `documentation/` and `LaunchSolution.bat`. Source root contains `T850.sln`, `Framework/`, `DayScene/`, `T8ditor/`, `Assets/`, and `scripts/`.

## Route the Task

| Task | Load/use |
|---|---|
| which skill/doc to load for a subsystem (this router) | `t850-engine` skill |
| build, run, test, config, assets (Windows/MSBuild) | `t850-build-run` skill |
| macOS build, configure, Debug/Release, editor, scenes, `--api metal`/`vulkan`, self-tests | `t850-macos-build-run` skill |
| iOS Simulator/device build, install, start, signing, rotation, smoke test | `t850-ios-build-run` skill |
| Apple packages, VerifyMacRelease, TestMacRelease, GitHub macos/ios jobs, Gatekeeper | `t850-apple-release` skill |
| Mac/Simulator frame/GPU timing, frames in flight, `--profileGpu`, Instruments | `t850-apple-performance` skill |
| external/private editor, static extensions, component inspectors, editor SDK | `t850-editor-extensions` skill |
| native crash, assert, call stack, CDB, dump analysis, macOS/iOS Simulator crash helper | `t850-crash-debugging` skill |
| voxel terrain, mutable mesh, chunks, streaming, block edits | `t850-voxel-terrain` skill |
| screenshots, RT dumps, replay, visual baselines, image comparison | `t850-visual-regression` skill |
| same frame across D3D11, D3D12, Vulkan, OpenGL and WebGPU | `t850-api-frame-comparison` skill |
| Android, Steam Deck, install, deploy, package, release (non-Apple) | `t850-platform-deploy` skill |
| PresentMon, FPS/frame time, CPU/GPU bottlenecks, Deck performance loop | `t850-deck-performance` skill |
| profiler scopes, telemetry counters, upload/streaming instrumentation, choosing built-in versus external tooling | `t850-profiling` skill |
| runtime ImGui controls, scene/profile precedence, startup-vs-live settings | `t850-scene-runtime-controls` skill |
| new compute kernel, `compute_kernels.json`, compute pass, `compute_buffers`, binding registers, constants builder, compute falling back to graphics | `t850-compute-kernel` skill |
| Metal shader twin, GLSL twin, `macos`/`ios` targets, sampler/buffer limits | `t850-metal-shaders` skill |
| native Metal backend internals, `--shaderFlow`, `MTL_DEBUG_LAYER`, frames in flight, readback delivery, Metal resource caches | `t850-metal-backend` skill |
| GPU uploads, staging, fences, retirement, resource lifetime, memory | `t850-gpu-resource-lifetime` skill |
| an `[ERROR]`, compute fallback, pipeline or dispatch failure, Dawn/MSBuild check failure, undefined symbols, native exit code | `t850-error-triage` skill, before any fix |
| prove all builds pass locally, Windows/ARM64 matrix, Android ABIs | `t850-local-build-validation` skill |
| PR/branch GitHub Actions health, failed jobs, reruns | `t850-github-ci-validation` skill |
| before committing; reviewing another agent's change | `t850-change-self-check` skill |
| D3D11, D3D12, GL or WebGPU build, run or parity from a Linux workstation | `t850-windows-remote-host` skill |
| Windows x64/ARM64 GPU, CPU and shader-cost capture and reporting | `t850-arm64-gpu-benchmark` skill |
| current implementation status | `documentation/current-status-and-roadmap.md` |
| subsystem owner/dependencies | `documentation/dependency-map.md` then one owning document |
| runtime scene choice | `documentation/runtime/runtime-hosts.md` |
| documentation maintenance | `documentation/doc-conventions.md` and `documentation/README.md` index |

Use only the indexed documentation tree; superseded documents belong in Git history. Implementation prompts are completed maintenance contracts, not current status.

## Subsystem Routing

| Area | Read first | Source owner |
|---|---|---|
| platform/window loop | `architecture/platform-event-loop.md` | `Framework/src/core/` |
| architecture/lifecycle | `architecture/main-architecture.md` | Framework core + app/scene hosts |
| resource/cache paths | `architecture/resource-locator.md` | `ResourceLocator.*` |
| input/cameras | `input/camera-and-controls.md` | platform input + `CameraProfiles.*` |
| geometry/glTF | `geometry/loading-geometry.md` | `Framework/src/utils/gltf/`, mesh creation |
| shaders/PSOs | `rendering/shader-management.md` | descriptors, shader/cache/backend classes |
| render passes/RTs | `rendering/render-graph.md` | `RenderGraph.*`, JSON graphs |
| compute shaders/kernels/dispatch | `rendering/compute-shader-implementation.md` | `*Compute.cpp`, `ComputeKernelRegistry.*` |
| WebGPU/Dawn backend, shader flows | `rendering/webgpu-runtime-summary.md`, `rendering/shader-management.md` | `Framework/*/video/webgpu/` |
| native Metal backend, macOS/iOS | `rendering/metal-backend-plan.md`, `rendering/metal-shaders.md`, `platform/macos.md`, `platform/ios.md`; skills `t850-macos-build-run`, `t850-ios-build-run`, `t850-metal-shaders` | `Framework/*/video/metal/` |
| browser/Emscripten target | `platform/browser.md` | `Framework/src/core/WebFramework.cpp`, `T850/web/` |
| draw path | `rendering/geometry-rendering-flow.md` | `PrimitiveInst`, mesh/skinned draw |
| textures/IBL | `rendering/textures-and-ibl.md` | textures, `IBLResources`, material slots |
| animation | `animation/animation-system.md` | `AnimationController`, `RenderSkinnedMesh` |
| physics | `physics/jolt-physics.md` | `Framework/*/physics/` |
| navigation | `navigation/navmesh-detour.md` | `Framework/*/navigation/` |
| gameplay | `game/game-entity-system-spec.md` | `Framework/*/game/`, SceneTemplate |
| voxel terrain | `terrain/voxel-terrain.md` | `Framework/*/terrain/`, MutableMesh, VoxelScene |
| editor | `editor/editor-overview.md` | `T8ditor/` |
| embeddable editor SDK | `editor/editor-sdk.md` | `T8ditor/include/t8ditor/EditorHost.h` |
| runtime ImGui | `editor/imgui-system.md` | `FrameworkImGui/` |
| scene schema/load | `scenes/scene-format-and-runtime.md` | `EditorSceneFile`, SceneTemplate |
| legacy runtime descriptors | `scenes/scene-setup-descriptors.md` | `SceneDescriptor`, `SceneSetup` |
| diagnostics | `debug/diagnostics.md` | `Framework/*/debug/` |

## Local Change Procedure

1. Start from one file, symbol, failing command, scene, backend, or visible behavior.
2. Read the owning doc and one nearby call site/test. For an error message, first find the code that emits it (`t850-error-triage`).
3. State one falsifiable hypothesis and one cheap check. Prove it before any action that takes more than a few minutes or changes another machine (SetupDawn, vcpkg, full rebuilds, deleting folders).
4. Make the smallest edit.
5. Run the focused check immediately.
6. Broaden builds/tests according to blast radius.
7. Update the owning doc when behavior, API, schema, command, output, or limitation changed.
8. Before committing, run `check_change.py` (`t850-change-self-check`).

## Non-Negotiable Architecture Rules

- Windows primary build is MSBuild/v143; keep CMake in parity for Android/Steam Deck.
- Every new Framework `.cpp`: add to `Framework.vcxproj`, its filters, `Framework/CMakeLists.txt` and, unless it is desktop-only, `cmake/AndroidBuild.cmake`. New DayScene sources go in `DayScene.vcxproj`, `DayScene/CMakeLists.txt` and `cmake/AndroidBuild.cmake`. `check_change.py` checks every added source; `ValidateBuildRegistration.ps1` covers only a fixed subset.
- Use `ResourceLocator` for portable runtime resources.
- Render-pass order belongs in render-graph JSON.
- Compute graph X/Y extent comes from `compute_extent_from`; authored `compute_depth` is a positive logical Z extent and defaults to 1.
- A compute pass may also bind `StructuredBuffer`s declared in the graph's top-level `compute_buffers[]` via `access: buffer_read|buffer_write`; naming a buffer in `compute_extent_from` gives a 1D dispatch over its `element_count`. For any new kernel or compute pass use `t850-compute-kernel`.
- Treat D3D11, D3D12, OpenGL, Vulkan, and WebGPU as peer backends. A capability one backend lacks is resolved by a shared capability query and render-graph validation, never by one backend throwing where the others silently skip.
- Profiling scopes mark phases, not calls. Never add a scope to a per-draw, per-query or per-upload path; see the `t850-profiling` skill.
- Keep Framework independent of T8ditor/editor-only UI.
- Keep gameplay core independent of `game/examples`, T8ditor, and ImGui.
- Preserve fixed-tick phase ordering, deferred mutation, stable IDs, validation, and service boundaries.
- Async navigation requests remain owned by their runtime object through queued, in-flight and completed states; component/object teardown must call `CancelRequestsForObject` so late worker results stay discarded.
- DetourCrowd is not the gameplay navigation path.
- Match the existing lifecycle hook spelling `OnDestoryScene`.
- T850-owned runtime config, scene descriptors, `.t8scene`, render-graph and compute-kernel JSON reject unknown keys. glTF extensions and opaque component `config_json` remain permissive; schema edits still require migration and validation.
- GPU drivers, resource registries and `ShaderProgramCache` are render-thread-affine. Workers prepare CPU data and return it to the owning thread for API creation/mutation/destruction.
- Never loosen/rebaseline visual acceptance merely to hide a failure.

## Validation Routing

| Change | Gate |
|---|---|
| local implementation | focused test/compile |
| Framework/game/schema/physics/nav | x64 Debug + ARM64 Debug + self-test when applicable |
| renderer/shared scene | Release + focused visual comparison |
| backend (`video/<api>/`) change | that backend on Windows; from Linux use `t850-windows-remote-host` |
| final/release | x64/ARM64 Debug+Release + Release self-test + full visual + platforms |
| docs | relative-link audit + `git diff --check` |

Exact commands live in the focused skills and `documentation/testing/verification.md`.

## Completion Report

State:

- behavior/files changed;
- build metadata added;
- commands run and result;
- visual cases/tolerance/skips;
- docs updated;
- each claim in docs, UI text and commit messages, backed by the code read or a measured run;
- unrun or environment-blocked platforms;
- remaining risks.

Do not claim an unrun gate passed. Do not classify an environment prerequisite as a source failure.
