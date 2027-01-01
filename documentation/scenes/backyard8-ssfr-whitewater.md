# Backyard 8: whitewater, environment reflections and G-buffer water lighting (2026-11-10)

Status: **implemented and verified on Vulkan (native Linux)**. D3D12, D3D11 and OpenGL were
**not run** on this tree (no Windows host, and the native Linux build is Vulkan-only:
`LinuxFramework::ChangeAPI` runs Vulkan even for `--api gl`); their gate is §5.3 and is an open
item, not a pass.

The implementation is checkpointed in `f424caf` ("WIP Backyard 8: whitewater, env reflections,
G-buffer lighting, half-res SSFR") and tuned in `31f0fc2` ("Backyard 8: tune whitewater and
half-resolution splat"); the config keys and Dev GUI landed in WO-1 (`e1921fb`); the GL twins and
a first screen-space re-freeze landed in WO-4 (`07458d2`); the wet-deck rework landed in
`197efd3`, and the refraction stand-in for hidden pool surfaces, with the final screen-space
re-freeze, in `3399fc6`. Cost and verification numbers below are WO-4's
measurements, re-run independently by the orchestrator, and re-run by Claude after `197efd3`
(§4, §5). Preceding record:
[backyard8-ssfr-realism.md](backyard8-ssfr-realism.md). Pipeline reference:
[backyard8-screen-space-fluid.md](backyard8-screen-space-fluid.md).

## 1. What changed and why

One row per artifact/improvement, from the design summary in
[backyard8-whitewater-work-orders.md](backyard8-whitewater-work-orders.md) and the checkpoint
commit. All files are relative to `T850/`.

| # | Item | What | Why it was needed | Files |
|---|---|---|---|---|
| 1 | Off-screen reflections | Reflected rays the screen trace cannot resolve sample the scene's sky cube (`@environment_map`, a new cube binding for compute passes); on-screen hits keep SSR, and rays that exit the frame keep the exit-pixel continuation. `EnvRadiance` in the shade. | The old fallback was a flat sky gradient plus exit-pixel continuation, so the house above the frame never appeared in reflections (R7 in the realism record). | `Framework/src/scene/RenderGraph.cpp`, `Framework/src/utils/ComputeKernelRegistry.cpp`, `Framework/src/utils/ComputeReflection.cpp`, `Framework/src/video/{d3d11,d3d12,vulkan,webgpu}/*`, `Assets/Shaders/CS_ParticleShade.hlsl` |
| 2 | SSR false hits | A screen-space crossing is accepted only if the G-buffer normal at the hit faces the ray (`TraceReflection`). | Rays tilted back toward the camera "hit" the top of the near coping (R7). | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 3 | Refraction of hidden surfaces | The refracted ray is marched through the depth buffer to at least the analytic box exit. When its hit is hidden from the camera (under the near coping, off screen), `PoolBoxHit` gives the true hit and its face, and `SameFaceStandIn` takes the colour of the nearest point of that face the camera sees. It walks along the face away from the camera and bisects back to the visibility edge. Since the box has no steps, a hit behind a step takes the submerged surface in front of it; when a whole line is hidden, the walk repeats from lines shifted across the face. Depth, absorption and caustics use the true hit (`RefractionHit.world`). (`3399fc6`) | Refraction lookups that left the pool fell back to the unrefracted pixel, producing jagged islands (R6). The next fallback (`f424caf`) used the last visible sample along the ray's screen path, which runs down its screen column. Every pixel in a column copied the same strip above the near coping, so the wall/floor corner became a vertical line that moved with the viewpoint. From the default camera this was the whole near half of the pool: the floor is directly visible only within 1.2 m of the far wall. The stand-in has no seam (at the visibility edge the walk is zero), and the old fallback fires nowhere in four test viewpoints (default, high, low diagonal, side). | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 4 | Pool behind a splash sheet | Water in the air shades the resting pool surface behind it as a second interface (`PoolSurfaceBehind`). | A breaking sheet of water should still show the pool through it, not the sky. | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 5 | Spray classification | Per-particle spray flag from the anisotropy pass (`CS_PbfAnisotropy` w-channel) instead of the screen-ring heuristic; splatted into `CS_FluidSplat` aux channel 3. | The screen-space "isolated droplet" test misclassified water in the air; the solver knows which particles are actually airborne. | `Assets/Shaders/CS_FluidSplat.hlsl`, `Assets/Shaders/CS_PbfAnisotropy.hlsl` |
| 6 | Sunlight under water | Direct sun rebuilt from G-buffer albedo and normal and `ShadowAccum`, absorbed along the refracted sun path (`SubmergedRadiance`); caustics only where the sun reaches (`SurfaceSunVisibility`). | The shade had no water column: the pool read as a milky volume with a flat sky colour (R5). | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 7 | Simulated caustics | Focusing 1/(1 + c·d·∇²h) of the smoothed PBF column heights modulates the procedural web; `CS_PbfFields` mode 1 writes the caustic focus field, `causticFocus` scales it. | Procedural caustics alone do not move with the simulated surface. | `Assets/Shaders/CS_PbfFields.hlsl`, `Assets/Shaders/CS_ParticleShade.hlsl` |
| 8 | In-scatter | Sun (Henyey–Greenstein, surface shadow) and sky light scattered toward the eye replace the constant fluid colour (`InScatter`). | Clear pool water is not a constant colour: light is scattered by the water itself. | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 9 | Sun glitter | Slope variance of ripples too fine for the pixel widens the glint and reflection cone (Toksvig, `RippleGradient` + main kernel). | Sub-particle ripples were invisible, so the surface read as a perfect mirror (R5). | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 10 | Flow ripples | Ripple slope follows per-particle agitation (smoothed speed); hashed, irregular wave set (`CS_PbfWhitewater` z-channel, `RippleGradient`). | Wind ripples were uniform; real pool water ripples where the flow is fast. | `Assets/Shaders/CS_PbfWhitewater.hlsl`, `Assets/Shaders/CS_ParticleShade.hlsl` |
| 11 | Backlit crests, meniscus | Thin water toward the sun glows (`backlight`); brighter contact line at walls (`contactLine`). | Free surfaces and wall contact are the most characteristic features of pool water. | `Assets/Shaders/CS_ParticleShade.hlsl` |
| 12 | Half resolution | Depth/thickness splat and smoothing at half resolution (`$window_half` targets `FluidDepthA/B`, `FluidThickness`), depth-aware upsample in the shade. The surface-mode splat does not test opaque depth (testing the farthest of the 2x2 full-resolution depths cost as much as halving saved); the shade re-tests at full resolution (`31f0fc2`). | The close-camera splat cost was the one-thread-per-particle scatter at full resolution (realism record §4); halving the target is the paper's main performance lever. | `Assets/Scenes/Backyard8Scene_RenderGraph.json`, `Assets/Shaders/CS_FluidSplat.hlsl`, `Assets/Shaders/CS_ParticleShade.hlsl`, `Framework/src/scene/RenderGraph.cpp` (`$window_half`) |
| 13 | Foam on the water | Ihmsen 2012 potentials (trapped air, crest, energy) in `CS_PbfWhitewater`; per-particle foam and entrained air that decay; foam lace texture; milky aeration. | The water start's breaking crests had no foam. | `Assets/Shaders/CS_PbfWhitewater.hlsl`, `Assets/Shaders/CS_FluidSplat.hlsl` (aux 0..2), `Assets/Shaders/CS_ParticleShade.hlsl` |
| 14 | Spray, foam, bubbles | Secondary particles in a ring buffer, classified by fluid neighbours (spray < 6, foam 6..20, bubble > 20), splatted into per-pixel channels by `CS_FluidWhitewater`; bubbles dimmed by the water above. | Isolated droplets drawn as chrome balls read as speckle; a density field of soft blobs reads as mist, lace and milky water. | `Assets/Shaders/CS_PbfWhitewater.hlsl`, `Assets/Shaders/CS_PbfDiffuse.hlsl`, `Assets/Shaders/CS_FluidWhitewater.hlsl` |
| 15 | Wet deck | Water landing on the deck/coping stamps a world-space wetness map that dries (45 s e-folding). The shade reconstructs it with a cubic B-spline over 4x4 texels (bilinear filtering showed the 6 cm texels as squares), darkens the surface to 50 % as the pores fill (wetness 0..0.5), and from 0.45 lays a level water film that reflects sharply by Fresnel: the screen where the SSR trace hits, the sky cube elsewhere (`WetSurface`). Wetness under 1 % is left untouched. | A splash that leaves no trace on the deck breaks the illusion. The first version (darkening to 55 % plus a fully rough sky sheen about the normal-mapped normal) cancelled itself: wet/dry brightness 1.005 on the pale stone and 0.953 on the asphalt (1080p, frame 240 of the water start), invisible. The rework measures 0.978 and 0.827, and soaked patches mirror the lit windows. The film reflects about the level normal: the normal map tipped grazing rays into the deck and shattered the image. | `Assets/Shaders/CS_PbfWhitewater.hlsl`, `Assets/Shaders/CS_PbfDiffuse.hlsl`, `Assets/Shaders/CS_PbfFields.hlsl` (mode 0), `Assets/Shaders/CS_ParticleShade.hlsl` |
| 16 | Claude's tuning pass (`31f0fc2`) | Potentials calibrated on particle dumps of the water start (trapped air 3..15, energy 0.5..10, crest 0.3..2; a calm pool never emits); shorter freshwater lifetimes (foam 1.5 s, aeration 1.2 s, secondary particles 2 s at full decay); secondary particles drawn as soft density blobs instead of pixel dots; foam lace modulates opacity; isolated splash particles shaded as whitewater; caustics capped at 2.5×; the half-res splat no longer tests opaque depth (the shade re-tests at full resolution). | The checkpoint's look was untuned: "foam covers too much of the surface after the drop". | `Assets/Shaders/CS_PbfWhitewater.hlsl`, `CS_PbfDiffuse.hlsl`, `CS_FluidWhitewater.hlsl`, `CS_FluidSplat.hlsl`, `CS_ParticleShade.hlsl` (per the commit message) |

## 2. Data flow

The solver's whitewater kernels run after the PBF step and publish four buffers through the
particle buffer registry (`PbfFluid::PublishWhitewaterBuffers`, `T850/Framework/src/simulation/PbfFluid.cpp`);
the render graph binds them by the names in `T850/DayScene/Backyard8FluidJson.h`
(`BackyardWaterWhitewater`, `BackyardWaterDiffuse`, `BackyardWaterCaustics`, `BackyardWaterWetness`).

```
 PBF solver step (grid: CS_PbfIntegrate / CS_PbfClearGrid / CS_PbfBuildGrid / CS_PbfDensity /
   CS_PbfSolve / CS_PbfUpdateVelocity / CS_PbfCull; sorted: CS_PbfSort* /
   CS_PbfSortedDensity / CS_PbfSortedSolve / CS_PbfUnsort / CS_PbfSortedVelocity /
   CS_PbfSortedSync / CS_PbfCull when the device limits allow it)
   │  positions, velocities, column heights, anisotropy (spray flag); grid path also
   │  rebuilds the fixed-capacity neighbour grid, the sorted path keeps CellStart,
   │  SortedPositions and SortedIds from the last substep
   ▼
 CS_PbfFields mode 0 (dispatch "whitewater-dry")            [ComputeWhitewater step 1]
   │  one thread per wetness texel (both modes bind the same buffers; the mode picks one)
   │  writes: BackyardWaterWetness only (drying, 45 s e-folding)
   │  runs FIRST, so this frame's water lands on an already-dried deck
   ▼
 CS_PbfWhitewater (grid) / CS_PbfSortedWhitewater (sorted)  [step 2]
   │  reads:  positions, velocities, grid  |  CellStart, SortedPositions, SortedIds + velocities
   │  writes: BackyardWaterWhitewater (per-particle foam, aeration, agitation, trapped air)
   │          BackyardWaterDiffuse (secondary pool: emit spray/foam/bubbles)
   │          BackyardWaterWetness (stamp where water lands on the deck)
   ▼
 CS_PbfDiffuse (grid) / CS_PbfSortedDiffuse (sorted)        [step 3]
   │  reads:  positions, velocities, grid  |  CellStart, SortedPositions, SortedIds + velocities
   │  reads/writes: BackyardWaterDiffuse (classify by fluid neighbours: spray < 6, foam 6..20,
   │          bubble > 20; move, land, age out — the buffer is a single read-write binding)
   │  reads/writes: BackyardWaterWetness (landing)
   ▼
 CS_PbfFields mode 1 (dispatch "whitewater-caustics")       [step 4]
   │  one thread per surface column; reads: column heights
   │  writes: caustic field only, published as BackyardWaterCaustics
   │          (focusing 1/(1 + c·d·∇²h) of the smoothed surface, clamped 0.35..2.5)
   ▼
 publish: BackyardWaterWhitewater / BackyardWaterDiffuse /
          BackyardWaterCaustics / BackyardWaterWetness
   ▼
 render graph (Assets/Scenes/Backyard8Scene_RenderGraph.json), screen-space mode:
   Fluid Clear        CS_FluidClear      → __fluid_depth_bits / __fluid_thickness_bits /
                                           __fluid_aux_bits (half-res targets, $window_half)
   Fluid Splat        CS_FluidSplat      reads GBuffer:DEPTH, BackyardWaterAnisotropy,
                                           BackyardWaterWhitewater; writes depth/thickness bits
                                           and aux channels (0 foam, 1 aeration, 2 agitation,
                                           3 spray)
   Fluid Resolve      CS_FluidResolve    → FluidDepthA (F32, half res), FluidThickness (RGBA16F)
   Fluid Smooth 1..8  CS_ParticleSmooth  a-trous ping-pong A↔B (half res; 6 enabled by the
                                           shipped JSON, an odd count copies B back to A)
   Whitewater Splat   CS_FluidWhitewater reads BackyardWaterDiffuse, GBuffer:DEPTH,
                                           FluidDepthA; writes __whitewater_bits
                                           (0 spray, 1 foam, 2 bubbles, 3 sparkle)
   Fluid Surface Shade CS_ParticleShade  reads FluidDepthA, FluidThickness, Deferred:COLOR0,
                                           GBuffer:DEPTH, @environment_map (cube),
                                           GBuffer:COLOR0/1, ShadowAccum:COLOR0,
                                           __fluid_aux_bits, BackyardWaterCaustics,
                                           BackyardWaterWetness; writes FluidParticles:COLOR0
                                           and clears __whitewater_bits
   Fluid Particle Composite (PARTICLE_COMPOSITE) → over Deferred → final image
```

The four published buffers and their element counts (`PublishWhitewaterBuffers`):
`BackyardWaterWhitewater` (particle count), `BackyardWaterDiffuse` (diffuse capacity, the
dispatch extent of `Whitewater Splat`), `BackyardWaterCaustics` (surface columns,
`surfaceWidth × surfaceDepth`), `BackyardWaterWetness` (wetness texels, `wetWidth × wetHeight`).

On the sorted path, `PbfFluid` creates the sorted anisotropy/whitewater/diffuse post passes
alongside the ten solver kernels and runs them on the sorted arrays left by the last
substep (`HasSortedPostState()`), writing the per-particle anisotropy/whitewater and the
secondary/wetness buffers by original particle id. They bind no fixed-capacity `GridBuffer`,
so `ComputeAnisotropy` and `ComputeWhitewater` skip the grid clear/build; `CS_PbfSortedSync`
refreshes `SortedPositions` from the culled `Positions` after `CS_PbfCull` so retired
particles carry `w = 0` for that frame's post passes. The grid kernels (`CS_PbfAnisotropy`,
`CS_PbfWhitewater`, `CS_PbfDiffuse`) remain unchanged and run when the sorted path is
unavailable, the last substep fell back to the grid, or a sorted post dispatch is
rejected at runtime (logged once; the grid post kernels take over, and a
GL device whose `GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS` is 8 disables the sorted
path at the capability gate because sorted whitewater binds SSBO index 8). Sorted whitewater/diffuse bind four
read-only buffers (the same limit as WebGPU's default four dynamic storage buffers), and
sorted whitewater binds four read-write buffers (8 storage buffers total, D3D11's 8 UAV /
8 storage floor). See [compute shader implementation](../rendering/compute-shader-implementation.md#sorted-pbf-neighbour-path-scene-8).

Constants blocks (cross-checked by WO-2's `check_fluid_constants.py`):

| cbuffer | DWORDs | Shared by | C++ mirror |
|---|---|---|---|
| `PbfWhitewaterConstants` | 48 (192 bytes) | `CS_PbfWhitewater`, `CS_PbfDiffuse`, `CS_PbfFields`, `CS_PbfSortedWhitewater`, `CS_PbfSortedDiffuse` | `struct PbfWhitewaterConstants` in `Framework/src/simulation/PbfFluid.cpp` (`static_assert(sizeof(...) == 192)`); manifest `constant_count` 48 for `pbf_whitewater`, `pbf_diffuse`, `pbf_fields`, `pbf_sorted_whitewater`, `pbf_sorted_diffuse` |
| `PbfAnisotropyConstants` | 16 (64 bytes) | `CS_PbfAnisotropy`, `CS_PbfSortedAnisotropy` | `struct PbfAnisotropyConstants` in `Framework/src/simulation/PbfFluid.cpp` (`static_assert(sizeof(...) == 64)`); manifest `constant_count` 16 for `pbf_anisotropy`, `pbf_sorted_anisotropy` |
| `ParticleShadeConstants` | 100 (400 bytes) | `CS_ParticleShade` | `Framework/src/utils/ComputeKernelRegistry.cpp` (`static_assert(sizeof(...) == 400)`); manifest `particle_shade` 100 |
| `WhitewaterSplatConstants` | 28 (112 bytes) | `CS_FluidWhitewater` | `Framework/src/utils/ComputeKernelRegistry.cpp` (`static_assert(sizeof(...) == 112)`); manifest `particle_whitewater` 28 |

## 3. Config keys and debug views

All keys live in `T850/Assets/Scenes/Backyard8Fluid.json` (WO-1, `e1921fb`); the JSON values
equal the C++ defaults in `T850/DayScene/Backyard8FluidJson.h` exactly (the shipped JSON and the
C++ defaults must agree; the schema is strict and rejects unknown keys).

`screenSpace` keys added by WO-1 (grouped as in the Dev GUI):

| Key | Default | What it does |
|---|---|---|
| `envIntensity` | 1.0 | Multiplier on the environment cube for reflected rays the screen trace cannot resolve (0 = sky gradient fallback) |
| `sunAttenuation` | 1.0 | Sunlight absorbed on its way down to submerged surfaces (0 = lit as if in air) |
| `causticFocus` | 1.0 | Caustic focusing by the simulated surface (0 = procedural pattern only) |
| `contactLine` | 0.5 | Brightening of the meniscus where the water meets a wall |
| `backlight` | 1.0 | Thin crests and sheets glowing when seen toward the sun |
| `scatterSun` | 0.6 | In-scattering: sun light scattered toward the eye inside the water |
| `scatterSky` | 0.8 | In-scattering: sky light scattered toward the eye |
| `scatterAnisotropy` | 0.45 | Henyey–Greenstein g of the in-scatter (0 = isotropic, clamped 0..0.95) |
| `rippleCalm` | 0.6 | Ripple slope multiplier for still water |
| `rippleAgitation` | 1.5 | Extra ripple slope at full local agitation |
| `foamStrength` | 1.0 | Surface foam |
| `foamTextureScale` | 0.35 | Foam lace cell size, metres |
| `aeration` | 1.0 | Milky entrained air under the surface |
| `bubbleStrength` | 1.0 | Bubble sparkles |
| `sprayStrength` | 1.0 | Secondary spray droplets |
| `wetness` | 1.0 | Darkening and sheen of wet deck/coping |

New top-level `whitewater` section (mirrors `t850::PbfWhitewaterSettings` field for field):

| Key | Default | What it does |
|---|---|---|
| `enabled` | true | Run the solver's whitewater kernels |
| `trappedAirMin` / `trappedAirMax` | 3.0 / 15.0 | Potential range mapped to 0..1 (calibrated on particle dumps) |
| `crestMin` / `crestMax` | 0.3 / 2.0 | Crest potential range |
| `energyMin` / `energyMax` | 0.5 / 10.0 | Energy potential range |
| `surfaceNeighbours` | 24.0 | At or above: a submerged particle |
| `foamGain` / `foamLifetime` | 3.0 / 1.5 | Per-second foam production at full potential; e-folding seconds |
| `aerationGain` / `aerationLifetime` | 2.5 / 1.2 | Same for entrained air |
| `maxDiffuse` | 65536 | Secondary particle pool (clamped 64..1<<20; changing it recreates the buffers) |
| `sprayRate` / `crestRate` | 12.0 / 8.0 | Secondary particles per second per fluid particle at full trapped air / crest |
| `diffuseLifetime` | 2.0 | Secondary particle life, seconds (randomised 0.5..1.5×) |
| `bubbleBuoyancy` / `bubbleDrag` | 3.0 / 0.5 | Bubble rise (× gravity) and drag |
| `sprayDrag` | 0.4 | Spray drag, per second |
| `dryingTime` | 45.0 | Wet deck drying, e-folding seconds |
| `wetTexel` / `wetResolution` | 0.06 / 320 | Wetness map texel size (m) and resolution (texels per side, centred on the basin; changing either recreates the buffers) |
| `causticGain` | 0.25 | Caustic focusing gain on the simulated surface curvature |

`debugView` now goes to 9: 0 shaded, 1 normals, 2 surface depth, 3 water path, 4 coverage,
5 reflection, 6 refraction, 7 whitewater (r foam, g aeration, b spray), 8 sun light under
water, 9 wetness. The `debugView` clamp in `BuildParticleDesc` was raised from 0..6 to 0..9 in
WO-1 (before that, views 7-9 silently showed view 6).

Dev GUI (`DrawScreenSpacePanel`, `T850/DayScene/Backyard8Scene.cpp`): a "Scene lighting"
section (env intensity, sun attenuation, caustic focus, contact line, backlight, in-scatter
sun/sky/anisotropy, ripple calm/agitation — all `lookChanged`) and a "Whitewater" section: the
screen-space fields (foam, foam cell size, aeration, bubbles, spray, wetness — `lookChanged`)
and the solver fields (spray rate, crest rate, diffuse lifetime, foam gain/lifetime, aeration
gain/lifetime, drying time, max secondary particles, wetness map resolution, wetness texel),
which call `m_pbf.SetWhitewater(...)` and then `RegisterParticleSystem()` — changing
`maxDiffuse`, `wetResolution` or `wetTexel` recreates the solver buffers, and the descriptor's
geometry (pool capacity, wetness map size) is refreshed from `WhitewaterLayout()`.

## 4. Cost

GPU timestamps from `DayScene --unattended --api vulkan --scene 8 --width 960 --height 540
--profile --profileFrames 400`, screen-space mode, default camera, averaged over 400 frames
(`GPU_N=397`). WO-4 measured these; the orchestrator reproduced them on three consecutive runs
(water: Fluid Splat 0.159-0.162 ms, Whitewater Splat 0.084-0.088 ms, shade 0.074 ms; lake:
0.119 / 0.005 / 0.044 ms). A cold first run reads about 1.5x higher (Fluid Splat 0.25 ms) because
the pool settle is slower; take a warm run. Re-measured by Claude after the wet-deck rework
(`197efd3`, warm runs): water 0.164 / 0.073 / 0.069 ms, lake 0.130 / 0.004 / 0.043 ms (Fluid
Splat / Whitewater Splat / shade), unchanged within run-to-run noise. After the refraction
stand-in (`3399fc6`) the shade costs 0.086 ms on the water start and 0.069 ms on the lake start
(+0.02 ms; at 1080p 0.162 / 0.202 ms, also +0.02 ms). Calm water shows the most hidden floor.

| Pass | GPU time, water start | GPU time, lake start |
|---|---|---|
| Fluid Particles (stamp) | 0.013 ms | 0.008 ms |
| Fluid Clear | 0.006 ms | 0.006 ms |
| Fluid Splat (half res) | 0.160 ms | 0.119 ms |
| Fluid Resolve | 0.004 ms | 0.004 ms |
| Fluid Smooth 1-6 (each) | 0.004-0.012 ms | 0.004-0.006 ms |
| Whitewater Splat | 0.086 ms | 0.005 ms |
| Fluid Surface Shade | 0.074 ms | 0.044 ms |
| CS_PbfWhitewater (solver) | not in the capture | not in the capture |
| CS_PbfDiffuse (solver) | not in the capture | not in the capture |
| CS_PbfFields mode 0 (whitewater-dry) | not in the capture | not in the capture |
| CS_PbfFields mode 1 (whitewater-caustics) | not in the capture | not in the capture |

The four solver kernels are dispatched from `PbfFluid.cpp`, not from the render graph, and no
`ProfileScopeGuard` exists around them, so `--profile` (render-graph scopes only) cannot see
them. They are reported as absent rather than as 0 in that capture; the opt-in GPU timestamp
profiler (`--profileGpu --profileGpuPasses render-graph`, `T850_ENABLE_GPU_PROFILING=ON`)
reports every compute dispatch as a `kernel:CS_Pbf*` region and does see them (see below).
The `Whitewater Splat` figure is a 400-frame average, so the splash frames are a fraction of
it; the checkpoint's 1080p figure of 0.17 ms during the splash (§1) is not comparable to this
960x540 average.

### Solver post-pass GPU times: grid vs sorted arrays (Apple M5, Metal native)

Measured on the Mac with GPU timestamp regions, scene 8, 640x360, screen-space compute,
`--backyard-start water --regressionFixedDt 0.0166667` (one fixed simulated step per frame,
41,505 particles), `--profileGpu --profileGpuPasses render-graph --logLevel error`, 48 frames
per process, three alternating separate runs in both orders. The table is the median (range)
of the per-frame sum of each kernel's dispatches in GPU milliseconds; the GPU clock varies
between separate runs, so compare the paired runs and the normalized ratios rather than
single absolute values.

| Kernel | Grid path (old) median (range) | Sorted path median (range) |
|---|---:|---:|
| `CS_PbfWhitewater` / `CS_PbfSortedWhitewater` | 1.069 (0.691..1.329) | 0.340 (0.317..0.387) |
| `CS_PbfAnisotropy` / `CS_PbfSortedAnisotropy` | 0.823 (0.553..1.149) | 0.326 (0.311..0.375) |
| `CS_PbfDiffuse` / `CS_PbfSortedDiffuse` | 0.304 (0.202..0.319) | 0.160 (0.148..0.181) |
| `CS_PbfSortedSync` (post-cull sorted refresh) | - | 0.073 (0.061..0.077) |
| `CS_PbfClearGrid` + `CS_PbfBuildGrid` (per-frame grid rebuild) | 0.129 (0.116..0.220) + 0.016 (0.012..0.021) | absent (0) |
| **Post-pass total** (three post kernels + grid rebuild/sync) | **2.452 (1.588..2.914)** | **0.899 (0.836..1.019)** |

Paired savings are 0.689..2.077 ms/frame at 640x360 on this machine; normalized to the
unchanged sorted density/solve/velocity total, the post-pass share falls from 0.294..0.309 to
0.108..0.116 (about 2.7x cheaper). Old and sorted post passes visit the same neighbours but in
different cell/slot order (the in-cell atomic order is not stable in either), so per-particle
float sums can differ in the last bits; the gate is `backyard8_regression.py` (9 statistics
captures and both water-level checks pass), not byte equality.

`CS_PbfSortedDensity`, `CS_PbfSortedSolve` and `CS_PbfSortedVelocity` now compute
`h2`/`h3`/`h6`/`h9` once per thread and pass them to the Poly6/Spiky helpers instead of
evaluating `pow(h, 9)`/`pow(h, 6)` per neighbour. In three alternating separate-run pairs
with the same binary and only those three Metal shaders swapped between the old `pow` and the
hoisted form, the medians were neutral within the separate-run spread: density 0.2868 ->
0.2858 ms/call, solve 0.3505 -> 0.3481 ms/call, velocity 0.2800 -> 0.2854 ms/call (each
normalized to the unchanged sort kernels moved by less than 5% in both directions); the
change was kept.

## 5. Verification

### 5.1 Linux (Vulkan, native)

WO-4 (`07458d2`) produced these checks and the orchestrator re-ran them on the same tree; Claude
re-ran the build, the self-test, the checkers and the full gate on the HEAD build after `197efd3`,
and the checkers and the full gate again after `3399fc6`; the table shows that final run.

| Check | Result |
|---|---|
| Linux build (`cmake --build build/linux --target DayScene`) | **pass** (exit 0; binary `T850/bin/SteamDeck/Release/DayScene`) |
| `DayScene --unattended --game-selftest` | **pass**: 78 PASS, 0 FAIL, exit 0 |
| `scripts/validation/check_fluid_constants.py` | **pass** (exit 0): 15 cbuffer names, 63 kernels, 68 `constant_count`s, 4 struct/kernel cross-checks; independent mutations (manifest count, swapped C++ members, HLSL packing) all fail it with exit 1 |
| `scripts/validation/check_gl_twins.py` | **pass** (exit 0): every twin matches its HLSL and the registered bindings |
| GL twin reproducibility | **pass**: regenerating the twins with the pinned SPIRV-Cross reproduces them byte-for-byte (`git diff` empty) |
| GL twins at runtime | **not run**: the native Linux build is Vulkan-only, so the twins are validated statically only (§5.3) |
| `backyard8_regression.py` — `screen-space` captures | **pass**: f24 0.001 %, f90 0.224 %, f300 0.073 % pixels, dbox <= 4 |
| `backyard8_regression.py` — `splat` captures | **pass** (references from `ba9f30e`, not re-frozen): f24 0.004 %, f90 0.050 %, f300 0.125 % pixels, dbox <= 1 |
| `backyard8_regression.py` — `spheres` captures | **pass** (not re-frozen): f24 0.002 %, f90 0.230 %, f300 0.240 % pixels, dbox 0 |
| Water levels (lake, water start) | **pass**: lake -0.0437 m (target -0.040 +/- 0.015), water -0.1690 m (target -0.170 +/- 0.020) |
| Full gate | `RESULT: PASS`, exit 0 |

### 5.2 The screen-space reference re-freeze

The `screen-space` references in `scripts/validation/backyard8_references.json` were last written
at `ba9f30e`, before `f424caf` rewrote `CS_ParticleShade.hlsl` and `31f0fc2` retuned it, so they
were stale by construction and the gate failed them (f90 50.6 %, f300 113.9 % pixels) while
`splat` and `spheres` passed at <= 0.31 %. The orchestrator showed this is not a config problem:
running with a JSON that omits the new WO-1 keys gives the same f90 statistics. WO-4 re-froze the
three `screen-space` entries from one run (`07458d2`). The wet-deck rework (`197efd3`) changed
them again: f24 is identical (nothing has landed yet), while at f90/f300 the deck is darker and
the reconstructed wet region covers 1-2 % more pixels. Claude re-froze the entries as the mean of
three runs, with the median bbox. The refraction stand-in (`3399fc6`) changed them a third time.
Coverage is the same within noise, and the mean colour moved by up to 4.6 levels at f300 (the near
half of the pool), so the entries were re-frozen the same way. `splat`, `spheres`, `tolerances` and
`water_level` were never re-frozen, which is why they still pass against `ba9f30e`.

The gate compares statistics (covered pixels, bounding box, mean colour) with tolerances, not
bytes. The renderer is not bit-exact run to run: atomic ordering in the solver grid and the
secondary-particle ring make two runs with an identical binary differ in individual bytes.
Measured spread of the statistics with the gate's own arguments: covered pixels f24 <= 0.005 %,
f90 <= 0.2 %, f300 <= 1.2 % (tolerances 0.5 / 2 / 2 %). The tightest margin is the f300 bounding
box: since the wet deck joined the covered region, its top edge is the farthest wet patch on the
far deck, set by chaotic droplet landings, which refraction does not affect. Over 12 runs it fell
at 226..232 px, so the reference is set to the midpoint, 229, rather than to a 3-run median, with
a 5 px tolerance. If that check ever flakes, raise the f300 `bbox_px` tolerance with this
explanation rather than re-freezing on a single run.

### 5.3 Windows (native x64 Release, not Proton) — **not run**

D3D12, D3D11 and GL were **not** executed: no Windows host is reachable from the verification
machine. This is an open item, not a pass. Commands (from [backyard8-ssfr-realism.md](backyard8-ssfr-realism.md) §5, run from
`T850/`):

```powershell
python scripts\validation\backyard8_regression.py --api d3d12 --day-scene bin\x64\Release\DayScene.exe
python scripts\validation\backyard8_regression.py --api d3d11 --day-scene bin\x64\Release\DayScene.exe
python scripts\validation\backyard8_regression.py --api gl    --day-scene bin\x64\Release\DayScene.exe
```

Attach one back buffer per API at frame 300 of the water start (`--backyard-start water
--dump-frame 300`) alongside each gate result. A D3D11 run under Proton is not evidence (Wine's
compiler).

Expected risks called out by the work order: the cube map bound to a compute kernel (D3D11/D3D12
SRV of a DDS cube, GL `samplerCube`), half-resolution targets, and the 100-DWORD constant block
(D3D12 root CBV path).

## 6. Remaining work

- **Windows backends unrun**: D3D12, D3D11 and GL have not been verified on this tree; the
  cube-map-in-compute binding and the 100-DWORD constant block are the expected risks (§5.3).
  The GL twins have never executed at all (the native Linux build is Vulkan-only). Run the gate
  on a native Windows host before calling those backends done.
- **Solver GPU time**: the four `CS_Pbf*` whitewater kernels are dispatched from `PbfFluid.cpp`
  with no `ProfileScopeGuard`, so `--profile` still cannot report them; use the opt-in GPU
  timestamp profiler (`--profileGpu --profileGpuPasses render-graph`, built with
  `T850_ENABLE_GPU_PROFILING=ON`), which reports each dispatch as `kernel:CS_Pbf*`. The Mac
  kernel costs and sorted-array savings are in §4; Windows, Steam Deck and Android were not
  measured for this path.
- **`screen-space` references are Vulkan-only**: they were re-frozen on Vulkan at
  `197efd3` (§5.2). Expect small per-backend differences on Windows; re-freeze per backend only
  once the difference is understood.
- **Exact curvature flow** (the paper's 40-100 iterations) is still not implemented; the shipped
  filter is the edge-aware a-trous chain at half resolution (item 1 of
  [backyard8-screen-space-fluid.md](backyard8-screen-space-fluid.md) "What the paper still asks
  for").
- **Exact thickness** (Eq. 9) and optional density-based spray separation remain open (item 5
  of the same list).

## Related documents

- [backyard8-ssfr-realism.md](backyard8-ssfr-realism.md) — the immediately preceding record
  (root causes R1-R9, fixes, cost, Windows commands)
- [backyard8-screen-space-fluid.md](backyard8-screen-space-fluid.md) — pipeline reference and
  gap analysis against van der Laan et al. 2009
- [backyard8-particle-fluid-investigation.md](backyard8-particle-fluid-investigation.md) —
  Phase 0/1 and the renderer investigation
- [backyard8-whitewater-work-orders.md](backyard8-whitewater-work-orders.md) — the work orders,
  design summary and status table for this branch
