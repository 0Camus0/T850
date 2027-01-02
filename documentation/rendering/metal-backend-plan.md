# Native Metal Backend (macOS) — Plan

Status: implemented 2026-12-29 (phases 0–4 and the parity/benchmark/doc part of
phase 5); pipeline targets, target shaders, the 32-byte `ios` GBuffer packing,
Metal GPU timestamp profiling and iOS runs are in place (iPhone 17e Simulator
scenes 0, 1 and 4; iPhone 17 Simulator scenes 0–8, all without errors on
2026-12-31, Metal, self-tests included, scene 0 also landscape and rotated
while running; no physical device tested; see pipeline targets below), with
precompiled MSL still to follow.
Native Metal is the macOS default (`--api metal`); `--api vulkan` keeps the
MoltenVK fallback. See "Implementation status" below and the verification
record in [macOS build and run](../platform/macos.md).

## Implementation status (2026-12-29)

Landed files:

- `Framework/include/video/metal/MetalDriver.h`, `Framework/src/video/metal/MetalDriver.mm`
  — `MetalDriver : BaseDriver` (device/queue/CAMetalLayer, frame command buffer,
  render passes per RT, buffers, textures/samplers, PSO cache, blend/depth/cull
  mapping, argument-buffer encoding, dumps/readback, resize/flush) with
  `MetalDevice`, `MetalDeviceContext`, `MetalRT`, `MetalShader`, buffer and
  texture classes.
- `Framework/include/video/metal/MetalShaderTranslator.h`,
  `Framework/src/video/metal/MetalShaderTranslator.mm` — HLSL → SPIR-V (glslang)
  → MSL (`spirv_cross::CompilerMSL`, argument buffers Tier2) with the shared
  `OpType*` `OpName` `_t` rename pass (`Framework/include/video/SpirvTypeRename.h`,
  `Framework/src/video/SpirvTypeRename.cpp`, also used before Vulkan shader
  module creation on `VK_KHR_portability_subset` devices) that fixes the scene 8
  struct/member name collision, plus `StageResult::args` decoding.
- `Framework/include/video/metal/MetalCompute.h`,
  `Framework/src/video/metal/MetalCompute.mm` — compute pipelines, buffers,
  2D/3D storage textures, dispatch, sync/async readback (`MetalComputePipeline`,
  `MetalComputeBuffer`, `MetalComputeTexture3D`, `MetalArgBinding`).
- `FrameworkImGui/src/ImGuiMetalBackend.mm` — ImGui on Metal (`imgui_impl_metal`
  + `imgui_impl_sdl3`, `MTLTexture` as `ImTextureID`, multi-viewport descriptor
  handling).
- Integration: `GraphicsApi::METAL` (default api on macOS in
  `Framework/include/core/Config.h`), `ConfigRuntime` `"metal"`, `LinuxFramework`
  (`SDL_WINDOW_METAL`, `MetalDriver`, title), `T8ditor --api metal`, CMake
  OBJCXX + `spirv-cross` + imgui `metal-binding`, `Profiler`/`ImGui` factory.

Verified (Release, Apple M5): scenes 0–8 with 0 `[ERROR]`; scene 1 backbuffer
0.00–0.05% vs the Vulkan baseline at tolerance 8; scene 7 ~0.4–0.5%; scene 8
PBF water renders and `scripts/validation/backyard8_regression.py --api metal`
is its reference (passes 9/9 captures + 2 levels; native and translated Metal
differ by 0.3%, the same as two runs of one build). MoltenVK now also renders
scene 8 and passes the same regression since 2026-12-31 (the shared SPIR-V
type-name rename fixes the argument-buffer naming collision that previously
rejected `CS_FluidSplat`, `CS_FluidResolve` and `CS_FluidClear` with
`vkCreateComputePipelines` result -3 and drew the fallback with errors);
`--game-selftest` 78 PASS; `--compute-selftest --api metal` PASS;
`--fluid-selftest --api metal` PASS; scene 7 `--backyard-selftest --api metal`
13 gates PASS; `MTL_DEBUG_LAYER=1` clean; T8ditor `--api metal --dump-frame 30`
exit 0 with full editor UI. On-screen `--benchmark --benchmarkFrames 600`
at 1280×720 now measures 9.08 ms average, 8.82 ms median, 11.57 ms p95
(600 frames, exit 0; earlier ~10.7–12.8 ms) with `displaySyncEnabled=NO`
and one frame in flight (the MoltenVK fallback measures ~6.1 ms / 164 fps
with 3 frames in flight). These numbers predate overlapping frames, see
[Frame overlap and per-draw work](#frame-overlap-and-per-draw-work).

Measured cause of the Metal gap, now fixed (scene 1,
`--benchmark --benchmarkNoPresent --benchmarkFrames 1200` at 1280×720):
before the private-texture change Metal measured 7.06 ms against Vulkan
4.35 ms, with the CPU part only about 0.5–1 ms. Static sampled textures now
use `MTLStorageModePrivate` via a batched staging blit (one shared staging
buffer, one pending blit command buffer committed without per-texture
waits); after the change the no-present run measured 5.66 ms average
(median 5.24 ms, p95 7.77 ms), with a separate measurement at 5.43 ms
average and repeated runs under background load varying upward. DXT textures
upload directly as BC1/BC2/BC3 when `supportsBCTextureCompression` (Mac),
otherwise CPU-decompress to RGBA8; float cube maps are RGBA32F where
`supports32BitFloatFiltering` holds (Mac) and RGBA16F otherwise. Test
overrides `T850_METAL_DISABLE_BC=1` / `T850_METAL_FORCE_HALF_CUBE=1` force
the decompressed / half-cube paths. A first-few-hundred-frames group of
frames at about 16.7 ms remains an open observation.

### Frame overlap and per-draw work

The driver keeps **two frames in flight** (2026-12-30). `BaseDriver::WaitForFrameSlot()`
is the common early-wait entry point (empty by default; implemented by Metal,
Vulkan and D3D12): the platform framework calls it once per frame before reading
input, so the CPU wait for the GPU is not added to input latency. `WaitForFrameSlot`
and `BeginFrame` use the same driver wait and a frame waits only once: `BeginFrame`
waits only for the frame slot it reuses, either through the early call or on its
own. The early wait is telemetry scope `gpu.frame_slot_wait`; because it runs
outside the telemetry frame, the driver buffers its duration and publishes it at
the next `BeginFrame` (otherwise `gpu.gpu_wait`, which stays around `BeginFrame`,
would read about zero). Each slot owns a constant ring (16 MiB), an argument ring
(4 MiB), its transient buffers and its retired buffers, so the CPU never writes
memory that a running frame reads (ring slices are returned as `MetalRingAlloc`
from `MetalDriver::AllocateConstantRing`/`AllocateArgRing`). `T850_METAL_FRAMES=1|2|3` overrides the count
at driver start. Vulkan and D3D12 use the same default and style with
`T850_VULKAN_FRAMES=1|2|3` and `T850_D3D12_FRAMES=1|2|3`; their three swapchain
images stay and only the queued-frame count changes. On Vulkan the default 2
means a scene 7 picture differs slightly from `T850_VULKAN_FRAMES=3` and from
pre-two-frame builds: the ball gets its water level one frame earlier, exactly
like Metal (6 % of pixels, 0.09 % >8/255), so scene 7 Vulkan pictures from before
can only be compared byte-for-byte with `=3`; Vulkan scenes 0, 1, 2, 5 and 6 are
identical with 2 and 3 frames in flight, and all six scenes (including 7) are
identical with 3.

An asynchronous compute readback is delivered when its frame slot is reused,
never earlier and never by waiting. Every frame slot keeps a wait/reuse
generation that `WaitSlotCompletion` advances only when that slot is retired
(`WaitForFrameSlot`, `BeginFrame`, `WaitAllSlots`, ring-slot reuse); a ticket
records its requesting slot and generation at `RequestComputeReadback` and is
accepted only after the generation advances. Vulkan follows the same strict
slot-waited rule. D3D12 has one fence for the oldest of `m_framesInFlight`
present frames instead of per-slot fences: it delivers when
`m_frameSerial - slot.serial` reaches `m_framesInFlight` and the frame's
`WaitForFrameSlot` has run, or `m_framesInFlight + 1` when `Consume` runs before
the new frame's `WaitForFrameSlot`. On shutdown `DestroyDriver()`
runs `FlushGPUResources()`, then `ReleaseMetalComputeState()` releases every
pending readback `MTLBuffer`, then `DestroyShaders()`; Vulkan and D3D12 release
their pending readback staging buffers before the device/allocator is torn down. Mid-frame blocking command-buffer waits (`CommitCurrentCommandBufferAndWait`,
for example `CorrectVolumeFraction`'s read) and between-frame polls do not
deliver a ticket. The result therefore arrives a fixed number of frames later
for a fixed readback schedule and log level: a seeded scene 7
(`--backyard-spawn-seed 1`) is repeatable from run to run, while its picture
depends on the number of frames in flight because the water speed reaches the
solver later. An unseeded scene 7 picks its spawn seed from the clock and is not
repeatable run to run (shared scene behaviour).

The draw path sets only what changed on the live encoder (pipeline, depth, cull,
viewport, vertex buffer), marks each resource once per encoder, copies constants
into the ring only after an update, and binds a stage's last argument block again
when all its members are unchanged. Code that releases a texture, sampler, render
target or buffer calls `InvalidateCachedBindings`, because these caches compare
addresses; releasing a vertex or index buffer also clears a pending bind that
points at it, and destroying a shader clears the encoder's cached pipeline like
`ClearPipelineCache`.

Measured on an Apple M5 at 1710x985, offscreen, fixed time step, frames 100-600,
median of three rounds of the mean frame time in ms (the run requested 1920x1080,
but macOS clamped the normal window to the visible screen and the renderer used the
resulting 1710x985 pixel size from `SDL_GetWindowSizeInPixels`; `--offscreen` now
creates a hidden window that keeps the exact requested pixel size, so newer exact-size
runs log the real size and must not be compared as 1920x1080 with this table):

| Scene | One frame, before | Two frames | Three frames | CPU instructions per frame |
|---|---:|---:|---:|---|
| 0 | 2.08 | 1.47 | 1.46 | 8.8 M to 3.9 M |
| 1 | 9.76 | 8.14 | 8.01 | 25.7 M to 8.4 M |
| 6 | 11.20 | 9.52 | 9.37 | 41.6 M to 16.3 M |
| 7 | 18.84 | 17.27 | 16.69 | 26.5 M to 15.2 M |
| 8 | 23.68 | 22.63 | 22.84 | 20.4 M to 10.5 M |
| 2 (`q3dm6_mod_3`) | 7.94 | 5.97 | 6.50 | 30.2 M to 14.8 M |

The GPU changes its clock during a run, so differences of a few percent mean
nothing. Scene 7 gains about 0.5 ms on average from a third frame, but its slowest
5 % of frames get worse (about 38 instead of 31 ms) and input is shown later.

Metal GPU timestamp profiling is implemented for `--profileGpu` in opt-in
`T850_ENABLE_GPU_PROFILING=1` builds (`MetalGpuTimestampBackend` in
`MetalDriver.mm`: `MTLCommonCounterSetTimestamp` stage-boundary samples on
render/compute pass descriptors, with `MTLCommandBuffer` whole-frame fallback;
see [GPU timestamp profiling](gpu-timestamp-profiling.md)); iOS
Simulator/device profiling runs remain open.

Remaining phase 5–6 work: precompiled MSL / `MTLBinaryArchive` persistence, `--benchmarkMatrix` Metal
runs, interactive T8ditor hosted viewports, and re-verifying native WebGPU
(it was not rebuilt/run for this work; its framework path is untouched).
Scene 0–8 coverage on the iOS Simulator is done on the iPhone 17 Simulator
(all nine without errors on 2026-12-31; the iPhone 17e Simulator still shows
scenes 0, 1 and 4, and no physical device has been tested:
[iOS build and run](../platform/ios.md)).

Native shaders (2026-12-29, phase 2 extended): every engine shader now has a
hand-written native MSL twin under `Assets/Shaders/*.metal` (90 shared
top-level files plus four target-specific `FS_Mesh`/`FS_Quad` files under
`targets/{macos,ios}/`: 16 graphics families + 76 compute). `--shaderFlow auto` (default) compiles the native MSL
directly and falls back per shader to the HLSL → SPIR-V → MSL translator;
`--shaderFlow metal` is strict native and `--shaderFlow spirv` is strict
translation. Strict-metal gates: scenes 0–8, all self-tests, scene 7 backyard
selftest, `backyard8_regression.py --shader-flow metal` (9/9 captures + water
levels), T8ditor dump, `MTL_DEBUG_LAYER=1`, and the native-vs-translated dump
comparison (scene 1 0.00%, max ≤2) all pass; the native-shader audit passes
0 failed / 0 missing across every recorded permutation and compute kernel. Conventions,
flow details and validation commands are in
[native Metal shaders](metal-shaders.md).

iOS + translator-free build (2026-12-30): the iOS target (`CMAKE_SYSTEM_NAME=iOS`,
arm64, iOS 17+) builds `DayScene.app` with `T850_METAL_NATIVE_ONLY=ON` forced
(no glslang/SPIRV-Cross/Vulkan sources or link, `ImGuiVulkanBackend` excluded,
translator code compiled out of `MetalShaderTranslator.mm`/`MetalDriver.mm`/
`MetalCompute.mm`), stages `Assets/{Shaders,Models,Fonts,Textures,Scenes,Layouts}`
+ `config.json` into the bundle, and enters through SDL3's `SDL_main.h` /
`SDLUIKitSceneDelegate` (`Info.plist` scene manifest). `LinuxFramework` forces
Metal + fullscreen, creates the window with `SDL_WINDOW_METAL |
SDL_WINDOW_FULLSCREEN | SDL_WINDOW_HIGH_PIXEL_DENSITY`, sets `ResourceLocator`
base path to the bundle (`SDL_GetBasePath`) and cache path to
`SDL_GetPrefPath("T850","DayScene")`. Device and simulator bundles
cross-compile, link, stage and ad-hoc sign on 2026-12-30 (no Vulkan/glslang/
SPIRV-Cross symbols; `vtool` platform IOS / IOSSIMULATOR, minos 17.0); the
macOS native-only build passes `--game-selftest` (78), compute/fluid self-tests
and strict-metal scenes 1/7/8. The iPhone 17e Simulator draws scenes 0, 1 and
4 undistorted (scenes 1 and 4 under `MTL_DEBUG_LAYER=1`), and the iPhone 17
Simulator ran all nine scenes 0–8 without errors on 31 December 2026 (Metal,
self-tests included), with scene 0 also in landscape and rotated while running;
no physical device has been tested. Details:
[iOS build and run](../platform/ios.md).

## Pipeline targets, target shaders and samplers (2026-12-30)

Pipeline targets turn the single Apple layout into explicit targets (`macos`
default on Mac, `ios` default on iOS, selected with `--target` / JSON
`"target"`), with named render-graph layouts resolving through the active
target: `gbuffer` is 7 attachments / 36 B/px on `macos` and every non-Apple
target, and 7 / 32 B/px on `ios` (COLOR4 `RGBA8` packed emissive). `macos`
accepts any backend and all flows; `ios` is Metal-only with `auto`/`metal`
(no `spirv`). Metal checks the target limits once at startup (tier 1, 7
attachments, 16 samplers / 31 textures / 31 buffers per stage, 16384
threadgroup, 64 MiB buffers, 36/32 B/px) and resolves the BC / float-cube /
border policy once, logging it with the limits.

Samplers follow HLSL's own assignment: native `smpN` is sampler register
`sN`. `FS_Mesh` has 14 samplers (shared `smp0` for `tex16`–`tex23`, `smp7`
for the lightmap), `FS_Quad` 16, `FS_WireMesh`/`FS_EditorLine` 1 — max
16/stage, inside the Apple2/Apple5 argument-buffer limit. Engine binding
mirrors Windows: `Set(slot)` and `SetSampler(slot)` write HLSL sampler
registers (text and lines keep their own sampler via `Set(0)`, no
previous-draw inheritance); the translated path keeps paired-texture binding.
Border colour uses opaque white only on Apple7+; Apple5/6 and the Simulator
clamp depth borders to the edge (filtering unchanged), so `MTL_DEBUG_LAYER=1`
is clean, with `T850_METAL_FORCE_BORDER_EDGE=1` forcing edge mode on the Mac.

Target shaders: `FS_Mesh` and `FS_Quad` load from
`Shaders/targets/<target>/{FS_Mesh,FS_Quad}.metal` (the target's
`targetShaders`) and share bodies through `Shaders/include/*.inc`; a missing
target shader is a hard error naming target, shader and exact path, and the
startup log shows `shaders=target`. The `ios` target packs HDR emissive into
`RGBA8` COLOR4 with a shared exponent (the `macos` target keeps `RGBA16F`
unchanged); `FS_Quad` fetches the texel unfiltered and decodes it in the
deferred passes, so emissive values above 1.0 are preserved and a cleared
target decodes to zero. `ShaderProgramKey` carries the target id (0 for
non-Metal backends) so `macos`/`ios` programs never collide, and permutation
dumps gain an optional `"target"` field with no manifest version bump; the
checked-in `Assets/Shaders/shader_permutations.json` is not regenerated.

Verified (Release, 2026-12-30, before the later mesh-shader `SV_Depth`/
`NO_ALPHA_TEST` changes to `FS_Mesh`):

- `check_shader_limits.py` (tracked manifest and batch/meta) and
  `check_sampler_registers.py` PASS; native audit 0 failed/0 missing; the packing
  helpers are covered by `scripts/validation/emissive_pack_test.mm`.
- `--game-selftest --shaderFlow metal` 78 PASS; compute/fluid/backyard scene-7
  self-tests PASS.
- Scenes 0–8 with `--shaderFlow metal` under `MTL_DEBUG_LAYER=1` exit 0 with
  0 `[ERROR]`. At that date scenes 0–6 and seeded scene 7 dumps were
  byte-identical to the earlier native-Metal build (scene 7's random AO noise
  excepted), scene 8 was within normal run-to-run variation, and other RTs
  stayed within the run-to-run `rand()` noise variation; the later mesh
  `SV_Depth`/`NO_ALPHA_TEST` changes alter scenes 1/2 and seeded scene 7 by
  small deterministic pixel counts, so the combined tree is no longer
  byte-identical to the pre-mesh-shader-change build. Scenes 2 (Quake3Mock) and 4 (SceneTemplate) with
  real scene files without `--sceneProfile` dump byte-identical to the forced
  Windows-profile dumps (frame 30 and 300); scenes 1/6/7 with
  `--shaderFlow spirv` keep their `source=translated` counts.
- `T850_METAL_FORCE_BORDER_EDGE=1` logs `border=edge`; with the same AO noise
  position its shadow delta is 13.10% of `ShadowAccum` pixels (max 41) and
  4.00% of the backbuffer (max 6), with GBuffer and ShadowMap identical.
- `--target ios` on the Mac renders the 32 B/px layout with packed emissive
  COLOR4 (`targets/ios` shaders, `shaders=target`); `--api vulkan` with the
  default `macos` target is unchanged.
- Both iOS targets build from empty directories; on the iPhone 17e Simulator
  scenes 0, 1 and 4 draw undistorted (scene 1 also under `MTL_DEBUG_LAYER=1`;
  scene 4 with `HeightmapExample.t8scene` under `MTL_DEBUG_LAYER=1`), and
  `--target macos` fails the startup check with
  `limit=maxColorBytesPerPixel needed=36 available=32`. On the iPhone 17
  Simulator, all nine scenes 0–8 ran without errors on 31 December 2026
  (Metal, self-tests included), with scene 0 also landscape and rotated while
  running; no physical device has been tested.
- At that date the same source built and run on Linux (Steam Deck, Vulkan) had
  scene 0–7 dumps bit-identical to earlier Deck runs, the Quake start position
  fixed, and `--game-selftest` 78 PASS; with the final default
  `T850_VULKAN_FRAMES=2`, scene 7 differs from `=3`/pre-two-frame runs (ball
  water level one frame earlier), and the packed pressure solver adds small
  RADV rounding differences even at `=3` (see
  [Backyard water simulation](../scenes/backyard-water-simulation.md)). WebGPU
  was not rebuilt/run for this work (its framework path is untouched).

## Purpose

Add a native Metal backend (`GraphicsApi::METAL`, `--api metal`) so macOS no
longer needs the Vulkan-on-Metal translation stack for rendering. The existing
Vulkan/MoltenVK path stays as the fallback and parity reference.

Goals:

- Render, compute and present DayScene (scenes 0–8) and T8ditor on Metal with
  the existing HLSL shaders as the single shader source.
- Keep the API-neutral layers unchanged: render graph JSON, `BaseDriver`
  contracts, compute-kernel manifest, `ShaderKey` permutations, `ResourceLocator`.
- Make the macOS default backend Metal once parity gates pass; keep
  `--api vulkan` (MoltenVK) selectable.

Non-goals for the first delivery: Metal-only features (mesh shaders, ray
tracing, MetalFX), x86_64 macOS, Catalyst, removing MoltenVK. (iOS itself is
now wired as a translator-free Metal target, see [iOS build and run](../platform/ios.md).)

## Why (what the MoltenVK port showed on 2026-12-29)

- Scenes 0–7, the 78-test gameplay suite, the compute self-test and the 13
  Backyard water gates pass through MoltenVK, but the stack is two translators
  deep: glslang HLSL→SPIR-V at runtime, then MoltenVK's SPIRV-Cross SPIR-V→MSL
  at pipeline creation.
- **Scene 8 (PBF particle fluid) did not work on MoltenVK before 2026-12-31.**
  MoltenVK's Metal3 argument-buffer MSL gives the block struct the same name as
  the first SSBO member (`device Positions* Positions [[id(2)]];`), so Metal
  rejects the shader whenever two buffers share one `float4`/`uint` block type.
  `vkCreateComputePipelines` returned `VK_ERROR_INITIALIZATION_FAILED` for
  `CS_PbfIntegrate/Solve/UpdateVelocity/Cull/Anisotropy/Whitewater/Diffuse`,
  `CS_FluidClear/Splat/Resolve/SurfaceShade`; the solver never initialised
  (`PbfFluid::TryInitialize failed`, 0 particles) and the 9-capture
  `backyard8_regression.py --skip-level` run failed 9/9 with an almost black
  backbuffer. Disabling argument buffers lets all PBF pipelines compile, but
  then a quad shader with more than 16 samplers exceeds Metal's direct sampler
  limit and the device is lost. The shared `RenameTypeNames()` pass
  (`Framework/src/video/SpirvTypeRename.cpp`) now renames type names to `_t`
  in a copy of the SPIR-V used for module creation when
  `VK_KHR_portability_subset` is enabled; MoltenVK scene 8 frame 90 now logs 0
  `[ERROR]` and `backyard8_regression.py --api vulkan` passes 9 captures + 2
  levels.
- MoltenVK draws the `CAMetalDrawable` lazily inside `vkQueueSubmit`, so
  `nextDrawable` blocks at frame end and caps the benchmark near 120 fps
  (bimodal frame times, e.g. 5.9 ms average with a 16 ms p95 tail).
- A latent fence bug in the Vulkan `BeginFrame`/acquire error path can wedge
  the app on `vkWaitForFences` after a resize/occlusion `OUT_OF_DATE`
  (`VulkanDriver.cpp`: fence reset before acquire, `ResizeSwapchain` resets
  `m_currentFrame`); independent of Metal but worth fixing in the Vulkan path.
- Owning the translation removes MoltenVK as a black box: we can fix the MSL
  naming, choose argument-buffer layout, compile MSL offline, attach Xcode GPU
  Frame Capture / Metal validation, use Metal GPU timestamps directly, and
  precompile MSL at build time instead of via MoltenVK's embedded SPIRV-Cross.

## Options considered

| Option | Reuses | Cost | Verdict |
|---|---|---|---|
| Stay on MoltenVK only | everything | zero | Fallback; scene 8's naming failure was fixed in the shared SPIR-V type-name rename (2026-12-31) |
| **Native Metal backend, MSL generated from HLSL→SPIR-V at precompile time** | HLSL shaders, reflection, ComputeKernelRegistry, render graph | one backend (~`Framework/src/video/metal/`) + MSL translator step | **Recommended** |
| Native Metal with hand-written MSL shaders | nothing | rewrite 77 shaders and every future shader twice | Later, per-shader only if profiling demands it |
| Dawn/WebGPU on Metal (reuse WebGPU backend) | WebGPU backend | Dawn macOS package, T8ditor excluded (no WebGPU), WGSL path limits | Fallback option only |

## Architecture

New files under `Framework/src/video/metal/` mirror the Vulkan backend layout:
`MetalDriver.{h,mm}`, `MetalDevice`, `MetalDeviceContext`, `MetalRT`,
`MetalTexture`, `MetalVertexBuffer`, `MetalIndexBuffer`,
`MetalConstantBuffer`, `MetalShader`, `MetalCompute`, `MetalUtils`.
`MetalDriver : BaseDriver`; `Device`/`DeviceContext` and the resource classes
implement the existing interfaces in `Framework/include/video/BaseDriver.h`.

### Frame and command model

- One `MTLCommandBuffer` per frame, committed in `CompleteFrame(Present)` and
  retained by its frame slot until that slot is reused; two frames in flight.
- `PushRT`/`PopRT` and `BeginFrame`/`CompleteFrame(SubmitNoPresent)` map to
  `MTLRenderCommandEncoder`s built from `MTLRenderPassDescriptor`
  (clear/load/store per attachment, `DontCare` where the graph allows it);
  `Clear()`, `ClearBackbufferWithColor`, `SetViewport`, `SetScissorRect`,
  blend/depth/raster enums, `SetCullFace` map to encoder/PSO state.
- Swapchain: `SDL_Metal_CreateView`/CAMetalLayer from the SDL3 window;
  `nextDrawable` + `presentDrawable` (display-sync configurable for benchmark
  runs), `drawableSize` follows `SetDimensions`, resize recreates the layer
  size without tearing down the device.
- Offscreen render targets and `FlushGPUResources` use the same submit paths
  as Vulkan: `SubmitNoPresent`, `WaitForGPU`, retained-buffer retirement,
  default offscreen output RT, final-frame dump capture, float RT readback.

### Bindings and pipelines

- Descriptor model: Metal 3 argument buffers (one `MTLBuffer` per descriptor
  set, `[[id(n)]]` = Vulkan binding number) so texture/sampler/buffer counts
  are not capped at Metal's direct limits (the >16 sampler quad shader needs
  this). Per-shader encoded set cached like Vulkan's descriptor sets; dynamic
  UBO offsets become argument-buffer entries pointing into the existing
  per-frame CB ring.
- Shaders: `UsesGLSL()` stays false, so callers keep feeding the HLSL sources;
  `MetalShader::CreateShaderAPI` obtains SPIR-V (glslang, same as Vulkan),
  reflects it with `SPIRVReflection`, and translates to MSL with SPIRV-Cross
  (new vcpkg dependency, `spirv-cross-msl`/`core`/`glsl`). Vertex input
  layouts, stage inputs and binding tables come from that reflection exactly
  as in `VulkanShader.cpp`.
- Precompile: extend `ShaderPrecompiler` / `--compileShaders` to write MSL +
  reflection into `Shaders/.t8shadercache` per driver signature, with runtime
  translation as the fallback; optional `MTLBinaryArchive` persistence for
  compiled pipeline states. Keep the same `ShaderKey` permutation coverage.
- MSL naming rule: SPIRV-Cross names the block struct after the first SSBO
  variable and reuses it for every buffer of the same element type. Fix by
  either (a) HLSL rule: each structured buffer declares its own wrapper
  element struct, or (b) a translator rename pass before MSL emission. Do
  both: the rule in the shader docs, the rename pass as a safety net; add the
  scene 8 PBF kernels as the regression case.
- Compute: `CreateComputePipeline`/`CreateComputeBuffer`/`CreateComputeTexture3D`/
  `DispatchCompute`/`ReadComputeBuffer`/`RequestComputeReadback`/
  `ConsumeComputeReadback` on `MTLComputeCommandEncoder`; 2D and 3D storage
  textures (`access::read_write`), threadgroup sizes from the kernel manifest,
  blit copies for readback with ticket completion.
- Textures/samplers: existing DDS/CIL/GLTF uploaders stay; map `BaseRT`
  formats and sampler parameters to `MTLPixelFormat`/`MTLSamplerDescriptor`;
  cube maps and float textures for IBL stay on the existing loaders; mip
  generation via blit encoder (`SupportsRenderTargetMipGeneration`).
- NDC/orientation: HLSL compiled for Vulkan/D3D already uses y-up NDC with
  z∈[0,1]; Metal matches that, so only the texture/RT UV-origin capability
  flags (`NeedsVFlip`, `SurfaceColorFormat`) are validated, not the projection
  path.

### Integration points

- `Framework/Descriptors.h`: add `GraphicsApi::METAL`; `BaseDriver::ApiTag()`
  returns `"metal"`; `ConfigRuntime::ParseGraphicsApi` accepts `metal`;
  `--help` and `--api` text; `ConfigRuntime` default API becomes `metal` on
  macOS only when Metal is built and selected.
- `Framework/src/core/LinuxFramework.cpp` (the shared SDL3 loop):
  `ChangeAPI(GraphicsApi::METAL)` constructs `MetalDriver`; `#if defined(OS_MAC)`
  selects Metal as the default API and falls back to Vulkan on request.
- `FrameworkImGui`: new `ImGuiMetalBackend.mm` on `imgui_impl_metal` +
  `imgui_impl_sdl3` (enable the vcpkg imgui `metal-binding` feature); register
  it in `CreateImGuiRendererBackend`. Multi-viewport platform windows are
  enabled only after the per-viewport Metal path is verified.
- `Framework/src/debug/ProfilerGpuBackend.cpp` / `GpuTimestampProfiler.cpp`:
  Metal strategy using `MTLCommandBuffer.GPUStartTime/GPUTime` for whole-frame
  timestamps and `MTLCounterSampleBuffer` at stage boundaries for pass-level
  timestamps, matching the Vulkan/D3D12 JSON schema.
- `Framework/src/utils/ShaderPrecompiler.cpp`, `ShaderDiskCache.cpp`,
  `ShaderProgramCache.cpp`, `DeviceInfo.cpp` (GPU name/ID for driver
  signature), `RuntimeProfile.cpp` (`"macos"`).
- Build: `CMakeLists.txt` APPLE branch adds `enable_language(OBJCXX)`, the
  metal sources inside the existing `if(APPLE)` block (so Windows vcxproj
  parity is not affected), links `-framework Metal -framework QuartzCore
  -framework Foundation`, and adds `spirv-cross` + imgui `metal-binding` to the
  macOS vcpkg manifest. MoltenVK stays in `SetupMacToolchain.sh` for the
  fallback path.

## Phases

| Phase | Deliverable | Exit gate |
|---|---|---|
| 0. Skeleton | `GraphicsApi::METAL`, Metal driver factory, SDL3 CAMetalLayer swapchain, clear + present, `--api metal` accepted | Window clears to a colour and exits cleanly; no validation errors |
| 1. Shader pipeline | HLSL→SPIR-V→MSL translator + reflection, MSL naming fix (scene 8 kernels compile), precompile/cache | Scene 1 `VS_Mesh/FS_Mesh` + `FS_Quad` draw through Metal; all scene 8 kernel MSL compiles |
| 2. Core driver | Buffers, textures, samplers, RTs, render passes, PSO cache, blend/depth/cull, vertex input, CB ring, uploads, frame dump/readback | Scene 0 and Scene 1 frame dumps non-blank; `--dump-frame` exits 0; ImGui not yet required |
| 3. Compute + fluid | Compute pipelines/buffers/3D storage textures, readback tickets, async readback | `--compute-selftest` PASS; scene 7 `--backyard-selftest` 13/13; scene 8 PBF solver initialises and `backyard8_regression.py` 9 captures + 2 levels PASS |
| 4. ImGui + T8ditor | `ImGuiMetalBackend` (imgui_impl_metal + sdl3), runtime GUI, loading overlay, T8ditor hosted viewport | Scene 0–8 GUI shows; T8ditor `--dump-frame 30` exits 0; no ImGui validation errors |
| 5. Parity/quality | Visual comparison vs Vulkan/MoltenVK, benchmark, GPU timestamps, precompiled MSL, `MTLBinaryArchive`, docs | 78/78 game self-test, compute self-test, scene dumps within agreed tolerance, benchmark JSON, macOS doc updated |
| 6. Optional | Hand-tuned MSL/SIMD for fluid kernels, mesh shaders | Per-shader profiling evidence |

Rough effort: phases 0–2 ≈ 1.5–2 weeks, 3 ≈ 1 week, 4 ≈ 3–5 days, 5 ≈ 1 week
for one engineer familiar with the engine.

## Test and acceptance plan

- Self-tests on Metal: `--game-selftest` (78 PASS), `--compute-selftest`
  (arithmetic, storage images, 3D storage textures), `--scene 7
  --backyard-selftest` (13 gates).
- Fluid: `scripts/validation/backyard8_regression.py --api metal` (9 captures
  + 2 water-level checks), `pbf_water_level.py`; compare against the D3D12
  references and record any tolerance that is re-baselined.
- Visual parity: same-scene frame dumps (`--dump-frame N --regressionFixedDt`)
  compared with `scripts/compare_dumps.py` against native Vulkan (Steam Deck /
  Windows) and MoltenVK; run scene 0–8 smoke dumps.
- Performance: DayScene `--benchmark --benchmarkFrames 600` JSON (target: beat
  the MoltenVK reference 5.9–8.2 ms average at 1280x720 with no 16 ms
  drawable-wait tail), scene 7/8 frame times, MSL precompile vs runtime
  translation time, startup time. Use the no-present form to separate GPU
  work from overlap: scene 1 measured Metal 7.06 ms vs Vulkan 4.35 ms
  before the private-texture change, and 5.66 ms average (median 5.24 ms,
  p95 7.77 ms) after it (`--benchmarkNoPresent --benchmarkFrames 1200`) —
  on-screen it measures 9.08 ms average, 8.82 ms median, 11.57 ms p95
  (`--benchmarkFrames 600`). Overlapping frames then targets ≤5.0 ms without
  presenting and overlapping 2–3 frames; the 16.7 ms first-few-hundred-frames
  group remains an open observation.
- Default scene content for gates: scenes 2 (Quake3Mock) and 3
  (RagdollEditor) load the demo helmet (`Models/DamagedHelmet.glb`) by
  default, and scene 4 (SceneTemplate) is blank without a scene file — use
  `--scene 2 --sceneFile Scenes/Q3/q3dm6_mod_3.t8scene` and `--scene 4
  --sceneFile Scenes/HeightmapExample.t8scene` for real-content gates.
- Correctness: Metal API validation on (`MTL_DEBUG_LAYER=1` + validation
  layer), Xcode GPU Frame Capture review of scene 1 and scene 8, no
  `[ERROR]`/device-lost lines in logs, resize/fullscreen/occlusion stress.
- MoltenVK fallback: `--api vulkan` keeps running the same gates; the scene 8
  MSL naming bug (argument-buffer struct/member collision) is fixed by the
  shared SPIR-V type-name rename (2026-12-31: scene 8 frame 90 0 `[ERROR]`,
  `backyard8_regression.py --api vulkan` PASS), and the Vulkan fence-on-acquire
  bug is fixed independently.

## Risks and mitigations

| Risk | Mitigation |
|---|---|
| HLSL→SPIR-V→MSL translation differences (naming collisions, sampler limits) | Translator is ours: rename pass + argument buffers; scene 8 kernels are the regression corpus; precompile at build time catches failures earlier |
| >16 samplers on direct binding | Metal3 argument buffers (required for the 18-sampler quad shader) |
| Argument-buffer encoding cost per draw | Cache encoded sets per shader/PSO like Vulkan descriptor sets; only rewrite dynamic offsets |
| NDC/UV/depth orientation differences | Capability flags (`NeedsVFlip`, `SurfaceColorFormat`), compare against Vulkan dumps, depth `D32F` mapping |
| Texture format gaps (RGBA16F, R32F, F16, R32UI, D32F, cube, mipmapped RT) | Format table unit-tested per render-graph target; keep `Supports*` queries honest so the graph validates |
| Synchronization/frame pacing | Per-frame command buffer + semaphore pool; no lazy drawable fetch at submit; benchmark `Present` vs `SubmitNoPresent` separately |
| ImGui docking multi-viewport on Metal | Ship single-window first, add viewport path after T8ditor dump gate |
| Long-lived MoltenVK behavior regressions | Keep `--api vulkan` in CI, fix the Vulkan fence/acquire path separately; the shared SPIR-V type-name rename covers the MSL naming collision |
| CI macOS GPU coverage | Self-tests and compute self-test run headless; visual/benchmark gates run where a Metal device is available and record skips explicitly |

## Open decisions

1. Default API on macOS: switch to `metal` after phase 5, or keep `vulkan`
   until phase 6.
2. Whether `MTLBinaryArchive` is always written or opt-in (`Shaders/.t8cache`).
3. Whether hand-written MSL becomes a supported source dialect or stays an
   internal optimization.
4. Whether T8ditor hosted viewports need Metal multi-viewport in phase 4 or a
   later follow-up.

## Related documents

- [macOS build and run](../platform/macos.md)
- [Shader management](shader-management.md)
- [Render graph](render-graph.md)
- [Compute shader implementation](compute-shader-implementation.md)
- [Geometry rendering flow](geometry-rendering-flow.md)
- [Textures and IBL](textures-and-ibl.md)
- [GPU timestamp profiling](gpu-timestamp-profiling.md)
- [Backyard water simulation](../scenes/backyard-water-simulation.md)
- [Backyard 8 fluid investigation](../scenes/backyard8-particle-fluid-investigation.md)
- [Documentation index](../README.md)
