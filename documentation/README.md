# T850 Engine Documentation

Status: full documentation and skill audit updated on 2026-12-31 (previous audit 2026-09-26).

This tree documents the current T850 rendering/game engine, runtime hosts, editor, build/deploy workflows, diagnostics, and acceptance gates. Superseded documents are removed and remain available through Git history. Every documentation page (apart from this index) and every workspace skill is listed below; `.github/skills/` is also linked as `.opencode/skills` and `.claude/skills`.

## Start Here

| Need | Read |
|---|---|
| learn terrain and RTS blockout authoring step by step | [Editor tutorials](tutorials/README.md) |
| current implementation and verified gates | [Current status](current-status-and-roadmap.md) |
| first Windows setup/build/run | [Windows setup, build, and run](development/windows-build-and-run.md) |
| CLI/config fields | [Runtime configuration](development/runtime-configuration.md) |
| choose Sandbox/Day/Q3/Ragdoll/SceneTemplate/VoxelScene/Minecraft/Backyard/Backyard8 | [Runtime hosts](runtime/runtime-hosts.md) |
| tests and merge/release gates | [Verification](testing/verification.md) |
| make or compare image dumps | [Visual regression](debug/visual-regression.md) |
| Android build/install/deploy | [Android](platform/android.md) |
| Steam Deck build/run/package/deploy | [Steam Deck](platform/steam-deck.md) |
| macOS build/run (native Metal, MoltenVK fallback) | [macOS](platform/macos.md) |
| iOS build (native Metal, translator-free app bundle) | [iOS](platform/ios.md) |
| build, run and test T850 on macOS arm64 | [T850 macOS build/run skill](../.github/skills/t850-macos-build-run/SKILL.md) |
| build, run and test T850 on iOS and Simulator | [T850 iOS build/run skill](../.github/skills/t850-ios-build-run/SKILL.md) |
| native Metal backend procedure (build/run, flows, validation, frames in flight, readback) | [T850 Metal backend skill](../.github/skills/t850-metal-backend/SKILL.md) |
| add or change a Metal shader and its HLSL/GLSL twins | [T850 Metal shaders skill](../.github/skills/t850-metal-shaders/SKILL.md) |
| make, check or publish macOS/iOS packages | [T850 Apple release skill](../.github/skills/t850-apple-release/SKILL.md) |
| measure frame time or GPU time on a Mac or Simulator | [T850 Apple performance skill](../.github/skills/t850-apple-performance/SKILL.md) |
| CI jobs, release packaging and runner pins | [CI and release packaging](development/ci.md) |
| find a subsystem owner | [Dependency map](dependency-map.md) |
| all workspace skills | [Skills](#skills) |
| local-agent workflow | [T850 engine router](../.github/skills/t850-engine/SKILL.md) |
| build/run/test skill | [T850 build/run skill](../.github/skills/t850-build-run/SKILL.md) |
| native crash/CDB and macOS/iOS crash-helper skill | [T850 crash-debugging skill](../.github/skills/t850-crash-debugging/SKILL.md) |
| voxel terrain/streaming skill | [T850 voxel-terrain skill](../.github/skills/t850-voxel-terrain/SKILL.md) |
| image dump/compare skill | [T850 visual regression skill](../.github/skills/t850-visual-regression/SKILL.md) |
| platform deploy/package skill | [T850 platform deploy skill](../.github/skills/t850-platform-deploy/SKILL.md) |
| error message triage skill | [T850 error-triage skill](../.github/skills/t850-error-triage/SKILL.md) |
| pre-commit and review skill | [T850 change self-check skill](../.github/skills/t850-change-self-check/SKILL.md) |
| remote Windows host skill | [T850 Windows remote-host skill](../.github/skills/t850-windows-remote-host/SKILL.md) |

## Skills

| Skill | Use |
|---|---|
| [t850-api-frame-comparison](../.github/skills/t850-api-frame-comparison/SKILL.md) | Dump and compare the same frame on D3D11, D3D12, Vulkan, OpenGL and WebGPU; diagnose visual mismatches. |
| [t850-arm64-gpu-benchmark](../.github/skills/t850-arm64-gpu-benchmark/SKILL.md) | Measure Windows x64/ARM64 GPU performance, D3D12/Dawn/Edge WebGPU, raster versus compute. |
| [t850-build-run](../.github/skills/t850-build-run/SKILL.md) | Windows setup, build, run, self-tests, assets, launcher and T8ditor smoke tests. |
| [t850-change-self-check](../.github/skills/t850-change-self-check/SKILL.md) | Pre-commit and review gates: `check_change.py`, per-path checks, claims and repository rules. |
| [t850-compute-kernel](../.github/skills/t850-compute-kernel/SKILL.md) | Add or change compute kernels, `compute_kernels.json`, compute passes and GL twins. |
| [t850-crash-debugging](../.github/skills/t850-crash-debugging/SKILL.md) | Native crash stacks, dumps, unattended CDB runs, macOS/iOS Simulator crash helper. |
| [t850-deck-performance](../.github/skills/t850-deck-performance/SKILL.md) | Build, deploy, run and profile T850 on Steam Deck with PresentMon. |
| [t850-editor-extensions](../.github/skills/t850-editor-extensions/SKILL.md) | Embed T8ditorCore and add static panels, commands, inspectors and validators. |
| [t850-engine](../.github/skills/t850-engine/SKILL.md) | Router for engine work and workflow selection. |
| [t850-error-triage](../.github/skills/t850-error-triage/SKILL.md) | Trace an `[ERROR]`, compute fallback, Dawn/MSBuild or link failure, or native exit code to its cause. |
| [t850-github-ci-validation](../.github/skills/t850-github-ci-validation/SKILL.md) | Monitor PR/push CI, verify head SHA checks, diagnose and rerun infrastructure failures. |
| [t850-gpu-resource-lifetime](../.github/skills/t850-gpu-resource-lifetime/SKILL.md) | D3D12/Vulkan/D3D11/OpenGL resource creation, uploads, fences, swapchains and lifetime bugs. |
| [t850-local-build-validation](../.github/skills/t850-local-build-validation/SKILL.md) | Local Windows build matrix, source registration, self-tests, Android ABIs and Deck checks. |
| [t850-metal-backend](../.github/skills/t850-metal-backend/SKILL.md) | macOS/iOS native Metal backend internals, `--api`/`--shaderFlow` choices, validation and readback. |
| [t850-platform-deploy](../.github/skills/t850-platform-deploy/SKILL.md) | Build, sign, install, deploy, package or publish Android, Steam Deck, Linux/SteamRT and Windows releases. |
| [t850-profiling](../.github/skills/t850-profiling/SKILL.md) | CPU scopes, telemetry counters, upload instrumentation, GPU timestamps and external tools. |
| [t850-scene-runtime-controls](../.github/skills/t850-scene-runtime-controls/SKILL.md) | Runtime ImGui controls, scene JSON settings, profiles, live quality changes and streaming controls. |
| [t850-visual-regression](../.github/skills/t850-visual-regression/SKILL.md) | Screenshots, frame dumps, baselines, PPM comparison and cross-backend image checks. |
| [t850-voxel-terrain](../.github/skills/t850-voxel-terrain/SKILL.md) | Voxel terrain, mutable meshes, block edits, greedy meshing, streaming, collision and persistence. |
| [t850-windows-remote-host](../.github/skills/t850-windows-remote-host/SKILL.md) | Drive Windows builds, runs and parity checks over SSH from Linux with `windows_parity.py`. |
| [t850-macos-build-run](../.github/skills/t850-macos-build-run/SKILL.md) | macOS arm64 toolchain, builds, Metal/MoltenVK runs, shader flows, self-tests and scene 8. |
| [t850-ios-build-run](../.github/skills/t850-ios-build-run/SKILL.md) | iOS Simulator build/install/start/dumps/rotation/smoke and device build/signing on iPhone 17. |
| [t850-metal-shaders](../.github/skills/t850-metal-shaders/SKILL.md) | HLSL/GLSL/Metal twins, target shaders, threadgroups and shader-flow gates. |
| [t850-apple-release](../.github/skills/t850-apple-release/SKILL.md) | macOS/iOS zip packages, verification, CI Apple jobs, signing, Gatekeeper and notarisation. |
| [t850-apple-performance](../.github/skills/t850-apple-performance/SKILL.md) | Frame/GPU time on Mac and Simulator, frames in flight, Metal versus translated shaders, Instruments. |

## Operations

| Area | Document | Status |
|---|---|---|
| Windows setup/build/run/release packaging | [development/windows-build-and-run.md](development/windows-build-and-run.md) | Five-runtime-API scope refreshed 2026-09-26 |
| Cross-platform build and compile-time assessment | [development/compile-time-assessment-2026-09-28.md](development/compile-time-assessment-2026-09-28.md) | Final platform matrix and measured compile bottlenecks on 2026-09-28 |
| Tag-time release verification, 2026-11-12 | [development/release-verification-2026-11-12.md](development/release-verification-2026-11-12.md) | Dated Windows/Linux tag-pipeline run; seven release assets at that date; macOS and iOS packages were added later |
| Runtime JSON and CLI | [development/runtime-configuration.md](development/runtime-configuration.md) | Strict config/recovery fields verified 2026-09-26 |
| Cloud models/textures | [development/cloud-assets.md](development/cloud-assets.md) | Verified 2026-08-19 |
| Verification, CI, self-tests, smoke gates | [testing/verification.md](testing/verification.md) | Current 78-test and release-package gates verified 2026-09-26 |
| Raw dumps and visual baselines | [debug/visual-regression.md](debug/visual-regression.md) | Verified 2026-08-19 |
| Android | [platform/android.md](platform/android.md) | Build/package contract audited 2026-09-26; tested on a phone (Adreno 840) and a tablet (Mali-G720); CI builds arm64-v8a and x86_64 APKs |
| Steam Deck | [platform/steam-deck.md](platform/steam-deck.md) | Package contract audited 2026-09-26; Steam Deck OLED completed the SteamRT Release build and 78/78 wrapper self-tests on 2026-09-28; Backyard water runs in real time |
| macOS (native Metal default, Vulkan/MoltenVK fallback) | [platform/macos.md](platform/macos.md) | Verified 2026-12-29: scenes 0–8 on Metal, 78/78 self-tests, compute/fluid/backyard/backyard8 regressions, T8ditor dump, variant benchmark; re-verified 2026-12-30 after native-only/iOS wiring; 2026-12-31 MoltenVK scene 8 verified (shared SPIR-V type-name rename; 0 errors, backyard8 regression passes) plus unattended background behavior; 2026-12-31 audit rebuilt Release, re-ran 78 self-tests and Metal/MoltenVK scene 5 dumps |
| iOS (native Metal, translator-free bundle) | [platform/ios.md](platform/ios.md) | Cross-compiled and bundle-verified 2026-12-30 (device + simulator, no Vulkan/glslang/SPIRV-Cross symbols, signed); iPhone 17e Simulator scenes 0, 1 and 4 draw undistorted; iPhone 17 Simulator scenes 0–8 all ran without errors on 2026-12-31 (Metal, self-tests included; scene 0 also landscape and rotated while running); 2026-12-31 audit rebuilt both Release apps and ran scene 4 and scene 8 dumps on the iPhone 17 Simulator; no physical iPhone or iPad tested |
| Browser/WebGPU deployment | [platform/browser.md](platform/browser.md) | Scene catalog has eight scenes (0–7); current packaged browser/runtime state and historical releases |
| Runtime host selection | [runtime/runtime-hosts.md](runtime/runtime-hosts.md) | Nine hosts (scenes 0–8) including Backyard8Scene; updated through 2026-12-31 with scene 8 and the macOS/iOS hosts |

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
| Future WebGPU platform ports | [rendering/webgpu-platform-gaps.md](rendering/webgpu-platform-gaps.md) | Windows remains Dawn/D3D12; Android/Deck remain native Vulkan; Apple platforms use native Metal |
| Cross-backend compute shaders, manifest registry and 3D dispatch | [rendering/compute-shader-implementation.md](rendering/compute-shader-implementation.md) | Implementation verified 2026-09-26; multi-slice hardware gate pending |
| Reproducible Windows GPU/ETW profiling workflow | [rendering/gpu-performance-profiling-workflow.md](rendering/gpu-performance-profiling-workflow.md) | Verified x64/ARM64 2026-09-22 |
| Opt-in D3D12/Vulkan/WebGPU/Metal GPU timestamp profiling | [rendering/gpu-timestamp-profiling.md](rendering/gpu-timestamp-profiling.md) | D3D12/Vulkan/WebGPU verified 2026-09-22; Metal backend added 2026-12-30 (iOS profiling not yet run) |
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
| Backyard scene and GPU pool water simulation | [scenes/backyard-water-simulation.md](scenes/backyard-water-simulation.md) | Full solver on D3D11, D3D12, Vulkan, OpenGL 4.3, WebGPU and native Metal (macOS/iOS); runs in real time on the Steam Deck OLED and the Galaxy Tab S9; 13 headless gates; dated verification 2026-11-05, Metal runs recorded 2026-12-31 |
| Backyard water: remaining work and implementation directions | [scenes/backyard-water-remaining-work.md](scenes/backyard-water-remaining-work.md) | 31 tasks (W-01..W-31) with a status table in section 0; W-01..W-31 resolved except W-07 (solid fraction, not needed for the PR) and W-16 (documentation spot-check, item F) |
| Backyard water: staged execution plan | [scenes/backyard-water-staged-plan.md](scenes/backyard-water-staged-plan.md) | Section 0 is the current brief and item table (A-K: GL port, Steam Deck, browser, Android, launcher, real-time substeps, wind); section 4 is the stage and review log |
| Backyard water: session record 2026-10-31 | [scenes/backyard-water-session-2026-10-31b.md](scenes/backyard-water-session-2026-10-31b.md) | W-26, W-06 steps 3–4, W-07 analysis; read with the staged plan's 2026-11-01 review, which corrects its W-06 claims |
| Backyard scene 8: PBF particle fluid and renderer investigation | [scenes/backyard8-particle-fluid-investigation.md](scenes/backyard8-particle-fluid-investigation.md) | Phase 0, Phase 1, R4, D3D12 root-signature budget, structured-buffer strides, GL twins and build filters implemented; 2026-11-08: GL image-origin fixed, screen-space renderer moved to F32 scatter depth + Gaussian smoothing + corrected normals/compositing (Vulkan, D3D12 and GL frame-24 parity; Proton D3D11 colour mismatch is the Wine compiler), config-driven panel; R5 and a native Windows driver run remain |
| Backyard scene 8: screen-space fluid and the curvature-flow paper | [scenes/backyard8-screen-space-fluid.md](scenes/backyard8-screen-space-fluid.md) | Gap analysis against van der Laan et al. 2009; current pipeline is clear/scatter/resolve with F32 depth, edge-aware a-trous smoothing, Snell refraction, screen-space reflection, spray and a runtime switch to the particle renderer (blended water, lit spheres as a debug style) (2026-11-09, Vulkan); remaining gaps (exact curvature flow, half-res, Perlin foam, cubemap reflection) |
| Backyard scene 8: diagnosis and fix plan | [scenes/diagnosis.md](scenes/diagnosis.md) | Corrects the investigation record: transposed splat projection, inverted falloff, raster-mode gate, D3D12/D3D11/GL blockers, solver collapse; phased fix plan with acceptance checks; Vulkan evidence 2026-11-07, Windows backends not yet reproduced |
| Backyard scene 8: diagnosis 2 (screen space, GL, remaining difficulty) | [scenes/diagnosis-2.md](scenes/diagnosis-2.md) | 2026-11-08 sequel; partly superseded by diagnosis 3 (D3D12 works, the depth pass stores a minimum, the normal formula and D3D11 compiler claims are corrected) |
| Backyard scene 8: diagnosis 3 (SSFR review and implementation plan) | [scenes/diagnosis-3.md](scenes/diagnosis-3.md) | 2026-11-08 current plan: D3D11 root causes (`Sample` in `cs_5_0` natively; Wine's HLSL compiler under Proton), D3D12 parity with Vulkan, normal sign errors, half-precision depth, thickness over-count, scene-depth bias, gather cost; target SSFR pipeline (scatter, F32 depth, curvature flow with the correct sign, graphics shade with IBL, half resolution) and phased plan |
| Backyard scene 8: diagnosis 3 implementation status | [scenes/diagnosis-3-implementation.md](scenes/diagnosis-3-implementation.md) | Implemented 2026-11-08: clear/scatter/resolve with F32 depth, 2-pass Gaussian baseline, corrected normals/refraction/composite, runtime pass gating; Vulkan/D3D12/GL frame-24 parity, normal quadrant 100%, self-test 78 PASS; exact curvature flow, half-res, IBL, foam and spray remain |
| Backyard scene 8: fluid rendering fixes and D3D11/D3D12 port | [scenes/backyard8-fluid-render-d3d-port.md](scenes/backyard8-fluid-render-d3d-port.md) | 2026-11-09, Vulkan verified: what was still wrong after diagnosis 3, the fixes (a-trous smoothing, refraction/reflection, alpha, spray, particle renderer drawing blended water with a lit-spheres debug style, relaxed solver seed), kernel ABI, pass gating, and the D3D12/D3D11 port and verification protocol with Vulkan reference numbers; D3D/GL not yet run |
| Backyard scene 8: work summary and next steps | [scenes/backyard8-fluid-summary-and-next-steps.md](scenes/backyard8-fluid-summary-and-next-steps.md) | 2026-11-09 session record: renderer fixes, particle water style, relaxed seed, resting-pool start at scene 7's level (29,880 particles), real-time Dev GUI, 4K dispatch fix, Linux window placement; verification results, prioritised next fixes and how to reproduce the measurements |
| Backyard scene 8: session record 2026-11-10 | [scenes/backyard8-session-2026-11-10.md](scenes/backyard8-session-2026-11-10.md) | Dated record: solver fixes, native Windows D3D12/D3D11/GL verification, 2x6 solver experiment, cleanup items and regression gate; partly superseded by the screen-space realism and whitewater records |
| Backyard scene 8: screen-space water realism fixes | [scenes/backyard8-ssfr-realism.md](scenes/backyard8-ssfr-realism.md) | 2026-11-10, Vulkan verified: invisible solver wall from `freeboard` (domes over the coping), isotropic spheres replaced by Yu–Turk anisotropic ellipsoids, plane-aware smoothing, shade rewrite (water column, caustics, ripples, glossy SSR with off-frame continuation, refraction lookup fixes), settled droplets hidden; per-start level gate (water start −0.170 m), GPU cost, Windows verification commands |
| Backyard scene 8: whitewater, environment reflections and G-buffer water lighting | [scenes/backyard8-ssfr-whitewater.md](scenes/backyard8-ssfr-whitewater.md) | 2026-11-10, Vulkan verified: the checkpoint `f424caf` + tuning `31f0fc2` + wet-deck rework `197efd3` + hidden-surface refraction `3399fc6` (Ihmsen 2012 foam/aeration, secondary spray/foam/bubble pool, wet deck, environment-cube reflections, G-buffer sun and caustics under water, half-resolution splat with depth-aware upsample), the new config keys and debug views 7-9, cost and gate results with the `screen-space` reference re-freeze; D3D12/D3D11/GL not run |
| Backyard scene 8: whitewater work orders | [scenes/backyard8-whitewater-work-orders.md](scenes/backyard8-whitewater-work-orders.md) | Work orders for the whitewater work; companion to the whitewater record |
| Backyard scene 8: surfel splatting for the particle renderer | [scenes/backyard8-particle-surfels.md](scenes/backyard8-particle-surfels.md) | 2026-11-11, Vulkan verified: the particle water style now runs the screen-space pipeline with surfel front-layer reconstruction (per-particle disc axis, 13-tap normal gather, `FluidNormal` target, `surfelBand`/`surfelSharpness`/`surfelSmoothing` keys), feeding the existing water shade at Mode 2; gate PASS on HEAD; D3D11/D3D12/GL not run |
| Backyard scene 8: surfel splatting work orders | [scenes/backyard8-surfel-work-orders.md](scenes/backyard8-surfel-work-orders.md) | Work orders for the surfel particle renderer; companion to the surfel record |
| Backyard scene 8: 4K performance (WO-P0 through WO-P4) | [scenes/backyard8-perf4k.md](scenes/backyard8-perf4k.md) | 2026-11-11: the 4K GPU-sharing root cause (qwen-local on the same GPU: 144 → 46 fps), the per-pass and real-time before/after measurements, the `thicknessDownsample` setting, `backyard8_perf.py` usage, the point-light upload fix, and the remaining costs |
| Backyard scene 8: 4K performance work orders | [scenes/backyard8-perf4k-work-orders.md](scenes/backyard8-perf4k-work-orders.md) | Work orders WO-P0..P4; companion to the 4K performance record |
| Backyard scene 8: Windows port and parity work orders | [scenes/backyard8-windows-port-work-orders.md](scenes/backyard8-windows-port-work-orders.md) | Dated Windows port/parity work orders for D3D12, D3D11 and GL |

## Tutorials

| Material | Topic |
|---|---|
| [Editor tutorials](tutorials/README.md) | Index and learning path for the hands-on authoring series |
| [1. Choose a Grid and Scale](tutorials/01-grid-and-scale.md) | Grid choice, cell size and scale |
| [2. Create RTS Terrain](tutorials/02-create-rts-terrain.md) | Flat and heightmap terrain authoring |
| [3. Place Blockout Buildings](tutorials/03-place-buildings.md) | Footprints, occupancy and colored blockouts |
| [4. Test and Iterate](tutorials/04-test-and-iterate.md) | Navigation, physics, save/reload and Play |
| [5. Assign Building Models](tutorials/05-assign-building-models.md) | Fitted model visuals, parts and animations |
| [Tutorial image maintenance](tutorials/images/README.md) | Capture regeneration notes |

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
