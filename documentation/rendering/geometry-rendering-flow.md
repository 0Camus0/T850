# Geometry Rendering Flow

Status: verified against source on 2026-08-19.

This document follows a mesh from scene/editor ownership through `PrimitiveInst`, `RenderGraph`, `RenderMesh` / `RenderSkinnedMesh`, state tracking, shader and PSO selection, vertex/index buffer binding, and the final API `DrawIndexed` call.

Related documents:

- [Loading geometry](../geometry/loading-geometry.md)
- [Dependency map](../dependency-map.md)
- [Shader management](shader-management.md)
- [Textures, samplers, and IBL](textures-and-ibl.md)
- [Render graph](render-graph.md)
- [Animation system](../animation/animation-system.md)

## Purpose and responsibilities

Geometry rendering is where per-instance scene state, shared mesh assets, material data, pass signatures, and backend API state meet.

The runtime path is still centered on `PrimitiveInst::Draw()` and `RenderMesh::Draw()` / `RenderSkinnedMesh::Draw()`. `RenderQueue` and `DrawItem` types exist as scaffolding for a future flat, sortable queue, but the current draw path still walks each `RenderMesh` instance directly.

```mermaid
flowchart LR
  Scene["Scene or T8ditor"] --> Inst["PrimitiveInst"]
  RG["RenderGraph pass"] --> Inst
  Inst --> Base["PrimitiveBase"]
  Base --> Static["RenderMesh::Draw"]
  Base --> Skin["RenderSkinnedMesh::Draw"]
  Base --> Mutable["MutableMesh::Draw"]
  Static --> Tracker["MeshDrawStateTracker"]
  Skin --> Tracker
  Mutable --> Tracker
  Tracker --> API["DeviceContext + buffers"]
  Static --> Shader["BaseDriver::GetShader"]
  Skin --> Shader
  Shader --> PSO["D3D12/Vulkan/WebGPU pipeline or GL/D3D11 shader bind"]
  API --> Draw["DrawIndexed"]
```

## Key files and classes

| File/class | Role |
|---|---|
| `Framework/include/scene/PrimitiveInstance.h` | Per-scene instance wrapper: transform, visibility, global key, override textures, environment map, physics links. |
| `Framework/src/scene/PrimitiveInstance.cpp` | Composes transforms and bridges instance state into `PrimitiveBase::Draw()`. |
| `Framework/include/scene/PrimitiveBase.h` | Abstract render primitive interface and shared per-draw state fields. |
| `Framework/include/scene/PrimitiveManager.h` / `Framework/src/scene/PrimitiveManager.cpp` | Owns primitive allocations and factory entry points for imported meshes, mutable meshes, quads, and splines. |
| `Framework/src/scene/RenderGraph.cpp` | Sets per-pass `ShaderKey` signatures and brackets multi-mesh pass scopes. |
| `Framework/src/scene/RenderMesh.cpp` | Static mesh draw path: culling, sorting, material CBs, shader selection, VB/IB binding, texture binding, draw calls. |
| `Framework/src/scene/RenderSkinnedMesh.cpp` | Skinned mesh draw path: bone texture, skinned shader variants, skinned wireframe/skeleton debug. |
| `Framework/include/scene/MutableMeshData.h` / `Framework/src/scene/MutableMeshData.cpp` | Validated CPU-owned procedural vertex/index/section/material snapshots and bounds. |
| `Framework/include/scene/MutableMesh.h` / `Framework/src/scene/MutableMesh.cpp` | Backend-neutral procedural primitive: complete snapshot replacement, culling, material sections, shader/texture binding, and buffer retirement. |
| `Framework/include/scene/RenderContainer.h` / `Framework/src/scene/RenderContainer.cpp` | Generational render-instance slots, active-instance compaction, cameras/resources, and render-graph execution. |
| `Framework/include/scene/RenderQueue.h` | Future flat draw-list structures plus current `MeshDrawStateTracker` declaration. |
| `Framework/src/scene/RenderQueue.cpp` | State tracker implementation for deduping binds across a pass. |
| `Framework/include/scene/MeshPool.h` and `Framework/src/scene/MeshPool.cpp` | Shared vertex/index pool buffers used by mesh assets. |
| `Framework/include/video/BaseDriver.h` | `DeviceContext`, buffers, shaders, driver interfaces, and `RetireBuffer()` lifetime contract. |
| API buffer/context files under `Framework/src/video/*` | Backend mappings for VB/IB bind, topology, constant buffers, and `DrawIndexed`. |

## High-level runtime flow

Frame slot waits: the Win32 and Linux frameworks call
`BaseDriver::WaitForFrameSlot()` before `ProcessInput()` for D3D12, Vulkan and
Metal (Android Vulkan waits in `BeginFrame()`; WebGPU uses the no-op default),
and `BeginFrame()` reuses that wait so the CPU wait for the GPU is not added to
input latency and a frame waits at most once. Vulkan and D3D12 keep three swapchain images but queue two
frames by default (`T850_VULKAN_FRAMES` / `T850_D3D12_FRAMES=1|2|3`), like Metal
with `T850_METAL_FRAMES=1|2|3`; `BaseDriver::FramesInFlight()` reports the queued
count. On Vulkan the 2-frame default makes scene 7 differ slightly from `=3` and
pre-change pictures (ball water level one frame earlier; 6 % pixels, 0.09 % >8/255);
`T850_VULKAN_FRAMES=3` is byte-identical, and scenes 0, 1, 2, 5, 6 are identical
with 2 or 3. Compute readback staging buffers and shared frame constants are released in
the driver shutdown path before the device/allocator is destroyed.

```mermaid
sequenceDiagram
  participant RG as RenderGraph
  participant Inst as PrimitiveInst
  participant Mesh as RenderMesh/RenderSkinnedMesh
  participant Tracker as MeshDrawStateTracker
  participant Driver as BaseDriver
  participant DC as DeviceContext

  RG->>Inst: SetGlobalKey(pass signature)
  RG->>Inst: SetTexture / SetEnvironmentMap
  RG->>Inst: Draw()
  Inst->>Inst: use Final transform
  Inst->>Mesh: copy textures/env/key to PrimitiveBase
  Inst->>Mesh: Draw(world, viewProj)
  Mesh->>Tracker: Begin or reuse pass scope
  Mesh->>Driver: GetShader(finalKey)
  Mesh->>DC: bind topology/VB/IB/CB/textures
  Mesh->>Driver: ShaderBase::Set()
  Mesh->>DC: DrawIndexed(count, startIndex, baseVertex)
  Mesh->>Tracker: End if private scope
  Inst->>Mesh: restore previous PrimitiveBase state
```

## `PrimitiveInst`: scene instance to primitive draw

`PrimitiveInst` is the per-scene wrapper around a shared `PrimitiveBase` implementation.

It stores:

- `pBase`: the concrete primitive (`RenderMesh`, `RenderSkinnedMesh`, `RenderQuad`, etc.).
- `pViewProj`: pointer to the view-projection matrix used for the draw.
- transform matrices: `Scale`, `RotationX`, `RotationY`, `RotationZ`, `Position`, and final `Final`.
- `gKey`: global pass/effect key supplied by the scene or render graph.
- per-instance override textures and environment map.
- `InstanceMaterialMaps`: when true, the instance's slots 0 (base colour), 3 (normal) and 6
  (metallic-roughness) take priority over the shared material's maps in `RenderMesh::Draw()`.
  Otherwise material textures win and instance slots are only fallbacks (slot 3 for normals).
  It is a plain flag, not a `ShaderKey` bit, so it adds no shader permutation; the mesh's own
  material must declare those maps for the textured permutation to exist (Backyard balls ship
  1×1 placeholders for exactly this).
- visibility and physics/ragdoll handles.

`PrimitiveInst::Update()` composes the world matrix as:

```text
Final = Scale * RotationX * RotationY * RotationZ * Position
```

`PrimitiveInst::Draw()`:

1. Early-outs when not visible or no primitive is bound.
2. Saves the current mutable state on `pBase`.
3. Copies instance textures, environment map, global key, brightness, parallax state and the `InstanceMaterialMaps` flag into `pBase`.
4. Calls `pBase->Draw(&Final.m[0][0], &pViewProj->m[0][0])`.
5. Restores the previous `pBase` state.

The save/restore behavior allows several `PrimitiveInst` objects to reference the same primitive resource while still supplying per-instance draw state.

## Mutable procedural geometry and stable instances

`MutableMesh` is the procedural `PrimitiveBase` implementation. A worker or gameplay system builds a complete `MutableMeshSnapshot`, but `ReplaceSnapshot()` validates and commits it only on the render/main thread. The primitive reuses mesh shader permutations for forward, GBuffer, shadow-map, and radial-depth passes; it supports material sections, optional slot-0 `DiffuseTex`, and AABB frustum culling.

Pass eligibility is checked before frustum extraction, constant preparation,
or geometry binding. A mesh with no eligible material sections records
`render.mutable_mesh.empty_pass` and returns without changing draw state.
This avoids preparing opaque-only terrain for the transparent pass while
preserving mixed opaque/transparent section behavior. Non-GL draws reuse the
shared frame cache with `Kind::Mutable` (its own point-light filtering rules
are preserved); OpenGL keeps its combined-buffer path.

`PrimitiveManager::CreateMutableMesh()` allocates and creates the primitive with the manager's `EngineContext`, stores it with the other owned primitives, and returns its index for `GetPrimitive()` access.

Replacement creates the new vertex/index buffers before retiring the old pair.
D3D11 and OpenGL use the default immediate `BaseDriver::RetireBuffer()` behavior.
D3D12 and Vulkan retain replacements until their in-flight frames advance;
WebGPU retirement is submission-completion-driven inside `WebGPUContext`.

Every successful `ReplaceSnapshot()` (including an empty snapshot) increments
`MutableMesh::GeometryRevision()`. The unchanged-shadow cache includes that revision in
its small per-frame key part and the snapshot version, sections and materials in its large
part, so replacing terrain or chunk geometry redraws the shadow map even when the caller
leaves `MutableMeshSnapshot::version` at 0 and the new geometry has the same counts and
bounds.

`RenderContainer` stores instances in reusable slots addressed by `RenderInstanceHandle {index,generation}`. Removal invalidates the old generation, and stale handles cannot access a replacement instance. Before `RenderGraph::Execute()`, the container compacts active slots into a contiguous scratch array because the graph still consumes `PrimitiveInst* + count`.

Voxel chunk construction, streaming, and edit policy are documented in [Mutable voxel terrain](../terrain/voxel-terrain.md).

## RenderGraph bridge

`RenderGraph::ExecutePass()` sets the pass signature before each mesh draw:

1. `ResolveSignature(draw.signature)` creates a pass `ShaderKey`.
2. `extra_signatures` are OR'd into that key.
3. Each target `PrimitiveInst` receives `SetGlobalKey(sig)`.
4. `PrimitiveInst::Draw()` is called.
5. The instance is reset to a forward pass key afterward.

`RenderGraph` also opens a pass-scoped `MeshDrawStateTracker::Begin()` around multi-mesh draw sections and closes it with `End()`. This lets state dedupe survive across multiple `RenderMesh::Draw()` calls inside the same graph pass.

Without an outer pass scope, `RenderMesh::Draw()` and `RenderSkinnedMesh::Draw()` create a private tracker scope, preserving legacy per-draw behavior.

`RenderGraph::Execute()` also keeps unchanged shadow-depth passes (`pass.kind ==
"shadow_depth"` or legacy all-mesh `SHADOW_MAP_PASS` passes) from redrawing. Its exact
two-part byte key rebuilds the small part every frame from pass target/state descriptors,
draw lists/signatures, light and camera/projection state, quality settings, and each
drawn instance's index/base pointer/visibility/transform/masks, skinned flags and
`MutableMesh` geometry revision; skinned bone texture data is compared directly with the
previous stored pose data rather than copied into the key. The large part is built only
when the small part equals the previous frame's small part and covers mesh/subset/geometry
identity, full subset `ShaderKey` (including `NO_ALPHA_TEST`), material asset
parameters/textures, legacy material fields, and mutable mesh snapshot/sections/materials
(including runtime `alphaMode`). A small-part change redraws immediately and invalidates
the stored large part (one extra redraw on the first still frame rebuilds/stores it); a
large-only change while still is caught by the large comparison and redraws; when both
match, the pass is skipped without touching the depth target and still applies its state
side effects; see [Unchanged Shadow Map Cache](render-graph.md#unchanged-shadow-map-cache).

## Static mesh draw path

`RenderMesh::Draw()` is the main static geometry path.

```mermaid
flowchart TD
  Start["RenderMesh::Draw(world, vp)"] --> Context["Resolve driver/deviceContext/camera/pass"]
  Context --> Cull["Classify geometry AABBs against frustum"]
  Cull --> SortGeo["Sort geometry order by pass/material/depth groups"]
  SortGeo --> LoopGeo["For each visible geometry"]
  LoopGeo --> CBs["Build instance buffer; reuse shared frame block on key match"]
  CBs --> VB["Resolve vertex buffer: mesh pool or legacy VB"]
  VB --> SortSub["Sort subsets"]
  SortSub --> LoopSubset["For each drawable subset"]
  LoopSubset --> SubCull["Subset/cluster culling"]
  SubCull --> Mat["Fill material constant buffer from MaterialAsset"]
  Mat --> IB["Resolve index buffer: mesh pool or legacy IB"]
  IB --> BindGeom["Bind topology + VB + IB through MeshDrawStateTracker"]
  BindGeom --> Key["Build final ShaderKey"]
  Key --> Shader["GetShader(finalKey), Shader::Set"]
  Shader --> BindCB["Bind frame/instance/material CBs"]
  BindCB --> Textures["Bind material/env/pass textures"]
  Textures --> Draw["DeviceContext::DrawIndexed"]
```

### Pass and camera setup

`RenderMesh::Draw()` reads the current pass from `gKey.getPass()`. It uses `SceneProps::GetPrimaryCamera()` as the render camera, but can use `SceneProps::pCullingCamera` for GBuffer/Forward culling when available.

The draw path extracts frustum planes once per draw. It can classify geometry AABBs serially or in parallel through the engine thread pool when the mesh count is large.

### Culling and subset filtering

Static meshes use multiple levels of culling/filtering:

- geometry AABB frustum test,
- subset AABB frustum test when the parent geometry is intersecting,
- optional cluster culling for GBuffer when culling metadata is ready.

Subset pass rules:

- `GBUFFER`, `SHADOW_MAP`, and `RADIAL_DEPTH` draw only non-forward-only subsets.
- `FORWARD` draws only forward-only subsets.
- A subset is forward-only when `alphaMode == BLEND` or `transmissionFactor > 0`.

Mesh fragment depth comes from rasterization in `FORWARD`, `GBUFFER`, `SHADOW_MAP` and the
shader-only `DEPTH_PRE_PASS` variant: `FS_Mesh` writes no `SV_Depth`, `gl_FragDepth`,
`frag_depth` or `[[depth(any)]]`. The shadow-map and depth-pre fragments return `void` in
HLSL/MSL/WGSL but still run `ApplyAlphaMask` (discard). `RADIAL_DEPTH_PASS` is the only mesh
pass with a custom depth write (`gl_FragDepth` radial distance, implemented in
`FS_Mesh.glsl`). GLES 3.0/3.1 keeps `gl_FragDepth` in the G-buffer and shadow passes because
it has no clip control; desktop GL relies on `glClipControl(GL_ZERO_TO_ONE)`. No mesh
pipeline sets a depth bias or slope-scaled depth bias.

Alpha-mask discard is a per-material variant: `ShaderKey::NO_ALPHA_TEST` is set for
`alphaMode` OPAQUE (0) and BLEND (2), and omitted for MASK (1). `RenderMesh::GatherInfo()`
reads `alphaMode` once and writes the bit into the material key; the same key prewarms
only that material's variant for the base key, `FORWARD`, `GBUFFER`, `SHADOW_MAP`,
`RADIAL_DEPTH` and parallax. `RenderMesh::Create()` keeps parsing `alphaMode` for the
legacy field and `MaterialAsset` but does not change the key; `RenderMesh::Draw()` and
`RenderSkinnedMesh::Draw()` start from `SubSetInfo::key` (which already carries the bit)
and do not re-derive it. `RenderSkinnedMesh::Create()` recompiles its passes from
`subset.key` and creates only that variant. `MutableMesh::CompileShaders()` keeps both
variants for `GBUFFER`, `SHADOW_MAP` and `RADIAL_DEPTH` (materials can change at run
time) and only `NO_ALPHA_TEST` for `FORWARD`/`NONE` (where `DrawsInPass()` admits only
BLEND); its draw key sets the bit for non-MASK sections.
`BackyardScene::EnsureWaterShaderPermutations()` creates the variant selected by the
loaded water mesh's `alphaMode` (prewarming both only if the material is not resolved).
`FS_Mesh.*` wraps `ApplyAlphaMask` in `#ifndef NO_ALPHA_TEST`; the define alone decides,
and cutout (MASK) materials keep the discard branch unchanged. A separate
`FORWARD_PASS` scene-depth discard is not alpha-mask and is kept for all variants.

This is why transparent/transmission materials are drawn in a forward pass after deferred opaque work.

### Sorting

Geometry and subsets are sorted before drawing:

- Forward pass groups transmission before other transparent subsets and sorts by depth.
- GBuffer/shadow/radial-depth group opaque and masked subsets.
- Remaining ordering falls back to final shader key bits to reduce shader/PSO switches.

This is not yet a global scene-wide sort. It is per `RenderMesh::Draw()` call, with cross-instance state dedupe supplied by `MeshDrawStateTracker` when the render graph opens a pass scope.

## Material and constant buffers

Per geometry, `RenderMesh::Draw()` builds:

- `MeshInstanceCBuffer`: `WVP`, `World`, `WorldView`, `TimeParams`.
- `MeshFrameCBuffer`: light data, camera data, parallax settings, packed lights.
- `MeshMaterialCBuffer`: material parameters and UV transforms for the current subset.

Material data source:

1. Prefer `sub_info->matAsset` and `MaterialAsset::params/textures`.
2. Fall back to legacy `SubSetInfo` material fields if `matAsset` is missing.

The frame block depends only on the camera, the lights and the parallax settings, not on the
mesh. Static/skinned and mutable meshes share `RenderMesh::SharedFrameConstants` on non-GL
backends: `Acquire()` keys on the mesh kind and the exact camera matrices/planes/FOV, active
lights and their fields, light scales/enables, scene pointer and parallax tuple; a key match
reuses one CPU block and one GPU constant buffer, a miss refills and calls `Commit()`
(`UpdateFromBuffer` plus `ForgetConstantBuffer(0)`). `RenderMesh::FillSharedFrameConstants()`
keeps the static/skinned packing and the mutable packing separate so their outputs are
unchanged. OpenGL keeps the old per-geometry frame fill and the legacy combined
`RenderMesh::CBuffer`; the combined instance/frame/material copies are built only when
`UsesGLSL()`. The water GPU parameters are built once per `Draw()` call and assigned to each
subset material buffer.

On OpenGL, the path binds the legacy combined `RenderMesh::CBuffer` at slot 0. On
D3D11/D3D12/Vulkan/Metal/WebGPU, the path binds split buffers:

- slot 0: frame data (the shared buffer when available),
- slot 1: instance data,
- slot 2: material data.

`MeshDrawStateTracker::UpdateAndBindConstantBuffer()` compares the new data against the
buffer's last system-memory copy. It updates and binds only when the contents or bound slot
changed. `BindConstantBuffer()` binds an already-uploaded shared frame buffer; it re-emits
`Set()` for D3D12 root bindings after a shader change because `OnShaderChanged()` clears the
tracked CB slots. `RenderMesh`, `MutableMesh` and `RenderSkinnedMesh` all use the same
shared frame cache and fall back to their per-geometry frame buffer if creation fails.

The shared frame cache is process-global GPU state, not a per-driver member.
`RenderMesh::SharedFrameConstants::ReleaseAll()` releases both cached buffers (`Static` and
`Mutable`) and clears `gpu`/device/key/valid; it is safe when nothing was acquired and
idempotent. `BaseDriver::DestroyShaders()` calls it as the common shutdown hook: every
backend's `DestroyDriver()` reaches it after its last GPU work and before destroying the
device, Vulkan allocator or WebGPU context/state (the WebGPU destructor's `DestroyDriver()`
runs while `WebGPUDriverState` is still alive). This also covers `ChangeAPI`, Android Vulkan
runtime recreation and WebGPU device recovery. The device/API-object address check in
`Acquire()` is only a second guard because addresses can be reused after driver recreation;
it is not a substitute for releasing the buffers at shutdown.

Rule for future GPU caches: no process-global GPU object without an explicit release in the
driver shutdown path.

## Vertex and index buffer binding

The preferred runtime path uses shared mesh pools populated by `MeshAssetCache`:

- `MeshInfo::vbPoolAlloc` selects a `VertexPool`.
- `SubSetInfo::ibPoolAlloc` selects an `IndexPool`.
- `VertexPool::GetGPUBuffer()` / `IndexPool::GetGPUBuffer()` return the shared GPU buffers after explicit upload.
- Draw calls pass `offsetElems` values as `startIndex` and `baseVertex`.

Fallbacks still exist:

- `MeshInfo::VB` for legacy per-geometry vertex buffers.
- `SubSetInfo::IB` for legacy per-subset index buffers.

If no uploaded VB/IB can be resolved, the subset/geometry is skipped and an error is logged.

```mermaid
flowchart LR
  MeshInfo["MeshInfo"] --> VBAlloc["vbPoolAlloc valid?"]
  VBAlloc -->|yes| VPool["MeshAssetCache::GetVertexPool"]
  VBAlloc -->|no| LegacyVB["MeshInfo::VB"]
  VPool --> VBGPU["VertexPool::GetGPUBuffer"]
  Subset["SubSetInfo"] --> IBAlloc["ibPoolAlloc valid?"]
  IBAlloc -->|yes| IPool["MeshAssetCache::GetIndexPool"]
  IBAlloc -->|no| LegacyIB["SubSetInfo::IB"]
  IPool --> IBGPU["IndexPool::GetGPUBuffer"]
  VBGPU --> Bind["BindIndexedGeometry"]
  LegacyVB --> Bind
  IBGPU --> Bind
  LegacyIB --> Bind
```

`MeshDrawStateTracker::BindIndexedGeometry()` dedupes:

- primitive topology,
- vertex buffer pointer/stride/offset,
- index buffer pointer/index format.

It calls:

- `DeviceContext::SetPrimitiveTopology()`,
- `VertexBuffer::Set()`,
- `IndexBuffer::Set()`.

## Shader selection and PSO resolution

For each drawable subset, `RenderMesh::Draw()` builds the final shader key:

1. Start from `SubSetInfo::key` (material features, `NO_ALPHA_TEST` from `GatherInfo`, plus vertex-layout bits).
2. Set the global pass from `gKey.getPass()`.
3. OR low feature/toggle bits from `gKey`.
4. Add `PARALLAX` for `FORWARD` or `GBUFFER` when the subset has a height map and parallax is enabled.
5. Resolve the shader through `BaseDriver::GetShader(finalKey)`.

After `s->Set(*deviceContext)`:

- D3D11 binds VS/PS/input layout.
- OpenGL binds a linked program and enables shader-reflected attributes.
- D3D12 resolves and binds a PSO from shader, current RT formats, blend/depth/cull, and topology.
- Vulkan resolves and binds a graphics pipeline from shader, render pass/format, topology, vertex stride, blend/depth/cull.
- WebGPU resolves a driver-owned render pipeline from program/layout/render state and binds it on the active render-pass encoder.

`MeshDrawStateTracker::OnShaderChanged(s)` is called after shader bind. This invalidates cached texture and CB bindings when the shader changes, which is required because D3D12 texture/root-parameter mappings are per shader.

## Texture binding

Static mesh texture binding is feature-driven:

- If the shader key has `DIFFUSE_MAP`, bind base color to slot 0.
- If it has `NORMAL_MAP`, bind normal to slot 3.
- If it has `HEIGHT_MAP`, bind height/parallax to slot 5.
- Advanced PBR maps bind to the material texture slots described in the render graph and shader docs.

The graph/scene can also inject per-pass textures into `PrimitiveInst::Textures`, such as:

- scene depth (`Textures[7]`),
- scene color (`Textures[9]`),
- IBL/environment textures (slots 10-15).

For static meshes, `RenderMesh::Draw()` uses `MeshDrawStateTracker::ShouldBindTexture()` and `ShouldBindEnvMap()` to skip redundant texture binds across subsets and across mesh instances in a render-graph pass scope. Samplers are still set each time because the backend may need per-shader sampler-slot lookup.

## `DrawIndexed`

The final draw call uses one of three paths:

| Path | Call |
|---|---|
| Cluster culling path | `DrawIndexed(cluster.indexCount, subsetIndexOffset + cluster.indexOffset, vertexPoolOffset)` |
| Shared pool subset | `DrawIndexed(subsetIndexCount, subsetIndexOffset, vertexPoolOffset)` |
| Legacy fallback | `DrawIndexed(subset.NumVertex, 0, 0)` |

Backend mappings:

| Backend | Mapping |
|---|---|
| D3D11 | `ID3D11DeviceContext::DrawIndexed(indexCount, startIndex, baseVertex)` |
| D3D12 | `ID3D12GraphicsCommandList::DrawIndexedInstanced(indexCount, 1, startIndex, baseVertex, 0)` |
| OpenGL | `glDrawElements()` or `glDrawElementsBaseVertex()`; `startIndex` becomes a byte offset using the bound index format. |
| Vulkan | `vkCmdDrawIndexed(commandBuffer, indexCount, 1, startIndex, baseVertex, 0)` |
| WebGPU | `wgpu::RenderPassEncoder::DrawIndexed(indexCount, 1, startIndex, baseVertex, 0)` |

## Skinned mesh draw path

`RenderSkinnedMesh::Draw()` mirrors much of `RenderMesh::Draw()` but adds skinning requirements:

- If `m_hasSkin` is false, it falls back to `RenderMesh::Draw()`.
- It expects scene simulation to have evaluated the CPU pose. `RenderGraph::Execute()` uploads visible skinned bone textures before opening any render pass.
- It uses the same mesh pool lookup and final key composition.
- The subset key includes `HAS_SKINNING_TEX`, which generates `USE_SKINNING_TEXTURE`.
- It binds the bone texture to vertex-shader slot 24 through `Texture::SetVS()`.

Differences from static meshes:

- The current path does not use static bind-pose AABB culling for skinned subsets because GPU-skinned vertices can move outside bind-pose bounds.
- Some texture binding still reads legacy `SubSetInfo` texture fields directly, although material constants are filled from `MaterialAsset` when available.
- The bone matrix data is sampled in `VS_Mesh.hlsl` from `BoneTexture`.
- Non-GL draws use the shared frame cache (kind `Static`) and bind frame/instance/material
  split buffers directly; OpenGL builds the combined buffer from the same three parts.

```mermaid
flowchart TD
  SkinDraw["RenderSkinnedMesh::Draw"] --> HasSkin{"m_hasSkin?"}
  HasSkin -->|no| Static["RenderMesh::Draw"]
  HasSkin -->|yes| CB["Share frame CB; build instance/material CBs"]
  CB --> Pools["Resolve VB/IB pools"]
  Pools --> Key["Final key includes HAS_SKINNING_TEX"]
  Key --> Shader["GetShader + Shader::Set"]
  Shader --> BoneTex["Bind BoneTexture to VS slot 24"]
  BoneTex --> Draw["DrawIndexed"]
```

## State tracker and RenderQueue status

`RenderQueue` and `DrawItem` are present as Phase C scaffolding:

- `DrawItem` describes one dispatchable submesh draw with sort key, final shader key, pool references, material pointer, constant buffer pointer, and draw ranges.
- `RenderQueue` stores and sorts `DrawItem` entries.
- Its execution path is not wired yet; current rendering still happens through per-instance `RenderMesh::Draw()`.

`MeshDrawStateTracker` is the active optimization layer today. It tracks the last:

- shader,
- textures,
- environment map,
- constant buffers, including `BindConstantBuffer()` for shared frame data, `ForgetConstantBuffer()` after a refill, and invalidation on shader change,
- vertex buffer and stride/offset,
- index buffer and format,
- topology.

It is process-wide and pass-scoped by `Begin()` / `End()`. D3D12 invariants are explicitly considered: `Shader::Set()` is still called each draw because PSO depends on current render state and RT formats, while the tracker only invalidates dependent caches when the shader changes.

## Wireframe and debug geometry

### Static mesh wireframe

`RenderMesh::DrawWireframe()`:

- requires `LineRenderer` and wire geometry buffers,
- uses the active scene camera,
- resolves the same shared vertex pool when available,
- uses per-geometry wireframe index buffers,
- draws through `LineRenderer::DrawLines()`,
- can bind primary/secondary depth textures for overlay depth testing.

Static editor mesh overlays in T8ditor use `EditorLineRenderer`, while Framework wire/debug overlays use `LineRenderer`. Both paths rely on `VS_EditorLine`/`FS_EditorLine`-style shaders for manual overlay depth tests when scene depth textures are bound.

### Skinned mesh wireframe

`RenderSkinnedMesh::DrawWireframe()`:

- uses a dedicated wire shader with skinning bits,
- binds the shared vertex pool or fallback VB,
- binds per-geometry wireframe IBs as `LINE_LIST`,
- binds constant buffers and bone texture,
- optionally binds GBuffer depth textures for manual depth comparison,
- calls `DrawIndexed()` with the wire index count and base vertex.

### Wireframe depth comparison

Wireframe overlays are usually drawn after the deferred scene has been resolved, with hardware depth testing disabled and sampled GBuffer/deferred depth textures bound for a manual depth test. T850 uses reversed-Z depth for D3D12 and Vulkan: depth clears to `0.0`, depth states compare with `GREATER_EQUAL`, and larger normalized depth values are closer to the camera.

For depth-tested wireframe shaders (`FS_WireMesh.*` and `FS_EditorLine.*`), compare sampled scene depth against the rasterized fragment depth from the pixel/fragment stage. On HLSL this is `SV_POSITION.z` as seen by the pixel shader; on GLSL this is `gl_FragCoord.z`. Do not pass clip depth through a regular interpolated varying and recompute `z / w` for the comparison. D3D12 and Vulkan share HLSL source, but Vulkan's HLSL-to-SPIR-V path can expose small interpolation/depth differences, especially on tiny models, as an outline or shell around picked meshes.

The current reversed-Z discard shape is:

```text
discard when sceneDepth > epsilon and wireDepth < sceneDepth * (1.0 - bias)
```

where `wireDepth` must be rasterized fragment depth, not manually reconstructed clip depth.

### Skeleton debug

`RenderSkinnedMesh::DrawSkeleton()`:

- updates CPU skeleton line positions from the current animated pose,
- uploads the skeleton VB,
- draws grey base skeleton lines plus optional highlighted bone sets through `LineRenderer`,
- disables depth testing for the skeleton overlay.

## Extension points

When extending geometry rendering:

1. Add or reuse a `ShaderKey` bit for new compiled shader behavior.
2. Ensure `RenderMesh::GatherInfo()` / `RenderSkinnedMesh` compiles that key for every needed pass.
3. Feed per-instance state through `PrimitiveInst` or through a future `RenderEntity`/`DrawItem`.
4. Add material parameters to `MaterialAsset` and update constant-buffer fill code.
5. Add texture slots consistently across `MaterialAsset`, render graph resource binding, shader registers, and draw binding code.
6. If the feature changes vertex layout, update import, `SubSetInfo`/`MeshInfo`, shader input, and API reflection assumptions.
7. If batching is the goal, continue wiring `RenderQueue::Execute()` instead of adding more per-instance loops.

## Known limitations and gotchas

- `RenderQueue` is not the active executor yet; state dedupe is handled by `MeshDrawStateTracker`.
- `PrimitiveInst::Draw()` mutates and restores shared `PrimitiveBase` state, so missing restore logic can leak state between instances.
- `PrimitiveInst::SetTexture()` does not bounds-check the texture slot.
- `RenderMesh` still carries legacy VB/IB and material fields as fallbacks.
- Skinned meshes do not currently perform conservative animation-aware frustum culling.
- `Shader::Set()` must still be called for every subset/draw on D3D12/Vulkan/WebGPU because pipeline state depends on render state and RT formats.
- Unknown or uncompiled final shader keys cause `GetShader` misses and skipped subsets.
- Mesh pool accessors return null and log when pools are dirty or not uploaded.
- GL shared-pool drawing with nonzero base vertex relies on `glDrawElementsBaseVertex()` on the desktop GL path.

## Debugging checklist

1. Confirm `PrimitiveInst::Visible`, `pBase`, and `pViewProj` are valid.
2. Confirm `PrimitiveInst::Update()` was called after transform edits.
3. Log `gKey.bits` and `gKey.getPass()` before draw.
4. Check `ShouldDrawSubsetInPass()` expectations for alpha/transmission materials.
5. Check `MeshInfo::vbPoolAlloc` and `SubSetInfo::ibPoolAlloc`; if invalid, confirm legacy `VB`/`IB` exist.
6. Look for `[RenderMesh] Skipped geometry/subset: no uploaded vertex/index buffer`.
7. Check `MaterialAsset*` and fallback `SubSetInfo` material fields.
8. Check `BaseDriver::GetShader(finalKey)` misses.
9. For D3D12/Vulkan/WebGPU, inspect pipeline creation logs if `Shader::Set()` succeeds but drawing fails.
10. For texture issues, verify feature bits in `s->key` match the texture slots actually bound.
11. For culling issues, temporarily disable frustum culling or check geometry/subset/cluster bounds.
12. For skinned meshes disappearing, remember bind-pose bounds are not conservative for GPU skinning and the current skinned path avoids subset AABB culling.
