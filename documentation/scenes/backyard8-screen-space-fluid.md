# Screen-Space Fluid Rendering in Backyard Scene 8

Status: 2026-11-10 realism fixes (solver rim at the real coping, Yu–Turk anisotropic
ellipsoids, plane-aware smoothing, and a rewritten shade with the water column, caustics,
ripples, glossy SSR with off-frame continuation) are verified on **Vulkan only**; see
[backyard8-ssfr-realism.md](backyard8-ssfr-realism.md) for the root causes, changed files, cost
and the Windows verification commands. The 2026-11-10 whitewater pass (Ihmsen 2012 foam and
aeration, secondary spray/foam/bubble pool, wet deck, environment-cube reflections, G-buffer
sun and caustics under water, half-resolution splat) is recorded in
[backyard8-ssfr-whitewater.md](backyard8-ssfr-whitewater.md) (verified on Vulkan, with cost and
regression numbers; D3D12/D3D11/GL not yet run). The 2026-11-09 fixes are recorded in
[backyard8-fluid-render-d3d-port.md](backyard8-fluid-render-d3d-port.md). The 2026-11-08
cross-backend results below predate all of these.

This note scopes the gap between the particle renderer and

> Wladimir J. van der Laan, Simon Green, Miguel Sainz.
> **Screen Space Fluid Rendering with Curvature Flow.** NVIDIA / Rijksuniversiteit
> Groningen, 2009. `Screen_space_fluid_rendering_with_curvature_flow.pdf`.

The implementation record is
[diagnosis-3-implementation.md](diagnosis-3-implementation.md); the plan is
[diagnosis-3.md](diagnosis-3.md).

## Current pipeline

```
 PBF positions ─► CS_PbfAnisotropy / CS_PbfSortedAnisotropy (after the solver step)
               │      ─► BackyardWaterAnisotropy
               │      (smoothed centre + ellipsoid quadric + spray flag per particle)
               └► CS_ParticleSplat (stamp) ─► __particle_projected_BackyardWater
                                                    │
   ┌─ solver whitewater kernels (2026-11-10, see backyard8-ssfr-whitewater.md) ─────────────┐
   │  CS_PbfWhitewater / CS_PbfSortedWhitewater ─► BackyardWaterWhitewater (per-particle    │
   │                       foam/air/agitation), BackyardWaterDiffuse (secondary spray/foam/  │
   │                       bubble pool), BackyardWaterWetness (deck wetness map)            │
   │  CS_PbfDiffuse / CS_PbfSortedDiffuse ─► BackyardWaterDiffuse (classify by fluid         │
   │                       neighbours, move, land); the sorted variants read the sorted      │
   │                       arrays and skip the 64-slot neighbour grid                       │
   │  CS_PbfFields mode 0 (whitewater-dry) ─► wetness drying                                │
   │  CS_PbfFields mode 1 (whitewater-caustics) ─► BackyardWaterCaustics (focus field)      │
   └─────────────────────────────────────────────────────────────────────────────────────────┘
                                                    │
                        CS_FluidClear ──────────────┤ (depth bits / thickness bits / aux bits,
                        CS_FluidSplat (scatter) ────┤  all at half resolution, $window_half)
                                                    │  one thread per particle:
                                                    │  InterlockedMin(ellipsoid front depth)
                                                    │  InterlockedAdd(thickness chord, spheres)
                                                    │  aux channels: foam / aeration /
                                                    │  agitation / spray (from the solver)
                        CS_FluidResolve ────────────┴─► FluidDepthA (F32, half res)
                                                         FluidThickness (RGBA16F, half res)
                        CS_ParticleSmooth x6 (plane-aware a-trous, F32 ping-pong, half res)
                                                    │
                        CS_FluidWhitewater ─────────► __whitewater_bits (spray/foam/bubble/
                                                    │  sparkle channels, full res)
                        CS_ParticleShade (compute) ─┴─► FluidParticles (RGBA16F, full res)
                                                    │  depth-aware upsample of the half-res
                                                    │  depth; reads @environment_map (cube),
                                                    │  GBuffer:COLOR0/1, ShadowAccum,
                                                    │  BackyardWaterCaustics,
                                                    │  BackyardWaterWetness
                        PARTICLE_COMPOSITE ─────────┴─► over Deferred
```

The particle renderer (render mode splat, style water or spheres) reuses the stamp, clear and
scatter: `CS_FluidSplat` with `ScreenSpace = 0` keeps the nearest sphere per pixel as a packed
(depth, index) key and still sums the thickness. `CS_FluidSphereShade` then draws either
**water** (style 0, default): the summed thickness, smoothed, read as a height field for the
normal, with the same refraction, absorption, Fresnel sky reflection and sun highlight as the
screen-space shade, and edges that fade with thickness; or **spheres** (style 3, debug): the
nearest particle lit as an opaque sphere. The water style has no front-surface
reconstruction, so it reflects only the sky and its normals are softer; screen space remains
the final look.

Second surface reconstruction (2026-11-11): the particle renderer now uses the same
pipeline with `screen_space.surfels` — the water style (renderMode 0, blend 1, style 0)
maps to `render_mode = ScreenSpace` with surfel front-layer reconstruction, so the shade
is shared and the difference is only how the surface is reconstructed: the surfel front
layer (per-particle disc axis, 13-tap normal gather into the new `FluidNormal` target)
instead of the smoothed depth. See
[backyard8-particle-surfels.md](backyard8-particle-surfels.md).

### PBF solver paths (sorted vs grid)

`PbfFluid` runs one of two forms of the same PBF solver. The sorted-by-cell path is the default
wherever the device's compute limits allow it: after `CS_PbfIntegrate`, `CS_PbfSortClear`,
`CS_PbfSortCount`, `CS_PbfSortSums`, `CS_PbfSortBlocks`, `CS_PbfSortCells` and `CS_PbfSortScatter`
counting-sort the predicted positions, velocities and original ids by grid cell into
`SortedPositions`/`SortedVelocities`/`SortedIds` with a `CellStart` prefix table; each iteration
runs `CS_PbfSortedDensity` then `CS_PbfSortedSolve` (ping-pong positions, no unsort between
iterations); `CS_PbfUnsort` copies positions and lambdas back to `Predicted`/`Lambda` and
`CS_PbfSortedVelocity` performs the XSPH update straight into live `Positions`/`Velocities`.
After `CS_PbfCull`, `CS_PbfSortedSync` refreshes the sorted positions so the per-frame
`CS_PbfSortedAnisotropy`, `CS_PbfSortedWhitewater` and `CS_PbfSortedDiffuse` post passes read the
sorted arrays and skip the fixed-capacity grid clear/build. The grid path (`CS_PbfClearGrid`,
`CS_PbfBuildGrid`, `CS_PbfDensity`, `CS_PbfSolve`, `CS_PbfUpdateVelocity`, and the grid
anisotropy/whitewater/diffuse kernels) runs when the device limits do not cover all fourteen
sorted kernels (missing pipeline, UAV/storage-buffer/dynamic-storage-buffer limit, storage-binding
count or 64/256 threadgroup shape), or when a sorted dispatch/scratch allocation fails before the
unsort. The startup log says `[PBF] Sorted-by-cell path enabled (...)` or
`[PBF] Sorted-by-cell path unavailable; using the fixed-capacity grid path`; a runtime failure of
a sorted post pass logs once and the grid post kernels take over until pipelines are rebuilt.
There is no runtime CLI or environment switch for the path. To compare both, run scene 8 on a
device that takes each path, check the log line and the `--profileGpu` kernel rows (`CS_PbfSort*` /
`CS_PbfSorted*` / `CS_PbfUnsort` versus `CS_PbfClearGrid`/`CS_PbfBuildGrid`/`CS_PbfDensity`), then
run the same fixed-step capture (`--backyard-no-hud --backyard-start water --width 960 --height 540
--regressionFixedDt 0.0166667 --dump-frame 90`) or `scripts/validation/backyard8_regression.py` and
compare the water-level checks and regression tolerances (both paths use the same arithmetic with
a different neighbour traversal order). Full kernel bindings, buffers and order:
[sorted PBF neighbour path](../rendering/compute-shader-implementation.md#sorted-pbf-neighbour-path-scene-8).

Key properties:

| Concern | Implementation |
|---|---|
| Surface depth | `CS_FluidSplat` scatters the minimum front with `InterlockedMin` on the float bits. With the anisotropy buffer each particle is an ellipsoid ray-cast inside the tight screen rectangle of its dual quadric (flat discs on a free surface, films in a sheet); settled lone droplets (negative bound) are skipped; an unset buffer (zero bound) falls back to spheres. One thread per particle, so cost is particles × footprint, not screen coverage × particle count. |
| Depth precision | `FluidDepthA/B` are F32 (R32F). RGBA16F had 10 mantissa bits, which terraced normals at 4–16 m. |
| Thickness | Chord sum of isotropic spheres, unweighted, divided by the lattice packing factor (4.19), stored as 1/1024 m fixed point, blurred 5x5 in the resolve. `a` is a silhouette anti-alias coverage, not opacity. |
| Smoothing | Plane-aware a-trous: 5x5 cubic B-spline taps at spacing 1, 2, 4, 8, 16, then 1, taken in symmetric pairs (a pair counts only when both ends are valid, so occlusion boundaries are not pulled toward the camera); the range test measures each tap against the local plane, not the centre depth, so grazing surfaces still smooth. Each pixel stops once the spacing exceeds half its projected `smoothingWorldRadius` (0.3 m); taps more than `depthTolerance` (0.3 m) off the plane are another layer. |
| Normals | View-space positions from the smoothed depth; central differences inside the surface, one-sided across a jump of more than two particle radii; cross product; world-space wind ripples added on up-facing water, octaves faded by the pixel footprint. |
| Shading | Paper Eq. 13 with physical terms: water path = geometric gap to the floor under the pool surface (chord sum for water in the air); Snell refraction through that column, the lookup pulled back until both bilinear corners lie under water; sun-projected caustics on the submerged floor and walls; Beer–Lambert with in-scattered colour; SSR against `GBuffer:DEPTH` over a ~1° glossy cone, rays that leave the frame continue the object at the exit pixel, camera-facing rays and misses take a horizon-to-zenith sky; Schlick Fresnel from the macro/ripple half-normal; normalised Blinn–Phong sun glint; spray whitewater for isolated droplets. |
| Composite | Alpha = coverage (lowered only for spray). The splat resolve is disabled in screen-space mode, so the background is not blended in twice. |
| Runtime switch | `ParticleSystemDesc::render_mode`; `--fluid-render splat\|screen-space`; the Dev GUI renderer combo. The scene enables/disables the graph passes without rebuilding pipelines or the graph. |

## Verified results (frame 24, 960×540, 2026-11-08, before the 2026-11-09 fixes)

| Backend | Particle target | Mean RGB |
|---|---|---|
| Vulkan (native) | 122,702 px, bbox `x[264,695] y[0,342]` | (11.1, 29.7, 32.8) |
| D3D12 (Proton, DXC/vkd3d) | 122,702 px, same bbox | (11.1, 29.7, 32.8) |
| OpenGL (Wine) | 122,702 px, same bbox | (11.1, 29.6, 32.6) |
| D3D11 (Proton, Wine compiler) | 122,702 px, same bbox | (59.6, 60.4, 60.4) — geometry correct, shading wrong (F2) |

The normal quadrant test at frame 24 gives left `n.x = −0.54` / 100%, right `+0.53` / 100%,
bottom `n.y = −0.70` / 100% correct sign. Vulkan and OpenGL frame 300 both show a continuous
blue pool with a specular waterline; the old dark band and octagonal terraces are gone. (GL
frame 300: 85,115 px, bbox `x[0,959] y[269,479]`, mean (12.1, 22.8, 25.5).)

## What the paper still asks for

1. **Exact curvature flow.** The exact mean-curvature update was implemented and tested; at 8
   and 40 full-resolution iterations it reduced but did not remove the cubic-lattice facets.
   The shipped filter is the edge-aware a-trous pass chain. Exact flow needs the paper's 40–100
   iterations, ideally at half resolution.
2. **Half-resolution depth/smoothing** with bilateral upsample. **Addressed on 2026-11-10**
   (whitewater pass): the graph now has a `$window_half` size reference; `FluidDepthA/B` and
   `FluidThickness` are half resolution, the splat tests the farthest full-resolution depth of
   each half pixel, and the shade upsamples with a depth-aware bilinear filter. The smoothing
   is still the a-trous chain, not the paper's exact curvature flow (item 1).
3. **Full-screen graphics shade with environment reflection.** **Addressed on 2026-11-10**:
   the compute shade now binds the IBL cubemap (`@environment_map`, a new cube binding for
   compute passes); rays the screen trace cannot resolve sample the cube instead of the sky
   gradient. The shade is still a compute pass, not `FS_Quad`.
4. **Perlin noise/foam** (Eqs. 10–12) and **spray classification** by density. **Partly
   addressed on 2026-11-10**: foam is now simulated per particle (Ihmsen 2012 potentials,
   carried foam/aeration that decay, foam lace texture, secondary spray/foam/bubble pool) and
   spray is classified by the solver (per-particle spray flag from the anisotropy pass plus the
   secondary pool's fluid-neighbour count), not by the screen-ring heuristic. What remains:
   the paper's Perlin-noise foam (Eqs. 10–12) is not implemented; the foam lace is a procedural
   texture instead.
5. **Exact thickness** (Eq. 9) and optional density-based spray separation. Still open.

## Tuning

Everything is in `Assets/Scenes/Backyard8Fluid.json`: `particles` (render mode, style, radius,
opacity, colours, draw count, anisotropy buffer) and `screenSpace` (passes, strength, world
filter radius and its pixel cap, layer threshold, depth radius, packing factor, thickness,
absorption, fluid colour, zenith (`reflection`) and horizon (`skyHorizon`) sky, splat refraction
path (`refraction`), SSFR `refractionStrength`, reflection range, specular, `glintExponent`,
Fresnel, normal scale/stencil, spray whitewater (`foam`), ripples (`rippleSlope`,
`rippleWavelength`, `rippleSpeed`, `rippleDistance`), caustics (`caustics`, `causticScale`,
`causticSpeed`, `causticDepth`), anisotropy (`anisotropy`, `anisotropySmoothing`,
`anisotropyMaxRatio`, `anisotropyRadius`, `anisotropySprayRadius`, `anisotropyNeighbours`,
`anisotropySprayNeighbours`, `anisotropyMaxStretch`, `thicknessDownsample` (0 auto = half
grid at window height >= 1440, 1 = depth grid, 2 = half grid; JSON default 0), splat
fallback, debug view). The Dev GUI exposes the same values and writes them back into the
in-memory config.

The 2026-11-10 whitewater pass added 16 more `screenSpace` keys (scene lighting:
`envIntensity`, `sunAttenuation`, `causticFocus`, `contactLine`, `backlight`, `scatterSun`,
`scatterSky`, `scatterAnisotropy`, `rippleCalm`, `rippleAgitation`; whitewater: `foamStrength`,
`foamTextureScale`, `aeration`, `bubbleStrength`, `sprayStrength`, `wetness`) and a new
top-level `whitewater` section mirroring the solver's `PbfWhitewaterSettings` (potentials,
gains/lifetimes, secondary particle pool, drying time, wetness map, caustic gain). The JSON
values equal the C++ defaults. Full key-by-key list and the Dev GUI sections ("Scene lighting",
"Whitewater"): [backyard8-ssfr-whitewater.md](backyard8-ssfr-whitewater.md) §3.

`debugView`: 1 normals, 2 surface depth, 3 water path, 4 coverage, 5 reflection, 6 refraction,
7 whitewater (r foam, g aeration, b spray), 8 sun light under water, 9 wetness.

### Steam Deck quality levels

Next to the `android` block, `Backyard8Fluid.json` carries a `deck` block with
three tuned levels — `quality`, `balanced`, `fast` — plus `deck.defaultQuality`
(`quality`, the default). `--backyard8-quality` also accepts `full`, which
selects the unmodified desktop base profile (no override: 0.13 m spacing,
6 iterations x 2 substeps at 1/60 s, `restDensityScale` 0.907); `full` has no
override block because it applies nothing. Every level uses the same override
fields as `android` (`solverIterations`, `substeps`, `smoothingIterations`,
`thicknessDownsample`, `maxStepsPerFrame`, `particleRadius`, `anisotropy`,
`whitewater`, `fixedStep`, plus the optional `restDensityScale`; zero/negative
keeps the base value, while absent `restDensityScale` keeps the solver's value
and a present value must be finite and in (0, 2], the same rule as
`solver.restDensityScale`) and is applied by the shared
`ApplyBackyard8DeviceOverride` only when `GetDeviceInfo()` reports a Steam Deck.
Select a level by name with `--backyard8-quality <full|quality|balanced|fast>`
(CLI wins), `T850_BACKYARD8_QUALITY`, or `deck.defaultQuality`; an invalid name
is rejected with the name in the log and exit code 1, never a silent
fall-back. On desktop the name is logged but the base profile stays in force;
on Android the existing `android` profile is applied and the explicit Deck name
is not logged, so desktop results do not change from the pre-deck-block
behaviour. The Android profile block itself is unchanged, but it now goes
through the shared override, so Android's drawn particle radius and soft depth
bias scale with its solver radius like the Deck levels (see below). The tuned
levels differ by particle radius (quality 0.13 m, balanced 0.145 m, fast
0.16 m), `restDensityScale` (0.8742, 0.8981, 0.904) and `maxStepsPerFrame`
(2, versus 3 in the desktop/`full` base) at a shared 6 iterations / 2 substeps
/ 1/30 s step; smoothing, thickness, anisotropy and whitewater stay at desktop
base values because those settings cost or gain nothing measurable. When an
override changes
`solver.particleRadius`, `ApplyBackyard8DeviceOverride` scales `particles.radius`
and `particles.depthBias` by the same ratio (new solver radius / base solver
radius), so the drawn particle size follows the spacing without each level
repeating those values; the Android override goes through the same shared
function and gets the same scaling. The render radius slider edits the scaled
`particles.radius` value.

**Why `restDensityScale` differs per level.** `full` runs 1/60 s steps in two
substeps (each substep 1/120 s). The Deck levels run 1/30 s in two substeps
(each substep 1/60 s, twice as long) to keep the frame budget. With the base
`restDensityScale` 0.907 that longer substep leaves the pool compressed: the
lake settles at -0.1017 m (quality), -0.0617 m (balanced) and -0.0499 m (fast)
instead of -0.0440 m at `full`. Four substeps restores -0.0437 m but doubles
solver cost; 9/12 iterations or smaller `stiffnessEps` do not fix it. Lowering
`restDensityScale` per level is free (frame time is unchanged) and restores the
lake:

| Level | Spacing (m) | `restDensityScale` | Lake level, 1800 frames (m) | Frame time, 1280x720 water (ms) |
|---|---:|---:|---:|---:|
| `quality` (default) | 0.13 | 0.8742 | -0.0436 | 24.9 |
| `balanced` | 0.145 | 0.8981 | -0.0450 | 22.7 |
| `fast` | 0.16 | 0.904 | -0.0451 | 21.3 |
| `full` (base) | 0.13 | 0.907 | -0.0440 | — |

Frame times are the mean of 800 frames over three runs on Steam Deck at
1280x720, start `water`. Lake levels were measured on Steam Deck at 640x360,
start `lake`, frame 1800, fixed 1/60 s, with `pbf_water_level.py --spacing
<level spacing>`. The accepted side effect of the lower rest density is that
the `water` start (after the sphere drop) settles lower: -0.143 m (quality),
-0.139 m (balanced), -0.128 m (fast) instead of -0.170 m at `full`.

To recalibrate after changing a level's `fixedStep`, `substeps`,
`particleRadius` or solver settings, run the lake check with the real spacing
and adjust `restDensityScale` until the level is -0.044 +/- 0.015 m:

```bash
# off-Deck (e.g. macOS with Metal); change --api for Vulkan/Windows
python3 scripts/validation/backyard8_regression.py --api metal --shader-flow metal \
  --day-scene bin/macOS/Release/DayScene --deck-lake-levels

# or a single manual run (the dump directory must already exist)
mkdir -p /tmp/b8
T850_BACKYARD8_FORCE_DECK=1 T850_PBF_DUMP=1800 T850_PBF_DUMP_DIR=/tmp/b8 \
  ./DayScene --unattended --api vulkan --scene 8 --backyard-no-hud \
  --backyard8-quality quality --width 640 --height 360 --regressionFixedDt 0.0166667 \
  --dump-frame 1800 --logLevel info
python3 scripts/validation/pbf_water_level.py /tmp/b8/pbf_f1800.csv \
  --spacing 0.13 --target -0.044 --tolerance 0.015
```

`backyard8_regression.py --deck-lake-levels` runs only `quality`, `balanced` and
`fast`, forcing the Deck levels with `T850_BACKYARD8_FORCE_DECK=1` and reading
each level's spacing from the JSON; it does not read `backyard8_references.json`.
The normal regression run passes `--backyard8-quality full` to every capture and
lake/water level check, so on a Deck it validates the base profile the references
were captured with. `pbf_water_level.py --spacing` defaults to 0.13 m for the
base profile; pass the level's spacing for balanced (0.145) and fast (0.16).

The loader logs `Deck profile quality=<name>` (including the applied rest
density and draw radius) and the final config line carries `quality=<name>`;
`full` reports `quality=full` with `deck=0` in the timing line because no
override is applied. Every device also logs `[Backyard8][timing] sim/wall`
every 5 s of wall time with steps/frame and the capped share, so slow motion is
visible off-Deck too.
`T850_BACKYARD8_FORCE_DECK=1` forces the Deck levels on a non-Deck host.
`--backyard8-quality-selftest` checks parsing, precedence, the default level,
all four names from the shipped JSON, `restDensityScale` application/default/
validation, the particle/depth-bias scaling and the non-Deck base without a
video driver (under `OS_ANDROID` it instead checks the `android` block stays in
force and is scaled for every name).

`particles.splatFallback` (Dev GUI “keep splat underneath”) restores the old splat resolve as a
debug fallback. It is off by default; turn it on for Proton D3D11 or while investigating a
backend whose screen-space result is missing.

## Cost at 4K

The 960x540 figures in
[backyard8-ssfr-whitewater.md](backyard8-ssfr-whitewater.md) §4 predate the 4K performance
work. At 3840x2160 (RTX PRO 6000 Blackwell, Linux, Vulkan, screen-space renderer), the
4K performance work orders (WO-P0 through WO-P4, see
[backyard8-perf4k.md](backyard8-perf4k.md)) measured the per-pass GPU time before
(`b890a58`) and after (`2fd3500` plus status commits), in milliseconds:

| View, start | Fluid Splat | Fluid Surface Shade | Render graph total |
|---|---|---|---|
| Default, water | 2.40 → 0.92 | 0.97 → 0.94 | 6.12 → 4.65 (-24 %) |
| Default, lake | 1.61 → 0.76 | 0.70 → 0.69 | 4.83 → 3.99 (-17 %) |
| Close, water | 5.60 → 2.44 | 1.60 → 1.35 | 10.09 → 6.78 (-33 %) |
| Close, lake | 4.25 → 2.29 | 1.26 → 1.22 | 8.20 → 6.26 (-24 %) |

Real time (HUD on, no fixed dt): default/water 140 → 174 fps, default/lake 172 → 205 fps,
close/water 88 → 124 fps, close/lake 103 → 134 fps. The new `screenSpace.thicknessDownsample`
setting (0 = auto, 1 = depth grid, 2 = half grid) is what moved the splat; the remaining
costs and the later candidates are listed in
[backyard8-perf4k.md](backyard8-perf4k.md) §"What is left" and §"Later candidates".
