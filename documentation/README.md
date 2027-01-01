# T850 Engine Documentation

Status: full documentation and skill audit completed on 2026-09-26.

This tree documents the current T850 rendering/game engine, runtime hosts, editor, build/deploy workflows, diagnostics, and acceptance gates. Superseded documents are removed and remain available through Git history.

## Start Here

| Need | Read |
|---|---|
| learn terrain and RTS blockout authoring step by step | [Editor tutorials](tutorials/README.md) |
| current implementation and verified gates | [Current status](current-status-and-roadmap.md) |
| first Windows setup/build/run | [Windows setup, build, and run](development/windows-build-and-run.md) |
| CLI/config fields | [Runtime configuration](development/runtime-configuration.md) |
| choose Sandbox/Day/Q3/Ragdoll/SceneTemplate/VoxelScene/Minecraft | [Runtime hosts](runtime/runtime-hosts.md) |
| tests and merge/release gates | [Verification](testing/verification.md) |
| make or compare image dumps | [Visual regression](debug/visual-regression.md) |
| Android build/install/deploy | [Android](platform/android.md) |
| Steam Deck build/run/package/deploy | [Steam Deck](platform/steam-deck.md) |
| macOS build/run (native Metal, MoltenVK fallback) | [macOS](platform/macos.md) |
| iOS build (native Metal, translator-free app bundle) | [iOS](platform/ios.md) |
| native Metal backend procedure (build/run, flows, validation, frames in flight, readback) | [T850 Metal backend skill](../.github/skills/t850-metal-backend/SKILL.md) |
| CI jobs, release packaging and runner pins | [CI and release packaging](development/ci.md) |
| find a subsystem owner | [Dependency map](dependency-map.md) |
| local-agent workflow | [T850 engine router](../.github/skills/t850-engine/SKILL.md) |
| build/run/test skill | [T850 build/run skill](../.github/skills/t850-build-run/SKILL.md) |
| native crash/CDB and macOS/iOS crash-helper skill | [T850 crash-debugging skill](../.github/skills/t850-crash-debugging/SKILL.md) |
| voxel terrain/streaming skill | [T850 voxel-terrain skill](../.github/skills/t850-voxel-terrain/SKILL.md) |
| image dump/compare skill | [T850 visual regression skill](../.github/skills/t850-visual-regression/SKILL.md) |
| platform deploy/package skill | [T850 platform deploy skill](../.github/skills/t850-platform-deploy/SKILL.md) |
| error message triage skill | [T850 error-triage skill](../.github/skills/t850-error-triage/SKILL.md) |
| pre-commit and review skill | [T850 change self-check skill](../.github/skills/t850-change-self-check/SKILL.md) |
| remote Windows host skill | [T850 Windows remote-host skill](../.github/skills/t850-windows-remote-host/SKILL.md) |

## Operations

| Area | Document | Status |
|---|---|---|
| Windows setup/build/run/release packaging | [development/windows-build-and-run.md](development/windows-build-and-run.md) | Five-runtime-API scope refreshed 2026-09-26 |
| Cross-platform build and compile-time assessment | [development/compile-time-assessment-2026-09-28.md](development/compile-time-assessment-2026-09-28.md) | Final platform matrix and measured compile bottlenecks on 2026-09-28 |
| Runtime JSON and CLI | [development/runtime-configuration.md](development/runtime-configuration.md) | Strict config/recovery fields verified 2026-09-26 |
| Cloud models/textures | [development/cloud-assets.md](development/cloud-assets.md) | Verified 2026-08-19 |
| Verification, CI, self-tests, smoke gates | [testing/verification.md](testing/verification.md) | Current 78-test and release-package gates verified 2026-09-26 |
| Raw dumps and visual baselines | [debug/visual-regression.md](debug/visual-regression.md) | Verified 2026-08-19 |
| Android | [platform/android.md](platform/android.md) | Build/package contract audited 2026-09-26; device runtime still required |
| Steam Deck | [platform/steam-deck.md](platform/steam-deck.md) | Package contract audited 2026-09-26; device runtime still required |
| macOS (native Metal default, Vulkan/MoltenVK fallback) | [platform/macos.md](platform/macos.md) | Verified 2026-12-29: scenes 0–8 on Metal, 78/78 self-tests, compute/fluid/backyard/backyard8 regressions, T8ditor dump, variant benchmark; re-verified 2026-12-30 after native-only/iOS wiring; 2026-12-31 MoltenVK scene 8 verified (shared SPIR-V type-name rename; 0 errors, backyard8 regression passes) plus unattended background behavior |
| iOS (native Metal, translator-free bundle) | [platform/ios.md](platform/ios.md) | Cross-compiled and bundle-verified 2026-12-30 (device + simulator, no Vulkan/glslang/SPIRV-Cross symbols, signed); iPhone 17e Simulator scenes 0, 1 and 4 draw undistorted; iPhone 17 Simulator scenes 0–8 all ran without errors on 2026-12-31 (Metal, self-tests included; scene 0 also landscape and rotated while running); no physical iPhone or iPad tested |
| Browser/WebGPU deployment | [platform/browser.md](platform/browser.md) | Current packaged browser/runtime state and historical releases |
| Runtime host selection | [runtime/runtime-hosts.md](runtime/runtime-hosts.md) | Seven hosts verified 2026-09-26 |

## Architecture and Shared Systems

| Area | Document | Status |
|---|---|---|
| Main architecture and ownership | [architecture/main-architecture.md](architecture/main-architecture.md) | Render-thread ownership audited 2026-09-26 |
| Platform event loops/windows | [architecture/platform-event-loop.md](architecture/platform-event-loop.md) | Bounded WebGPU recovery audited 2026-09-26 |
| Resource lookup/cache paths | [architecture/resource-locator.md](architecture/resource-locator.md) | Compute-manifest packaging audited 2026-09-26 |
| Input/controllers/camera profiles | [input/camera-and-controls.md](input/camera-and-controls.md) | Verified 2026-08-19 |
| FrameworkImGui/runtime UI | [editor/imgui-system.md](editor/imgui-system.md) | Verified 2026-08-30 |
| Diagnostics/telemetry/profiler/dumps | [debug/diagnostics.md](debug/diagnostics.md) | Recovery/cache diagnostics audited 2026-09-26 |
| Cross-system dependencies | [dependency-map.md](dependency-map.md) | Compute and animation flows refreshed 2026-09-26 |

## Rendering and Assets

| Area | Document | Status |
|---|---|---|
| Geometry/glTF/.x loading | [geometry/loading-geometry.md](geometry/loading-geometry.md) | Animation ownership refreshed 2026-09-26 |
| Shader keys/cache/reflection/PSOs | [rendering/shader-management.md](rendering/shader-management.md) | Program-cache affinity and compute manifest refreshed 2026-09-26 |
| Current WebGPU architecture and support boundary | [rendering/proposal-webgpu.md](rendering/proposal-webgpu.md) | Bounded recovery status refreshed 2026-09-26 |
| WebGPU implementation/runtime handoff | [rendering/webgpu-runtime-summary.md](rendering/webgpu-runtime-summary.md) | Runtime, compute, profiling and recovery state refreshed 2026-09-26 |
| WebGPU port lessons | [rendering/webgpu-port-lessons.html](rendering/webgpu-port-lessons.html) | Narrative architecture/performance reference refreshed 2026-09-26 |
| Proposed Dawn D3D12 native pipeline persistence | [rendering/dawn-d3d12-native-pipeline-cache-proposal.md](rendering/dawn-d3d12-native-pipeline-cache-proposal.md) | PipelineLibrary/ShaderCacheSession design verified against Dawn and T850 source 2026-09-28 |
| Future WebGPU platform ports | [rendering/webgpu-platform-gaps.md](rendering/webgpu-platform-gaps.md) | Windows remains Dawn/D3D12; Android/Deck remain native Vulkan |
| Cross-backend compute shaders, manifest registry and 3D dispatch | [rendering/compute-shader-implementation.md](rendering/compute-shader-implementation.md) | Implementation verified 2026-09-26; multi-slice hardware gate pending |
| Reproducible Windows GPU/ETW profiling workflow | [rendering/gpu-performance-profiling-workflow.md](rendering/gpu-performance-profiling-workflow.md) | Verified x64/ARM64 2026-09-22 |
| Opt-in D3D12/Vulkan/WebGPU GPU timestamp profiling | [rendering/gpu-timestamp-profiling.md](rendering/gpu-timestamp-profiling.md) | Whole-frame and pass-level implementation verified 2026-09-22 |
| WebGPU/compute/browser remediation backlog | [rendering/webgpu-compute-remediation-plan.md](rendering/webgpu-compute-remediation-plan.md) | R18 complete; R19 implementation complete with hardware gate pending; revised 2026-09-26 |
| JSON render graph | [rendering/render-graph.md](rendering/render-graph.md) | Attachment lifetime/initialization verified 2026-09-26 |
| Device profiles: data-driven per-platform tuning | [rendering/device-profiles.md](rendering/device-profiles.md) | Planned 2026-11-06; Android profile design, no code yet |
| Native Metal backend (macOS + iOS) | [rendering/metal-backend-plan.md](rendering/metal-backend-plan.md) | Implemented 2026-12-29 (phases 0–4 + parity/benchmark), native shaders 2026-12-29, Metal GPU timestamps 2026-12-30, translator-free iOS wiring 2026-12-30; two frames in flight and strict slot-reuse readback delivery 2026-12-30; remaining: MSL precompile (no physical device tested); iPhone 17 Simulator scenes 0–8 verified 2026-12-31 |
| Native Metal shaders | [rendering/metal-shaders.md](rendering/metal-shaders.md) | 2026-12-29: 75 hand-written `.metal` twins, `--shaderFlow auto|metal|spirv` (native first, SPIR-V fallback), audit + strict-metal gates |
| Cascaded shadow maps | [rendering/cascaded-shadow-maps.md](rendering/cascaded-shadow-maps.md) | Five-runtime-API scope refreshed 2026-09-26 |
| Mesh draw path/state tracking | [rendering/geometry-rendering-flow.md](rendering/geometry-rendering-flow.md) | Skinned pre-pass ownership refreshed 2026-09-26 |
| Textures/samplers/IBL/material slots | [rendering/textures-and-ibl.md](rendering/textures-and-ibl.md) | Verified 2026-08-30 |
| Animation/skinning/bone textures | [animation/animation-system.md](animation/animation-system.md) | Graph pre-pass upload verified 2026-09-26 |

## Simulation, Gameplay, Editor, and Scenes

| Area | Document | Status |
|---|---|---|
| Jolt physics/gameplay layers/ragdolls | [physics/jolt-physics.md](physics/jolt-physics.md) | Verified 2026-08-19 |
| Recast/Detour/game navigation | [navigation/navmesh-detour.md](navigation/navmesh-detour.md) | Request cancellation verified 2026-09-26 |
| Game entities/components/control/events | [game/game-entity-system-spec.md](game/game-entity-system-spec.md) | Implemented v1; strict schema/cancellation refreshed 2026-09-26 |
| Mutable voxel terrain/chunk streaming | [terrain/voxel-terrain.md](terrain/voxel-terrain.md) | Implemented reference, verified 2026-08-30 |
| Authored image-based terrain | [terrain/heightmap-terrain.md](terrain/heightmap-terrain.md) | Implemented, verified 2026-09-07 |
| Square-grid placement and colored building blockouts | [terrain/placement-grid.md](terrain/placement-grid.md) | Implemented, verified 2026-09-07 |
| Tagged gameplay regions | [scenes/scene-regions.md](scenes/scene-regions.md) | Implemented, verified 2026-09-07 |
| P0-P14 maintenance contracts | [game/game-entity-system-implementation-prompts.md](game/game-entity-system-implementation-prompts.md) | Executed; reference only |
| T8ditor | [editor/editor-overview.md](editor/editor-overview.md) | Strict scene loading refreshed 2026-09-26; WebGPU intentionally unsupported |
| Embeddable editor/static extensions | [editor/editor-sdk.md](editor/editor-sdk.md) | First implementation, 2026-09-09 |
| Editor/runtime architecture assessment | [editor/architecture-review.md](editor/architecture-review.md) | Review and first extraction, 2026-09-07 |
| `.t8scene` and runtime loading | [scenes/scene-format-and-runtime.md](scenes/scene-format-and-runtime.md) | Strict owned-schema behavior verified 2026-09-26 |
| SceneDescriptor/SceneSetup | [scenes/scene-setup-descriptors.md](scenes/scene-setup-descriptors.md) | Strict descriptor behavior verified 2026-09-26 |
| Backyard scene and GPU pool water simulation | [scenes/backyard-water-simulation.md](scenes/backyard-water-simulation.md) | Full solver on D3D11, D3D12, Vulkan, **OpenGL 4.3** and WebGPU (native and browser); runs in real time on the Steam Deck OLED and the Galaxy Tab S9; 13 headless gates; verified 2026-11-05 |
| Backyard water: remaining work and implementation directions | [scenes/backyard-water-remaining-work.md](scenes/backyard-water-remaining-work.md) | 31 tasks (W-01..W-31) with a status table in section 0; W-01..W-31 resolved except W-07 (solid fraction, not needed for the PR) and W-16 (documentation spot-check, item F) |
| Backyard water: staged execution plan | [scenes/backyard-water-staged-plan.md](scenes/backyard-water-staged-plan.md) | Section 0 is the current brief and item table (A-K: GL port, Steam Deck, browser, Android, launcher, real-time substeps, wind); section 4 is the stage and review log |
| Backyard water: session record 2026-10-31 | [scenes/backyard-water-session-2026-10-31b.md](scenes/backyard-water-session-2026-10-31b.md) | W-26, W-06 steps 3–4, W-07 analysis; read with the staged plan's 2026-11-01 review, which corrects its W-06 claims |
| Backyard scene 8: PBF particle fluid and renderer investigation | [scenes/backyard8-particle-fluid-investigation.md](scenes/backyard8-particle-fluid-investigation.md) | Phase 0, Phase 1, R4, D3D12 root-signature budget, structured-buffer strides, GL twins and build filters implemented; 2026-11-08: GL image-origin fixed, screen-space renderer moved to F32 scatter depth + Gaussian smoothing + corrected normals/compositing (Vulkan, D3D12 and GL frame-24 parity; Proton D3D11 colour mismatch is the Wine compiler), config-driven panel; R5 and a native Windows driver run remain |
| Backyard scene 8: screen-space fluid and the curvature-flow paper | [scenes/backyard8-screen-space-fluid.md](scenes/backyard8-screen-space-fluid.md) | Gap analysis against van der Laan et al. 2009; current pipeline is clear/scatter/resolve with F32 depth, edge-aware a-trous smoothing, Snell refraction, screen-space reflection, spray and a runtime switch to the particle renderer (blended water, lit spheres as a debug style) (2026-11-09, Vulkan); remaining gaps (exact curvature flow, half-res, Perlin foam, cubemap reflection) |
| Backyard scene 8: diagnosis and fix plan | [scenes/diagnosis.md](scenes/diagnosis.md) | Corrects the investigation record: transposed splat projection, inverted falloff, raster-mode gate, D3D12/D3D11/GL blockers, solver collapse; phased fix plan with acceptance checks; Vulkan evidence 2026-11-07, Windows backends not yet reproduced |
| Backyard scene 8: diagnosis 2 (screen space, GL, remaining difficulty) | [scenes/diagnosis-2.md](scenes/diagnosis-2.md) | 2026-11-08 sequel; partly superseded by diagnosis 3 (D3D12 works, the depth pass stores a minimum, the normal formula and D3D11 compiler claims are corrected) |
| Backyard scene 8: diagnosis 3 (SSFR review and implementation plan) | [scenes/diagnosis-3.md](scenes/diagnosis-3.md) | 2026-11-08 current plan: D3D11 `SampleLevel`, normal sign/cross-product, F32 depth, scatter, thickness packing, compositing, splat fallback, phased acceptance checks |
| Backyard scene 8: diagnosis 3 implementation status | [scenes/diagnosis-3-implementation.md](scenes/diagnosis-3-implementation.md) | Implemented 2026-11-08: clear/scatter/resolve with F32 depth, 2-pass Gaussian baseline, corrected normals/refraction/composite, runtime pass gating; Vulkan/D3D12/GL frame-24 parity, normal quadrant 100%, self-test 78 PASS; exact curvature flow, half-res, IBL, foam and spray remain |
| Backyard scene 8: fluid rendering fixes and D3D11/D3D12 port | [scenes/backyard8-fluid-render-d3d-port.md](scenes/backyard8-fluid-render-d3d-port.md) | 2026-11-09, Vulkan verified: what was still wrong after diagnosis 3, the fixes (a-trous smoothing, refraction/reflection, alpha, spray, particle renderer drawing blended water with a lit-spheres debug style, relaxed solver seed), kernel ABI, pass gating, and the D3D12/D3D11 port and verification protocol with Vulkan reference numbers; D3D/GL not yet run |
| Backyard scene 8: work summary and next steps | [scenes/backyard8-fluid-summary-and-next-steps.md](scenes/backyard8-fluid-summary-and-next-steps.md) | 2026-11-09 session record: renderer fixes, particle water style, relaxed seed, resting-pool start at scene 7's level (29,880 particles), real-time Dev GUI, 4K dispatch fix, Linux window placement; verification results, prioritised next fixes and how to reproduce the measurements |
| Backyard scene 8: screen-space water realism fixes | [scenes/backyard8-ssfr-realism.md](scenes/backyard8-ssfr-realism.md) | 2026-11-10, Vulkan verified: invisible solver wall from `freeboard` (domes over the coping), isotropic spheres replaced by Yu–Turk anisotropic ellipsoids, plane-aware smoothing, shade rewrite (water column, caustics, ripples, glossy SSR with off-frame continuation, refraction lookup fixes), settled droplets hidden; per-start level gate (water start −0.170 m), GPU cost, Windows verification commands |
| Backyard scene 8: whitewater, environment reflections and G-buffer water lighting | [scenes/backyard8-ssfr-whitewater.md](scenes/backyard8-ssfr-whitewater.md) | 2026-11-10, Vulkan verified: the checkpoint `f424caf` + tuning `31f0fc2` + wet-deck rework `197efd3` + hidden-surface refraction `3399fc6` (Ihmsen 2012 foam/aeration, secondary spray/foam/bubble pool, wet deck, environment-cube reflections, G-buffer sun and caustics under water, half-resolution splat with depth-aware upsample), the new config keys and debug views 7-9, cost and gate results with the `screen-space` reference re-freeze; D3D12/D3D11/GL not run |
| Backyard scene 8: surfel splatting for the particle renderer | [scenes/backyard8-particle-surfels.md](scenes/backyard8-particle-surfels.md) | 2026-11-11, Vulkan verified: the particle water style now runs the screen-space pipeline with surfel front-layer reconstruction (per-particle disc axis, 13-tap normal gather, `FluidNormal` target, `surfelBand`/`surfelSharpness`/`surfelSmoothing` keys), feeding the existing water shade at Mode 2; gate PASS on HEAD; D3D11/D3D12/GL not run |
| Backyard scene 8: 4K performance (WO-P0 through WO-P4) | [scenes/backyard8-perf4k.md](scenes/backyard8-perf4k.md) | 2026-11-11: the 4K GPU-sharing root cause (qwen-local on the same GPU: 144 → 46 fps), the per-pass and real-time before/after measurements, the `thicknessDownsample` setting, `backyard8_perf.py` usage, the point-light upload fix, and the remaining costs |
| Backyard scene 8: diagnosis 3 (SSFR review and implementation guide) | [scenes/diagnosis-3.md](scenes/diagnosis-3.md) | 2026-11-08: D3D11 root causes (`Sample` in `cs_5_0` natively; Wine's HLSL compiler under Proton), D3D12 parity with Vulkan, normal sign errors, half-precision depth, thickness over-count, scene-depth bias, gather cost; target SSFR pipeline (scatter, F32 depth, curvature flow with the correct sign, graphics shade with IBL, half resolution) and phased plan |

## Governance

| Document | Purpose |
|---|---|
| [current-status-and-roadmap.md](current-status-and-roadmap.md) | implemented state, verification evidence, open work |
| [doc-conventions.md](doc-conventions.md) | writing/freshness requirements |
| [documentation-audit-2026-09-26.md](documentation-audit-2026-09-26.md) | full documentation/skill consistency audit for the current hardening changes |
| [glossary.md](glossary.md) | engine terminology |

## Historical Review Records

These dated documents preserve review context and are not the current status authority:

- [WebGPU branch ownership audit](architecture/webgpu-branch-ownership-audit.md)
- [Compute shader branch review](rendering/compute-shader-branch-review.md)
- [Compute flow assessment, 2026-09-17](rendering/compute-flow-assessment-2026-09-17.md)

## Small-Model Reading Rule

Do not load every document. Use this sequence:

1. read [Current status](current-status-and-roadmap.md);
2. read one operational guide or one subsystem owner document;
3. inspect the exact script/function named there;
4. execute the smallest listed gate;
5. update the owning document if behavior changed.

Do not infer current status from implementation prompts; they are completed maintenance contracts.

## Documentation Contract

A current guide must state:

- working directory;
- exact command and prerequisites;
- expected output/artifact;
- success and failure conditions;
- ownership/lifetime or phase when relevant;
- what is implemented versus optional/planned;
- related documents.

See [Documentation conventions](doc-conventions.md). Current implementation, verified gates, and remaining work are maintained in [Current status](current-status-and-roadmap.md).
