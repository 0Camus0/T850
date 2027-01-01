# Render Graph

Status: capability-validation behavior verified against source and focused tests on 2026-09-18.
Named compute buffers (`compute_buffers`, `buffer_read`/`buffer_write`) added 2026-11-07:
schema, validation and Vulkan execution verified; **D3D11, D3D12 and GL are not yet
validated on-device — see "Verification status" below.**

This document explains T850's data-driven render graph: JSON descriptors, render target creation, pass execution, input/output edges, render-target push/pop behavior, state overrides, mesh and fullscreen-quad draws, post-processing, and final output routing.

Related documents:

- [Main architecture](../architecture/main-architecture.md)
- [Dependency map](../dependency-map.md)
- [Loading geometry](../geometry/loading-geometry.md)
- [Shader management](shader-management.md)
- [Textures, samplers, and IBL](textures-and-ibl.md)
- [Geometry rendering flow](geometry-rendering-flow.md)

## Purpose and responsibilities

The render graph is a runtime description of the frame pipeline. It does not replace the low-level API drivers; instead, it tells the Framework which render targets to allocate, which passes to run, which textures to bind between passes, which shader pass signature to use, and which render state overrides to apply.

```mermaid
flowchart LR
  JSON["*_RenderGraph.json"] --> Desc["RenderGraphDesc"]
  Desc --> RTs["CreateRenderTargets"]
  Desc --> DAG["BuildGraph nodes/edges"]
  RTs --> Execute["RenderGraph::Execute"]
  DAG --> Execute
  Execute --> Mesh["mesh draw commands"]
  Execute --> Quad["fullscreen/final quad commands"]
  Execute --> Driver["BaseDriver PushRT/PopRT/SetState"]
  Driver --> API["D3D11/D3D12/GL/Vulkan/WebGPU backends"]
```

## Key files and classes

| File/class | Role |
|---|---|
| `Framework/include/scene/RenderGraphDescriptor.h` | JSON-facing descriptor structs: `RTDesc`, `TextureInput`, `StateDesc`, `DrawCmd`, `RenderPassDesc`, `RenderGraphDesc`. |
| `Framework/include/scene/RenderGraph.h` | Runtime graph class, graph nodes/edges, environment texture slots, load/create/execute APIs. |
| `Framework/src/scene/RenderGraph.cpp` | Descriptor loading, string-to-enum maps, RT creation/destruction, graph-edge construction, pass execution. |
| `Framework/include/scene/RenderQuad.h` and `Framework/src/scene/RenderQuad.cpp` | Fullscreen quad primitive and post-process shader permutation creation. |
| `Framework/src/scene/RenderContainer.cpp` | Reusable wrapper that owns a `RenderGraph`, quads, scene props, and mesh instances. |
| `Framework/src/video/BaseDriver.cpp` | Generic `PushRT`, `PushRTLoad`, offscreen target binding, and shared RT state tracking. |
| API driver `PopRT()` implementations | Transition RT outputs back to shader-readable/backbuffer states and generate mips where supported. |
| `Assets/Scenes/*_RenderGraph.json` | Data-driven graph files for DayScene, SceneTemplate, SandboxScene, T8ditor, RagdollEditor, and Quake3Mock. |
| Scene/editor integration files | `DayScene.cpp`, `SceneTemplate.cpp`, `Quake3Mock.cpp`, `RagdollEditor.cpp`, `SandboxScene.cpp`, `EditorApp.cpp`. |

## Runtime ownership and lifetime

`RenderGraph` owns descriptor and graph metadata, but not GPU resources directly. GPU render targets are owned by `BaseDriver::RTs`; `RenderGraph` stores the driver RT handles by name in `m_rtHandles`.

```mermaid
classDiagram
  class RenderGraph {
    +Load(path)
    +CreateRenderTargets(driver, props)
    +DestroyRenderTargets(driver)
    +Execute(driver, props, meshes, quads, cameras, envMaps, finalOutputRT)
    +GetRTHandle(name)
  }
  class RenderGraphDesc {
    +render_targets
    +passes
  }
  class GraphNode {
    +index
    +desc
    +rt_handle
    +inputs_from
    +outputs_to
  }
  class GraphEdge {
    +from_pass
    +to_pass
    +rt
    +attachment
    +slot
  }
  class BaseDriver {
    +RTs
    +CreateRT()
    +PushRT()
    +PushRTLoad()
    +PopRT()
  }
  RenderGraph --> RenderGraphDesc
  RenderGraph --> GraphNode
  RenderGraph --> GraphEdge
  RenderGraph --> BaseDriver
```

Typical lifetime:

1. Scene/editor calls `m_renderGraph.Load("Scenes/..._RenderGraph.json")`.
2. Scene/editor calls `CreateRenderTargets()` after the driver and `SceneProps` are initialized.
3. `CreateRenderTargets()` preflights every resolved `RTDesc` against the driver before allocating through `BaseDriver::CreateRT()`, then calls `BuildGraph()` on success. It returns `false` on validation or allocation failure.
4. Each frame calls `Execute()`.
5. Resize or graph reload calls `DestroyRenderTargets()` and `CreateRenderTargets()` again.
6. Scene shutdown calls `DestroyRenderTargets()`.

`RenderContainer` packages the same pattern for systems that want a reusable render target/graph container. It creates its own fullscreen quads, stores a `RenderGraph`, can own or borrow `SceneProps`, recreates RTs on resize, and executes the graph with either internally stored meshes or supplied mesh arrays.

## Descriptor JSON schema

### Mesh Preparation Optimization

Optimization published in web v0.1.10 on 2026-09-18: standard graphics passes use the conservative
`PrimitiveBase::MayDrawInPass` query before preparing mesh bindings. Unknown
primitives return true. Static/skinned meshes reuse their existing material
classification, including shared material overrides and transmission; mutable
meshes use their existing section alpha-mode rules and readiness check. The
query does not replace frustum culling or cache eligibility across frames.

When no mesh can participate, the pass skips its resource-binding and draw
preparation. It still performs target binding, clears, viewport/scissor setup,
target pop, camera restoration and post-state changes. Compute passes run before
this check, callbacks and quad draws conservatively keep work enabled, and the
cube-face path is unchanged. Thus a zero draw count is not treated as proof that
a whole graph node has no side effects. Minecraft's transparent pass remains in
the descriptor and automatically renders when eligible materials are present.

Input textures and environment textures are resolved once per standard pass
execution, then applied to eligible meshes from a fixed-size snapshot. The
snapshot is discarded at the end of the pass, so resize, graph rebuild and
environment changes cannot leave cross-frame pointers behind. A callback marks
the snapshot dirty before subsequent mesh commands. Material texture bindings
retain their original behavior. This deliberately avoids a persistent raw-pointer
cache and removes string splitting/map lookup from the per-mesh loop.

`MeshDrawStateTracker` also reuses extracted frustum planes within its pass scope
when the view-projection matrix is byte-identical. Begin/End/Reset invalidate
the snapshot, changed matrices recompute it, and calls outside a pass recompute
unconditionally. Static and mutable mesh culling use this path. Cascade split
distances, light camera construction, shadow-map resolution, cascade count and
GPU shadow rendering are unchanged. Hardware CPU-cache misses were not measured;
this optimization removes repeated calculations and lookups, not a proven
hardware-cache pathology.

Mesh passes also share frame constants across geometries and passes through
`RenderMesh::SharedFrameConstants` (`RenderMesh.h`/`RenderMesh.cpp`): one block
per exact camera/light/parallax input set, keyed on the mesh packing kind, camera
matrices and planes, light list and scales, scene pointer and parallax tuple.
`RenderMesh`, `RenderSkinnedMesh` and `MutableMesh` reuse it on non-GL backends;
OpenGL keeps the per-geometry frame fill and combined buffer. `Acquire()` and
`Commit()` are render-thread-affine, and `Commit()` invalidates tracker slot 0
so the next bind re-emits the backend `Set()` (including D3D12 root bindings).
The cache owns process-global GPU buffers: `SharedFrameConstants::ReleaseAll()`
releases both entries and clears their device/key/valid state, and is called from
`BaseDriver::DestroyShaders()` (the common path of every backend's `DestroyDriver()`)
after the last GPU work and before the device, Vulkan allocator or WebGPU
context/state is destroyed. It is idempotent and safe with no entries; the
device/API-object address check in `Acquire()` is only a second guard because
addresses can be reused after `ChangeAPI`, Android runtime recreation or WebGPU
device recovery. No process-global GPU object may outlive the driver without an
explicit shutdown release.

Validation: `T-GRAPH-MESH-PREPARATION-01` covers empty-pass clear/pop/post-state
semantics, mesh eligibility changes, hidden meshes, input/environment replacement,
target reconstruction, callback mutation, shared materials, masking and transmission.
`T-PASS-FRUSTUM-REUSE-01` compares all six planes exactly across repeated matrices,
matrix changes and pass boundaries. Wasm shared tests and Windows x64/ARM64
Debug/Release Framework/DayScene builds passed; x64 console self-tests passed.
Headless Chrome passed Minecraft compute/raster, GUI/resize, mobile optional-feature
fallbacks, touch/camera controls and Day Scene spectator transitions. Headless
Firefox was environment-blocked because it exposed no WebGPU adapter.

Matched 1,200-frame fixed-step Minecraft captures with zero and eight enemies
retained identical per-frame draw/index/pass-counter hashes. In the zero-enemy
comparison, 787,200 scene pixels outside the changing HUD were byte-identical.
Empty transparent-pass CPU time in the eight-enemy instrumented comparison fell
from 1.516 ms to 0.046 ms. Three alternating profiling-disabled runs measured
baseline CPU work of 6.41/5.21/8.61 ms versus 3.55/3.12/4.81 ms locally; host-load
variation is substantial, so these are not guaranteed FPS gains. No cascade
quality reduction was performed. The tested build was subsequently published
as web v0.1.10; deployment details are in the browser platform guide.

Evidence: `%LOCALAPPDATA%/T850Profiles/render-graph-optimization-20260918`.

### Unchanged Shadow Map Cache

`RenderGraph::Execute()` caches the output of unchanged shadow-depth passes using a
two-part, exact byte key. A pass is a shadow pass when `pass.kind == "shadow_depth"` or,
in legacy graphs without a kind, all of its draws are mesh draws with the
`SHADOW_MAP_PASS` signature. Comparison is byte-vector equality, not a hash. When both
parts match, every enabled shadow pass is skipped without pushing, clearing, loading or
popping its target, and without changing render state tracking or drawing meshes; the
target retains its previous contents.

The **small part** is built every frame from state that can change per frame:

- shadow and quality settings in `SceneProps` (`ToogleShadow`, `ShadowBias`, `ShadowMin`,
  `ShadowMapResolution`, PCF scale/samples, cascade-debug and parallax-shadow settings,
  frustum culling, point-light toggle, light scales/volume steps, and the other
  `QualityDesc` values: God Rays resolution, SSAO kernel size/radius, DOF sample
  settings);
- every light and light camera, and all resolved shadow projections and cascade views
  (descriptors, split boundaries, atlas layout/transform, viewport, camera,
  view-projection, frustum corners);
- each shadow pass's target (handle, size, color/depth formats, attachments), pass
  name/kind/target/camera, viewport, clear/push/pop policy, pre/post render state, active
  light camera, Gaussian kernel selection, selected shadow camera (generated
  projection/cascade camera, light camera or main camera as applicable), disabled-pass
  flag, draw list, mesh indices and resolved `ShaderKey` signature;
- each drawn caster's mesh index, base pointer, visibility, transform (`Final`),
  feature/pass/instance-material-map masks, skinned flags/width/snapshot flag, and
  `MutableMesh::GeometryRevision()`. Hidden or otherwise non-drawn casters contribute
  nothing, so their motion does not invalidate the map; any change that makes them drawn
  adds their entry (and hiding a drawn caster removes it).

Skinned bone texture data is not copied into the small key every frame.
`RenderSkinnedMesh::GetBoneTextureData()` is compared directly (size and `memcmp`)
against the stored pose data from the previous stored small key; a difference marks the
small part as changed and copies the new pose only when it changes. A pose change
therefore takes the small-different path below (redraw and invalidate the large part).

The **large part** is built only when the small part equals the previous frame's small
part. It contains:

- each drawn caster's entity id, brightness, parallax sample/height inputs and persistent
  texture bindings (excluding transient depth/scene-color and environment slots);
- for `RenderMesh`/`RenderSkinnedMesh`: mesh asset/geometry identity, bounds,
  vertex/index buffers and pools, subsets, full subset `ShaderKey` (including the
  alpha-mask / `NO_ALPHA_TEST` bit), shared `MaterialAsset` content/params/textures and
  legacy subset material fields;
- for `MutableMesh`: snapshot version, readiness, counts, bounds, sections and materials
  (including material `alphaMode`, which selects `NO_ALPHA_TEST`). `GeometryRevision()`
  is in the small part because a committed snapshot replacement invalidates the map
  immediately.

State machine per `Execute()` (when shadows are enabled):

1. **Small part differs** (including the first frame, a bone-pose change, or no stored
   small part): store the new small part, mark the stored large part invalid, and redraw
   the shadow passes. This is the only part paid while casters, bones, cameras or quality
   settings move every frame.
2. **Small part equal, stored large part invalid**: build and store the large part and
   redraw once more. This is the single extra redraw after movement stops (or after a
   small-part invalidation).
3. **Small part equal, stored large part valid**: build the large part and compare it with
   the stored large part. If equal, keep the shadow map; if different (for example a
   material parameter, shader key, legacy material field or `MutableMesh` snapshot
   material changed while frame-varying inputs stayed still), redraw and store the new
   large part. The next still frame keeps again.

The cache is only eligible when every enabled shadow pass is a plain graphics mesh pass:
no texture inputs, no cube faces, no environment binding, no callbacks, non-empty draws and
only known `RenderMesh`/`RenderSkinnedMesh`/`MutableMesh` primitives. Another pass shape
fails the small build; an unknown drawn primitive fails the large build, and both keep
redrawing conservatively. Disabled shadow passes are recorded in the small part; a call
that actually disables or enables a pass invalidates both parts, as do `Load()`,
`Configure()`, `DestroyRenderTargets()` (and therefore `CreateRenderTargets()` and resize),
`InvalidateShadowCache()`, and `ToogleShadow == 0`. `InvalidateShadowCache()` also clears
the stored bone poses. `RenderGraph::DisablePass()`/`EnablePass()` invalidate both key parts when
the pass set changes (`IsShadowPass()` classifies `shadow_depth` passes and legacy all-mesh
`SHADOW_MAP_PASS` graphs). `RenderContainer::Resize()` destroys and recreates targets, so the
first frame after a resize redraws. `Configure()` expands or rebuilds shadow passes; the
first frame after loading or reconfiguration also redraws.

A skipped pass still applies the state it would leave behind: pre-state and post-state
depth/cull/blend, `ActiveLightCamera`, and `ActiveGaussKernel`; its camera override is
scoped by `ExecutePass()` and therefore needs no restoration. Skipped passes emit
`render.pass.shadow_kept` (+1 per skipped pass) and are not counted in `render.pass.count`.
The graph logs `[RenderGraph] Shadow depth map kept: inputs unchanged (N pass(es) skipped)`
once when it enters the kept state, and a debug line when it redraws.

Scene 8's static sun shadow pass is kept during normal gameplay (one pass per frame),
including moving fluid particles/whitewater and wall-clock time; its large part is
rebuilt and compared on each kept frame so material/mesh changes are still caught. Scene
5's static voxel terrain keeps its shadow pass too once chunk streaming settles, and
Minecraft redraws while chunks stream or enemies move and then keeps its four generated
CSM passes once casters settle (an enemy moving every frame redraws and pays only the
small part). Scenes 1 and 7 change a light camera/light or a scripted caster every frame,
so they redraw and pay only the small part. `RenderMesh` and `RenderSkinnedMesh` caster
changes (transform, visibility, material, shader key, bone pose) and `MutableMesh`
snapshot replacements invalidate the map; `MutableMesh::GeometryRevision()` increments on
every committed `ReplaceSnapshot()` even when callers leave `MutableMeshSnapshot::version`
at 0.

`T-GRAPH-MESH-PREPARATION-01` exercises the state machine on `NullTestDriver`: first
draw/clear, first still frame rebuilds/stores the large part and redraws, repeated still
frames keep, explicit invalidation (redraw, large rebuild, keep), the trace moving ->
still -> still -> still -> material change -> still (redraw, redraw, keep, keep, redraw,
keep), visibility, material shader key, light camera, light list/colour, shadow
quality/resolution, non-shadow quality settings, pass disable/enable, shadow toggle, target
recreation and graph reload. The CPU fixture does not populate `RenderSkinnedMesh`'s
private bone texture data; skinned pose invalidation is covered by the direct pose compare
and by the animated scene runs.

#### Measured per-scene cost (macOS arm64)

Measured in this workspace with temporary instrumentation around the small/large key
builders (not part of the shipped code), Release build, Apple M5, Metal backend, 640x360,
`--profile --profileFrames 120` (scenes 0 and 2: 30 frames), `--logLevel error`, via the
updated background `run-safe.sh` (window not activated). Values are medians over steady
frames (or all 181 Execute calls for scenes 1 and 7); macOS background scheduling made
absolute times vary during a run, so these are approximate CPU costs on this machine, not
a comparison to another host. Bytes are exact builder output sizes for one frame. For
scenes 1 and 7 the large part is normally skipped while moving; the large bytes/time shown
are a measured build of that part on the same frame.

| Scene (args) | Small bytes | Small ms | Large bytes | Large ms | Behaviour |
|---|---:|---:|---:|---:|---|
| 0 Sandbox | 0 | 0.000 | 0 | 0.000 | shadows off; no key built |
| 2 Quake3 | 0 | 0.000 | 0 | 0.000 | shadows off; no key built |
| 1 DayScene | 1436 | 0.010 | 33519 | 0.071 | small differs every frame (rotating light camera); redraw every frame |
| 5 Voxel (`--scene 5`) | 3664 | 0.015 | 11275 | 0.043 | kept (1 pass) once chunk streaming settles; redraws while chunks commit |
| 6 Minecraft (`--scene 6 --minecraftEnemyCount 0 --minecraftDrawDistance 2`) | 16484 | 0.266 | 55180 | 0.334 | kept (4 CSM passes) after streaming; large built every kept frame |
| 6 Minecraft (`--scene 6 --minecraftEnemyCount 1 --minecraftDrawDistance 2`) | 16868 | 0.246 | 65580 | 0.345 | moving enemy: small differs every frame; redraw every frame; large skipped |
| 7 Backyard (`--scene 7 --backyard-spawn-seed 1`) | 2002 | 0.013 | 157924 | 0.295 | moving scripted ball: small differs every frame; redraw every frame; large skipped |
| 8 Backyard8 (`--scene 8 --backyard-no-hud --backyard-start water --postProcessMode compute`) | 1906 | 0.014 | 156489 | 0.315 | kept (1 pass) steady; large built and compared every kept frame |

For context, the earlier single-key implementation measured on Steam Deck (Release, mean
200 frames, user measurement, before this split): scene 1 0.09 ms / 35 KB, never kept;
scene 5 0.05 ms / 15 KB, kept (frame 1.96 -> 1.87 ms); scene 6 0.98 ms / 330 KB, never
kept; scene 7 0.47 ms / 160 KB, never kept; scene 8 0.46 ms / 158 KB, kept (frame 26.9 ->
26.2 ms); scenes 0 and 2 shadows off. The two-part key removes the large mesh/material
part from the per-frame cost of the moving/redraw scenes; the kept scenes (5 and 8) still
build the large part each kept frame to preserve exact material invalidation.

Metal native and SPIR-V dump comparisons at 960x540 with `MTL_DEBUG_LAYER=1` matched
byte-for-byte on every dumped target for scenes 0-7 in both shader flows (including
`ShadowMap_Depth` where dumped); scene 8 matched on all non-fluid targets
(`GBuffer_Albedo`, `GBuffer_Normals`, `Deferred`, `WaterDepth`) while the PBF
fluid-dependent targets varied between runs. The game self-test passes 78 tests, the
compute and fluid self-tests pass, and telemetry runs reported `render.pass.shadow_kept =
1` on steady frames for scenes 5 and 8, `4` for settled Minecraft (no enemies), and none
for scenes 1 and 7 and Minecraft with a moving enemy.

The authored [ForwardScene graph](../../T850/Assets/Scenes/ForwardScene_RenderGraph.json)
is a single-target example shared by native D3D12 and the first WebGPU scene.
`DEFAULT_PASS` names `PassType::NONE` (the existing default mesh shading path),
which draws opaque subsets as well. `FORWARD_PASS` retains its existing
transparent/transmission-subset filter. SceneTemplate no longer assumes the
first target is a multi-attachment GBuffer when initializing its fullscreen quad;
pass inputs in the graph supply those bindings.

The graph is loaded with glaze from JSON into `RenderGraphDesc`. Unknown keys are errors. This is required because a misspelled execution, access, or extent field must not silently turn a compute pass into graphics work.

Top-level shape:

```json
{
  "render_targets": [],
  "passes": []
}
```

### Render targets

`render_targets[]` entries map to `RTDesc`.

| Field | Type | Meaning |
|---|---|---|
| `name` | string | Logical name used by pass targets and texture inputs. |
| `color_count` | int | Number of color attachments. Use `0` for depth-only targets. |
| `color_format` | string | Shared color format when `color_formats` is empty. |
| `color_formats` | string array | Per-color-attachment formats. Overrides `color_format`. |
| `depth_format` | string | Depth format, commonly `F32`, `CUBE_F32`, or `NONE`. |
| `size` | `[int,int]` | Explicit dimensions; `[0,0]` means screen/override size. |
| `linear_filter` | bool | Sets RT texture filtering to linear or nearest. |
| `generate_mips` | bool | Requests mip generation where supported. |
| `storage` | bool | Requests storage/UAV creation usage on D3D11, D3D12, Vulkan, WebGPU, and desktop OpenGL 4.3+. |
| `initialized` | bool | Requests a deterministic one-time zero clear before the first graph execution after allocation/recreation; defaults to false. |
| `size_ref` | string | Named dynamic size such as `$shadow_resolution` or `$god_rays_resolution`. |
| `layout` | string | Named colour layout (for example `"gbuffer"`). Supplies `color_count` and `color_formats` from the active pipeline target; see [Named colour layouts](#named-colour-layouts). |

Supported color format strings:

- `NONE`
- `RGBA8`
- `RGBA16F`
- `RGBA32F`
- `R8`
- `F16`
- `F32` (single-channel floating-point color)
- `RGB8`

Supported depth format strings:

- `NONE`
- `FD16` (requires backend support; currently D3D11)
- `F32`
- `CUBE_F32`

### Named colour layouts

The optional `layout` field on `RTDesc` names a target-defined colour layout:
a named set of colour formats defined alongside the pipeline target table
(`macos`, `ios`, and the existing `pc/*`/`android/*` targets) rather than as
separate user-editable JSON. The only named layout used today is `"gbuffer"`,
and the nine scene render graphs use it for their GBuffer target:

```json
{ "name": "GBuffer", "layout": "gbuffer", "depth_format": "F32", "size": [0,0], "linear_filter": true }
```

- `layout` supplies `color_count` and `color_formats` (the full ordered
  colour-attachment list) for the **active** target, resolved before graph
  validation and target creation. `macos` and every non-Apple target resolve
  `gbuffer` to the historic 7 attachments / 36 bytes per pixel
  (`RGBA8, RGBA16F, RGBA8, RGBA8, RGBA16F, RGBA8, RGBA8`); `ios` resolves it
  to 7 attachments / 32 bytes per pixel (only COLOR4 differs, `RGBA8` packed
  emissive instead of `RGBA16F`).
- A render target with `layout` may omit `color_count` (it is resolved from
  the layout). If it specifies `color_count` explicitly — including
  `color_count: 1` — the value must equal the layout's colour-attachment
  count; a non-empty authored `color_formats` must also match the resolved
  formats. Either mismatch fails loading with a layout-mismatch diagnostic:
  `[InvalidRenderTarget] target='<name>' feature='layout=<value>' layout
  mismatch: authored color_count=<n> differs from resolved <m>` (or
  `authored color_formats differ from resolved layout`).
- `depth_format`, `size`, `linear_filter`, `generate_mips`, `storage`,
  `initialized` and `size_ref` stay explicit per target — all nine GBuffer
  entries keep `"depth_format": "F32"` and `"size": [0,0]`.
- Explicit `color_format` / `color_formats` / `color_count` remain valid for
  any target and any scene without `layout`; `ForwardScene_RenderGraph.json`
  uses no layout and is unchanged.
- Diagnostics for an unknown layout remain
  `[InvalidRenderTarget] target='<name>' feature='layout=<value>'`; the
  layout-mismatch cases above are reported the same way with `layout
  mismatch: ...`.
- The source descriptor stays exactly as parsed (it keeps
  `"layout": "gbuffer"` and no derived fields are written into it). Layout
  resolution works on a resolved copy, so `GetSourceDescriptor()` exposes the
  layout name while `GetEffectiveDescriptor()` exposes concrete
  `color_count`/`color_formats`; validation, resource-lifetime checks,
  `CreateRenderTargets` and compute storage-format checks all see the
  resolved copy.
- A Metal render-target creation whose summed colour bytes exceed the active
  target's budget also fails with
  `limit=maxColorBytesPerPixel needed=<sum> available=<target limit>`.

### Validation and capabilities

Unknown color/depth names, invalid attachment counts, mismatched per-attachment
format counts, negative extents and targets with no attachments fail structural
graph loading with `[InvalidRenderTarget]` and the target name. Format lookups
never substitute RGBA8 or NONE for an unknown name. `cube_faces` must be zero,
or six with a declared `CUBE_F32` target.

Creation resolves screen/override/shadow extents and asks the shared
`BaseDriver::ValidateRenderTarget` policy before allocating any graph target.
The driver supplies `SupportsCubeRenderTargets`,
`SupportsRenderTargetDepthFormat`, `SupportsRenderTargetColorFormat`,
`SupportsRenderTargetMipGeneration` and `MaxRenderTargetColorAttachments`.
A valid unsupported request produces `[UnsupportedRenderTarget]`, naming the
backend and feature; the graph adds the pass and target. Cube targets must be
square. A failed preflight leaves no executable nodes. An allocation failure
releases already-created graph targets and returns `false`.

Mips have one explicit graph fallback: `generate_mips: true` becomes a single
level on a backend without render-target mip generation, with a
`[CapabilityFallback]` diagnostic naming the pass, target, backend and feature.
Capable D3D11/GL backends retain the request. Depth/color formats and cube targets
are not silently substituted. Direct `BaseDriver::CreateRT` requests have no
implicit fallback: unsupported requests return `-1`. `RenderContainer`
initialization and resize propagate the graph result; other callers must check
the boolean and stop using the failed graph.

Shader-derived requirements are checked at shader load rather than inferred
from graph JSON. `SupportsComparisonSamplers` describes the implemented engine
sampler path. Unsupported reflected comparison sampling fails with
`[UnsupportedShaderFeature]` containing backend, shader name, stage and key.
See [format and sampler support](textures-and-ibl.md#render-target-format-contract).

If the selected driver cannot support compute textures, an authored storage target is
allocated without storage/UAV usage so graphics initialization and raster fallback remain
available. Compute pipelines are not created for that driver.

`size_ref` is resolved from `SceneProps`:

- `$shadow_resolution` -> `SceneProps::ShadowMapResolution`
- `$god_rays_resolution` -> `SceneProps::GoodRaysResolution`

On Android, screen-sized render targets can be scaled by the hard-coded Android render scale in `RenderGraph::CreateRenderTargets()`. Width/height overrides are used for `[0,0]` targets when supplied by scenes/editor viewport hosts.

### Passes

`passes[]` entries map to `RenderPassDesc`.

| Field | Type | Meaning |
|---|---|---|
| `name` | string | Human-readable pass name and graph node id. Some runtime skips are name-based. |
| `target` | string | Render target name to bind. Empty string means draw to backbuffer/offscreen/final output. |
| `execution` | string | `graphics` by default, or `compute_if_supported` to use a compute kernel with the authored draws as fallback. |
| `compute_shader` | string | Resource-relative HLSL path for a compute pass. |
| `compute_entry` | string | Compute entry point; defaults to `CS`. |
| `compute_permutation` | string | Stable compute permutation name; defaults to `base`. |
| `compute_extent_from` | string | Storage output whose dimensions determine dispatch counts. |
| `compute_depth` | integer | Logical Z extent; defaults to 1 and must be positive. |
| `compute_resources` | array | Complete typed binding list for constants, sampled textures, samplers, and storage outputs. |
| `clear` | bool | Whether to clear after target binding. |
| `clear_color` | `[float,float,float,float]` | Clear color used when `clear` is true. |
| `clear_depth` | float | Descriptor field exists, but current clear path uses driver clear defaults rather than this value directly. |
| `state` | object | Pre-pass depth/cull/blend overrides. |
| `post_state` | object | Explicit state restoration after pass. |
| `camera` | string | `main`, `light`, or empty. |
| `gauss_kernel` | int | Sets `SceneProps::ActiveGaussKernel` for blur passes. |
| `active_light_camera` | int | Sets `SceneProps::ActiveLightCamera`. |
| `inputs` | array | Texture inputs consumed by this pass. |
| `bind_environment_map` | bool | Binds sky/IBL environment resources to quad/mesh slots. |
| `draws` | array | Mesh or quad draw commands. |
| `pop` | bool | Whether to pop/end the RT after drawing. Default true. |
| `push` | bool | Whether to push/bind the target before drawing. Default true. |
| `cube_faces` | int | Cubemap loop count, usually `6`. |
| `per_face_camera` | string | `omni` selects `omniCams[face]` during cubemap loops. |

### Texture inputs

`TextureInput` entries bind a source texture to a primitive texture slot.

```json
{ "source": "GBuffer:DEPTH", "slot": 4 }
```

Source format:

- `RTName:COLOR0` through `RTName:COLOR7`
- `RTName:DEPTH`
- `RTName` as shorthand for `RTName:COLOR0`
- built-ins beginning with `@`

Currently implemented built-in input:

- `@ssao_noise` -> `SceneProps::SSAOKernel.NoiseTex`

### Typed compute resources

Every `compute_if_supported` pass declares the complete shader binding ABI in
`compute_resources`. Each item contains `resource`, `access`, and
`shader_register`.

| Access | Resource | Binding |
|---|---|---|
| `constants` | `@kernel_constants` | Registry-packed constant words at `bN` |
| `sampled` | `RT:COLORn` or `RT:DEPTH` | Read-only texture at `tN` |
| `sampler` | Same texture as a sampled resource | Sampler at `sN` |
| `storage_write` | Storage-enabled color target | Write-only texture at `uN` |
| `buffer_read` | A `compute_buffers[]` name | `StructuredBuffer` at `tN` |
| `buffer_write` | A `compute_buffers[]` name | `RWStructuredBuffer` at `uN` |

### Named compute buffers

A compute pass that needs particle-style data rather than a render target declares
`StructuredBuffer`s in the top-level `compute_buffers` array:

```json
{
  "compute_buffers": [
    { "name": "ParticlePositions", "structure_stride": 16, "element_count": 65536,
      "access": "read_write", "clear": true }
  ],
  "passes": [{
    "name": "Simulate", "target": "", "execution": "compute_if_supported",
    "compute_shader": "Shaders/CS_PbfIntegrate.hlsl", "compute_entry": "CS",
    "compute_extent_from": "ParticlePositions",
    "compute_resources": [
      { "resource": "@kernel_constants",   "access": "constants",    "shader_register": 0 },
      { "resource": "ParticlePositions",   "access": "buffer_write", "shader_register": 0 }
    ],
    "draws": []
  }]
}
```

`compute_buffers[]` fields:

| Field | Meaning |
|---|---|
| `name` | Graph-unique name referenced from `compute_resources` and `compute_extent_from` |
| `structure_stride` | Bytes per element; must be a positive multiple of 4 |
| `element_count` | Element count (`byteWidth = stride * count`); may be omitted when `size_ref` is set |
| `access` | `read_only` or `read_write`, fixed at creation |
| `clear` | Zero the buffer when the graph is created |
| `size_ref` | `$window` sizes `element_count` from the current viewport pixel count |

Buffers share the render-target lifetime: they are created in `CreateRenderTargets`
and destroyed with it, on the render thread. Rules enforced at load time:

- buffer names must be non-empty and unique;
- a pass may not reference an undeclared buffer;
- a `buffer_write` binding to a buffer declared `read_only` is rejected;
- when `compute_extent_from` names a buffer, the dispatch is 1D over
  `element_count` elements and that buffer must be written by the same pass;
- a pass may bind one buffer to several registers (including two write registers);
  unlike a storage texture there is no single dispatch-sized extent to collide on;
- read/write feedback on the same buffer in one dispatch is rejected;
- dispatches exceeding 65535 groups in any dimension are rejected with
  `[DispatchTooLarge]` rather than silently truncated (D3D11/D3D12 hard limit,
  Vulkan minimum guarantee).

Graphs without a `compute_buffers` key load exactly as before, so this is additive.

#### Verification status (named compute buffers)

| Backend | Status | Evidence |
|---|---|---|
| Vulkan | Verified | Graph logged `Compute buffer '<name>': N elements x M bytes`; compute pass resolved the `buffer_read`/`buffer_write` bindings on the live driver. |
| D3D11 | Verified through DXVK-D3D11 (not a native Windows driver) | `particle_splat` graph ran under GE-Proton 11-11: named buffers resolved, both particle passes dispatched, `FluidParticles` non-empty and identical to D3D12/Vulkan. PBF buffers are now `float4`/`SolidBox`, matching the D3D11 view strides. Native Windows driver run still pending. |
| D3D12 | Verified through vkd3d-proton (not a native Windows driver) | `particle_splat` graph ran under GE-Proton 11-11: named buffers resolved, both particle passes dispatched, non-empty `FluidParticles` RT, root cost 10/64 after the root-CBV fallback. Native Windows driver run still pending. |
| OpenGL | **Not validated on-device** | As D3D11 (`GLCompute.cpp`). GL also needs the `.glsl` twin of any new kernel. |
| WebGPU | **Not validated on-device** | Graph path is backend-agnostic; WebGPU buffer limits (size, binding count) are unexercised. |

The graph layer added no backend-specific code: it resolves JSON to the existing
`ComputeBindingDesc` that each backend already accepts. That is a strong argument, not
a substitute for running it. **Before relying on this feature on D3D, run
`DayScene.exe --game-selftest` plus one scene with a buffer compute pass on a Windows
build** (`scripts/build.ps1`), and on GL run a graph that dispatches a new kernel and
confirm its `.glsl` twin compiles.

Graph loading rejects unknown accesses, duplicate or incomplete bindings, invalid
permutations, missing attachments, writes to non-storage targets, sampler entries
without a matching sampled texture, and read/write feedback on the same subresource.
`compute_extent_from` must name one declared storage output or one written compute
buffer. Workgroup dimensions are reflected from the compiled pipeline on every
backend; they are not authored in JSON. Dispatch uses ceiling division against the
selected output width/height (or buffer element count) and the authored
`compute_depth`, producing X, Y and Z group counts.

`RenderGraphDescriptor.h` mentions `@environment_map`, but the current execution path binds environment maps through `bind_environment_map`, not through this input string.

### State overrides

`state` and `post_state` use `StateDesc`.

Supported values:

| Field | Values |
|---|---|
| `depth_stencil` | `READ_WRITE`, `READ`, `NONE` |
| `cull_face` | `FRONT_FACES`, `BACK_FACES`, `FRONT_AND_BACK` |
| `blend` | `BLEND_DEFAULT`, `BLEND_OPAQUE`, `ADDITIVE`, `ALPHA_BLEND`, `NON_PREMULTIPLIED` |

State is only changed when a field is non-empty and recognized. Restoration is not automatic; use `post_state` when a pass changes state that later passes should not inherit.

### Draw commands

`DrawCmd` entries describe the work inside a pass.

| Field | Meaning |
|---|---|
| `type` | `mesh`, `fullscreen_quad`, or `final_quad`. Default is `fullscreen_quad`. |
| `mesh_indices` | Mesh indices to draw for `mesh`; empty array means draw all meshes. |
| `signature` | Render graph signature string resolved to a `ShaderKey` pass. |
| `extra_signatures` | Feature signatures OR'd into the main key. Currently used for `USE_OMNIDIRECTIONAL_SHADOWS`. |

Supported pass signatures include:

- `FORWARD_PASS`
- `GBUFF_PASS`
- `SHADOW_MAP_PASS`
- `FSQUAD_1_TEX`, `FSQUAD_2_TEX`, `FSQUAD_3_TEX`
- `DEFERRED_PASS`
- `SHADOW_COMP_PASS`
- `VERTICAL_BLUR_PASS`, `HORIZONTAL_BLUR_PASS`
- `BRIGHT_PASS`, `HDR_COMP_PASS`
- `ADAPT_LUMINANCE_PASS`
- `COC_PASS`, `COMBINE_COC_PASS`
- `DOF_PASS`, `DOF_PASS_2`
- `BACKBUFFER_PASS`
- `RAY_MARCH`
- `RADIAL_DEPTH_PASS`
- `LIGHT_RAY_MARCHING`
- `LIGHT_ADD`
- `FADE_PASS`
- `GOD_RAY_CALCULATION_PASS`, `GOD_RAY_BLEND_PASS`
- `SSAO_PASS`
- `DEFERRED_LDR_PASS`
- `DEFERRED_LIGHT_VOLUME_PASS`

Unknown signatures log an error and resolve to an empty valid key.

Mesh draws in `FORWARD_PASS`, `G_BUFFER_PASS` and `SHADOW_MAP_PASS` use the rasterized fragment
depth; `FS_Mesh` does not write `SV_Depth`/`gl_FragDepth`/`frag_depth`/`[[depth(any)]]`.
`RADIAL_DEPTH_PASS` is the one mesh signature with a custom fragment depth (`gl_FragDepth`
radial distance in `FS_Mesh.glsl`, GL only); GLES 3.0/3.1 also keeps `gl_FragDepth` in the
G-buffer and shadow passes because it has no `glClipControl`. Mesh material keys carry
`NO_ALPHA_TEST` for OPAQUE/BLEND materials (discard compiled out) and omit it for MASK
(cutout discard kept). `RenderMesh::GatherInfo` decides it once from `alphaMode` and
prewarms only that variant per material key/pass; `MutableMesh` keeps both variants for
its non-forward passes.

`LIGHT_ADD` is a strict two-texture operation: the additive source must be bound at slot 0
and the base scene at slot 1. A pass that only copies one render target must bind it at slot
0 and use `FSQUAD_1_TEX`. `RenderGraph::Load` rejects `LIGHT_ADD` passes missing either slot;
without that guard, Vulkan's defined fallback image can turn the output uniformly white while
other backends appear to work through undefined or stale bindings.

`PassType::E` is broader than the JSON signature map. The enum currently contains `NONE`, `FORWARD`, `GBUFFER`, `SHADOW_MAP`, the three standard fullscreen-quad passes, `FSQUAD_TESTING`, `DEFERRED`, `SHADOW_COMP`, vertical/horizontal/one-pass blur, `BRIGHT`, `HDR_COMP`, `LUMINANCE_MAP`, `ADAPT_LUMINANCE`, `COC`, `COMBINE_COC`, `DOF`, `DOF_2`, `BACKBUFFER`, God Rays calculation/blend, `SSAO`, `RAY_MARCH`, `RADIAL_DEPTH`, `LIGHT_RAY_MARCHING`, `LIGHT_ADD`, `FADE`, `DEFERRED_LDR`, `DEFERRED_LIGHT_VOLUME`, lens-flare sun/ghost, and `COUNT`. Enum values without an entry in `RenderGraph.cpp`'s `s_passMap` cannot be selected by a render-graph `signature` string until an explicit mapping is added.

## Graph construction

`BuildGraph()` creates one `GraphNode` per pass and one `GraphEdge` per render-target attachment dependency.

```mermaid
flowchart TD
  Passes["Pass array in JSON order"] --> LastWriter["Track last writer per RT attachment"]
  LastWriter --> Inputs["For each input RTName:ATTACHMENT"]
  Inputs --> Edge["Create GraphEdge from last writer to consumer"]
  Edge --> NodeAdj["Fill inputs_from / outputs_to"]
  Passes --> Target["If pass has target, update lastWriter[target]"]
```

Important behavior:

- The graph stores dependency edges for inspection/debugging.
- Execution still happens in JSON pass order; there is no topological sort.
- Dependencies are resolved against the last writer of the exact color/depth attachment, so pass ordering in JSON is meaningful.
- Reads before a writer are rejected unless the render-target declaration sets `initialized: true`; those targets receive a one-time zero clear before graph passes and previous-frame history targets use this explicit contract.
- Pass names must be nonempty and unique, and every nonempty pass target must name a declared render target.
- Built-in inputs beginning with `@` do not create graph edges.

## Execution flow

`RenderGraph::Execute()` receives:

- driver,
- `SceneProps`,
- contiguous `PrimitiveInst` mesh array,
- quad primitive array,
- main/light/omni cameras,
- environment texture indices,
- optional `finalOutputRT`.

It first scans enabled passes to detect whether `DEFERRED_LIGHT_VOLUME_PASS` is present and sets `SceneProps::DeferredLightVolumesEnabled`. Then it executes nodes in JSON order.

Some pass skipping is hard-coded:

- `Shadow Depth` is skipped when shadows are disabled.
- Unchanged shadow-depth passes are skipped by the shadow-map cache described under
  [Unchanged Shadow Map Cache](#unchanged-shadow-map-cache); the skip preserves target
  contents and still applies the pass's state side effects.
- `Shadow Accumulation`, `Shadow Blur V`, and `Shadow Blur H` are skipped when both shadows and SSAO are disabled.
- Certain inputs are skipped/cleared when shadows or SSAO are disabled, such as `DepthPass:DEPTH`, `GBuffer:COLOR3`, `@ssao_noise`, and `ShadowAccum:*`.

```mermaid
sequenceDiagram
  participant Scene
  participant RG as RenderGraph
  participant Driver as BaseDriver
  participant Mesh as PrimitiveInst mesh
  participant Quad as Fullscreen quad

  Scene->>RG: Execute(driver, props, meshes, quads, cameras, envMaps)
  loop pass in JSON order
    RG->>Driver: SetDepth/Cull/Blend from state
    RG->>RG: select camera/kernel/light camera
    RG->>Driver: PushRT / PushRTLoad / final output/offscreen bind
    RG->>Quad: bind pass inputs to texture slots
    alt mesh draw
      RG->>Mesh: bind pass inputs/env maps
      RG->>Mesh: SetGlobalKey(signature)
      RG->>Mesh: Draw()
    else fullscreen/final quad
      RG->>Quad: SetGlobalKey(signature)
      RG->>Quad: Draw()
    end
    RG->>Driver: PopRT when pass.pop requires it
    RG->>Driver: apply post_state
  end
```

## Render-target push/pop behavior

The graph drives the backend RT stack through `BaseDriver`.

| Graph/driver operation | Meaning |
|---|---|
| `PushRT(handle)` | Bind an RT for rendering using the backend's normal set/clear path. If another RT is current, it is popped first. |
| `PushRTLoad(handle)` | Bind an RT while preserving/loading existing contents. Used when `push=false` and the target was not already current. |
| `PopRT()` | End RT rendering and resume backbuffer/offscreen handling. Backends also transition resources or generate mips. |
| `BindOffscreenTarget(false)` | Used for offscreen mode when a pass targets the default output instead of a named RT. |

Graph flags:

- `push=true`, `pop=true`: normal isolated pass.
- `push=true`, `pop=false`: opens a target and leaves it current for a later continuation pass.
- `push=false`, `pop=false`: continue rendering into an already-open target.
- `push=false`, `pop=true`: continue/load a target and close it after drawing.

The SceneTemplate graph uses this for deferred composition, deferred light volumes, and forward transparent rendering into the same `Deferred` target.

Backend-specific `PopRT()` responsibilities:

- D3D11 and OpenGL generate mips for RTs marked `GenMips`.
- D3D12 transitions color/depth resources to shader-readable states.
- Vulkan ends the active render pass and transitions color/depth images to shader-read layouts.
- All backends reset `CurrentRT` or bind the active offscreen target as appropriate.

## Standard deferred pipeline

The common SceneTemplate graph follows this frame shape:

```mermaid
flowchart TD
  Shadow["Shadow Depth -> DepthPass"] --> ShadowAccum["Shadow Accumulation -> ShadowAccum"]
  GBuffer["GBuffer -> GBuffer RT"] --> ShadowAccum
  ShadowAccum --> ShadowBlur["Shadow Blur V/H"]
  GBuffer --> Deferred["Deferred fullscreen -> Deferred RT"]
  ShadowBlur --> Deferred
  Deferred --> LightVolumes["Deferred Light Volumes, additive, same Deferred RT"]
  LightVolumes --> Copy["Opaque Scene Copy -> Extra16F"]
  Copy --> Forward["Forward Transparent -> Deferred RT"]
  Deferred --> LightAdd["Light Add -> Extra16F"]
  LightAdd --> Luminance["Adapt/Store Luminance"]
  Luminance --> Bloom["Bright + Bloom Blur"]
  Bloom --> HDR["HDR Composition -> ExtraHelper"]
  HDR --> BackBuffer["BackBuffer final_quad"]
```

DayScene adds more post-processing, such as god rays and depth-of-field/CoC passes. T8ditor and SceneTemplate use smaller graph variants oriented around editor/runtime viewport needs.

The DayScene `God Rays` calculation pass reads `GBuffer:DEPTH` and `DepthPass:DEPTH`, writes storage-enabled `GodRaysCalc:COLOR0`, and dispatches `ceil(width/8) x ceil(height/8) x 1`. Its existing `LIGHT_RAY_MARCHING` fullscreen draw remains the explicit raster mode and the fallback for desktop GL below 4.3 or OpenGL ES. DayScene also declares optional compute implementations for the God Rays horizontal/vertical blur, Bright, and HDR Composition passes; their existing fullscreen pixel-shader draws remain in the same descriptors. Shadow blur and 512x512 bloom blur remain raster after matched tests exposed unacceptable R8 quantization and cross-frame parity differences respectively. `LIGHT_ADD`, luminance adaptation, CoC, DoF, deferred lighting, copies, and final presentation remain graphics passes.

Every maintained scene graph now exposes the shared Bright and HDR Composition compute alternatives: DayScene, MinecraftScene, Quake3Mock, RagdollEditor, SandboxScene, SceneTemplate, and T8ditor. Graphs that previously wrote Bright directly into `BloomAccum` now use a separate storage-enabled `BrightPass`, preserving the existing raster bloom H/V ping-pong before composition. God Rays compute remains DayScene-specific because the other graphs do not author that effect.

Minecraft additionally writes `TorchParticles` with `CS_TorchParticles`. The compute kernel
needs only the main camera, authored emitter state, and frame time, and writes every output
pixel so no clear or atomic blend is required on compute-capable backends. `Light Add` samples
that texture together with `Deferred`, placing the fire before luminance adaptation and bloom.
The fallback pass clears `TorchParticles` to transparent, preserving base-only rendering on
desktop GL below 4.3 and OpenGL ES.

The particle workload is logically independent of shadow-map, GBuffer, and deferred-lighting
generation, so a future dedicated compute queue could dispatch it early and overlap those
graphics passes. The current D3D12 and Vulkan implementations record compute and graphics on
one graphics command list/queue, while D3D11 uses one immediate context; JSON passes also
execute serially. Therefore moving the pass earlier changes order but does not create GPU
parallelism. A real overlap implementation requires a compute queue, queue-owned descriptors
and command buffers, and a fence/semaphore before `Light Add` samples the storage result.
That synchronization can cost more than this small effect, so the current implementation
uses the existing same-queue UAV/write-to-sampled-read barrier.

`--postProcessMode compute` selects every declared compute alternative for A/B testing, while `raster` selects all authored graphics or clear fallbacks. Selection is per render-graph pass rather than a Cartesian shader-key permutation. Desktop GL 4.3+ participates through its own compute implementation; older desktop GL and OpenGL ES follow the authored fallback. `auto` is rejected.

A successful dispatch writes the pass target without executing its draw list and still applies
the authored `post_state`. If pipeline creation is unavailable or a dispatch fails, execution
falls through to the same pass's graphics draw. Compute-only passes can author an empty draw
list plus a clear color as their unsupported-backend behavior; Minecraft uses this to produce
a transparent torch-particle target on OpenGL.

Use the unified `--postProcessMode compute|raster` selector for God Rays and other post-processing alternatives. Older desktop GL and OpenGL ES select the raster fallback when compute is requested.

## Fullscreen and final quads

`RenderQuad::Create()` creates the fullscreen quad primitive and precompiles many `FS_Quad` pass variants:

- deferred composition,
- fullscreen copy variants,
- blur passes,
- bright/HDR/luminance/DoF passes,
- backbuffer/final pass,
- god rays,
- SSAO,
- ray marching,
- light add,
- fade and lens flare passes.

During graph execution:

- `fullscreen_quad` draws use `quads[0]`.
- `final_quad` also currently uses `quads[0]`; its distinct type mainly changes the intent and makes sure input textures are rebound before final output.
- Mesh draw commands use the provided mesh `PrimitiveInst` array.

The `quads` comment in `RenderGraph.h` says `quads[7] = final`, but `RenderGraph::ExecutePass()` currently draws `quads[0]` for both fullscreen and final quad types. Editor debug overrides may draw selected RTs with other quad instances outside the graph.

## Environment and material texture slots

`RenderGraph.h` reserves slots for environment and advanced material resources:

| Slot | Meaning |
|---|---|
| 10 | diffuse IBL |
| 11 | specular IBL |
| 12 | BRDF LUT |
| 13 | Charlie IBL |
| 14 | Charlie LUT |
| 15 | Sheen E LUT |
| 16-23 | advanced material maps such as sheen, clearcoat, occlusion, specular, transmission |
| 25 | lightmap |

When `bind_environment_map` is true, the graph binds sky/environment resources to both fullscreen quads and mesh instances as appropriate. When false, it clears those slots to avoid leaking a previous pass's resources.

## Scene and editor integration

Examples:

- `DayScene` loads `Scenes/DayScene_RenderGraph.json`, creates RTs, caches RT handles, and calls `m_renderGraph.Execute()` each frame.
- `SceneTemplate` can choose a graph from a `.t8scene` render profile, falls back to `Scenes/SceneTemplate_RenderGraph.json`, and supports viewport/final-output RT overrides.
- `Quake3Mock`, `SandboxScene`, and `RagdollEditor` each load their own graph JSON.
- T8ditor loads `Scenes/T8ditor_RenderGraph.json`, copies visible editor objects into a contiguous mesh array, executes the graph, and can override the backbuffer with a selected RT debug texture afterward.
- `MeshEditorPanel` uses `Scenes/RagdollEditor_RenderGraph.json` for the embedded mesh editor view.

`GetRTHandle(name)` is used by scenes/editor overlays to access graph-created RTs for:

- debug RT viewing,
- adapting older pass handle fields,
- depth textures for wireframe overlays,
- benchmark/offscreen capture routing.

## Extension points

To add a new render graph feature:

1. Add fields to `RenderGraphDescriptor.h` if the JSON schema needs new data.
2. Add string mappings in `RenderGraph.cpp` for new formats, signatures, state names, or built-ins.
3. Precompile the matching shader pass in `RenderQuad::Create()`, `RenderMesh::GatherInfo()`, or the relevant primitive.
4. Extend `ExecutePass()` for new draw types, built-in texture sources, camera selectors, or pass-level behavior.
5. Update graph JSON files in `Assets/Scenes`.
6. Verify D3D12/Vulkan PSO behavior if the change alters RT formats, topology, input layout, or resource binding.

## Legacy and Cascaded Shadow Sampling

Legacy graphs such as DayScene do not declare `shadow_projections`. Their depth
pass still uses the selected light camera, while the shared shadow-composition
shader consumes the fixed-size shadow-sampling payload introduced for cascades.
[RenderQuad::UploadShadowSamplingCB](../../T850/Framework/src/scene/RenderQuad.cpp)
must bridge those contracts: one view using the existing light VP matrix, a
whole-texture atlas transform, the legacy shadow-map resolution, and the current
shadow bias/minimum light. Upload this payload on HLSL backends and copy it into
the loose-uniform payload on OpenGL. An empty projection list must not skip the
upload or reuse previous cascade values.

Fixed on 2026-09-14: the cascade integration returned early for empty projection
lists, leaving legacy shadow composition without initialized shadow matrices and
parameters. Explicit cascade projections retain their existing path. The shared
[self-test suite](../../T850/Framework/src/game/GameSelfTest.cpp) now includes
`T-SHADOW-LEGACY-01`, covering legacy data, an explicit two-cascade payload, and
returning from cascades to legacy rendering without stale matrices or splits.

Verification used the working `Q3.8_v2` checkout with matched DayScene snapshot
replays at 1280x720. D3D11/D3D12/Vulkan courtyard shadow depth and accumulation
matched exactly; 17 of 18 dumped targets matched within two 8-bit levels. The
final backbuffer retained small differences, so this is not exact final-frame
parity. OpenGL has a pre-existing full-kernel blur correction relative to the
reference: a temporary old-kernel probe made shadow accumulation, deferred
lighting and god rays exact matches. The corrected blur was restored, and its
shadow/deferred targets repeated exactly; final-frame variation remained.

x64 Debug/Release builds and all 54 self-tests passed. ARM64 Debug/Release
compile/link passed, without ARM64 execution. Minecraft D3D12/Vulkan smoke captures
with four cascades, draw distance four and one enemy completed without errors;
all four atlas tiles contained rendered depth. These are focused shadow gates,
not a full scene/editor/platform visual matrix. Raw snapshots, images and reports
from this run are local ignored outputs under `bin/x64/Release` and
`VisualBaselines/day-shadow-regression`.

## Known limitations and gotchas

- Execution is JSON order, not topologically sorted graph order.
- Dependency edges reflect declared sampled RT attachments from their most recent prior writer; execution remains authored JSON order.
- Unknown render-graph JSON keys are rejected during strict parsing.
- Unknown signatures log an error but resolve to an empty valid `ShaderKey`, which may cause a later shader miss rather than a parse failure.
- `clear_depth` exists in the descriptor but is not directly used by the current clear call.
- State restoration is explicit. If a pass sets blend/depth/cull without `post_state`, later passes inherit that state.
- `@environment_map` is documented in comments as a possible built-in source, but current execution uses `bind_environment_map`.
- Pass skip logic for shadows/SSAO depends on specific pass names; the unchanged-shadow cache recognizes `shadow_depth` passes and legacy all-mesh `SHADOW_MAP_PASS` passes instead. Its two-part key is an exact byte vector compared byte-for-byte (not a hash): it includes mesh texture pointers, the RT handle/format/size, and camera/light/mesh/material/bone inputs, but not texture contents; it only handles plain graphics mesh passes. It assumes shadow-target contents persist across frames while no pass writes them, including when no clear/push/pop is recorded.
- `push=false`/`pop=false` continuation passes require careful ordering and can leave a target current longer than expected.
- D3D11/GL mip generation on pop is implemented, but D3D12/Vulkan mip generation is not equivalent in this path.
- `RenderGraph::Execute()` needs a contiguous `PrimitiveInst` array; editor code copies visible objects into one before executing.

## Debugging checklist

1. Check `[RenderGraph] Loaded` and `[RenderGraph] Created RT` logs for descriptor load and RT allocation.
2. Check `[RenderGraph] Built graph` node/edge count after `CreateRenderTargets()`.
3. Use `PrintGraph()` at debug log level to inspect pass dependencies and RT handles.
4. Verify JSON pass order when an input samples an RT written by another pass.
5. Confirm `GetRTHandle(name)` returns a non-negative handle for each expected RT.
6. For black fullscreen passes, verify `inputs[].source` and `slot` match the shader's expected texture registers.
7. For missing mesh output, verify draw `signature`, mesh index selection, pass camera, and depth/cull state.
8. For wrong blending or culling, check both `state` and `post_state`.
9. For D3D12/Vulkan issues, inspect RT format/depth format changes because they create distinct PSO/pipeline entries.
10. For editor output issues, confirm the editor passed a contiguous mesh array and the intended final-output RT.
