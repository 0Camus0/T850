# Current Status and Remaining Work

Status: engine wrap-up update on 2026-09-26. Historical evidence sections retain
their original dates and validate only the revisions named in those sections.

Release follow-up on 2026-10-06 adds a validated cloud-backed Emscripten/WebGPU
ZIP with the seven-scene launcher, prepared shaders and lightweight tracked
metadata. Tagged releases publish it standalone and embed the same `web/` tree
in each Windows ZIP so `T850Launcher.exe` can open Browser WebGPU directly.

Apple platform update (2026-12-29 to 2026-12-31): T850 has a native Metal
backend, built by CMake for arm64 macOS (DayScene and T8ditor) and iOS
(translator-free DayScene app for device and Simulator). On macOS, `--api metal`
is the default and `--api vulkan` runs the same SDL3/Vulkan loop through
MoltenVK. The pipeline target tables add `macos` and `ios` rows with a named
`gbuffer` colour layout (36 bytes/pixel on macOS, 32 bytes/pixel with packed
emissive on iOS), per-target `.metal` shaders, 16 sampler registers per stage
and startup limit checks. CI gains `macos` and `ios` jobs and tagged releases
publish `T850-macOS-arm64-Release.zip`, `T850-iOS-Simulator-Release.zip` and
`T850-iOS-Device-Release-unsigned.zip`. Backyard 8 (DayScene scene index 8,
`Backyard8Scene`) is the PBF particle-fluid pool: its sorted-by-cell solver path
falls back to the fixed-capacity grid path by device limits, and its Steam Deck
quality levels live in `Backyard8Fluid.json`. Details and dated evidence:
[macOS build and run](platform/macos.md), [iOS build and run](platform/ios.md),
[native Metal backend plan](rendering/metal-backend-plan.md), [native Metal
shaders](rendering/metal-shaders.md), [CI and release packaging](development/ci.md)
and [screen-space fluid rendering in Backyard scene 8](scenes/backyard8-screen-space-fluid.md).

This is the single source of truth for implementation maturity, verified gates, known limits, and remaining engineering work. Subsystem documents own behavior and commands; Git history preserves completed plans and superseded reviews.

## Engine Status

2026-09-26 engine hardening adds requester-aware navigation cancellation,
strict T850-owned JSON schemas, attachment-level render-graph lifetime checks,
deterministic initialization for declared history targets, graph-owned pre-pass
bone uploads, configurable bounded WebGPU recovery, a strict manifest-backed
compute registry, authored three-dimensional dispatch depth, render-thread
cache assertions and assembled release-package validation. The x64 Release
suite passes 78/78 checks; Win32/x64/ARM64 Release, Web/Wasm, Android arm64/x86_64
Release and SteamRT runtime/editor builds pass. D3D11, D3D12, Vulkan, OpenGL and
WebGPU compute self-tests pass. A physical Steam Deck completed the official
SteamRT Release build and 78/78 wrapper self-tests on 2026-09-28. Physical Android
install/graphics execution and equipped-device performance remain hardware gates.

Historical editor-build slice (2026-09-09): [T8ditorCore/static extensions](editor/editor-sdk.md)
now supports an external host, panels/commands, component inspectors/validators,
revision-checked gameplay edits, and shared factory registration for default Play.
x64/ARM64 Debug/Release solution builds pass (ARM64 compile/link only). The x64
Debug/Release gameplay suite has 53 passing tests. External MSBuild Debug/Release
self-tests and CMake Debug build/staging/self-test pass. Native Debug extension
workflows pass on D3D11/D3D12/Vulkan/OpenGL; Release extension and stock terrain
workflows pass on D3D12/Vulkan. Win32, Android, Steam Deck, and the full historical
visual-baseline matrix were not run for this slice. This is an initial SDK slice,
not replaceable Play, full document transactions, or a completed SceneWorld refactor.

| Area | State |
|---|---|
| D3D11, D3D12, OpenGL, Vulkan, WebGPU | Implemented peer DayScene runtime backends on supported Windows targets; T8ditor uses D3D11/D3D12/Vulkan/OpenGL there and stays off WebGPU |
| Native Metal (macOS default, iOS) | Implemented: `MetalDriver`, `MetalCompute`, `MetalShaderTranslator`, `ImGuiMetalBackend`, native `.metal` shaders (90 shared + 4 target files), `macos`/`ios` targets; `--api vulkan` is the MoltenVK fallback on macOS |
| macOS and iOS builds | Implemented through CMake: arm64 macOS DayScene + T8ditor; iOS arm64 translator-free DayScene.app (device and Simulator); CI jobs `macos` and `ios` |
| Backyard 8 (scene 8, PBF particle fluid) | Implemented: `Backyard8Scene`, `PbfFluid` sorted-by-cell solver with fixed-capacity grid fallback, screen-space/splat/spheres renderers, whitewater, Deck quality levels and Android override; regression script `backyard8_regression.py` |
| Graphics backend dispatch | Implemented: shared callers use `BaseDriver` capabilities; ImGui and GPU profiling use per-API strategies (including Metal) |
| JSON render graph/deferred/PBR/post processing | Implemented |
| Texture atlas framework | Implemented: managed memory textures, stable IDs, immutable rectangular atlas metadata, validated half-texel UVs, explicit pixelation |
| Minecraft production atlas | Implemented: classic `terrain.png`, named scene mapping, nearest sampling, blue translucent water tile |
| glTF/GLB, Draco, `.x`, mesh/material caches | Implemented |
| Animation/GPU bone texture/ragdolls | Implemented |
| Jolt physics/gameplay layers/queries | Implemented |
| Recast/Detour build/query/off-mesh links | Implemented |
| Gameplay v1 (P0-P14) | Implemented |
| Mutable voxel terrain reference | Implemented: chunks, atlas-aware meshes, streaming, FPS collision, edits, persistence |
| T8ditor game authoring/validation/overlays | Implemented |
| Authored heightmap editing | Native 16-bit import, sculpt/material brushes, mutable rendering, LOD, scene persistence |
| Generic tagged regions | Stable-ID oriented boxes, authoring controls, runtime point/tag queries |
| Square-grid terrain blockouts | Cell metrics, footprint occupancy, flat-only buildings by default, colored boxes, nav exclusions |
| Placement model visuals | Uniform GLB fitting, per-instance parts/clip playback, box proxy retained for collision/navigation |
| Editor tutorials | Separate [hands-on series](tutorials/README.md), including grid choice, terrain, buildings, and Play |
| Fidelity Play through temporary `.t8scene` | Implemented |
| Fast in-memory Play | Not implemented; optional future work |
| Gameplay hot reload/live Play editing | Not implemented |
| Visual state-machine graph | Not implemented; table authoring is supported |
| Cross-scene persistent gameplay entities | Not implemented; out of scope for v1 |
| 100/1,000-entity benchmark scenes | Not implemented; budgets remain unmeasured |

## Current Editor Evidence

The local terrain/placement work has focused Framework and editor regression
coverage: native precision, sculpting, LOD, regions, flatness, occupied footprints,
blockout geometry, undo/removal, reload, and hosted Play. The editor test requires
automatic window-driven runtime loading and verifies camera stability/movement.
See [terrain](terrain/heightmap-terrain.md) and [placement](terrain/placement-grid.md)
for exact commands and current bounds. No later CI/platform pass is implied by
the historical table below.

The local model-assignment fixture imports one GLB with 92 joints and 17 clips.
Checks cover square/rectangle fitting, independent animated bones, mixed static/
skinned shader attributes, invalid asset/clip/part transactions, Clear Model
undo/redo, reload, and hosted Play. D3D11/D3D12/Vulkan images were inspected; Vulkan
validation is clean after retaining immutable sampler variants for shared textures.
OpenGL lifecycle checks run, but the close-up editor capture is overexposed and
does not pass visual acceptance. This is not a cross-API pixel-parity result.

For this 2026-09-09 editor slice, all six Windows configurations built with 52
self-tests on Win32/x64 Debug/Release. See the 2026-09-26 engine status above
for the current 78-test full suite.
ARM64 is cross-compiled, not executed; its clean Debug/Release rebuild required
`PreferredToolArchitecture=x64`, four workers and `/FS` after mixed-host PDB/linker
failures. Release terrain workflow regressions pass on D3D12/Vulkan. Android, Steam
Deck and the full historical visual-baseline suite were not rerun for this change.
See the illustrated [model assignment lesson](tutorials/05-assign-building-models.md).

## Editor Build Delivery (2026-09-08)

Windows CI already builds and verifies both hosts in every Win32/x64/ARM64
Debug/Release cell, including T8ditor in Release artifacts. Builds now request the
x64-hosted MSVC tools. The Steam Deck job explicitly builds and packages the separate
Linux `T8ditor` binary alongside `DayScene`, and checks the archive entry. The SteamRT
`--with-editor` flag now selects both build targets; previously it only configured
the editor target. `T850.sh --editor` launches it with the shared Linux setup.

Local shell tests verify target routing, missing-editor rejection, packaging and
launch arguments. These are not Linux compilation/render evidence; GitHub Actions
results must be checked against the pushed `editor_refactor_4` commit. With PR #34
open, validation uses the PR trigger; the temporary branch-push trigger was removed
to avoid duplicate matrices. Master pushes and release tags retain their triggers.
The initial Linux runs stopped before CMake on the discontinued Bullseye security
feeds. The build now retires those entries inside the disposable Sniper SDK while
preserving APT verification and all unrelated feeds. See the
[SteamRT prerequisite notes](platform/steam-deck.md) for the EOL scope and limits.

## Historical Evidence (2026-08-30)

| Gate | Result |
|---|---|
| PR #33 build registration | Passed |
| Windows Win32/x64/ARM64 Debug and Release | Passed, including DayScene and T8ditor |
| Android arm64-v8a and x86_64 Release | Passed in CI |
| Android local development/production Debug | Passed |
| Steam Deck/SteamRT | Passed in CI |
| Gameplay/terrain/atlas self-tests | 43/43 passed |
| Vulkan validation | Zero errors in deterministic Minecraft capture |
| Atlas redesign visual preservation | Old accepted D3D12 versus redesigned D3D12 exact across all 12 render targets |
| Polymorphism refactor visual preservation | D3D12 exact against atlas-only baseline; D3D11/Vulkan/OpenGL variance unchanged |
| Deterministic API captures | D3D11, D3D12, Vulkan, and OpenGL exited 0 with complete nonuniform 1280x720 frame-61 dumps |
| Documentation and source diff | `git diff --check` passed before each pushed change |

Successful full CI run for the backend refactor and ARM64 fix: [GitHub Actions run 33325073153](https://github.com/0Camus0/T850/actions/runs/33325073153).

## Graphics Backend Architecture

Shared application, scene, editor, and diagnostic code does not downcast `BaseDriver` to perform backend work.

- `ImGuiRendererBackend` has D3D11, D3D12, OpenGL, Vulkan, WebGPU and Metal implementations for platform/renderer initialization, frame hooks, draw submission, preview texture IDs, descriptor ownership, Android native-window rebinding where applicable, and shutdown. WebGPU platform viewports remain disabled and T8ditor does not select that backend; on macOS T8ditor runs on Metal (default) or the MoltenVK fallback.
- `ProfilerGpuBackend` has per-API timestamp-query strategies. `Profiler` retains API-neutral CPU timing, scope accounting, and reporting.
- `BaseDriver` virtual capabilities own API tags, shader dialect, UV origin, deferred-rendering support, render-target mip support, pre-present overlays, late-present sources, and native-surface suspend/resume.
- API switches remain at composition boundaries only: driver/backend factories, configuration parsing, API selection UI, and benchmark scheduling.

Profiler accounting remediation is implemented locally: nested scope tokens,
separate CPU/GPU sample counts, reset generations and inclusive tree reporting
have deterministic shared regression tests. R1 completion and remaining
validation blockers are tracked in the
[ordered remediation plan](rendering/webgpu-compute-remediation-plan.md#r1-fix-profiler-scope-accounting-and-remove-the-vulkan-leak);
this does not mark the low-overhead profiling workstream complete.

R2 shared render-target/capability validation is implemented locally, including
strict format parsing, graph preflight/rollback and named comparison-sampler
load rejection. Focused tests pass; the all-scenes gate remains blocked by
Vulkan teardown diagnostics and Minecraft overlay incompatibility. See the
[R2 completion record](rendering/webgpu-compute-remediation-plan.md#r2-reconcile-strict-versus-lenient-backend-behavior)
for exact passing and unpassed gates.

WebGPU follow-up on 2026-09-21 enables native launcher and benchmark routing for
x64/ARM64, adds strict WGSL to both launchers and their precompile queue, and
keeps T8ditor explicitly outside the WebGPU scope. Confirmed native/browser
device loss now receives a configurable bounded framework-owned recreation
budget (three consecutive attempts by default); native single-loss recovery and
repeated-loss exhaustion tests pass. Browser repeated-loss and long-run leak
equivalence remain open in R20.

Profiling workstream R4-R8 and R21 now has committed implementation: registered
IDs, worker publication, upload matrices, phase/work aggregates, CPU-only and
compile-out modes, completion-qualified D3D12/Vulkan/Dawn timestamps, pass-level
capture, no-present throughput, matched x64/ARM64 CPU matrices, x64 shader
preparation timing, and integrated reporting. Full repeated Release captures are
retained. The shader matrix is diagnostic evidence from a hashed dirty-tree
binary and must be rerun from a clean committed worktree before release use.
Remaining GPU timestamp acceptance is limited to perturbation/external
correlation and pending-callback/device-loss stress. See
[diagnostics](debug/diagnostics.md#cpu-profiling-workstream) and the
[profiling workflow](rendering/gpu-performance-profiling-workflow.md).

## Texture Atlas and Materials

`BaseDriver::CreateTextureFromMemory(key, ...)` registers memory-backed textures in the same owned texture registry as file resources. `TextureAtlas` is immutable metadata over a stable managed texture ID and supports rectangular images/tiles, exact grid validation, content identity, and half-texel UV regions.

`TextureAtlasDesc::pixelationFactor` is explicit. The Framework default preserves source detail; Minecraft authors `atlas_pixelation_factor: 2` to preserve its accepted pixel-art appearance.

`MaterialAssetCache::AcquireTextureVariant()` creates an immutable cached variant. Callers must not mutate texture pointers or IDs on an acquired material.

## Gameplay and Terrain

Gameplay v1 includes schema v2, stable IDs, fixed tick, component lifecycle, event/state systems, player/AI control, Jolt queries, navigation facade, groups, health/weapons, runtime DevGui, telemetry, editor authoring, validation, undo snapshots, and self-tests.

The generic `VoxelScene` remains a generated finite streamed terrain reference. Minecraft is a separate authored block-world integration using the Framework atlas, async chunk generation/remeshing, voxel-native A* navigation, collision-authoritative mob locomotion, gameplay HUD, and render graph. Recast remains an optional Minecraft diagnostic overlay and the production navigation path for mesh scenes.

## Build and Release State

- Windows primary toolchain: Visual Studio 2022/MSBuild/v143.
- Android, Steam Deck, macOS and iOS: CMake through platform wrappers
  (`BuildAndroid.bat`/Gradle, Steam Deck scripts, `T850/scripts/macos/*.sh`,
  `T850/scripts/ios/*.sh`).
- GitHub Actions: registration gate; Windows Win32/x64/ARM64 Debug+Release; Android arm64-v8a/x86_64; SteamRT; cloud-backed Emscripten/WebGPU; native x64/ARM64 Edge tests; `macos` (Release DayScene + T8ditor, 78 self-tests, shader audits, package verify); `ios` (Simulator + device Release bundles and smoke test); tagged-release packaging.
- `v*` tags package Windows ZIPs, signed Android APKs, Steam Deck tarball, standalone browser ZIP, macOS arm64 zip, iOS Simulator zip, unsigned iOS device zip, launcher and checksums into a GitHub Release. Windows ZIPs embed the validated browser runtime.

Use:

- [Windows build and run](development/windows-build-and-run.md)
- [Android build and deployment](platform/android.md)
- [Steam Deck build and deployment](platform/steam-deck.md)
- [macOS build and run](platform/macos.md)
- [iOS build and run](platform/ios.md)
- [Verification gates](testing/verification.md)

## Remaining Engineering Work

1. Add Markdown-link and command-snippet validation to CI (the local `T850/scripts/validation/check_doc_links.py` validates relative links in `documentation/`; command snippets are not checked).
2. Add GPU-equipped retained visual reports as CI artifacts.
3. Create reviewed 100/1,000-entity Release benchmark scenes and measure budgets.
4. Expand headless success-path physics/navigation/editor save-reload tests.
5. Add installed-package launch smoke tests on equipped Android and Steam Deck hardware; assembled archives are now structurally inspected before tagged publication.
6. Add shader-cache operation tooling; render-graph attachment lifetime and explicit-initialization validation are implemented.
7. Add named atlas-region descriptors and mip-safe edge extrusion for filtered atlases.
8. Add voxel sunlight/emissive propagation, ambient occlusion, fluid simulation, and transparent sorting when required.
9. Add asynchronous chunk collision cooking, hierarchical voxel path regions for large crowds, LOD, indirect drawing, and floating origin based on measured project needs.
10. Add hot reload, cross-scene persistence, or granular editor commands only when a project requires them.
11. Add precompiled MSL / `MTLBinaryArchive` persistence for the native Metal backend (MSL is compiled at pipeline creation today); exercise T8ditor interactive editing and hosted viewports on Metal unattended; record a physical iPhone/iPad run.

## Known Limits

- Heavy Q3 Vulkan scenes need more VRAM than the 2 GiB audit GPU for every retained visual case.
- Nexus visual cases require models not present in the public runtime manifest.
- Runtime telemetry flushes on normal shutdown; direct process termination can lose output.
- Android device install/launch and on-device performance still require equipped hardware evidence even though local and CI builds pass.
- Steam Deck runtime performance still requires device evidence even though SteamRT CI builds pass.
- T850-owned config, scene, render-graph and compute-manifest readers reject unknown keys; glTF extensions and opaque component payloads remain permissive.
- Minecraft water currently uses a static authored atlas frame; animated fluids and simulation are not implemented.
- Generic `VoxelScene` still uses a generated atlas; Minecraft demonstrates the production file-backed atlas path.
- Native Metal is arm64 Apple Silicon only; x86_64 macOS is not configured. Static sampled textures upload through private storage with a batched staging blit; MSL is compiled by the Metal runtime compiler at pipeline creation (no precompiled MSL / `MTLBinaryArchive` yet). `--benchmarkMatrix` maps D3D11/D3D12 requests to the Vulkan fallback on macOS, not Metal. A normal macOS window is clamped to the visible screen; `--offscreen` creates a hidden window at the exact requested size. GPU timestamp profiling on Metal is opt-in (`T850_ENABLE_GPU_PROFILING=1`) and has not been run on iOS.
- iOS builds `DayScene` only (no T8ditor), minimum iOS 17.0, translator-free native Metal; `--shaderFlow spirv` is rejected there. The app bundle copies every asset directory (about 1.7 GB on the current tree) and has no cloud downloader. The Simulator has run scenes 0–8 without errors on the iPhone 17 Simulator; no physical iPhone or iPad has been tested, and the device zip is ad-hoc signed and needs re-signing before install.
- Backyard 8's Steam Deck quality levels (`quality`, `balanced`, `fast`; default `quality`; `full` = desktop base) apply only when a Steam Deck is detected unless `T850_BACKYARD8_FORCE_DECK=1` forces them. The sorted-by-cell PBF solver path requires the device's compute limits to cover all fourteen sorted kernels; devices below them (for example a GL device with 8 storage-buffer binding points) run the fixed-capacity grid path. Scene 8's reference gate is `scripts/validation/backyard8_regression.py`, not the Vulkan cross-backend captures used by scenes 0–7.

## Related Documents

- [Documentation index](README.md)
- [Main architecture](architecture/main-architecture.md)
- [Dependency map](dependency-map.md)
- [Texture and IBL resources](rendering/textures-and-ibl.md)
- [FrameworkImGui](editor/imgui-system.md)
- [Diagnostics](debug/diagnostics.md)
- [Mutable voxel terrain](terrain/voxel-terrain.md)
- [Visual regression](debug/visual-regression.md)
- [macOS build and run](platform/macos.md)
- [iOS build and run](platform/ios.md)
- [CI and release packaging](development/ci.md)
- [Backyard 8 fluid rendering](scenes/backyard8-screen-space-fluid.md)
