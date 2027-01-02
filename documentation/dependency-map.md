# Dependency Map

Status: verified against source on 2026-08-30; Apple targets, scene 8, sorted PBF, self-test event pump and local validation scripts refreshed 2026-12-31.

This document cross-links the subsystem documentation and shows the major class/data dependencies between architecture, assets, rendering, animation, physics, navigation, editor authoring, and scene runtime.

## Related documents

- [Main architecture](architecture/main-architecture.md)
- [Platform event loop](architecture/platform-event-loop.md)
- [Resource locator and cache paths](architecture/resource-locator.md)
- [Input, camera, and controls](input/camera-and-controls.md)
- [FrameworkImGui runtime UI](editor/imgui-system.md)
- [Debug and diagnostics](debug/diagnostics.md)
- [Loading geometry](geometry/loading-geometry.md)
- [Shader management](rendering/shader-management.md)
- [Native Metal backend plan](rendering/metal-backend-plan.md)
- [Native Metal shaders](rendering/metal-shaders.md)
- [macOS build and run](platform/macos.md)
- [iOS build and run](platform/ios.md)
- [Render graph](rendering/render-graph.md)
- [Geometry rendering flow](rendering/geometry-rendering-flow.md)
- [Textures, samplers, and IBL](rendering/textures-and-ibl.md)
- [Animation system](animation/animation-system.md)
- [Jolt physics](physics/jolt-physics.md)
- [NavMesh and Detour](navigation/navmesh-detour.md)
- [Mutable voxel terrain](terrain/voxel-terrain.md)
- [Editor overview](editor/editor-overview.md)
- [Scene format and runtime](scenes/scene-format-and-runtime.md)
- [SceneSetup descriptors](scenes/scene-setup-descriptors.md)
- [Current status and remaining work](current-status-and-roadmap.md)

## Documentation dependency table

| If you change... | Read first | Then read |
|---|---|---|
| Platform/window/API lifecycle | [Platform event loop](architecture/platform-event-loop.md) | [Main architecture](architecture/main-architecture.md), [Debug and diagnostics](debug/diagnostics.md), [Shader management](rendering/shader-management.md) |
| Resource paths, Android packaged assets, or generated caches | [Resource locator and cache paths](architecture/resource-locator.md) | [Loading geometry](geometry/loading-geometry.md), [Shader management](rendering/shader-management.md), [Jolt physics](physics/jolt-physics.md), [NavMesh and Detour](navigation/navmesh-detour.md), [Scene format and runtime](scenes/scene-format-and-runtime.md) |
| Input, controllers, camera profiles, or hosted viewport input | [Input, camera, and controls](input/camera-and-controls.md) | [Platform event loop](architecture/platform-event-loop.md), [Editor overview](editor/editor-overview.md), [Scene format and runtime](scenes/scene-format-and-runtime.md), [Jolt physics](physics/jolt-physics.md) |
| Runtime/editor ImGui, docking, platform windows, or hosted scene panels | [FrameworkImGui runtime UI](editor/imgui-system.md) | [Input, camera, and controls](input/camera-and-controls.md), [Editor overview](editor/editor-overview.md), [Platform event loop](architecture/platform-event-loop.md), [Debug and diagnostics](debug/diagnostics.md) |
| Mesh import or asset format conversion | [Loading geometry](geometry/loading-geometry.md) | [Resource locator and cache paths](architecture/resource-locator.md), [Geometry rendering flow](rendering/geometry-rendering-flow.md), [Animation system](animation/animation-system.md), [Jolt physics](physics/jolt-physics.md), [NavMesh and Detour](navigation/navmesh-detour.md) |
| Shader feature bits or passes | [Shader management](rendering/shader-management.md) | [Resource locator and cache paths](architecture/resource-locator.md), [Render graph](rendering/render-graph.md), [Geometry rendering flow](rendering/geometry-rendering-flow.md) |
| Mesh shader pass outputs, fragment depth, alpha-mask variant (`NO_ALPHA_TEST`), or native Metal target shaders | [Shader management](rendering/shader-management.md), [Native Metal shaders](rendering/metal-shaders.md) | [Geometry rendering flow](rendering/geometry-rendering-flow.md), [Render graph](rendering/render-graph.md), [Visual regression](debug/visual-regression.md) |
| Texture loading, sampler state, IBL, or cubemap profiles | [Textures, samplers, and IBL](rendering/textures-and-ibl.md) | [Resource locator and cache paths](architecture/resource-locator.md), [Shader management](rendering/shader-management.md), [Render graph](rendering/render-graph.md), [Scene format and runtime](scenes/scene-format-and-runtime.md) |
| Render pass order, render targets, or unchanged shadow-map caching | [Render graph](rendering/render-graph.md) | [Textures, samplers, and IBL](rendering/textures-and-ibl.md), [Cascaded shadow maps](rendering/cascaded-shadow-maps.md), [Shader management](rendering/shader-management.md), [Geometry rendering flow](rendering/geometry-rendering-flow.md), [Debug and diagnostics](debug/diagnostics.md), [Editor overview](editor/editor-overview.md) |
| D3D12 bind caches, descriptors, or offscreen compute dispatch | [Compute shader implementation](rendering/compute-shader-implementation.md) | [Shader management](rendering/shader-management.md), [Render graph](rendering/render-graph.md), [GPU resource lifetime](../.github/skills/t850-gpu-resource-lifetime/SKILL.md) |
| Native Metal backend, Metal shaders, Vulkan/MoltenVK SPIR-V type-name rename, frames in flight, readback delivery, `--shaderFlow` | [Native Metal backend plan](rendering/metal-backend-plan.md) | [Native Metal shaders](rendering/metal-shaders.md), [macOS build and run](platform/macos.md), [iOS build and run](platform/ios.md), [Shader management](rendering/shader-management.md), [GPU timestamp profiling](rendering/gpu-timestamp-profiling.md), [Compute shader implementation](rendering/compute-shader-implementation.md) |
| Frame queue depth (`T850_METAL_FRAMES`/`T850_VULKAN_FRAMES`/`T850_D3D12_FRAMES`), `WaitForFrameSlot` early wait, frame-bound readback delivery, readback staging shutdown, quit during loading | [Platform event loop](architecture/platform-event-loop.md), [Compute shader implementation](rendering/compute-shader-implementation.md) | [Native Metal backend plan](rendering/metal-backend-plan.md), [macOS build and run](platform/macos.md), [Debug and diagnostics](debug/diagnostics.md), [Geometry rendering flow](rendering/geometry-rendering-flow.md), [GPU resource lifetime](../.github/skills/t850-gpu-resource-lifetime/SKILL.md) |
| Draw-call behavior, shared frame constants (including shutdown release), or `MeshDrawStateTracker` state dedupe | [Geometry rendering flow](rendering/geometry-rendering-flow.md) | [Textures, samplers, and IBL](rendering/textures-and-ibl.md), [Loading geometry](geometry/loading-geometry.md), [Shader management](rendering/shader-management.md), [Render graph](rendering/render-graph.md), [GPU resource lifetime](../.github/skills/t850-gpu-resource-lifetime/SKILL.md) |
| Skeletal animation or key-segment search | [Animation system](animation/animation-system.md) | [Geometry rendering flow](rendering/geometry-rendering-flow.md), [Jolt physics](physics/jolt-physics.md) |
| Ragdoll, character physics, or Q3 collision bounds | [Jolt physics](physics/jolt-physics.md) | [Animation system](animation/animation-system.md), [Scene format and runtime](scenes/scene-format-and-runtime.md), [Editor overview](editor/editor-overview.md) |
| NavMesh authoring/runtime pathing | [NavMesh and Detour](navigation/navmesh-detour.md) | [Jolt physics](physics/jolt-physics.md), [Scene format and runtime](scenes/scene-format-and-runtime.md), [Editor overview](editor/editor-overview.md) |
| Mutable meshes, voxels, chunks, streaming, or terrain persistence | [Mutable voxel terrain](terrain/voxel-terrain.md) | [Geometry rendering flow](rendering/geometry-rendering-flow.md), [Resource locator](architecture/resource-locator.md), [Input and camera](input/camera-and-controls.md) |
| Editor panels or authoring workflow | [Editor overview](editor/editor-overview.md) | [Scene format and runtime](scenes/scene-format-and-runtime.md), subsystem doc for the authored feature |
| External editor hosts/static extensions | [Editor SDK](editor/editor-sdk.md) | [Editor overview](editor/editor-overview.md), component factories, GameLogicSystem, PlayScenePanel |
| Heightmap placement cells, blockouts, and buildability | [Placement grid](terrain/placement-grid.md) | [Heightmap terrain](terrain/heightmap-terrain.md), [Navigation](navigation/navmesh-detour.md), [Editor tutorials](tutorials/README.md) |
| `.t8scene` schema or runtime loading | [Scene format and runtime](scenes/scene-format-and-runtime.md) | [SceneSetup descriptors](scenes/scene-setup-descriptors.md), [Editor overview](editor/editor-overview.md), [Render graph](rendering/render-graph.md), [Jolt physics](physics/jolt-physics.md), [NavMesh and Detour](navigation/navmesh-detour.md) |
| Runtime control descriptors, `SceneProps` mappings, or profiles | [SceneSetup descriptors](scenes/scene-setup-descriptors.md) | [Scene format and runtime](scenes/scene-format-and-runtime.md), [FrameworkImGui runtime UI](editor/imgui-system.md), [Textures, samplers, and IBL](rendering/textures-and-ibl.md) |
| Runtime diagnostics, frame dumps, telemetry, profiling, `SelfTestEvents`, or loading quit | [Debug and diagnostics](debug/diagnostics.md) | [Platform event loop](architecture/platform-event-loop.md), affected subsystem doc |
| Documentation links or local documentation checks | [Verification gates](testing/verification.md) | `T850/scripts/validation/check_doc_links.py`, [t850-change-self-check](../.github/skills/t850-change-self-check/SKILL.md) |
| Backyard 8 fluid config, Android/Deck device overrides, Deck quality levels (`full`/`quality`/`balanced`/`fast`) or `restDensityScale` / water-level checks | [Screen-Space Fluid Rendering in Backyard Scene 8](scenes/backyard8-screen-space-fluid.md) | [Steam Deck Build and Deployment](platform/steam-deck.md), [t850-scene-runtime-controls](../.github/skills/t850-scene-runtime-controls/SKILL.md), [t850-deck-performance](../.github/skills/t850-deck-performance/SKILL.md), [t850-profiling](../.github/skills/t850-profiling/SKILL.md), [t850-visual-regression](../.github/skills/t850-visual-regression/SKILL.md) |
| Backyard water simulation, VOF fluid kernels, or pressure solve | [Backyard water simulation](scenes/backyard-water-simulation.md) | [Compute shader implementation](rendering/compute-shader-implementation.md), [Shader management](rendering/shader-management.md), [Backyard water remaining work](scenes/backyard-water-remaining-work.md) |
| Compute kernel HLSL, SPIR-V validity, or WebGPU compute pipeline fallback | [Compute shader implementation](rendering/compute-shader-implementation.md) | [t850-compute-kernel](../.github/skills/t850-compute-kernel/SKILL.md), [t850-change-self-check](../.github/skills/t850-change-self-check/SKILL.md), [t850-error-triage](../.github/skills/t850-error-triage/SKILL.md) |
| Vulkan/D3D12 compute readback, frame slots, or GPU timestamp profiling | [Compute shader implementation](rendering/compute-shader-implementation.md), [GPU timestamp profiling](rendering/gpu-timestamp-profiling.md) | [Debug and diagnostics](debug/diagnostics.md), [Platform event loop](architecture/platform-event-loop.md), [GPU resource lifetime](../.github/skills/t850-gpu-resource-lifetime/SKILL.md) |

## High-level class dependencies

```mermaid
classDiagram
  class RootFramework {
    +pVideoDriver
    +UpdateApplication()
  }
  class AppBase {
    +CreateAssets()
    +OnUpdate()
    +OnDraw()
    +OnInput()
    +InputManager IManager
  }
  class InputManager
  class ImGuiSystem
  class ImGuiRendererBackend
  class Profiler
  class ProfilerGpuBackend
  class DevGuiContext
  class CameraController
  class SceneBase {
    +SceneProp
    +OnLoadScene()
    +OnUpdate()
    +OnDraw()
  }
  class EditorApp
  class EngineContext {
    +driver
    +device
    +deviceContext
    +physics
    +threadPool
    +config
  }
  class BaseDriver {
    +CreateShader()
    +CreateRT()
    +PushRT()
    +PopRT()
    +WaitForFrameSlot()
    +FramesInFlight()
  }
  class RenderGraph {
    +Load()
    +CreateRenderTargets()
    +Execute()
  }
  class PrimitiveManager {
    +CreateMesh()
  }
  class RenderMesh
  class RenderSkinnedMesh
  class Texture
  class TextureAtlas
  class IBLResources
  class EnvironmentMapSet
  class ResourceLocator {
    +ReadBinary()
    +ReadText()
    +ResolveCachePath()
  }
  class ShaderDiskCache
  class MeshAssetCache
  class JoltPhysicsSystem
  class NavMesh
  class EditorSceneFile
  class SceneDescriptor
  class SceneSetup

  RootFramework --> AppBase
  AppBase <|-- EditorApp
  AppBase --> InputManager
  AppBase --> ImGuiSystem
  ImGuiSystem --> ImGuiRendererBackend
  Profiler --> ProfilerGpuBackend
  ProfilerGpuBackend --> BaseDriver
  AppBase --> SceneBase
  AppBase --> EngineContext
  EngineContext --> BaseDriver
  EngineContext --> JoltPhysicsSystem
  SceneBase --> RenderGraph
  EditorApp --> RenderGraph
  RenderGraph --> ResourceLocator
  SceneBase --> PrimitiveManager
  EditorApp --> PrimitiveManager
  PrimitiveManager --> RenderMesh
  RenderMesh <|-- RenderSkinnedMesh
  RenderMesh --> Texture
  TextureAtlas --> Texture
  TextureAtlas --> BaseDriver
  RenderMesh --> MeshAssetCache
  RenderGraph --> EnvironmentMapSet
  EnvironmentMapSet --> Texture
  IBLResources --> EnvironmentMapSet
  IBLResources --> Texture
  IBLResources --> ResourceLocator
  MeshAssetCache --> ResourceLocator
  ShaderDiskCache --> ResourceLocator
  SceneBase --> NavMesh
  SceneBase --> CameraController
  SceneBase --> DevGuiContext
  EditorApp --> CameraController
  EditorApp --> ImGuiSystem
  EditorApp --> DevGuiContext
  NavMesh --> ResourceLocator
  JoltPhysicsSystem --> ResourceLocator
  EditorApp --> EditorSceneFile
  SceneBase --> EditorSceneFile
  EditorSceneFile --> ResourceLocator
  SceneBase --> SceneSetup
  SceneSetup --> SceneDescriptor
  SceneSetup --> ResourceLocator
```

## Asset-to-draw flow

This is the core path for static and skinned mesh rendering.

```mermaid
flowchart LR
  File[".glb/.gltf/.x"] --> ResourceManager["ResourceManager::Load"]
  ResourceManager --> XDB["XDataBase"]
  XDB --> RenderMeshLoad["RenderMesh::Load"]
  RenderMeshLoad --> PrimitiveManager["PrimitiveManager::CreateMesh"]
  PrimitiveManager --> StaticOrSkin{"skin/animation data?"}
  StaticOrSkin -->|no| RenderMesh["RenderMesh"]
  StaticOrSkin -->|yes| RenderSkinnedMesh["RenderSkinnedMesh"]
  RenderMesh --> MeshAsset["MeshAssetCache + MeshPool"]
  RenderSkinnedMesh --> MeshAsset
  RenderMesh --> MaterialAsset["MaterialAssetCache"]
  RenderSkinnedMesh --> MaterialAsset
  MaterialAsset --> ShaderKey["ShaderKey"]
  ShaderKey --> Shader["BaseDriver::CreateShader/GetShader"]
  MeshAsset --> Draw["DeviceContext::DrawIndexed"]
  Shader --> Draw
```

Key documents:

- [Loading geometry](geometry/loading-geometry.md)
- [Resource locator and cache paths](architecture/resource-locator.md)
- [Shader management](rendering/shader-management.md)
- [Geometry rendering flow](rendering/geometry-rendering-flow.md)

## Resource and cache lookup flow

```mermaid
flowchart TD
  AuthoredPath["Authored path in scene/config/shader/mesh"] --> Normalize["ResourceLocator::NormalizePath"]
  Normalize --> Read["ReadBinary / ReadText / Exists"]
  Normalize --> Resolve["ResolveFilePath"]
  Normalize --> Cache["ResolveCachePath"]
  Read --> Desktop["desktop candidates: cwd, base, Assets, T850/Assets"]
  Read --> Android["Android AAssetManager packaged assets"]
  Resolve --> DiskOnly["filesystem path for disk-backed users"]
  Cache --> ShaderCache["Shaders/.t8shadercache"]
  Cache --> MeshCache["source .t8cache: .t8mesh / .t8jolt"]
  Cache --> NavCache["Navigation/.t8cache/*.t8nav"]
  Cache --> IBLCache["Textures/GeneratedIBLCache/*.t8ibl"]
```

Key documents:

- [Resource locator and cache paths](architecture/resource-locator.md)
- [Loading geometry](geometry/loading-geometry.md)
- [Shader management](rendering/shader-management.md)
- [Jolt physics](physics/jolt-physics.md)
- [NavMesh and Detour](navigation/navmesh-detour.md)

## Input and camera control flow

```mermaid
flowchart LR
  Platform["Win32 / Linux / Android events"] --> Input["InputManager"]
  Input --> RuntimeApp["DayScene App"]
  Input --> EditorApp["T8ditor EditorApp"]
  RuntimeApp --> SceneInput["SceneTemplate / Quake3Mock / SandboxScene"]
  SceneInput --> CameraInput["CameraInputState"]
  CameraInput --> CameraController["CameraController"]
  CameraController --> Profile["Orbit / Free Fly / Colliding Fly / FPS profiles"]
  Profile --> Camera["Camera"]
  EditorApp --> EditorCamera["EditorCamera orbit mode"]
  EditorApp --> Hosted["Hosted Play/Mesh/Ragdoll viewports"]
```

Key documents:

- [Input, camera, and controls](input/camera-and-controls.md)
- [Platform event loop](architecture/platform-event-loop.md)
- [Editor overview](editor/editor-overview.md)
- [Scene format and runtime](scenes/scene-format-and-runtime.md)

## Runtime UI and hosted panel flow

```mermaid
flowchart TD
  App["DayScene App / T8ditor EditorImGui"] --> ImGuiSystem["ImGuiSystem"]
  ImGuiSystem --> Factory["ImGui backend factory"]
  Factory --> Backend["ImGuiRendererBackend"]
  Backend --> Platform["SDL3 or Android adapter"]
  Backend --> Renderer["D3D11 / D3D12 / GL / Vulkan adapter"]
  ImGuiSystem --> Frame["NewFrame / Render / platform windows"]
  ImGuiSystem --> TextureIDs["backend-owned preview texture IDs"]
  App --> DevGui["DevGuiContext"]
  DevGui --> SceneGui["SceneBase::DrawDevGui"]
  T8ditor["T8ditor hosted windows"] --> Hosted["HostedViewportPanel"]
  Hosted --> DevGui
  ImGuiSystem --> Loading["LoadingProgress renderer"]
```

GPU profiling follows the same composition pattern: `Profiler` owns API-neutral scope accounting and `ProfilerGpuBackend` owns timestamp resources for the selected API. The opt-in `GpuTimestampProfiler` owns completion-qualified whole-frame and pass batches; on Vulkan it ends the frame in `CompleteFrame` immediately before `vkEndCommandBuffer` in both branches, after the pre-present overlay callback. Frame-bound compute readbacks retire only after their frame slot was waited for (per-slot wait generations on Vulkan and Metal; D3D12 after `m_framesInFlight` completed frames once `WaitForFrameSlot` has run, never an earlier fence-status poll and never waiting in `Consume`); Vulkan and D3D12 release pending readback staging buffers in `DestroyDriver()` after the GPU is idle. `BaseDriver::FramesInFlight()` returns the configured queued-frame count (Vulkan/D3D12 `T850_VULKAN_FRAMES`/`T850_D3D12_FRAMES` default 2 beside three swapchain images, Metal `T850_METAL_FRAMES`, WebGPU 3/6, immediate 1) and is the base for caller patience. `BaseDriver::WaitForFrameSlot()` is called before input by the Win32/Linux loops for D3D12/Vulkan/Metal and by `BeginFrame` (Android Vulkan waits in `BeginFrame`; WebGPU uses the no-op default); its early wait is telemetry scope `gpu.frame_slot_wait` (buffered and published at the next `BeginFrame` with an active telemetry frame, kept pending otherwise). On Vulkan the default `T850_VULKAN_FRAMES=2` puts scene 7's ball water level one frame earlier than `=3`/pre-change (like Metal; 6 % pixels, 0.09 % >8/255), so scene 7 Vulkan pictures compare byte-for-byte only with `T850_VULKAN_FRAMES=3`; scenes 0, 1, 2, 5, 6 are identical with 2 or 3 (all six with 3).

Key documents:

- [FrameworkImGui runtime UI](editor/imgui-system.md)
- [Input, camera, and controls](input/camera-and-controls.md)
- [Editor overview](editor/editor-overview.md)
- [Debug and diagnostics](debug/diagnostics.md)

## Texture and IBL resource flow

```mermaid
flowchart TD
  Paths["SceneDescriptor environment_* fields / material texture paths"] --> ResourceLocator["ResourceLocator"]
  ResourceLocator --> TextureLoad["Texture::LoadTexture / cil_load"]
  TextureLoad --> BackendTexture["API texture resource + sampler"]
  BackendTexture --> DriverSlots["BaseDriver::Textures"]
  DriverSlots --> MaterialSlots["RenderMesh material slots"]
  DriverSlots --> EnvSet["EnvironmentMapSet"]
  EnvSet --> IBL["LoadEnvironmentIBLResources"]
  IBL --> Cache["Textures/GeneratedIBLCache"]
  IBL --> EnvSlots["slots 10-15 diffuse/specular/BRDF/Charlie/sheen"]
  EnvSlots --> RenderGraph["RenderGraph bind_environment_map"]
  RenderGraph --> Draw["mesh / quad draw"]
```

Key documents:

- [Textures, samplers, and IBL](rendering/textures-and-ibl.md)
- [Resource locator and cache paths](architecture/resource-locator.md)
- [Render graph](rendering/render-graph.md)
- [Geometry rendering flow](rendering/geometry-rendering-flow.md)

## Frame/render flow

```mermaid
flowchart TD
  Platform["RootFramework platform loop"] --> AppUpdate["AppBase::OnUpdate"]
  AppUpdate --> SceneUpdate["Scene or Editor update"]
  SceneUpdate --> Physics["JoltPhysicsSystem::Update"]
  SceneUpdate --> Animation["RenderSkinnedMesh::UpdateAnimationPose"]
  AppUpdate --> AppDraw["AppBase::OnDraw"]
  AppDraw --> BeginFrame["BaseDriver::BeginFrame"]
  BeginFrame --> RenderGraph["RenderGraph::Execute"]
  Animation --> RenderGraph
  RenderGraph --> GraphUpload["Pre-pass UploadBoneTexture"]
  GraphUpload --> MeshDraw["RenderMesh / RenderSkinnedMesh draws"]
  MeshDraw --> ShaderSet["ShaderBase::Set"]
  ShaderSet --> PSO["D3D12/Vulkan PSO or GL/D3D11 shader state"]
  PSO --> DrawIndexed["DeviceContext::DrawIndexed"]
  DrawIndexed --> Overlays["Editor/debug overlays"]
  Overlays --> Present["SwapBuffers / EndFrame"]
```

Key documents:

- [Platform event loop](architecture/platform-event-loop.md)
- [Render graph](rendering/render-graph.md)
- [Geometry rendering flow](rendering/geometry-rendering-flow.md)

## Compute graph flow

```mermaid
flowchart LR
  Manifest["Shaders/compute_kernels.json"] --> Registry["ComputeKernelRegistry"]
  Registry --> Layout["Typed bindings + permutations + callbacks"]
  GraphJson["Render graph compute pass"] --> Validation["Strict binding/lifetime validation"]
  Layout --> Validation
  Validation --> Pipeline["Backend ComputePipeline"]
  Pipeline --> Threads["Reflected local size X/Y/Z"]
  GraphJson --> Depth["compute_depth (default 1)"]
  Threads --> Dispatch["Ceiling-divided DispatchCompute X/Y/Z"]
  Depth --> Dispatch
```

D3D12 skips unchanged descriptor heaps, root signatures, PSOs and graphics root
descriptor tables; the caches reset with the command list, a graphics root-signature
change, a descriptor-heap change (tables) and `D3D12Driver::InvalidatePipelineStateCache()`.
In `--offscreen` mode
`DispatchCompute` accepts the shared offscreen target that `Clear()` and `PopRT()`
leave current.

Key documents:

- [Compute shader implementation](rendering/compute-shader-implementation.md)
- [Render graph](rendering/render-graph.md)
- [Shader management](rendering/shader-management.md)

## Sorted PBF (scene 8) dependency

```mermaid
flowchart LR
  PbfFluid["PbfFluid::Step / StepSorted / ComputeAnisotropy / ComputeWhitewater"] --> Manifest["Shaders/compute_kernels.json: pbf_sort_* / pbf_sorted_* / pbf_unsort (29 PBF kernels)"]
  Manifest --> SortedKernels["CS_PbfSort*.hlsl/.metal/.glsl + CS_PbfSorted*.hlsl/.metal/.glsl (solver, anisotropy/whitewater/diffuse, post-cull sync) + CS_PbfUnsort.*"]
  PbfFluid --> Limits["BaseDriver::MaxComputeUAVs / MaxComputeStorageBuffersPerStage / MaxComputeDynamicStorageBuffersPerPipelineLayout / MaxComputeStorageBufferBindings / SupportsComputeStorageBindings / SupportsComputeThreadGroup"]
  Limits --> Gate{"All 14 kernels fit limits before creation + pipelines exist + 64/256 threadgroups?"}
  Gate -->|yes| Sorted["Sorted-by-cell substep (SortCells/Scatter, SortedDensity/Solve, Unsort, SortedVelocity) + post-cull Sync + sorted Anisotropy/Whitewater/Diffuse on the same sorted arrays (no grid clear/build)"]
  Gate -->|no| Grid["Fixed-capacity grid substep (ClearGrid/BuildGrid, Density/Solve/UpdateVelocity) + grid Anisotropy/Whitewater/Diffuse"]
  Sorted --> Scene8["Scene 8 (Backyard8)"]
  Grid --> Scene8
```

Changing a sorted kernel's bindings, constants (36-DWORD `PbfConstants` for the
ten solver kernels and post-cull sync, 16-DWORD `PbfAnisotropyConstants` for
sorted anisotropy, 48-DWORD `PbfWhitewaterConstants` for sorted
whitewater/diffuse), manifest or permutation entry, or threadgroup size (64
particle, 256 scan) touches all three shader forms,
`PbfFluid::CreatePipelines`/`StepSorted` plus
`ComputeAnisotropy`/`ComputeWhitewater` for the post passes, the post-cull
`CS_PbfSortedSync` dispatch in `Step`, and the `t850-compute-kernel` skill.
The three sorted post passes read `CellStart`, `SortedPositions`, `SortedIds`
and final `Velocities` by original id, bind no `GridBuffer`, and run only
while `HasSortedPostState()` holds (the last substep finished sorted and the
sorted capacity still matches the particle count); `CS_PbfSortedSync` refreshes
`SortedPositions` from the culled `Positions` after `CS_PbfCull`, and a
grid-fallback substep, particle-buffer rebuild or runtime rejection of a sorted
post dispatch (logged once, sticky until `CreatePipelines` runs again) sends the
anisotropy/whitewater calls back to the grid path. Widest sorted bindings are
sorted whitewater (4 UAVs + 4 read-only buffers = 8 storage buffers, 4 dynamic
read-only) and sorted solve/velocity (5 read-only buffers); changing a driver
limit (`MaxComputeUAVs`, `MaxComputeStorageBuffersPerStage`, WebGPU's
dynamic-storage-buffer override, `MaxComputeStorageBufferBindings` (GL
`GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS`, checked against the highest SSBO
binding index), `SupportsComputeStorageBindings`, `SupportsComputeThreadGroup`)
touches the sorted enablement gate. Scene 8 GUI/quick-action restarts store a
pending request and re-seed at the start of the next `OnUpdate` after
`FlushGPUResources()` (scene 7 defers GUI VOF rebuilds the same way), so no
recorded frame command buffer references a destroyed surface RT. WebGPU
compute pipeline creation uses a validation error scope
(`WebGPUContext::Push/PopValidationErrorScope`) so a failed pipeline returns
null without poisoning `WebGPUContext::Health`, and the grid fallback still
builds; uncaptured device errors still stop the app.
Scene 8 affected docs/skills:
[compute shader implementation](rendering/compute-shader-implementation.md),
[whitewater and reflections](scenes/backyard8-ssfr-whitewater.md),
[native Metal shaders](rendering/metal-shaders.md),
[t850-compute-kernel](../.github/skills/t850-compute-kernel/SKILL.md),
[t850-change-self-check](../.github/skills/t850-change-self-check/SKILL.md),
[t850-visual-regression](../.github/skills/t850-visual-regression/SKILL.md),
[t850-profiling](../.github/skills/t850-profiling/SKILL.md).

## Compute kernel SPIR-V validation

```mermaid
flowchart LR
  HLSL["Assets/Shaders/CS_*.hlsl"] --> Script["scripts/validation/check_compute_spirv.py"]
  Manifest["compute_kernels.json + shader_permutations.json (entry, permutations, defines, T850_SPIRV/T850_VULKAN)"] --> Script
  Script --> Glslang["glslangValidator -D -V -S comp -e entry --auto-map-bindings --auto-map-locations -Od --target-env vulkan1.0"]
  Glslang --> Val["spirv-val --target-env vulkan1.0"]
  Val -->|exit 0| Pass["All CS_*.hlsl valid"]
  Val -->|exit 1| Fail["Names the invalid shader"]
  Script -->|tools missing| Skip["exit 77 SKIP (never PASS)"]
```

`check_compute_spirv.py` is the automated guard for the HLSL rule "no buffer or
texture as a function parameter" and for any glslang `-Od` SPIR-V regression. It
runs in the `steamdeck` CI job after installing `glslang-tools` and
`spirv-tools`, and locally wherever the tools exist (`GLSLANG`/`SPIRV_VAL` or
`PATH`; exit 77 is SKIP, not PASS). See
[compute shader implementation](rendering/compute-shader-implementation.md) and
[t850-compute-kernel](../.github/skills/t850-compute-kernel/SKILL.md).

## Native Metal backend flow

```mermaid
flowchart LR
  Options["--api metal / --api vulkan, --shaderFlow auto|metal|spirv"] --> MetalDriver["MetalDriver (macOS/iOS)"]
  MetalDriver --> FrameSlot["FrameSlot: 16 MiB const ring + 4 MiB arg ring, wait/reuse serial"]
  MetalDriver --> MetalShader["MetalShader: native MSL or HLSL -> SPIR-V -> MSL"]
  MetalDriver --> MetalCompute["MetalCompute: pipelines, dispatch, readback tickets"]
  MetalCompute --> Readback["ConsumeComputeReadback delivers on slot reuse"]
  MetalDriver --> ImGuiMetal["ImGuiMetalBackend"]
```

Key documents and skill:

- [Native Metal backend plan](rendering/metal-backend-plan.md)
- [Native Metal shaders](rendering/metal-shaders.md)
- [macOS build and run](platform/macos.md)
- [iOS build and run](platform/ios.md)
- [T850 Metal backend skill](../.github/skills/t850-metal-backend/SKILL.md)

## Editor-to-runtime scene flow

```mermaid
flowchart LR
  EditorWorld["EditorWorld"] --> Snapshot["BuildEditorSceneSnapshot"]
  Snapshot --> SceneFile["EditorSceneFile / .t8scene"]
  SceneFile --> Save["SaveEditorSceneFile"]
  SceneFile --> PlayScene["Play Scene temp export"]
  PlayScene --> SceneTemplate["SceneTemplate"]
  SceneTemplate --> RenderGraph["RenderGraph"]
  SceneTemplate --> Physics["JoltPhysicsSystem"]
  SceneTemplate --> Navigation["NavMesh"]
  SceneTemplate --> GameLogic["GameLogicSystem"]
  GameLogic --> Registry["GameObjectRegistry + components"]
  GameLogic --> GamePhysics["GamePhysicsService"]
  GameLogic --> GameNavigation["GameNavigationService"]
  GamePhysics --> Physics
  GameNavigation --> Navigation
  SceneTemplate --> Ragdoll["RenderSkinnedMesh + ragdoll"]
  SceneDescriptor["SceneDescriptor JSON"] --> SceneSetup["SceneSetup"]
  SceneSetup --> SceneProps["SceneProps controls"]
  SceneSetup --> SceneTemplate
```

Key documents:

- [Editor overview](editor/editor-overview.md)
- [Scene format and runtime](scenes/scene-format-and-runtime.md)
- [SceneSetup descriptors](scenes/scene-setup-descriptors.md)
- [Jolt physics](physics/jolt-physics.md)
- [NavMesh and Detour](navigation/navmesh-detour.md)

## Animation-physics-ragdoll flow

```mermaid
flowchart TD
  GLTF["glTF skin/animation"] --> AnimData["xSkeleton + xAnimationInfo"]
  AnimData --> Controller["AnimationController"]
  Controller --> BoneMatrices["final bone matrices"]
  BoneMatrices --> BoneTexture["bone texture t24"]
  BoneTexture --> SkinnedDraw["RenderSkinnedMesh draw"]
  Controller --> RagdollPose["BuildRagdollPoseFromAnimation"]
  RagdollPose --> JoltRagdoll["Jolt kinematic ragdoll"]
  JoltRagdoll --> Dynamic["Switch to dynamic physics"]
  Dynamic --> RagdollState["GetRagdollState"]
  RagdollState --> SkeletonPose["BuildSkeletonPoseFromRagdollState"]
  SkeletonPose --> Controller
```

Key documents:

- [Animation system](animation/animation-system.md)
- [Jolt physics](physics/jolt-physics.md)
- [Geometry rendering flow](rendering/geometry-rendering-flow.md)

## Scene-driven navigation flow

```mermaid
flowchart TD
  SceneFile[".t8scene navigation_mesh"] --> SceneTemplate["SceneTemplate::EnsureNavMeshBuilt"]
  SceneTemplate --> Sources["NavSourceInstance from meshes"]
  Sources --> Geometry["NavMeshGeometry"]
  SceneFile --> Volumes["Nav volumes and authored links"]
  Volumes --> Geometry
  Physics["Jolt static triangle meshes"] --> Validator["ValidateNavOffMeshLinkWithPhysics"]
  Validator --> Geometry
  Geometry --> Recast["Recast build"]
  Recast --> Detour["Detour navmesh/query"]
  Detour --> Agents["ProjectPoint / FindPath / nav agents"]
  Detour --> Debug["NavMeshDebugRenderer"]
  Detour --> Baked[".t8nav cache/baked asset"]
```

Key documents:

- [NavMesh and Detour](navigation/navmesh-detour.md)
- [Jolt physics](physics/jolt-physics.md)
- [Scene format and runtime](scenes/scene-format-and-runtime.md)
- [Editor overview](editor/editor-overview.md)

## Cross-subsystem change checklist

Use this checklist before touching code that crosses subsystems:

1. If a data field is saved, update `.t8scene` schema, editor snapshot save/load, runtime load, and docs.
2. If a material or vertex attribute changes, update glTF conversion, `ShaderKey`, shaders, reflection/input layout, and draw binding.
3. If a render pass changes, update render graph JSON, shader pass defines, PSO expectations, editor rendering controls, and runtime scenes.
4. If animation pose data changes, update `AnimationController`, skinned draw, ragdoll binding, snapshots, and debug visualization.
5. If physics or NavMesh relies on render geometry, verify hidden/skinned/object filtering and cache keys.
6. If editor tools mutate state, add undo/redo coverage and Play Scene export coverage.
7. If cache content changes, bump or extend the relevant cache key/version and document the invalidation behavior.
8. If a path must work on Android, use `ResourceLocator::ReadBinary`/`ReadText` instead of assuming a resolved filesystem path exists.
9. If input routing changes, verify keyboard/mouse/gamepad state, ImGui capture gates, hosted viewport coordinate conversion, and Android virtual controls.
10. If ImGui UI changes, verify backend init/shutdown, docking IDs, platform-window behavior, Android native-window rebinding, and hosted scene panel IDs.
11. If texture or IBL behavior changes, verify material slot mapping, sampler params, render-graph environment slots, Android generated-cache fallback, and scene/profile cubemap overrides.
12. If runtime descriptor controls change, update `SceneDescriptor`, `SceneSetup`, scene/tool mapping tables, profile override handling, save-state behavior, and docs together.
