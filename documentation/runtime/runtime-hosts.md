# Runtime Hosts and Scene Selection

Status: verified against DayScene and T8ditor entry points on 2026-09-26; scene 8 (`Backyard8Scene`), the macOS/iOS hosts and their launchers were added through 2026-12-31 (see [macOS build and run](../platform/macos.md) and [iOS build and run](../platform/ios.md)).

The executable is named `DayScene.exe` (or `DayScene` on macOS/iOS/Linux), but it hosts nine runtime scene classes. Choose the host before changing code or selecting a regression case. Scene indices below are the `DayScene/Application.cpp` registration order.

## Executables

| Executable | Purpose |
|---|---|
| `DayScene.exe` (macOS/Linux: `DayScene`, iOS: `DayScene.app`) | Runtime shell containing Sandbox, DayScene, Quake3Mock, RagdollEditor, SceneTemplate, VoxelScene, MinecraftScene, BackyardScene, and Backyard8Scene |
| `T8ditor.exe` (macOS: `T8ditor`) | Authored scene editor and hosted Play/Mesh/Ragdoll tools; built for Windows and macOS, not iOS |

Framework libraries are not standalone applications.

## DayScene Scene Indices

| Index | Class | Primary input | Use it for |
|---:|---|---|---|
| 0 | `SandboxScene` | `--model` or `--sceneFile` | model/material/animation inspection and isolated rendering work |
| 1 | `DayScene` | built-in descriptor/assets | shipping/demo Sponza flow, benchmark matrix, full post stack |
| 2 | `Quake3Mock` | model or Q3 `.t8scene` | legacy Q3 compatibility and scene experiments |
| 3 | `RagdollEditor` | animated `--model` | runtime ragdoll/animation authoring behavior |
| 4 | `SceneTemplate` | authored `--sceneFile` | long-term `.t8scene` runtime, gameplay, physics, navigation, profiles |
| 5 | `VoxelScene` | generated chunks + persisted deltas | mutable block terrain, FPS traversal, streaming, place/remove reference |
| 6 | `MinecraftScene` | authored `Scenes/Minecraft.t8scene` block world | production atlas, streamed chunks, voxel navigation/collision, enemies, HUD and browser demo |
| 7 | `BackyardScene` | `Scenes/BackyardScene.json`, `Scenes/BackyardWater.json` and the pool layout | GPU VOF free-surface fluid solver, floating balls, wind, quick bar and the browser water demo |
| 8 | `Backyard8Scene` | `Scenes/Backyard8Scene.json` + `Scenes/Backyard8Scene_RenderGraph.json` + `Scenes/Backyard8Fluid.json` and `Models/Backyard/backyard_layout.json` | PBF particle fluid (sorted-by-cell solver with grid fallback), screen-space/splat/spheres particle rendering, whitewater, wet deck, Deck quality levels and Android override |

`Backyard8Scene` subclasses `BackyardScene` (it reuses the pool layout, camera/input and quick bar) and replaces
the water simulation with `PbfFluid`. Its tunables are in `Scenes/Backyard8Fluid.json` (strict schema),
the screen-space pipeline is in `Scenes/Backyard8Scene_RenderGraph.json`, and its reference gate is
`T850/scripts/validation/backyard8_regression.py` (nine captures plus two water-level checks). Scene 8 options:

```text
--backyard-start balls|water|lake        start mode (default from Backyard8Fluid.json scene.startMode = 2, lake)
--backyard8-quality full|quality|balanced|fast
                                         Deck quality level (CLI > T850_BACKYARD8_QUALITY > deck.defaultQuality,
                                         default quality; applied only on a Steam Deck unless
                                         T850_BACKYARD8_FORCE_DECK=1 is set; unknown names exit 1)
--backyard8-quality-selftest             check level parsing/loader, then exit (no graphics device)
--fluid-render splat|screen-space        particle renderer (aliases: splatting, screenspace, ss)
--fluid-config PATH                      alternate Backyard8Fluid.json (default Scenes/Backyard8Fluid.json)
--pbf-iterations N   --pbf-substeps N    solver iteration/substep overrides
--pbf-radius METRES  --pbf-overflow M    particle spacing / seed overflow height overrides
--pbf-k N   --pbf-visc N   --pbf-gravity M   --pbf-maxvel M
--pbf-wind SPEED [HEADING]               wind override (heading in degrees, default 0)
--pbf-diagnostics N                      log the PBF mass audit every N frames
--backyard-no-hud                        hide the runtime HUD
--backyard-restart-test N                request a GUI-phase restart every N frames (alternates
                                         restart still / falling ball; applied at the next OnUpdate)
--backyard-spawn-seed N                  fix the spawn/random-material RNG
```

`--backyard-selftest` and the input tests (`--backyard-pick-test`, `--backyard-pad-test`) drive scene 7, not
scene 8; `--backyard-restart-test` works on both scenes. See
[screen-space fluid rendering in Backyard scene 8](../scenes/backyard8-screen-space-fluid.md),
[Backyard 8 whitewater](../scenes/backyard8-ssfr-whitewater.md) and
[sorted PBF neighbour path](../rendering/compute-shader-implementation.md#sorted-pbf-neighbour-path-scene-8).

## Which Host to Change

- New authored scene/runtime behavior: `SceneTemplate`.
- Gameplay object/component/control/service work: Framework game module plus `SceneTemplate` integration.
- General rendering mesh/material change: Framework renderer; validate Sandbox and authored scenes.
- Day demo pass/benchmark behavior: `DayScene`.
- Q3 legacy behavior only: `Quake3Mock`.
- Full-skeleton runtime ragdoll tooling: `RagdollEditor` and shared ragdoll Framework code.
- Authoring UI, undo, validation, overlays, or Play Scene: T8ditor.
- Mutable/procedural block worlds: Framework terrain module plus `VoxelScene` reference integration.
- Authored Minecraft behavior: `MinecraftScene`, `Minecraft.t8scene`, voxel systems and shared gameplay services.
- Pool water, the VOF fluid solver and floating bodies: `BackyardScene` and `Framework/simulation/FluidSimulation`; see [Backyard water simulation](../scenes/backyard-water-simulation.md).
- Particle pool water, whitewater, screen-space fluid shading and Steam Deck scene 8 quality levels: `Backyard8Scene`, `Backyard8FluidJson`, `Framework/simulation/PbfFluid`, `Assets/Scenes/Backyard8Fluid.json` and the scene 8 shaders; see [Backyard 8 rendering](../scenes/backyard8-screen-space-fluid.md) and [whitewater](../scenes/backyard8-ssfr-whitewater.md).

Do not add new general runtime behavior to all legacy scene copies when `SceneTemplate` is the owning path. Audit duplicates only when a shared input/camera/rendering change requires parity.

## Launch Examples

From `bin/x64/Release`:

```powershell
# Sandbox static model
.\DayScene.exe --api d3d11 --scene 0 --model Models/DamagedHelmet.glb

# Day demo
.\DayScene.exe --api d3d12 --scene 1

# Quake3Mock authored q3dm6 scene
.\DayScene.exe --api gl --scene 2 --sceneFile Scenes/Q3/q3dm6_mod_3.t8scene

# Ragdoll runtime using the launcher-selected model
.\DayScene.exe --api d3d11 --scene 3 --model Models/doomslayer_cine_all_animations_no-damage_double-sided-opaque.glb

# Authored runtime
.\DayScene.exe --api d3d11 --scene 4 --sceneFile Scenes/DayScene.t8scene
.\DayScene.exe --api d3d12 --scene 4 --sceneFile Scenes/Q3/q3dm6_mod_3_jolt.t8scene

# Streamed mutable voxel terrain
.\DayScene.exe --api d3d12 --scene 5 --width 1280 --height 720

# Authored Minecraft runtime through native WebGPU
.\DayScene.exe --api webgpu --scene 6 --width 1280 --height 720

# Backyard 8 PBF particle water (screen-space renderer, no HUD)
.\DayScene.exe --api d3d11 --scene 8 --backyard-no-hud --backyard-start water --width 1280 --height 720

# Backyard 8 on a Mac (native Metal; run-safe wrapper from T850/bin/macOS/Release)
../../../scripts/macos/run-safe.sh 120 ./DayScene --unattended --api metal --scene 8 --backyard-no-hud --backyard-start water --width 960 --height 540 --dump-frame 90 --logLevel info
```

## SceneTemplate Ownership

SceneTemplate requires an explicit `--sceneFile` or hosted launch scene path.
It does not choose a map implicitly. One parsed document supplies startup resources
and runtime assembly. See [the architecture review](../editor/architecture-review.md)
for the current ownership boundary and remaining extraction work.

SceneTemplate:

- loads `.t8scene` through `EditorSceneFile`;
- loads render meshes and links physics/ragdolls/navigation;
- owns `GameLogicSystem`;
- builds/loads NavMesh and binds `GameNavigationService`;
- executes the JSON render graph;
- exposes runtime DevGui panels;
- shuts game logic down before navigation/render assets are destroyed or rebuilt.

The fixed-tick gameplay phases are separate from variable-rate camera/render presentation.

## T8ditor and Play Scene

Launch:

```powershell
.\T8ditor.exe --api d3d12
.\T8ditor.exe --api d3d11 --sceneFile Scenes/DayScene.t8scene
```

T8ditor authors shared `EditorSceneFile` data: objects, cameras, lights, physics, navigation, ragdolls, splines, game entities/groups/settings, and profiles.

Play Scene currently uses Fidelity mode only:

1. build an editor snapshot;
2. assign/migrate stable gameplay IDs;
3. validate gameplay data;
4. export a temporary `.t8scene`;
5. load it through the real SceneTemplate file path.

Validation errors block Play. Fast in-memory Play is not implemented.

Scenes without an authored player default to a gravity-free `FreeFly` camera at
their authored view (or fitted preview). A `physics_entities` entry of type
`player` still selects its grounded controller and spawn; explicit profile values
remain authoritative. A terrain mesh and its collision alone do not imply a
player. This avoids forcing an overview/RTS camera through FPS gravity.

## Regression Cases

`CaptureVisualBaselines.ps1` maps hosts to fixed inputs:

| Case | Host/input |
|---|---|
| `sandbox` | Sandbox + DamageHelmet + fixed orbit yaw |
| `day` | DayScene |
| `quake3` | Quake3Mock + authored q3dm6 scene |
| `ragdoll-editor` | RagdollEditor + Doom Slayer |
| `scene-template-q3-jolt` | SceneTemplate + Q3 Jolt scene |
| `scene-template-q3` | SceneTemplate + Q3 non-Jolt scene |
| `scene-template-day` | SceneTemplate + DayScene.t8scene |
| `scene-template-nexus` | SceneTemplate + Nexus, skipped when source models are absent |
| `voxel-streaming` | VoxelScene + generated streamed chunks; no external assets |

Scene 8 is gated separately by `T850/scripts/validation/backyard8_regression.py` (nine captures of the
screen-space, splat and spheres renderers plus lake/water level checks; `--deck-lake-levels` checks the
three tuned Steam Deck levels). On macOS the script starts DayScene through `scripts/macos/run-safe.sh`.

Use the case closest to the changed owner, then run the full matrix for shared rendering or final gates.

## Lifecycle

```mermaid
sequenceDiagram
  participant Platform as RootFramework
  participant App as DayScene App
  participant Scene as SceneBase host
  participant Framework as Engine services

  Platform->>App: InitVars / CreateAssets
  App->>Scene: OnLoadScene / CreateAssets
  loop frame
    Platform->>App: input/update/draw
    App->>Scene: OnInput / OnUpdate / OnDraw
    Scene->>Framework: render, physics, nav, gameplay
  end
  App->>Scene: OnDestoryScene / DestroyAssets
  App->>Framework: shutdown
```

The hook is intentionally spelled `OnDestoryScene` in the existing interface. Match it exactly.

## Related Documents

- [Main architecture](../architecture/main-architecture.md)
- [Scene format and runtime](../scenes/scene-format-and-runtime.md)
- [Editor overview](../editor/editor-overview.md)
- [Game entity system](../game/game-entity-system-spec.md)
- [Visual regression](../debug/visual-regression.md)
- [Backyard 8 screen-space fluid](../scenes/backyard8-screen-space-fluid.md)
- [Backyard 8 whitewater](../scenes/backyard8-ssfr-whitewater.md)
- [macOS build and run](../platform/macos.md)
- [iOS build and run](../platform/ios.md)
