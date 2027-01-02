# Backyard Water — Staged Plan

Companion to [backyard-water-remaining-work.md](backyard-water-remaining-work.md) (the task
catalogue W-01…W-24, with current status in its section 0) and
[backyard-water-simulation.md](backyard-water-simulation.md) (the implementation record).

The task catalogue is the source of truth for **what** each task is and how to prove it. This
document is only about **order and session boundaries**, so each stage can be executed cold, in
one context, without carrying the whole backlog.

Stage 0 baseline: `5bc72eb1`. Every solver stage that the PR needs is done and logged in section 4
(the last ones: W-29 frozen waves and the device fixes, `c2530faa`). **Next: finish the PR plan** —
section 0, "PR plan — status and remaining work", lists what is left in execution order, with the
how for each item.

---

## 0. Next steps for the local agents (updated 2026-11-02, PR preparation)

Start every session from the tip of `backyard_scene` and build:

```powershell
cd D:\Code\QwenFlashT850\T850-backyard\T850
& 'C:\Program Files\Microsoft Visual Studio\2022\Community\MSBuild\Current\Bin\MSBuild.exe' T850.sln '/t:Framework;DayScene' /p:Configuration=Release /p:Platform=x64 /m:2 /nologo /v:m
```

If the build fails with C2011 `align_val_t` after a project or header change, delete
`Lib\VStuff\Framework\Release\x64\*.pch` and rebuild. Shader and JSON edits need no rebuild: assets
load from the source tree. Scene ids: 0 Sandbox, 1 DayScene, 6 Minecraft, 7 Backyard.

**Every automated run passes `--unattended`** (owner rule, 2026-10-30). The owner works on this
machine while tests run: a test window must never capture the mouse or take focus, and no test may
move the cursor or send keystrokes (`SetCursorPos`, `mouse_event`, `SendInput`, `keybd_event`,
`SetForegroundWindow`). Test input features in-process instead, the way `--backyard-pick-test` does.

**Regenerate the Backyard GLBs after pulling `8f222f76`** (Blender command in the implementation
record 3.1). That commit fixes the water mesh's UV, which ran opposite to world Z and drew every
ripple and ball footprint mirrored across the pool (details in section 4, "Water mirrored in Z"). A
stale `Backyard_Water.glb` now logs `[Backyard] Water mesh UV is mirrored in Z` at startup.

**Current work: "PR plan — status and remaining work" further down this section.** The
"Done since the previous brief" list and Steps 1–5 are finished and kept for reference only.

### Done since the previous brief

- **Stage 3c (W-21)** — `e7111fd5`: the failure was uninitialised volume memory;
  `FluidSimulation::TryInitialize` now clears every volume. Accepted.
- **Stage 4 (W-11)** — `52125a5f`: `Scenes/BackyardWater.json`, three promoted solver values, strict
  key validation. Accepted; the review added the missing Android registration (`399399be`).
- Details of both, and of the review, are in section 4.
- **Stages 4a–4c (W-24 roof, W-23 textures, W-22 more balls)** — `36e82976`, `a6b655b0`, `58bdb475`.
  Reviewer follow-ups: `8f222f76` fixed the water drawn mirrored in Z (regenerate the GLBs, see
  above), and `dc4f06e6` removed the ball cap — any number of balls, a new inline-buffer compute
  binding, and a **Spawn 10 balls** button (section 4, "No ball cap"). Both fixes were verified
  independently by the local agent (section 4, "Independent verification after the two review
  fixes"). **Stage 4d is done** (`d5cd0c71`, section 4, "Stage 4d, part 2"): every ball gets a
  random palette material. **Next is Step 5 (Stage 5a).** Steps 1–4 below are kept for reference.
- **Owner requests after 4d (reviewer, section 4, "Pick and drag, PBR fixes, unattended runs")** —
  `f0105518` PBR lighting fixes in all three `FS_Quad` languages, `d74eb3a3` `--unattended`, and
  `f2501f8a` Ctrl + left-drag moves a ball.
- **Performance pass (reviewer, section 4, "Performance pass and documentation audit")** —
  `78d3f6f1` removed three CPU–GPU stalls: the D3D12 float-texture upload wait (engine-wide), the
  volume-correction readback (W-15 P1, most of W-04), and the wall-mask re-upload (W-15 P6, W-05).
  Stage 6a shrank accordingly. Measure with `scripts\validation\telemetry.ps1`, not FPS alone.
- **Documentation audit** — every engine document touched by these Framework changes now matches
  the code (list in section 4). Keep it that way: a Framework change ships with its doc update.
- **Stage 5a (W-02) is done** (section 4, "Stage 5a — W-02"). Part 1 (`55974492`) added the format;
  part 2 switched α, pressure and divergence to R32F. The gate shift that blocked part 2 was two
  test-side faults and one render artefact, not solver physics: the isotropy probe sat 9 cm off the
  impact, gate 5 leaned on fp16 noise, and the surface kernel read air trapped beside a floating ball
  as missing water. The surface kernel also got a groupshared tile (it recomputed every column 9×).
  Same session at 720p: D3D12 306.8 → 415.3 fps, Vulkan 353.4 → 402.3 fps (0 balls); with 30 balls
  266.7 → 377.0 and 327.2 → 360.2. See "After that" below for where this leaves the solver.
- **Stage 5b (W-03) attempt 3, Stage 6a (W-04), Stage 6b (W-06)** — `471f99de` van Leer flux
  (`4caaa0cd` raised the sweeps to 120), `01f63e19` + `3753a179` for the async readback, the
  persistent diagnostics buffer and buoyancy from the simulated surface. The ball now floats on the
  measured surface instead of the authored plane. Details and the A/B tables are in section 4.
- **Performance pass 2 (W-15 P2–P9)** — `4cb0900b` (P7, P8) and `32fd6fc1` (P4, P5) landed; P2 and
  P3 were built and rejected on measurement. Same-session 720p, 0 balls: D3D12 283.7 → 298.6 fps,
  Vulkan 264.0 → 280.6. See W-15.

The owner then asked for three things before the solver work resumes, in this order (one stage per
session, smallest first). Full specifications are in remaining-work W-24, W-23 and W-22. After
those the owner added a fourth scene request — **a different PBR material on every spawned ball**
(Step 4, remaining-work W-25). The solver work (Stage 5a, W-02) follows as Step 5.

### Step 1 — Stage 4a, W-24: the house roof is upside down (small)

- One sign in `build_house()` (`T850/scripts/blender/build_backyard.py`): the roof slabs **and** the
  standing seams use `rot=(sign * angle, ...)`; it must be `-sign * angle`. A +X rotation raises the
  +Y end, so today both slabs lift their outer edge and the roof is a V.
- Close the two gable triangles that the corrected roof exposes (walls stop at the eave height).
- Regenerate with the Blender command in the implementation record 3.1. `backyard_layout.json` must
  not change (`git diff` empty). Prove it with a frame-300 back-buffer dump and the printed min/max
  Z of the slabs (eave 3.2 m, ridge 5.1 m).

### Step 2 — Stage 4b, W-23: real textures with normal maps

- Asset task: the engine already loads glTF base colour, normal (MikkTSpace tangents when missing),
  metallic-roughness, occlusion and emissive textures, embedded or external, with
  `KHR_texture_transform`.
- Source: ambientCG, CC0 (`https://ambientcg.com/get?file=<ID>_1K-JPG.zip`); use the `NormalGL` map,
  never `NormalDX`. Candidate IDs per surface are in W-23 — pick by preview.
- A fetch script with pinned IDs and sha256 downloads into an uncommitted cache; the Blender
  generator wires Image Texture → Principled BSDF / Normal Map, generates **UVs in metres**
  (world box projection; `smart_project` scale is arbitrary), exports tangents and embeds the
  JPEGs in the generated `.glb`.
- Do not texture or re-UV the water mesh. Layout JSON unchanged; scenes 7/1/6 on five APIs 0 errors;
  same-session fps before/after.

### Step 3 — Stage 4c, W-22: a button that spawns more balls

- The solver has one body. The design in W-22 stores the body index in the wall mask (`2u + k`;
  static solids stay `1u`; every reader only tests `!= 0u`), so the two body kernels look up
  `BodyVelocity[mask − 2]`. *Done; since `dc4f06e6` the velocities are a per-dispatch structured
  buffer and there is no body cap — see W-22 "Follow-up fixes".*
- Host: body list in `FluidSimulation` (body 0 stays the scripted ball so the self-tests and gates
  7/8 are untouched), sphere–sphere contact, multi-body stamping, fastest-body substeps, volume
  correction summed over bodies.
- Scene: one render instance per ball sharing the ball primitive; random placement inside the basin
  minus radius and one cell, dropped straight down from above the water so it always lands in the
  pool; random radius (≥ 1.2 × cell) and density, mass derived and logged; `spawnSeed` for
  reproducible tests; new keys also go into the `glz::meta` in `BackyardWaterJson.cpp`.
- Measure fps with 0, 1 and 7 extra balls in one session: every footprint change re-uploads the mask
  (W-05), so the cost grows with the ball count.

### Step 4 — Stage 4d, W-25: a different PBR material on every ball (owner request) — DONE

**Done in `d5cd0c71` by the reviewer** (section 4, "Stage 4d, part 2"). It differs from the plan
below in three places: the override is a plain `PrimitiveInst::InstanceMaterialMaps` flag, not a
`ShaderKey` bit (no new permutation to compile); the ball GLB declares the three maps itself as 1×1
placeholders, so the textured permutation and the tangents come from the normal glTF path; and the
owner asked for **random** materials, so a seeded shuffle bag replaces `(k - 1) % 32`.
**Gate 10 and the probe are now written** by the local agent (section 4, "Stage 4d, part 3"): the
gate is headless and checks the palette, the disk and decode of all 32 sets and the real shuffle bag;
the probe is a same-seed A/B against the placeholder look, so it proves the pixels, not the log.

Every spawned ball shows its own PBR material, from a palette of **32 verified CC0 sets**. The
palette table is in remaining-work W-25; the data lives in `Scenes/BackyardBallMaterials.json`.
**Owner decisions (2026-10-30):** palette stays at 32, textures at 512², texture files are fetched by
script and not committed, and the two local models are consulted at each step as usual. The owner
pointed the delivery at the `t850-textures` R2 bucket and asked that the cloud manifest stay in sync
with the local side, so the assets were published first (see section 4, "Stage 4d, part 1" — done);
the engine work below is what the next session executes.

- **Read the shader before designing around it.** `METALLIC_MAP` samples a *metallic-roughness*
  texture: `metallic = PBRParams.x * sample.b`, `roughness = PBRParams.y * sample.g`. So a palette
  entry is a packed ORM map (`R` = AO, `G` = roughness, `B` = metalness) which also carries the
  roughness — one per-instance texture drives both. `GLOSS_MAP` is the wrong path here (it reads
  `.r` and ignores the factor), and the per-subset factor cannot differ per ball, so the ball
  material's `metallicFactor` and `roughnessFactor` both become **1.0**.
- **AO is not available per instance.** `OCCLUSION_MAP` is gated on `MaterialParams7.x`, which the
  renderer fills from the *subset's* material, so an instance AO map does nothing. Skip AO for balls
  (a convex sphere needs none) and record the limitation.
- **The ball GLB has no UVs.** `Backyard_Ball.glb` carries `POSITION` and `NORMAL` only, so no
  texture can land on it. Add spherical `TEXCOORD_0` and `TANGENT`, white `baseColorFactor`,
  `metallicFactor`/`roughnessFactor` = 1.0, and regenerate with
  `python scripts\models\build_ball.py` — it writes glTF directly, no Blender needed.
- **Renderer.** `PrimitiveInst` already owns per-instance `Textures[28]`, and `PrimitiveInst::Draw`
  pushes them into the shared primitive then restores them — that is the established override
  mechanism. Only slot 3 (normal) is read from the instance today; add the base-colour (0) and
  metallic-roughness (6) fallbacks **behind a new `ShaderKey::INSTANCE_MATERIAL_MAPS` bit**, so the
  other scenes that put an atlas in instance slot 0 (Minecraft, Voxel) keep their current
  behaviour. Propagate the bit through `finalKey` the way `FLUID_SURFACE` is propagated.
- **Textures come from the cloud, not from ambientCG on every machine.** `.gitignore` ignores
  `Assets/Textures/Ball/`; only the authoring machine runs
  `scripts/textures/fetch_ball_materials.py` (1K archives → 512² `Color.jpg`, `Normal.png`,
  `ORM.png` with Pillow), and `scripts/PushCloudTextures.ps1` (new) uploads them to the
  `t850-textures` R2 bucket and republishes the shared manifest. Every other machine gets them from
  `scripts/DownloadTextures.ps1` like the sky cubemaps — see `documentation/development/cloud-assets.md`.
  **This half is already done** (see section 4, "Stage 4d, part 1"): 96 objects, 138 textures in the
  manifest, verified end to end. 512² RGBA8 is 1 MB per map decoded, so the palette is ~96 MB of
  texture memory; textures upload lazily per material at runtime, so the resident count is bounded
  by the palette, not by the ball count.
- **Proof.** Gate 10 (headless: palette ≥ 32, every entry resolves and loads on the running API, the
  assignment is a permutation for the first 32 balls) plus a frame-dump probe script that projects
  each ball's centre from `snapshot.json`'s `camVP` into the dumped back buffer (`RT_Dump_*.ppm`)
  and asserts the sampled colours are pairwise distinct.

### Step 5 — Stage 5a, W-02 (after 4a–4d) — DONE

**Done** (section 4, "Stage 5a — W-02"). The notes below are kept for reference.

Scope, files and acceptance: section 3 (Stage 5a) and remaining-work W-02. Before starting:

- **Record the performance baseline first, in this session.** On 2026-10-30 this machine measures
  D3D12 220 fps and Vulkan 315 fps at 720p with no spawned balls (the 2026-10-29 Vulkan drop was
  environmental and is gone). Still run `perf.ps1` on D3D12 and Vulkan before changing anything. 5a
  should *gain* frame rate — α, pressure and divergence go from 8-byte RGBA16F texels to 4-byte R32F
  (W-15's P2) — so report the delta against your own baseline, never against a number in these
  documents.
- **Blast radius.** Five compute backends plus the registry, the reflection map and the kernels. The
  solver runs on D3D11, D3D12 and Vulkan; on GL and WebGPU it reports "Fluid solver unavailable" by
  design, so those two need the format mapped (or rejected with a clear message), not a working
  solver. Scene 7 must still log 0 errors on all five APIs.
- **Vulkan storage images are write-only here** (implementation record section 4, constraint 1).
  Keep the existing pattern: write through `RWTexture3D<float>` with `[[spv::format_r32f]]`, read
  through `Texture3D<float>`.
- **Two commits.** First the format plus an R32F round trip in `ComputeSelfTest`
  (`--compute-selftest` on D3D11, D3D12 and Vulkan); then switch α, pressure, divergence and the
  clear kernel. A failure is then bisectable.
- Keep `ReadVolumeFraction`'s CPU output (one float per voxel) unchanged; the self-tests and
  `FluidDebugRenderer` consume it. **Do not touch the transport scheme** — that is 5b.
- After any Framework header change, delete the PCH before trusting the binary. In Stage 3c a stale
  binary silently kept the old behaviour.

### PR plan — status and remaining work (updated 2026-11-02, reviewer)

Branch `backyard_scene` at `4e22d5b0`, about 105 commits ahead of `origin/master`, 0 behind, never
pushed. **Pushing and opening the PR need the owner's explicit go-ahead.** The history of the items
already done is in section 4: "Stage 8", "PR preparation notes (moved from section 0)", "Android and
Steam Deck froze" and "Frozen waves".

**How close.** The solver work is complete. It runs on D3D11, D3D12, Vulkan, WebGPU (native and
browser), Android, the Steam Deck **and OpenGL**, and all 11 gates pass. Left:

- the Deck changes (OLED detection and the 60-sweep cap)
- two features the owner asked for on 2026-11-02: wind on the balls, and real time on slow devices
- re-verification after the last engine changes
- small launcher and cleanup items
- the PR text

**Owner decisions, 2026-11-02:**

- Desktop keeps 120 sweeps; the Steam Deck runs 60, like Android and web (item B).
- The wind pushes the balls (item K).
- The device slow motion should go: "why are we capping?" (item J explains it and replaces the
  clamp).

| Id | Item | State | Size |
|---|---|---|---|
| A | OpenGL port (W-28) | **Done 2026-11-02**; see W-28's resolution | L |
| B | Steam Deck: detect the OLED, run 60 sweeps | **Done 2026-11-03** (`b31ac59d`): shared `utils/DeviceInfo`, run-time cap, verified on the Deck | S |
| C | Browser re-verify after the kernel changes | **Done 2026-11-05**: embedded and cloud bundles both run scene 7 with the solver ready and 0 errors; release zip validated (2040 files, 167 cloud routes) | S |
| D | Android: CI-style build, 30-minute tablet run | **Done 2026-11-05**: CI-exact build succeeds and downloads 112 assets from a clean install; 30-minute tablet run keeps the mean at 0.0006–0.0010 m with 0 errors | S–M |
| E | Launcher gaps | **Done 2026-11-05.** Meshes in the manifest (`fc80f70b`); CI contract checks in `TestLauncherWebGPU.ps1` plus `-SkipDisk` for CI; and the compiled launcher now downloads 96 ball textures from an empty asset root (four release bugs found and fixed) | S |
| F | Cleanup: script move, README, W-16 | Partly done | M |
| G | Final matrix and validation (2b) | **Done 2026-11-05.** 6/6 Windows cells, 78 gameplay PASS each, Deck `--with-editor` links and gates 1-13 PASS, registration PASS, 39/40 scene x API cells (W-32), 0 debug-layer errors, baselines deterministic with only the expected shading change, self-tests on all five APIs | M |
| H | Remaining owner decisions and PR text | Merge strategy and push approval open | S |
| I | Simulated buoyancy in the headless gates (optional) | Unblocked by the gate 7 improvement | S |
| J | Real time on slow devices: adaptive substeps (W-31) | **Done 2026-11-04**: kernel + envelope + budget; gate 13 reads 0.658–0.795 adaptive against 1.204 for a fixed 1/60; see W-31's resolution | M |
| K | Wind pushes the balls (W-30) | **Done 2026-11-03** (`4cf09a48`): gate 12 measured 0.2749 m/s against 0.2800 closed form; see W-30's resolution | S–M |
| — | W-07 solid fraction | Not needed for the PR | L |

**Unplanned work landed 2026-11-03/04** (owner requests while reviewing the wind, not part of the
staged list): the wind panel now reads a speed and a heading instead of raw X/Y/Z components
(`9aa11b19`), and the Debug view has a `show wind` arrow whose direction is the wind and whose shaft
length is its speed (`59e2a15d`). Getting the arrow to run on all five APIs also fixed two
pre-existing `WireframeArrow` bugs — a constant buffer 16 bytes short of `FS_W`'s `WVP + LineColor`
(WebGPU refused the draw, GL logged 200 "exceeds CB size" errors per run) and a basis written down
the columns of a row-vector matrix, which rotated every arrow 90 degrees, including DayScene's light
gizmo. Neither bug could have been found without the per-API verification, so the detour paid for
itself; it changes no solver behaviour and no gate.

**Order:**

1. B, then K, then J. All three change the solver or its settings, and J adds a kernel.
2. ~~A. The generator then covers the final kernel set.~~ **Done** — but because A landed *after*
   B/K/J were designed, re-run `generate_gl_compute_twins.ps1` (and commit the twins) whenever those
   items add or change a kernel. `check_gl_twins.py` fails CI if that is forgotten.
3. C, then D. Both re-measure after the kernels settle; D includes real time on the tablet.
4. G, then H.

E and F are independent and fit anywhere before G. I is optional; if attempted, do it before G.

**Verified on 2026-11-02; redo only if the code changes:**

- Deck CI-equivalent build at `4e22d5b0` links DayScene and T8ditor (98/98):
  `BuildSteamRuntime.sh --configuration Release --with-editor`.
- Deck compute, fluid and backyard self-tests PASS.
- The 11 gates PASS on D3D12, Vulkan, D3D11 and WebGPU.
- W-06 step 4 was re-measured after the sign fix, and 0.15 stays (see the W-06 table). Its status
  row was corrected on 2026-11-02.
- `m_surfaceCopyPipeline` is live: it is dispatched in `FluidSimulation.cpp` around L1742 and L1969.
  The dead-code item is closed.

#### A. OpenGL port (W-28) — **done 2026-11-02**

**Outcome.** Implemented as designed below, with two corrections found while implementing and a
measured performance result; all of it is written up in
`backyard-water-remaining-work.md` → W-28 → "W-28 resolution". Summary: 27 generated twins
(`scripts/shaders/generate_gl_compute_twins.ps1`) + `scripts/validation/check_gl_twins.py`,
`GLComputeTexture3D` and the 3D/inline dispatch paths, `TimeParams`/`CameraVP`/`WaterParams` in
`RenderMesh::CBuffer`, the `FLUID_SURFACE` port in `VS_Mesh.glsl`/`FS_Mesh.glsl`, and
`--api gl` PASS on `--compute-selftest`, `--fluid-selftest`, all 11 `--backyard-selftest` gates and
`--backyard-pick-test`, with scenes 1/6 byte-identical and scene 7 within +0.22/255 mean of D3D12.

**Two corrections to the steps below.**

1. `glBindImageTexture` takes `layered = GL_FALSE`, not `GL_TRUE`: `layered` applies to array
   textures only, and a `GL_TEXTURE_3D` image unit always carries the whole level.
2. `CS_FluidDiagnostics3D`'s accumulator clear could not stay a loop: NVIDIA's GLSL compiler
   rejects a writable unsized array indexed by a loop induction variable (`error C5025`). It is now
   eight explicit stores in the HLSL.

**The original plan follows, for the record.**

**Facts measured on 2026-11-02 (do not re-derive):**

- **GL version.** GL compute is desktop GL 4.3 only (`GLDriver.cpp` ~L216,
  `m_computeShadersSupported = GLEW_VERSION_4_3`). GLES is out of scope: keep
  `SupportsComputeTextures3D()` false there.
- **How twins load.** `GLCompute.cpp` loads `<kernel>.glsl` next to the `.hlsl`
  (`LoadComputeSource`, ~L38). It inserts `desc.defines` after the `#version` line, reflects the
  GLSL through glslang into `ReflectComputeBindings`/`SetValidatedLayout`, and so matches by
  binding number. A twin must declare exactly the registry's `binding_index` values.
- **Missing twins (27).** All 22 `CS_Fluid*` kernels, plus `CS_VolumePatternRead/Write` and
  `CS_VolumeFloatPatternRead/Write` (the 3D cases of `--compute-selftest`) and `CS_SeparableBlur`.
- **No SPIRV-Cross at run time.**
  - It is not in vcpkg: `Librerias/vcpkg/installed/*` has only glslang and spirv-reflect.
  - The packaged Tint has no GLSL writer: `SetupDawn.ps1` L150 enables only `SPV_READER`,
    `WGSL_READER` and `WGSL_WRITER`.
  - The Vulkan SDK ships `%VULKAN_SDK%\Bin\spirv-cross.exe` and `glslangValidator.exe`
    (`C:\VulkanSDK\1.4.341.1` here).
  - **Decision: generate the twins offline and commit them.** This is route (b) of W-28 without a
    new runtime dependency.
- **Binding limits.** The numbers fit GL's minimums: storage images use binding ≤ 4
  (`GL_MAX_IMAGE_UNITS` ≥ 8) and SSBOs ≤ 7 (`GL_MAX_COMPUTE_SHADER_STORAGE_BLOCKS` ≥ 8). GL keeps a
  separate namespace per binding type, so the shared numbering is legal.
- **HLSL features used.**
  - No `SamplerState` or `SampleLevel` (only `Load`).
  - `groupshared`: Surface3D, VolumeReduce3D.
  - `InterlockedAdd`/`InterlockedMax` on flat `uint` buffers: Diagnostics3D, VolumeReduce3D.
    Flattened for Tint already.
  - `asuint`.
  - `GetDimensions`: SurfaceCopy.

  All of these exist in GLSL 4.30.
- **Permutations.** Only `CS_FluidSeed3D` has a second one: `divergent`, define `SEED_DIVERGENT`.
- **The water would render flat on GL even with a working solver.**
  - `VS_Mesh.glsl` and `FS_Mesh.glsl` are hand-written and have no `FLUID_SURFACE` code (the HLSL
    has 14 and 43 references). This is the WebGPU flat-water bug, except that GL has no HLSL
    fallback.
  - On GL every mesh draw uploads one merged `RenderMesh::CBuffer`:
    - `RenderMesh.cpp` ~L2384 (`driver->UsesGLSL()`)
    - `MutableMesh.cpp` ~L410
    - `RenderSkinnedMesh.cpp` ~L1517 and the wire constant buffer, ~L984
  - That struct lacks three things the water shaders read:
    - `TimeParams`: VS displacement scale `.z`, ripple gate `.w`, time `.x`, ripple scale `.y`
    - `CameraVP`: the FS screen-space trace and reflections
    - the 24 `WaterGpuParams` vectors (`WaterOptics0`…`WaterMisc1`, `WaterTunables.h` ~L274)

    The HLSL path gets them from the split `MeshInstanceCB`/`MeshFrameCB`/`MeshMaterialCB`. The FS
    time is `MaterialParams3.w`, which GL already has.

**A1. Generator.** New script `T850/scripts/shaders/generate_gl_compute_twins.ps1`. Per kernel and
per permutation:

```powershell
$sdk = Join-Path $env:VULKAN_SDK 'Bin'
& "$sdk\glslangValidator.exe" -D -S comp -e CS --target-env vulkan1.0 `
    -DT850_SPIRV=1 -DT850_VULKAN=1 -o $spv $hlsl          # add -DSEED_DIVERGENT=1 for that permutation
& "$sdk\spirv-cross.exe" $spv --version 430 --no-es --combined-samplers-inherit-bindings --output $glsl
```

- **Flags.**
  - `-D` means HLSL input.
  - Take `-e` from the registry's `entry` field (`CS` everywhere today).
  - Define `T850_SPIRV` and `T850_VULKAN`. Only then do `[[vk::binding(N, 0)]]`,
    `[[spv::format_r32f]]`/`format_rgba16f` and `[[spv::nonreadable]]` apply, which yields
    `layout(binding = N, r32f) uniform writeonly image3D`. A storage image without a format
    qualifier is rejected by most GL drivers.
- **`--combined-samplers-inherit-bindings`.** SPIRV-Cross builds a `sampler3D` with a dummy sampler
  for each `Texture3D` read with `Load`. Without this flag that sampler loses its `binding = N` and
  the reflection no longer matches the registry.
- **Header.** `#version 430` stays the **first** line (`LoadComputeSource` checks it). Line 2 is
  `// GENERATED from CS_X.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit;
  hlsl-sha256=<hash>`.
- **`CS_FluidSeed3D`.** Generate base and `SEED_DIVERGENT`. If the bodies differ, write one file:
  `#version` / header / `#ifdef SEED_DIVERGENT` / divergent body / `#else` / base body / `#endif`.
  The runtime inserts `#define SEED_DIVERGENT` right after `#version`.
- **Kernel list.** Take it from `compute_kernels.json`. Write only a twin that is missing or already
  carries the GENERATED header. Never overwrite the eight hand-written twins (`CS_Arithmetic`,
  `CS_Blur`, `CS_Bright`, `CS_GodRays`, `CS_HDRComposite`, `CS_ImagePattern*`,
  `CS_TorchParticles`).
- **cbuffer packing.** glslang emits HLSL packing offsets. SPIRV-Cross fails, or emits
  `layout(offset=…)` (which needs `GL_ARB_enhanced_layouts`), when they are not std140-compatible.
  `FluidConstants` should pass. If a kernel fails, fix its HLSL cbuffer; never hand-edit the output.
- **Verified on 2026-11-02 (reviewer).** These commands were run into `%TEMP%`, on 7 kernels:
  `CS_FluidAirRise3D`, `CS_FluidSurface3D` (groupshared tile), `CS_FluidDiagnostics3D` (atomics),
  `CS_FluidStampBodies3D` (second UBO, three SSBOs), `CS_FluidSeed3D` (base and `SEED_DIVERGENT`;
  the two bodies differ in 2 lines), `CS_FluidVolumeReduce3D` (`shared vec3[64]`) and
  `CS_VolumePatternWrite`.
  - Every output parses as OpenGL GLSL 4.30 (`glslangValidator -G -S comp`), which is what
    `GLCompute` does at run time.
  - The bindings equal the registry's `binding_index` values.

  Air-rise output, for reference:
  - `layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;`
  - `layout(binding = 0, std140) uniform FluidConstants { uint Width; … float OpenCeilingPad2; }`
  - `layout(binding = 1) uniform sampler3D SPIRV_Cross_CombinedAlphaInSPIRV_Cross_DummySampler;`
  - `layout(binding = 2, r32f) uniform writeonly image3D AlphaOut;`
  - `layout(binding = 3, std430) readonly buffer WallMask { uint _data[]; }`

  SPIRV-Cross renames the sampled texture, which does not matter: GL binds by number. Its
  `do { … break; } while(false)` blocks are how it expresses early returns; leave them.

**A2. Drift guard.** Extend `scripts/validation/check_fluid_constants.py`, or add
`check_gl_twins.py` next to it. Fail when a generated twin's `hlsl-sha256` differs from its
`.hlsl`, and when a registered kernel has no twin. This is the protection the stale `.wgsl` twins
lacked.

**A3. Backend** (`GLCompute.cpp`, `GLDriver.h`/`.cpp`).

1. **Texture class.** `GLComputeTexture3D : ComputeTexture3D` with `GLuint id` and
   `GLenum internalFormat`; the destructor calls `glDeleteTextures`.
2. **`CreateComputeTexture3D(desc, initialData)`:**
   - `glTexStorage3D(GL_TEXTURE_3D, 1, ToGLStorageFormat(desc.format), w, h, d)`.
   - Filters `GL_NEAREST` and wrap `GL_CLAMP_TO_EDGE` on S/T/R; the kernels only `texelFetch`.
   - Upload `initialData` if set: `glTexSubImage3D` with `GL_RGBA`/`GL_HALF_FLOAT` or
     `GL_RED`/`GL_FLOAT`.
   - Restore `GL_TEXTURE_BINDING_3D` afterwards.
   - Reject `Rgba8Unorm` and `Unspecified`, as the other backends do.
3. **Capability.** `SupportsComputeTextures3D() override { return m_computeTexturesSupported; }`.
4. **`DispatchCompute`.** Today it rejects anything that is not a 2D `GLTexture`
   (`glTarget != GL_TEXTURE_2D`, ~L227), and it rejects inline buffers, because
   `dynamic_cast<GLComputeBuffer*>(nullptr)` fails.
   - **Validation loop.** Accept `binding.texture3D`; require `layout->dimension == Tex3D`.
   - **`ReadOnlyTexture` 3D.** Bind with `glBindTexture(GL_TEXTURE_3D, id)` on unit
     `layout->bindingIndex`. Save the **target** together with the previous id: the restore list
     today always reads `GL_TEXTURE_BINDING_2D`.
   - **`ReadWriteTexture` 3D.** Call `glBindImageTexture(unit, id, 0, GL_TRUE, 0, GL_WRITE_ONLY,
     internalFormat)`. **`layered` must be `GL_TRUE`**: `GL_FALSE` binds one slice, and every z
     writes slice 0. Check the format against the reflected `storageFormat`, as the 2D path does.
   - **Inline `ReadOnlyBuffer`** (`buffer == nullptr`, `inlineData` set). The fluid uses these
     for body lists and velocities (`FluidSimulation.cpp` ~L556, L1331, L1661, L1704; stride
     16 B).
     - Keep one persistent, grow-only SSBO in the driver.
     - Per dispatch, orphan it (`glBufferData(…, nullptr, GL_STREAM_DRAW)`), then
       `glBufferSubData`, then `glBindBufferBase(GL_SHADER_STORAGE_BUFFER, bindingIndex, ssbo)`.
     - Validate `inlineBytes > 0 && inlineBytes % inlineStride == 0`.
5. **Barriers.** Keep the existing `glMemoryBarrier` after every dispatch
   (`SHADER_STORAGE | SHADER_IMAGE_ACCESS | TEXTURE_FETCH | BUFFER_UPDATE`). It already covers
   image writes followed by `texelFetch` in the next kernel.
6. **Per-dispatch cost**, only after correctness, with a same-session `telemetry.ps1` A/B. Each
   dispatch currently does all of this, about 2000 times a frame at 120 sweeps:
   - five `glGet*` limit queries
   - `GL_CURRENT_PROGRAM` and `GL_ACTIVE_TEXTURE`
   - a `glGenBuffers`/`glDeleteBuffers` UBO
   - a `glGetError` drain

   Cache the limits at init. Replace the per-dispatch UBO with a persistent ring and
   `glBindBufferRange` at `GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT` offsets.
7. **Readback.** `RequestComputeReadback` stays unsupported; the base default makes the fluid fall
   back to the synchronous `ReadComputeBuffer`. That is acceptable for the PR; note the stall in
   the compute doc.
8. **Surface texture.** It is a 2D `CreateRT(RGBA16F)` (`EnsureSurfaceTarget`, ~L636), and
   `GLRT.cpp` L225 sets `glInternalFormat`, so the existing 2D image path should accept it.
   Verify: RT textures are mutable (`glTexImage2D`), and an image bind needs a complete texture
   (no mip filter).

**A4. Rendering on GL.** Without this the water stays flat.

1. **How GL maps constants (read this first).** GL has no constant buffers here.
   - `GLShader` parses the VS, then the FS (`GLSLParser::ParseFromMemory`).
   - It assigns each **new** uniform name the next byte offset in that order, with no padding:
     `vec4` = 16, `mat4` = 64 (`GLShader.cpp` ~L205–262).
   - `GLConstantBuffer::Set` then calls `glUniform*` from those offsets. A uniform past the struct
     end is skipped, with an `[ERROR]`.

   So the GLSL declaration order **is** the layout:
   - `VS_Mesh.glsl` declares `WVP`, `World`, `WorldView`, then 12 `vec4` ending with
     `Light0Direction`. That is bytes 0–383, matching `RenderMesh::CBuffer` up to `Light0Dir`.
   - The FS-only uniforms follow from byte 384, in `FS_Mesh.glsl` order: `EmissiveColor` (L93)
     … `LightRadius` (L134). This matches the struct after `Light0Dir`.
   - `WorldView` at L817 is a repeat and takes no new offset.

   Any uniform added to the VS takes byte 384 and shifts every FS uniform after it.
2. **`TimeParams`** (needed by the VS only).
   - Insert `XVECTOR3 TimeParams;` into `RenderMesh::CBuffer` **directly after `Light0Dir`**
     (`RenderMesh.h` ~L84).
   - Declare `uniform highp vec4 TimeParams;` in `VS_Mesh.glsl` **directly after
     `Light0Direction`**, unconditionally. Inside `#ifdef FLUID_SURFACE` it would shift the FS
     uniforms in some permutations and not in others.

   This is safe because the C++ side and GLSL side shift by the same 16 bytes:
   - On GL every user of `VS_Mesh.glsl` uploads `RenderMesh::CBuffer`: `FS_Mesh.glsl`,
     `FS_WireMesh.glsl`, `MutableMesh`, and skinned meshes through the bone texture.
   - `CBufferSkinned`/`CBufferSkinnedQT` in `RenderSkinnedMesh.h` are referenced by no `.cpp`.
   - No HLSL or WGSL layout uses `RenderMesh::CBuffer`.

   Fill it:
   - `ApplyMeshInstanceCB` (`RenderMesh.cpp` ~L1818): `dst.TimeParams = src.TimeParams;`
   - `CopyInstance` in `MutableMesh.cpp` ~L49: the same
   - `RenderSkinnedMesh.cpp` ~L1287: zero it in `baseCB`
3. **`CameraVP` and the water material** (FS only).
   - **Append** `XMATRIX44 CameraVP; t850::WaterGpuParams WaterParams;` at the **end** of
     `RenderMesh::CBuffer`, after `LightRadius[32]`.
   - In `FS_Mesh.glsl`, after `LightRadius`, declare `uniform highp mat4 CameraVP;` and the 24
     `uniform highp vec4 Water…;` in exactly the `WaterGpuParams` member order (`WaterOptics0`…5,
     `WaterWaves0`…2, `WaterReflect0`…2, `WaterFoam0`…3, `WaterRipple0`…5, `WaterMisc0`…1).
   - Because they come last, they may sit inside `#ifdef FLUID_SURFACE`. Nothing after them moves,
     and inactive uniforms cost no `glUniform` calls.
   - Fill them in `ApplyMeshFrameCB` (`dst.CameraVP = src.CameraVP;`) and `ApplyMeshMaterialCB`
     (`dst.WaterParams = src.WaterParams;`), plus the `MutableMesh` copies.
   - HLSL `mul(CameraVP, v)` is GLSL `CameraVP * v`, the same as `mul(WVP, pos)` →
     `WVP*skinnedPos` in the existing twin.
4. **Prove the layout before porting shader code.** Dump scenes 1 and 6 on GL
   (`--regressionFixedDt 0.0333333`, frame 300) before and after steps 2 and 3. They must be
   **byte-identical**: neither scene uses the new fields, so any shifted offset changes material
   colours.
   - Also grep the GL logs for `exceeds CB size`.
   - Optionally log the reflected byte position of `TimeParams` against
     `offsetof(RenderMesh::CBuffer, TimeParams)` (384) once, then remove the log.
5. **Port the `#ifdef FLUID_SURFACE` blocks by hand** (about 500 lines):
   - `VS_Mesh.hlsl` L38–41 and L224–263: bilinear height over texel centres, plus the fake ripples.
   - `FS_Mesh.hlsl` L183–190: declarations.
   - `FS_Mesh.hlsl` L323–539: ripple octaves, `WaterRippleGradient/Height/SlopeLow/GradientCoarse`,
     `WaterFoamNoise`, `WaterNormalMapGradient`, `WaterTraceScreenSpace`.
   - `FS_Mesh.hlsl` L1138–1193, L1326–1497 and L1505–1509.

   GL binds textures **by uniform name** (`RenderMesh.cpp` ~L2497–2506). Declare
   `uniform highp sampler2D FluidSurfaceTexture;`, `FluidNormalTex` and `FluidFloorTexture` with
   exactly those names. Translation table:

   | HLSL | GLSL |
   |---|---|
   | `Load(int3(p, 0))` | `texelFetch(t, p, 0)` |
   | `GetDimensions` | `textureSize(t, 0)` |
   | `SampleGrad` | `textureGrad` |
   | `lerp` | `mix` |
   | `frac` | `fract` |
   | `saturate(x)` | `clamp(x, 0.0, 1.0)` |
   | `mul(M, v)` | `M * v` |
6. **Preprocessor.** GL uses the engine's own (`GLSLParser.cpp` ~L170). It supports `#define`,
   `#ifdef`, `#ifndef`, `#if <expr>`, `#else` and `#endif`. Use plain `#ifdef FLUID_SURFACE`.
7. **Prove the path is live**, as for WebGPU in `a21bffa6`: a temporary unconditional magenta return
   inside `#ifdef FLUID_SURFACE` in `FS_Mesh.glsl` must show on GL. Then remove it.

**A5. Acceptance**, in this order, with `--api gl`:

1. `--compute-selftest`, including the 3D RGBA16F and R32F cases.
2. `--fluid-selftest`.
3. `--backyard-selftest`: all 11 gates, each inside the D3D12/Vulkan values in section 4. A SKIP is
   a FAIL once the capability is true.
4. `--backyard-pick-test --backyard-spawn 2`.
5. Scene 7 with `--backyard-spawn 8 --backyard-spawn-seed 777 --regressionFixedDt 0.0333333`:
   0 `[ERROR]`, and a frame-300 dump compared with `cmp_ppm.py` against D3D12. WebGPU's mean
   difference was −0.27/255; anything large points at A4.
6. A `telemetry.ps1` row for GL, same session as D3D12 and Vulkan.
7. Scenes 1 and 6 on GL, plus scenes 1/6/7 on the other four APIs. The `CBuffer` and mesh-shader
   changes are shared.
8. Docs:
   - the W-28 resolution in remaining-work
   - GL in the implementation record's sections 4, 5 and 13
   - `compute-shader-implementation.md`: GL 3D volumes, layered binds, inline buffers, sync
     readback, the generator

#### B. Steam Deck: detect the OLED and run 60 sweeps (owner decision 2026-11-02)

**Status: implemented (`b31ac59d`), verified on the Deck — see the verification block at the end of
this item.**

The owner's decision: desktop keeps 120 sweeps, and the Deck runs 60 like Android and web. Measured:
the Deck runs ~17 fps at 60 sweeps against ~10 at 120, and every gate passes at 60 on D3D12/Vulkan.

**The detection bug:**

- **Linux.** `DetectSteamDeckReason()` (`LinuxFramework.cpp` L34) looks for "steam deck" or
  "jupiter" in DMI. The owner's Deck is an OLED and reads `product_name=Galileo`,
  `board_name=Galileo`, `sys_vendor=Valve` (read 2026-11-02), so the log says
  `Handheld detection: no`.
- **Windows.** `DetectWindowsHandheldReason()` (`Win32Framework.cpp` ~L72) looks for "steam deck"
  only.
- **The cap.** `EffectivePressureIterations()` caps at compile time for `__EMSCRIPTEN__`/
  `OS_ANDROID` only. The Deck is `OS_LINUX`, and adding `OS_LINUX` to the `#if` would cap desktop
  Linux too, so it has to be a runtime check.

**Steps:**

1. **Shared detection.** New `Framework/include/utils/DeviceInfo.h` and
   `Framework/src/utils/DeviceInfo.cpp`:

   ```cpp
   namespace t850 {
     struct DeviceInfo {
       bool steamDeck = false;
       std::string handheldReason;   // empty when not a handheld
     };
     const DeviceInfo& GetDeviceInfo();   // probed once (function-local static)
   }
   ```

   - **Linux:** move `ReadFirstLine` and the DMI probe out of `LinuxFramework.cpp`. Steam Deck
     means `sys_vendor` is "Valve" (case-insensitive) and product or board is "Jupiter" (LCD) or
     "Galileo" (OLED). Keep the "steam deck" substring as a fallback.
   - **Windows:** move `ReadRegistryString` and `DetectWindowsHandheldReason` out of
     `Win32Framework.cpp`. Steam Deck means `SystemManufacturer` "Valve" with product or board
     Jupiter or Galileo, plus the substring. The other handhelds (ROG Ally, Legion Go, …) keep their
     reason string but `steamDeck` stays false: the owner decided for the Deck only.
   - **Android and Emscripten:** return the default; no probe.
   - Both frameworks' `InitializeGamepads()` read `GetDeviceInfo().handheldReason` instead of their
     own probes, so the `Handheld detection:` log line stays as it is.
2. **The cap.** In `WaterTunables::EffectivePressureIterations()` (include `utils/DeviceInfo.h`):

   ```cpp
   #if defined(__EMSCRIPTEN__) || defined(OS_ANDROID)
     return (std::min)(configured, kMobilePressureIterations);
   #else
     return GetDeviceInfo().steamDeck ? (std::min)(configured, kMobilePressureIterations) : configured;
   #endif
   ```

   The scene (`BackyardScene.cpp` L379, L961) and the self-test (`BackyardSelfTest.cpp` L216)
   already call it, so the gates validate what ships. `--backyard-iterations N` still overrides.
3. **Registration.** Add `DeviceInfo.cpp` to the Framework vcxproj and filters,
   `Framework/CMakeLists.txt` and `cmake/AndroidBuild.cmake`.
4. **Visibility.** The scene already logs the count at L367 (`Fluid solver running on …, %d pressure
   iterations`). Add the reason when it is capped: `(Steam Deck cap)` or `(mobile/web cap)`.
5. **Verify on the Deck:**
   - `Handheld detection: yes Steam Deck (Galileo Galileo Valve)`
   - `60 pressure iterations (Steam Deck cap)`
   - backyard, fluid and compute self-tests PASS
   - about 17 fps in scene 7

   Windows desktop must still report 120.

6. **Docs.**
   - the `WaterTunables.h` comment
   - the implementation record's section 11
   - `runtime-configuration.md` (sweep count per platform)
   - any platform doc that quotes the handheld detection (grep `Handheld detection`)

**Verification, 2026-11-03 (owner's Deck, OLED, RADV VANGOGH, branch `deck-w28` = `b31ac59d`).**
Built on the Deck with `steamdeck/BuildSteamRuntime.sh --configuration Release` inside the sniper SDK
container (171/171 targets, `DeviceInfo.cpp` compiled clean), source delivered as an incremental git
bundle. Backyard models and textures were missing from the cloud manifest, so they were copied and
downloaded by hand for this run (see the asset gap below).

| Check | Result |
|---|---|
| DMI, read from the machine | `sys_vendor=Valve`, `product_name=Galileo`, `board_name=Galileo`, `bios_version=F7G0114` |
| `Handheld detection:` | **`yes Steam Deck (Galileo Galileo Valve)`** — was `no` |
| Solver init | **`Fluid solver running on 100x22x50, 60 pressure iterations (Steam Deck cap)`** — was 120 with no cap |
| `--compute-selftest` | PASS, incl. odd-sized 3D rgba16float/r32float |
| `--fluid-selftest` | PASS, `meanSpeed=0.0562` |
| `--backyard-selftest` | **PASS**, 11 gates, 2 m 25 s. Still pool `maxAbs` 0.0003 m; isotropy ±0.0427 m; mass drift +0.008 %; boundary 0.00018 m/s; boundedness 0; float flicker 0.0007 m; `air 24 of 76276` (identical to desktop); `ball materials 32/32/32` |
| Scene 7 frame rate | 600 frames per 34.92 s of the `[Backyard][timing]` cadence ≈ **17.2 fps** at 60 sweeps, 0 `[ERROR]` |
| `sim/wall` | **0.54** — still slow motion, which is stage J's job, unchanged by this stage |

Windows desktop after the change: `Handheld detection: no`, `120 pressure iterations`, no cap note.

**Fixed 2026-11-03: the Backyard meshes are now in the cloud.**
`runtime_assets.json` had no `Backyard/*.glb` entry, so `DownloadModels.ps1`,
`steamdeck/DownloadCloudAssets.py` and the launcher's "Download Assets" could not install scene 7 on
a machine without a repository checkout — the scene died with `[SceneDescriptor] Cannot open
'Scenes/BackyardScene.json'` / `[glTF] cannot open 'Models/Backyard/*.glb'`.

Now: new `scripts/PushCloudModels.ps1` uploaded the 7 meshes (16.72 MB) to `t850-models` and
published `runtime_assets.json` (13 → 20 assets, with `size` + `sha256`); the union `manifest.json`
carries them too (218 assets, 80 models); `Assets/model-cloud-manifest.json` mirrors it. Verified by
installing into four empty roots (PowerShell downloader, the Deck's Python downloader, the web
catalog, and a full engine run of scene 7 with a cloud-only asset tree: all seven meshes loaded,
0 errors, water simulated). Two latent bugs in the publishing scripts were found and fixed on the
way (duplicate model entries in the union manifest, and a PowerShell 7.6 header cast that reported
successful uploads as failures); see the implementation record's 3.6.
#### C. Browser re-verify — **done 2026-11-05**

**Outcome.** `BuildWeb.ps1` (embedded) rebuilt the export (`T850WebSelfTests` passed, 1821 shader
artifacts) and headless Chrome on scene 7 logs

```
[Fluid] Solver ready on webgpu: grid=100x22x50 iterations=60
[Backyard] Fluid solver running on 100x22x50, 60 pressure iterations (mobile/web cap)
[ComputeSelfTest] PASS: arithmetic, odd-sized image kernels and volumetric storage textures
```

with **no `[ERROR]` at all**. "Solver ready" is the proof the new reduction pipeline exists: the
solver's readiness list includes `CS_FluidMaxVelocity3D`, so a rejected pipeline would have left the
scene on the static pool. The cloud path was rebuilt (`-AssetMode Cloud`, 167 routes), served and
loaded in the same scene with 0 errors and the solver ready, then `PackageWebRelease.ps1` produced a
21 MB zip and `ValidateWebReleasePackage.ps1 -Archive` PASSed it (2040 files, 167 cloud routes).

`build/web/WebShaders` was exported at 13:26 on 2026-11-02, and `CS_FluidAirRise3D` landed at
20:10. `FluidSimulation` treats a missing pipeline as "solver unavailable", so the bundle can fall
back to the static pool without failing. From `T850`:

1. `pwsh -File scripts\BuildWeb.ps1`. Embedded mode runs the scene-7 shader export, L87–104.
2. Serve `build\web\site` with `node web\server.mjs`.
3. Run `node web\test-firefox.mjs --browser chrome --headless`.

**Pass:** no `[ERROR]`, the `[Fluid]` init line instead of "Volume compute unsupported", and the
in-browser `[ComputeSelfTest] PASS:`.

Then repeat the release path from section 4: `-AssetMode Cloud`, `PackageWebRelease.ps1` under
pwsh 7, then `ValidateWebReleasePackage.ps1`.

#### D. Android — **done 2026-11-05**

**Outcome.** The CI-exact build (`BuildAndroid.bat Release --allow-unsigned-release --sdk … --abi
arm64-v8a`, no `--asset-profile`) succeeds, and its APK carries the four Backyard scene JSONs but
no Backyard meshes or water textures, so the runtime has to fetch them. The **production** flavour
is the one CI ships: from a clean install its exported entry point downloaded the cloud assets
(`Cloud assets ready (112 downloaded, 55 already present)`, 167 total, sha256-verified) and then
started the launcher. The tablet run itself used the development flavour rebuilt with
`--asset-profile backyard`.

Findings worth keeping:

- **The development flavour never ran the download**: its manifest declared only `LauncherActivity`
  as the entry point and did not declare `AssetDownloadActivity` at all, so a dev APK without
  packaged assets started scene 7 with `cannot open 'Models/Backyard/Backyard_Ground.glb'` for
  every mesh. The activity is now declared there too (startable on demand with
  `adb shell am start -n com.t850.engine/.AssetDownloadActivity`); production still uses it as the
  entry point, so a shipped install always has its assets first.
- The production launcher is `exported="false"`, so `am start` cannot inject `AUTO_RUN` into it —
  unattended runs need the development flavour (or the exported download activity).

1. **Build exactly as CI does**, without `--asset-profile` (`build.yml` L525):
   `T850\scripts\android\BuildAndroid.bat Release --allow-unsigned-release --sdk
   %LOCALAPPDATA%\Android\Sdk --abi arm64-v8a`. Then rebuild with `--asset-profile backyard` for
   the tablet.
2. **30-minute tablet run** (W-29 acceptance: mean surface within ±5 mm). The tablet dozes in
   seconds, which voids the run.
   - Before: `adb shell svc power stayon true`, then `adb shell input keyevent KEYCODE_WAKEUP`.
   - Launch with `--ei com.t850.engine.extra.LOG_LEVEL 1` (info; never measure at debug).
   - At the end, confirm `dumpsys power` shows `mWakefulness=Awake`, then run
     `adb shell svc power stayon false`.
   - Record at 5, 10, 20 and 30 min: the `[Backyard][surface]` mean, fps, and the count of
     `readback still pending` lines (must be 0).

#### E. Launcher — **done 2026-11-05**

**Outcome.** Both CI checks exist and run in `TestLauncherWebGPU.ps1`, `check_ball_textures.ps1`
takes `-SkipDisk`, and the compiled launcher was driven from an empty asset root end to end. That
last test found **four release-only bugs**, none of which any script-mode test could see:

1. **`$rootDir` came from the working directory.** Inside a ps2exe bundle both
   `$MyInvocation.MyCommand.Path` and `$PSScriptRoot` are empty (measured with a probe exe), so the
   launcher fell back to `(Get-Location).Path`: `Assets`, `config.json` and `scripts\ModelCloud.ps1`
   were resolved against whatever folder the shortcut started in. It now uses the process image.
2. **`ModelCloud.ps1` was never shipped** next to the compiled exe, and
   `Invoke-LauncherModelDownload` returns `$true` when the helper is missing — so a real install's
   Download Assets button silently did nothing. `build_launcher_release.ps1` now copies it into
   `<exe dir>\scripts\`.
3. **The ps2exe host never exposes `Get-FileHash`** (the utility module reports "already imported"
   and the cmdlet stays invisible), so the cloud check threw and the button's tooltip read "Cloud
   check failed". `ModelCloud.ps1` hashes with .NET when the cmdlet is unavailable.
4. **The download runspace cannot see `ModelCloud.ps1`'s functions**, so the sha256 verification threw
   for every file after the first fix. That path hashes inline with .NET now.

A failed check also writes `launcher-diagnostics.log` next to the exe, because a compiled WPF
launcher has no console and the generic status line hid the reason.

**Verified.** `bin\x64\Release` (release layout, `Textures\Ball` emptied: 96 textures + 32 markers
moved aside), compiled `T850Launcher.exe` started from `%TEMP%` on purpose, Download Assets invoked
through UI Automation: 96 files downloaded and hash-verified, and
`check_ball_textures.ps1 -RootDir bin\x64\Release` then PASSes (32 sets x 3 maps on disk, 96
manifest entries). Both new contract checks were also proven to bite: a launcher copy with the
`Ensure-T850CloudTextures` call removed, and one that passes `-Folder 'Ball'`, are both rejected.


1. **CI check in `scripts/TestLauncherWebGPU.ps1`** (runs in CI; it has no ball-texture check). Two
   read-only parts, never writing to R2:
   - **Static.** Parse `Launcher.ps1` and `Launcher_Release.ps1` with the AST, as the test already
     does, and assert both dot-source `ModelCloud.ps1` and call `Ensure-T850CloudTextures` with no
     folder filter.
   - **Manifest.** Add a `-SkipDisk` switch to `scripts/validation/check_ball_textures.ps1` (CI has
     no `Assets/Textures/Ball/`). It still asserts 32 sets × 3 maps in the live manifest. Warn
     and skip if the manifest URL is unreachable.
2. **Compiled launcher from an empty asset root.** Build with `build_launcher_release.ps1`, run
   `T850Launcher.exe` from the release layout with `Assets\Textures\Ball` empty, and press Download
   Assets. `check_ball_textures.ps1` must then PASS. Confirm `ModelCloud.ps1` is found next to the
   exe or under `scripts\`.
3. **Document the release decision** in `documentation/development/cloud-assets.md`. Recommended:
   packages do not carry the ball textures and rely on the first-run download, like the sky
   cubemaps. Gate 10 and the launcher already point at Download Assets. `ValidateReleasePackages.ps1`
   must agree with the doc.

#### F. Cleanup

1. **Script move.** Move `telemetry.ps1`, `input_test.ps1`, `perf.ps1`, `bisect_perf.ps1`,
   `cmp_ppm.py`, `ppm2png.py` and `read_session.py` from the untracked
   `D:\Code\QwenFlashT850\backyard-diag` into `T850/scripts/validation/`.
   - Paths relative to `$PSScriptRoot`; the source root is
     `Split-Path -Parent (Split-Path -Parent $PSScriptRoot)`.
   - Default exe `bin\x64\Release\DayScene.exe`; logs under a gitignored `T850\build\diag\`.
   - Every run passes `--unattended`.
   - Update every doc that cites `backyard-diag\` (grep `documentation/`).
2. **README.** The `documentation/README.md` Backyard rows still say "24 tasks … next W-24 roof".
   List the three Backyard documents with their current status: W-01…W-29, solver on five APIs
   and devices, OpenGL pending.
3. **W-16.** Sections 6–8 of the implementation record were refreshed for the air-rise kernel. Run
   the W-16 acceptance spot-check, then mark W-16 done:
   - storage layout, pressure convention, surface dispatch, ball model, volume-correction band
   - in section 7: W-08's open ceiling and W-19's inpainting
4. **Stale rows in remaining-work section 0:** done on 2026-11-02 (W-06, W-17 and W-28). Keep the
   rows in step with each item as it lands.

#### G. Final matrix and validation (after A) — **done 2026-11-05**

**Outcome, in the plan's own order.**

| Step | Result |
|---|---|
| Windows matrix | **6/6 cells build.** Win32/x64 × Debug/Release on the first pass; both ARM64 cells first failed because `SetupDawn.ps1` refused a stale audit for `WebGPUShaderCompiler.h`, fixed by `SetupDawn.ps1 -Architecture ARM64` (then 01:11 Debug, 01:55 Release). **78 gameplay assertions PASS** in each of the four runnable cells; ARM64 builds Framework + DayScene only and is not run |
| Device builds | Deck `--with-editor`: 0 build errors, `T8ditor` links, and the rebuilt `DayScene` passes gates 1–13 on the Deck (cfl 0.970, 0 errors) — this re-validates `GLCompute.cpp` on the SteamRT toolchain. Android's CI-exact build was item D |
| Registration | `& scripts\ValidateBuildRegistration.ps1` exits 0 (44 Framework headers, every source registered) |
| Scenes 0–7 × 5 APIs | **39 of 40 cells PASS with 0 `[ERROR]`** via the new `scripts/validation/run_scene_matrix.ps1`. The exception is scene 4 + WebGPU: a pre-existing wireframe-pipeline mismatch, recorded as **W-32** with the exact varying (fragment `@location(4) float4` vs vertex `float2`) and proof that master fails the same way |
| Debug layers | D3D12 `--d3d12debug` on scenes 1/6/7: **0 errors**, only the benign `Ignoring InitialState COPY_DEST` state warning (53/380/150). Vulkan `VK_LAYER_KHRONOS_validation`: **0 validation messages** on the same scenes; the loader debug log confirms `VkLayer_khronos_validation.dll` was loaded and the engine installs a debug-utils messenger |
| Visual baselines | Master (`822bb7f0`, existing worktree) vs this branch, 38 captured / 6 skipped on both sides. **Capture determinism proven**: the same build twice differs by 0.00 % and 0 channel delta on all four APIs. 7 cases identical, 35 differ, systematically across every backend (quake3 67.9/67.9/68.3/68.0 %, average channel delta ~4; sandbox ~84 % at 1.5) — the global shading change from the PBR split and `ShadowAccum` RGBA8, not a backend regression. Scene 7 is not in the baseline case list |
| Final binary | Backyard gates **1–13 PASS** on d3d11, d3d12, vulkan, gl, webgpu; compute self-test PASS ×5 (its `[ERROR]` lines are the deliberate negative cases); fluid self-test PASS ×5 (`meanSpeed` 0.0609–0.0612); pick test PASS ×5 |

**What this section found:** W-32 (pre-existing, documented), the stale Dawn ARM64 audit (fixed by
re-running the setup), and a diagnostic improvement so the WebGPU stage-interface check names the
failing location and both signatures.


1. **Windows matrix.** `scripts\RunWindowsBuildMatrix.ps1` from `T850`: Win32/x64/ARM64 ×
   Debug/Release; ARM64 as `'/t:Framework;DayScene'` with Community MSBuild.
   - Win32 and ARM64 have not been built since the Vulkan changes (`EnsureFrameSwapchainImage`,
     slot waits, dispatch budget), the WebGPU submit bound, the Linux loop and A. Watch for 32-bit
     handle casts.
   - 78 gameplay PASS per runnable cell.
2. **Device builds.** Android without `--asset-profile` (D.1). Deck `--with-editor` again:
   `GLCompute.cpp` is compiled on Linux, so A invalidates the 2026-11-02 result.

   **Faster option, in use since 2026-11-03:** the Linux box (`camus000@10.0.0.80`, 20 cores,
   gcc 15.2) builds the same `T850_PLATFORM_STEAM_DECK` target natively, without the container.
   `pwsh scripts/SyncRemoteBuild.ps1 -Build` syncs this branch there and builds DayScene: the
   first configure+build was 208 s including the vcpkg bootstrap, an incremental rebuild is
   **67 s**, against ~40 min for the Deck build. The remote worktree is a one-way consumer
   (git bundle, it cannot push back); `-Check` reports what it has.

   That build paid for itself immediately: it caught `ShadowDescriptor.h` declaring
   `enum class … : uint8_t` without `<cstdint>`, which MSVC and the Steam runtime's libstdc++
   accept and Ubuntu's gcc 15 headers reject (`found ':' in nested-name-specifier`). Fixed in
   `f5b65314`. The Linux build has no display, so it is a **compile/link** verifier: running needs
   Xvfb or a Wayland session (`SDL_VIDEODRIVER=dummy` segfaults at WSI init), and the Deck stays
   the runtime verifier.
3. **Registration.** `& scripts\ValidateBuildRegistration.ps1`; call it with `&`, because `-File`
   returns exit 1 on PASS. Then check any new C++ file by hand in the vcxproj, `CMakeLists.txt` and
   `cmake/AndroidBuild.cmake`.
4. **Scenes.** Scenes 0–7 × D3D11, D3D12, Vulkan, GL, WebGPU: 0 `[ERROR]`.
5. **Debug layers on scenes 1, 6 and 7.**
   - D3D12: `--d3d12debug`.
   - Vulkan: set `$env:VK_INSTANCE_LAYERS = 'VK_LAYER_KHRONOS_validation'` (plus
     `$env:VK_LAYER_PATH = "$env:VULKAN_SDK\Bin"` if the layer is not registered) and grep the log
     for `Validation Error`. Clear both variables afterwards.
6. **Visual baselines.** Run `CaptureVisualBaselines.ps1` on `origin/master` (a separate worktree)
   and on HEAD, and explain each difference. Expected: the PBR split `f0105518` and `ShadowAccum`
   RGBA8.
7. **Final binary.** Backyard (11 gates), fluid, compute and pick self-tests on all five APIs, and
   the Deck self-tests.

#### H. Owner decisions and PR text

**Decided on 2026-11-02:**

- Desktop `pressureIterations` stays 120.
- The Steam Deck runs 60 (item B).
- The wind pushes the balls (item K).
- Real time instead of slow motion on devices (item J).

**Still open:**

- Merge commit, not squash: the documents cite about 100 commit hashes.
- Push approval.

**PR text:**

- **Summary:** the scene, the solver, the APIs and devices it runs on.
- **Engine-wide changes that touch every scene:**
  - PBR channel split
  - `ShadowAccum` RGBA8
  - D3D12 ring uploads
  - P4/P5 bind caches
  - async compute readback
  - Vulkan lazy acquire, slot waits and dispatch budget
  - WebGPU submit bound
  - Linux main loop
  - GL compute volumes, from A
  - Steam Deck detection, from B
  - adaptive substeps, from J
- **Evidence table:** gates per API, devices, the matrix.
- **Known limitations:** W-07, the GL sync readback, and any slow motion left after J.
- **Links** to the three Backyard documents.

#### I. Simulated buoyancy in the headless gates (optional, not blocking)

Today the gates float the ball on the authored plane.

- **Why.** `FluidSimulation::QueryBodyWaterLevel` returns early when `m_surfaceOutput` is null, which
  is every headless run (comment at ~L1270). That was kept because simulated buoyancy put Vulkan's
  gate 7 at −19.9 mm of 20. Gate 7 is now −2.2 mm (the W-26 term is gone), so retry.
- **Change.** When `m_surfaceOutput` is null, read `m_surfaceTexture[m_surfaceCurrent]`, the
  headless ping-pong surface.
- **Accept** only if gates 7, 8 and 11 pass on D3D12, Vulkan and WebGPU with margin, and the
  float's settled `y` matches the scene probe (−0.07…−0.085 m).
- **Otherwise** revert and record the numbers in W-06.

#### J. Real time on slow devices: adaptive substeps (W-31, owner request 2026-11-02) — **done 2026-11-04**

**Outcome.** Implemented as designed below, with three additions the measurements forced (a decaying
velocity peak, a 1.5 envelope margin, and two gate-13 limits). The A/B table and the two Framework
bugs found on the way are in `backyard-water-remaining-work.md` → W-31 → resolution; the
implementation is in `backyard-water-simulation.md` §8.2 and §11.

The owner asked why the water is capped. **The scene already runs on real timestamps**:
`BackyardScene.cpp` ~L1008 takes `deltaSeconds * timeScale` from the frame clock. It then clamps
that to `maxDeltaTime` = 1/30 s, and the clamp is what turns a slow frame into slow motion.

**How the step works today** (`FluidSimulation::Step`, ~L1745):

- `substeps = max(bodySubsteps, ceil(frameDt / maxSubstepDt))`, at most 12.
- `maxSubstepDt` = 1/120 s.
- Every 1/30 s frame therefore costs 4 full substeps (all kernels plus `pressureIterations`
  sweeps), whatever the water is doing.
- On the Deck at 60 sweeps that is ~17 fps. Each frame simulates 1/30 s while 1/17 s passes:
  0.53–0.57× real time. At 120 sweeps, ~10 fps and 0.31×.

**Why the clamp exists, and which reasons still hold:**

1. **Stale.** The comments (`WaterTunables.h` ~L46, `BackyardScene.cpp` ~L1003) cite the explicit
   viscous bound h²/(6ν) = 0.0675 s. That held for ν = 0.02. The shipped ν is 1e-6 m²/s, a bound of
   ~1350 s; even the GUI maximum (0.01) gives 0.135 s. Correct both comments.
2. **Valid: hitches.** A stall (loading, window drag, a breakpoint, an Android resume) would hand the
   solver seconds of dt. The 12-substep ceiling would then push each substep far over the CFL bound,
   and the alpha transport would smear and lose mass.
3. **Valid: the spiral of death.** On a device slower than real time, a bigger delta means more
   substeps (at the fixed 1/120), a longer frame, and a bigger delta again. The clamp converts that
   into slow motion.
4. **The real cost driver.** `maxSubstepDt` = 1/120 is a fixed worst case. The alpha transport's
   bound is (|u|+|v|+|w|)·dt/h ≤ 1 with h = 0.09 m, so 1/120 s is only needed above 10.8 m/s. The
   measured pool maximum is ~1.4 m/s in a splash (tablet `[Backyard][fluid] maxSpeed=1.4280`) and
   ~0.02 m/s when calm.

   The other per-step terms are not limiting at 1/30 s:
   - velocity advection is semi-Lagrangian (unconditionally stable)
   - air rise is `c = 0.25·dt/h` = 0.09
   - buoyancy is symplectic with ω·dt ≈ 0.27
   - drag and heave damping are implicit

**Design: substeps from the measured velocity, plus a per-frame budget.**

1. **Measure the bound on the GPU.** New kernel `CS_FluidMaxVelocity3D`:
   - Reads `VelocityIn` (`Texture3D<float4>`); one thread per cell computes `|u|+|v|+|w|` at the
     cell centre, from the MAC faces as `CS_FluidDiagnostics3D` does.
   - Reduces with a groupshared max (the `CS_FluidVolumeReduce3D` pattern), then one
     `InterlockedMax` per group into a 1-`uint` buffer. `asuint` of a non-negative float orders
     like the float.
   - Do **not** reuse `CS_FluidDiagnostics3D`: it issues four atomics per voxel.
   - Register it in `compute_kernels.json`, the Android `shader_permutations.json` compute list and
     the constants guard; after A, it also needs a GL twin.
2. **Read it without stalling.**
   - Dispatch it once per frame, after the last substep.
   - Read it with `RequestComputeReadback`/`ConsumeComputeReadback`, exactly like the W-06
     body-level ticket: one request in flight, keep the last value, log if it stalls for 60 frames.
   - Headless and fixed-step runs read it synchronously (`ReadComputeBuffer`), so the gates stay
     deterministic.
3. **Substep size** in `FluidSimulation::Step`:

   ```cpp
   const float uBound = (std::max)({1.25f * m_measuredVelocitySum,     // lagged 1-3 frames
                                    1.7321f * fastestBodySpeed,       // a splash starts at the body
                                    m_settings.minCflSpeed});         // 0.5 m/s floor
   const float subDtCfl = std::clamp(m_settings.cflNumber * cell / uBound,
                                     1.0f / 480.0f, m_settings.maxSubstepDt);
   uint32_t substeps = (std::max)(bodySubsteps,
                                  static_cast<uint32_t>(std::ceil(frameDt / subDtCfl)));
   ```

   - New tunables: `cflNumber` = 0.5, `minCflSpeed` = 0.5 m/s, `adaptiveSubsteps` = true.
   - `maxSubstepDt` becomes the ceiling: try 1/30, after measuring (step 7).
   - `adaptiveSubsteps` = false must reproduce today's fixed 1/120 behaviour exactly.
   - The body term covers a splash that starts between readbacks: the impact velocity comes from the
     body, which the CPU knows now.
4. **Frame delta and budget** in `BackyardScene` (~L1008):
   - `frameDt = min(realDt * timeScale, maxDeltaTime)`, with the `maxDeltaTime` default raised from
     1/30 to 0.25 s. It becomes a hitch clamp only; keep the JSON key, change the comment.
   - New tunable `maxSubstepsPerFrame` (default 4; the hard cap of 12 stays). `Step` needs
     `ceil(frameDt / subDtCfl)` substeps; when that exceeds the budget, it simulates only
     `maxSubstepsPerFrame * subDtCfl` this frame.
   - Slow motion then happens only when the water truly needs more work than the budget, and the
     cost per frame stays bounded, so there is no spiral.
   - `SetDeltaTime` keeps receiving the requested delta; `Step` reports the simulated one, and
     `SimulationTime()` advances by it.
5. **Report it.** Extend the existing sim/wall line (~L1030) with substeps per frame and the share of
   frames that were budget-limited:
   `sim/wall 0.98, substeps 1.6/frame, budget-limited 3 %`.
6. **Settings plumbing.** For each new tunable:
   - `WaterTunables` field
   - `FluidSettings` field and setter
   - JSON key in the `glz::meta` of `BackyardWaterJson.cpp`; the `static_assert` count goes up by
     one per key
   - `Scenes/BackyardWater.json`
   - a GUI slider, next to "max substep dt"
7. **Measure in this order** (D3D12 and Vulkan, 120 and 60 sweeps; gates 1, 2, 3, 7, 8, 11):
   - fixed 1/120 (today)
   - fixed 1/60 and 1/30, with `adaptiveSubsteps` off
   - adaptive, with the ceiling at 1/30

   Record the table in W-31. This says whether the CFL estimate or the plain ceiling is what keeps
   the gates green. Gate 1's 2 mm / 0.05 % limits do not move.

**Estimate from the 2026-11-02 Deck numbers** (to verify; not a result):

- 100 ms per frame at 120 sweeps against 59 ms at 60 is ~0.17 ms per sweep. A 60-sweep substep is
  then ~12–13 ms, and render plus the fixed work ~8 ms.
- **Calm water,** 1 substep: ~21 ms, about 45 fps, real time.
- **A splash** at Σ|u| ≈ 2.5 m/s needs substeps of 0.018 s or less: 2 per ~33 ms frame, real time
  or close.

**Acceptance:**

- **Gates.** 1–11 PASS with `adaptiveSubsteps` on, on D3D12, Vulkan, D3D11 and WebGPU, plus the
  Deck self-tests.
- **New gate 13, "cfl".** With adaptive substeps, run the default drop for 10 s and log the largest
  `(Σ|u|)·subDt/h` seen; it must stay ≤ 1. Then gate 11's air limits and alpha within [0, 1].
- **Devices.** `sim/wall` ≥ 0.95, averaged over 60 s after the drop, on the Deck (60 sweeps) and
  the tablet, at info log level; fps reported.
- **Hitch.** On the Deck, run `kill -STOP <pid>; sleep 2; kill -CONT <pid>`. Expect no `[ERROR]`,
  `nonFinite=0`, and a simulation-time jump of at most 0.25 s.
- **Desktop.** No fps regression (same-session `telemetry.ps1`). Fast machines already run 1
  substep per frame.
- **Docs.**
  - W-31 resolution
  - implementation record section 8.2 (substepping) and section 11
  - `runtime-configuration.md`

#### K. Wind pushes the balls (W-30, owner decision 2026-11-02) — **done 2026-11-03**

**Outcome.** Implemented as specified below, with the numbers in `backyard-water-remaining-work.md`
→ W-30 → resolution. Gate 12 reads 0.2749 m/s against a 0.2800 m/s closed form (1.8 %), 0.0000
cross-wind, 0.00000 with the coefficient disabled, identical on D3D12, Vulkan and GL; gates 1–11 were
re-baselined and no gate constant was touched.


**Today.** The wind (`windX`/`windZ`, default 0.6 / −0.35 m/s) acts only on the water, as surface
stress in `CS_FluidForces3D` (`AIR_DENSITY` 1.2, `WIND_DRAG_COEFFICIENT` 1.3e-3; W-27). The balls
move with the water through the annulus current (`flowX`/`flowZ`, W-06 step 3) but feel no air.

**Physics.** Quadratic air drag on the part of the ball above the water, from the wind relative to
the ball, **horizontal only**.

- **Relative velocity:** `v_rel = (windX − vx, windZ − vz)`. Vertical air drag is left out. It is
  under 2 % of g for a falling ball, and it would shift the drop timing that gates 7 and 8 rely on
  for no visible gain.
- **Exposed frontal area.** This is the circular segment above the waterline. `AdvanceOneSphere`
  already computes the submerged depth `h`, clamped to [0, 2r]. With `s = 2r − h` and `d = r − s`:

  ```
  A_exp = r²·acos(d/r) − d·sqrt(r² − d²)          (s = 0 → 0, s = 2r → πr²)
  a_exp = A_exp / (π r²)
  ```

- **Drag rate,** in the integrator's own units (mass = ρ_w·V·`effectiveMass`, the same
  `effectiveMass` the water drag uses):

  ```
  k_air = (ρ_air / ρ_w) · 3 · Cd_air · a_exp · |v_rel| / (8 · r · effectiveMass)
  ```

  - ρ_air = 1.2, the same constant as `CS_FluidForces3D`.
  - ρ_w = `sphereWaterDensity`.
  - It mirrors the existing water term `k_w = dragScale = 3·Cd·f·|v_rel_w| / (8·r·effectiveMass)`.
- **Integration.** Replace the two horizontal lines (`s.vx = s.flowX + relVx / dragFactor;` and the
  `vz` twin, `FluidSimulation.cpp` ~L1515) with one implicit update toward both media:

  ```cpp
  const float kw = dragScale, ka = airScale;   // both already divided by |v_rel|
  s.vx = (s.vx + dt * (kw * s.flowX + ka * m_settings.windX)) / (1.0f + dt * (kw + ka));
  s.vz = (s.vz + dt * (kw * s.flowZ + ka * m_settings.windZ)) / (1.0f + dt * (kw + ka));
  ```

  - With `ka = 0` this is exactly today's line.
  - The steady state is a weighted mean of the current and the wind: the classic leeway.
  - `vy` keeps `/= dragFactor` (water only).
  - A `held` body is skipped, as now.
- **Expected size,** to check the gate against. A ball of density 0.6 floats with f = 0.6, which
  gives a_exp ≈ 0.415; both Cd are 0.47. Then v/(W − v) = sqrt(1.2/1000 · 0.415/0.6) ≈ 0.029.
  - **The ball drifts at about 2.8 % of the wind**, relative to the water, whatever its radius.
    Real buoys drift at 2–4 % of the wind, so this is the right order.
  - The default wind (0.69 m/s) gives ~2 cm/s, which is subtle; 5 m/s gives ~14 cm/s.
  - In the live scene the water's own wind drift adds on top, through `flowX`/`flowZ`.

**Steps:**

1. **Tunable.**
   - `WaterTunables::sphereAirDragCoefficient = 0.47f`, next to `sphereDragCoefficient`; 0
     disables.
   - JSON key `"sphereAirDragCoefficient"` in the `glz::meta` of `BackyardWaterJson.cpp`;
     `static_assert` 109 → 110 (plus J's keys if J lands first).
   - `Scenes/BackyardWater.json`.
   - A GUI slider "air drag (wind on balls)", 0–2, in the sphere section.
2. **Body field.** `FluidSphere::airDragCoefficient = 0.47f`. Set it everywhere `dragCoefficient`
   is set (`BackyardScene.cpp` L311, L926, L1775) and in the live-edit path that pushes
   `dragCoefficient` to the existing bodies.
3. **Integrator.**
   - Add `static float ExposedFrontalFraction(float h, float r)` (declared in `FluidSimulation.h`,
     because the gate uses it).
   - In `AdvanceOneSphere`, compute `airScale = k_air` from `m_settings.windX/windZ`, which
     `SetWind` already sets, and apply the update above.
4. **Probe.** Add `vx` and `vz` to the `[Backyard][ball]` line (~L1116) if they are not there yet,
   so the drift can be read from logs.
5. **Gate 12, "wind"** (`BackyardSelfTest`). It is headless, so the body's `flow` is zero (the
   body-level query is off there) and only the wind drives the ball, deterministically.
   - **Setup.** Reset. Put body 0 at rest, floating: y at the waterline where f(h) =
     `densityRatio` (bisection), 2r + one cell from the upwind wall, on the pool's longer axis
     (`PoolExtent()`).
   - **Run.** Wind 10 m/s along that axis, fixed dt 1/30, 20 s.
   - **Expected terminal speed:** `v_t = W·q/(1 + q)` with
     `q = sqrt((ρ_air/ρ_w)·Cd_air·a_exp / (Cd_w·f))`. About 0.28 m/s, with a time constant of
     ~4 s near terminal, so 15–20 s is settled.
   - **PASS:**
     - the mean along-wind speed over t = 15–20 s is within ±10 % of `v_t`
     - the cross-wind speed is under 0.05 `v_t`
     - the ball is still inside the basin
     - a second run with `sphereAirDragCoefficient = 0` moves under 1 mm/s
   - If the ball reaches the far wall before 20 s, use 8 m/s and 15 s, and record why.
   - Restore the wind and the tunable afterwards; the gates share one simulation.
6. **Re-baseline gates 1–11** before and after. The default wind now nudges the ball by roughly 1–2
   cm/s. If a ball-sensitive gate (7, 8, 10) moves past its limit for that reason alone, set
   `airDragCoefficient = 0` for that gate only, and write the reason next to the gate constant.
7. **Live check.** Scene 7 with wind 6 m/s along X (GUI or JSON), `--backyard-spawn 8
   --backyard-spawn-seed 777`, 60 s.
   - Every ball's x increases.
   - The balls collect at the downwind wall without jitter.
   - A held ball (Ctrl + drag) ignores the wind.
8. **Docs.**
   - the W-30 resolution, with the gate numbers
   - implementation record section 8.1 (body forces) and section 11 (tunable)
   - `runtime-configuration.md`, if a CLI flag is added

### Standing rules from the reviews

- **Test spatial changes off-centre.** The scripted ball drops on the pool's centre line, which is
  the axis of any mirror, so a flipped axis looks correct with it. Use `--backyard-spawn N` with a
  fixed `spawnSeed` and check that each ball's ripple is centred on the ball.
- **Self-tests:** `--fluid-selftest`, `--backyard-selftest` and every scene run with `--scene 7` (W-21
  is fixed; the scene-0 exception is gone).
- **Performance claims are same-session A/B only.** Measure the parent commit and the change in one
  session; `scripts\validation\bisect_perf.ps1 -Commit <sha> -Apis vulkan,d3d12 -Restore` builds the
  old tree, measures with `perf.ps1` and restores HEAD.
- **Register every new source file in all three build lists:** the vcxproj, the CMakeLists and
  `cmake/AndroidBuild.cmake`. `ValidateBuildRegistration.ps1` does not check Backyard or fluid files,
  so its PASS proves nothing here (Stage 4 missed Android this way).
- **Before adding a render pass, dump what the existing targets already hold.** Stage 3b re-drew the
  water into a new target that duplicated `Deferred:DEPTH`.
- **A zero-difference A/B is not a result until the target is shown to be non-empty and not
  saturated.** Stage 3b's CoC A/B measured an empty target (DOF off); with DOF on, `aperture: 90`
  saturated it. Revert temporary edits (DOF, aperture, extra dumps) before committing.
- **Every graph that runs `COC_PASS` binds slot 1** (the opaque depth again if it has no forward
  depth). WebGPU rejects an unbound declared texture, and Vulkan's placeholder texture is white.
- When a shared shader or graph changes, run `--scene 1` and `--scene 6` as well as `--scene 7`, on
  all five APIs, and quote the error counts.
- Commit locally on `backyard_scene`; never commit `T850/config.json`; never push.

**Hand-back:** append to section 4 under the stage heading: commit ids, before/after numbers, every
command run, and anything you could not verify.

---

## 1. Rules for running a stage

1. **One stage per session.** Do not start the next stage in the same context.
2. **Read first:** section 2 (current architecture) and section 3 (rules R1–R9) of
   `backyard-water-remaining-work.md`. Most failures came from breaking an R rule, not the
   physics.
3. **Record the baseline before changing anything.** Stage 0 produces the numbers every later
   stage compares against.
4. **Report measured numbers, not "pass".** Every stage has an acceptance list; quote the
   numbers.
5. **Never combine.** No drive-by refactors, no reformatting, no extra kernels.
6. **Append results** to section 4 of this document under the stage heading before closing the
   session — that is how the next session starts informed.
7. **Always pass `--scene 7`.** `config.json` is only read with `--config`; a run without
   `--scene 7` tests SandboxScene. Check the log contains `[Backyard]` lines before trusting it.
8. **Look at the solver, not just the shaded result.** The ImGui "Debug view" (remaining-work
   section 4.5) shows the displaced mesh, the voxels and a velocity slice. Use it before and after
   any solver or surface change.

---

## 2. Stage map

| Stage | Tasks | Size | Why here |
|---|---|---|---|
| 0. Baseline & guardrails | — | S | Without a recorded baseline no later claim is checkable |
| 1a. Vulkan gate must be trustworthy | W-18 | S | **DONE** — Vulkan self-test now PASS |
| 1b. Make failures provable | W-12 | M | **DONE** — gates 1, 2, 3, 6 pass on both APIs |
| 1c. Readback gates | W-12 gates 4, 5 + boundedness | M | **DONE** — gate 5 proven to fail on the id.z bug |
| 2. Cheap visible defects | W-01, W-08, W-13 | S–M | **DONE** — GL/WebGPU 0 errors; lid proven open; dead sphere path deleted |
| 3. Rendering correctness | W-19, W-09, W-10 | M | **DONE, reviewed** — W-19 (`fde8c70b`), W-09 (`36575066`), W-10 (`cb80e299`, redesigned in review `706531f1`: CoC consumes the nearer depth, no extra pass) |
| 3c. Vulkan fluid self-test after Backyard init | W-21 | S–M | **DONE** — root cause was NOT frame ownership: it was uninitialised GPU volume memory. Fixed in `TryInitialize` |
| 4. Data-driven tunables | W-11 | M | **DONE** — `Scenes/BackyardWater.json` drives all 101 settable fields; three solver literals promoted; strict key validation. See Stage 4 |
| 4a. House roof | W-24 | S | **DONE** — sign flipped, gables closed, 78 → 80 meshes, layout JSON unchanged |
| 4b. Textured materials | W-23 | M | **DONE** — CC0 ambientCG textures with NormalGL, metric world-box UVs, JPEGs embedded; −5.5 % fps; layout unchanged |
| 4c. Spawn more balls | W-22 | M–L | **DONE** — mask-encoded body index, gate 9 multi-body PASS, GUI spawn/clear. Review: Z-mirror fixed (`8f222f76`), **cap removed** (`dc4f06e6`, 100 balls tested) |
| 4d. Per-ball PBR materials | W-25 | M | **DONE** — 32 CC0 sets in R2 (part 1); `d5cd0c71`: cube-sphere GLB with UVs, per-instance maps behind `InstanceMaterialMaps` (no new permutation), random shuffle-bag assignment, 0 errors on five APIs. Gate 10 + the pixel probe landed in `2ec967a4` |
| 5a. 32-bit storage | W-02 | M | **DONE** — `55974492` format on five backends; part 2 switched α/pressure/divergence to R32F, fixed the isotropy probe, the trapped-air moat and the 9× surface kernel. Sweeps then went to 120 (`4caaa0cd`): still-pool loss 0.002 %, D3D12 295 fps |
| 5b. Conservative transport | W-03 | L | **Attempt 3 accepted** — van Leer/minmod limited face value: bulk 0.9969 → **0.9987**, cells below 0.98 −79 %, interface 3.35 → **2.66** cells, free (284.6 → 284.9 fps). Splitting and SLIC were measured and rejected. Two acceptance lines remain marginal |
| 6a. Analytic body + cheap readback | W-05, W-04 | S | **Mostly done in `78d3f6f1`** — no mask upload after startup (GPU stamp), no correction readback. **Open: W-04 step 3** (`ReadDiagnostics` allocates a buffer per call) **and step 5** (async readback, which W-06 needs) |
| 6b. Displacement + ball feels water | W-07, W-06 | M | **W-07 attempt 1 measured and reverted** (no global gain, fails gate 8 by 0.034 m). **W-06 not started**: the ball's buoyancy uses the authored water plane, not the simulated surface |
| 7. Solver cost | W-15 | M | Measured (`f7d831e9`); P1 and P6 done in `78d3f6f1` with a D3D12 upload fix. P3, P4, P5, P7, P8 here; P2 after W-02 (5a) and is now the largest lever |
| 8. Cleanup, docs, platforms | W-14, W-16, W-17 | S–M | Only once the code is stable |

### Additions found during Stage 0

- **W-18 — Vulkan fluid self-test exhausts the descriptor pool** (P1, S). Fails at step 109 of a
  400-frame run with `VK_ERROR_OUT_OF_POOL_MEMORY`; every physics gate passes identically on
  Vulkan first. The scene itself is clean on Vulkan, so this is harness plumbing, not the solver.
  Until it is fixed the Vulkan gate is untrustworthy, which undermines every stage that relies on
  "self-test PASS on D3D12 and Vulkan". **Must land in Stage 1** alongside W-12, before any
  solver change, or we will not be able to tell a real Vulkan regression from this defect.

### Dependency graph

```
0 ──► 1 ──► 2 ──► 3 ──► 4 ──► 5a ──► 5b ──► 6a ──► 6b ──► 7 ──► 8
                     │                         │      │
                     └─ independent of solver  └──────┘
```

Hard edges:

- **W-02 before W-03** — the transport work should land on 32-bit α, otherwise half-float
  rounding masks whether the scheme actually conserves.
- **W-04 before W-06** — the ball needs the local surface level, which needs a cheap readback.
- **W-05 before W-07** — displacement needs the body's previous and current configuration, which
  is far cleaner once the body is analytic.
- **W-11 before any solver tuning** — otherwise every change needs a rebuild to test.
- **W-14 after W-05/W-07** — those tasks add `ObjectConstants` to more kernels; deduplicating
  first would mean doing it twice.
- **W-16 last** — the record must describe the final code.

---

## 3. Stage details

Each stage lists: scope, files likely touched, acceptance, and exit criteria. Task text lives in
the catalogue; it is not repeated here.

### Measurement protocol (from Stage 0)

Two modes, because the two families of metric need different things:

- **Mode A — deterministic fixed step** (`fixedTimeStep = true`, `dt = 1/120 s`): all physics A/B
  numbers. Without it two runs land on different physical states at the same wall-clock time and
  cross-stage comparison is meaningless. D3D12 vs Vulkan at rest already differ under real dt
  (rms 0.0205 vs 0.0279), which proves the point.
- **Mode B — real dt** (clamped, CFL substeps): integration sanity, substep/CFL distribution and
  performance. This is the mode that exercises the clamp logic, so it must not be replaced by
  Mode A — it exercises something A cannot.

Both modes are needed; neither is a substitute for the other. `fixedTimeStep` exists as a tunable
but is not CLI-exposed, which is part of Stage 1.

Sampling rules:
- anchor metrics to **sim time**, not frame index or wall clock (`[sphere] t=…` is sim time);
- prefer anchoring to **physical events** over fixed times where possible ("ball velocity < 0.01
  for 10 consecutive frames" rather than "t = 10.7 s");
- run 3 repeats and record the **median** for real-dt metrics; one repeat suffices in fixed-step
  if two runs agree;
- report **p50 and p99**, not just means, for anything that can spike;
- exclude the ball region (1.5 cells around the body surface) from surface-rms so the −35 cm
  hollow cannot mask solver flatness regressions.

### Stage 0 — Baseline & guardrails

**Do**
- Build `T850.sln` / Release / x64 (`/m:1` if `-m:4` ICEs).
- Run `--fluid-selftest` on D3D12 and Vulkan.
- Run scene 7 at 1280×720 for ~20 s with `--logLevel debug`, capture the `[Backyard]` log lines.
- Fill in the §2.4 table of the catalogue with today's numbers.

**Acceptance** — 0 `[ERROR]` lines; self-test PASS on both APIs; the nine §2.4 metrics recorded.

**Exit** — baseline committed into section 4 of this file. No code changed.

---

### Stage 1a — Vulkan gate must be trustworthy (W-18) — **DONE**

**Problem** — the 400-frame fluid self-test failed at step 109 on Vulkan with
`VK_ERROR_OUT_OF_POOL_MEMORY`. Every physics gate passed identically first, and the Vulkan
*scene* was clean, so it was pool plumbing rather than the solver — but it made the Vulkan gate
unusable.

**Root cause** — `VulkanDriver::BeginFrame` early-returns when `m_frameStarted` is already true
(`if (m_frameStarted) return;`). A headless dispatch loop never reaches `CompleteFrame`, so the
frame stays open after the first dispatch and the descriptor pool is reset **exactly once**.
Every later dispatch then accumulates into that one pool until it is exhausted. The interactive
scene never sees this because it resets the pool at every render frame.

**Fix** — `VulkanDriver::RecycleOverflowingComputeFrame()`, called from the compute dispatch path
before `BeginFrame`. It only acts on a frame the *compute path itself* opened
(`m_frameOpenedByCompute`), so a renderer-owned frame can never be recycled under its draws. When
the set count for the current pool generation reaches **6144 (75% of `maxSets` 8192)** it
completes the frame (`SubmitNoPresent`), calls `WaitForGPU()` — required, because resetting a pool
invalidates every set allocated from it and none may still be in flight — and lets the next
`BeginFrame` start a clean generation.

The budget is deliberately a fraction of `maxSets` rather than a small batch size: one
interactive frame uses a few hundred sets and can never reach 6144, so the renderer path is
untouched and no per-frame submit is introduced. A headless loop keeps allocating until it does
reach it, which is exactly the case that used to run the pool dry.

**Files** — `Framework/include/video/vulkan/VulkanDriver.h`,
`Framework/src/video/vulkan/VulkanDriver.cpp`, `Framework/src/video/vulkan/VulkanCompute.cpp`.

**Measured**

| | Before | After |
|---|---|---|
| Vulkan fluid self-test, 400 frames | `Step 109 failed`, `FAIL: failures=1` | **`PASS`**, `meanSpeed=0.1341` |
| Recycles needed | — | 3 (at 6144 sets each) |
| Vulkan scene 7, 12 s | 0 errors | **0 errors**, ball at rest `submerged=0.60`, rms 3.24 cm |
| D3D12 scene 7, 12 s | rms 2.19 cm | **rms 2.19 cm** — unchanged |
| D3D12 self-test | PASS | **PASS** |

Cross-backend agreement after the fix: D3D12 `meanSpeed=0.1340`, Vulkan `0.1341`.

**Environment note** — after editing `VulkanDriver.h` an incremental link produced the
`_EXCEPTION_DISPOSITION` / `std::align_val_t` `C2011` redefinition pair from stale CRT
precompiled state; no `.pch` existed to delete. `MSBuild /t:Rebuild /m:1` clears it. Expect this
after header edits in this project; go straight to a rebuild rather than debugging the headers.

**Exit** — Vulkan gate trustworthy. Every later stage can now rely on "self-test PASS on D3D12
and Vulkan".

---

### Stage 1b — W-12 gates — **DONE (gates 1, 2, 3, 6)**

New `DayScene/BackyardSelfTest.{h,cpp}`, a standalone solver on the real pool grid with no
renderer, plus `--backyard-selftest`, `--backyard-selftest-frames`, `--backyard-no-ball` and
`--fluid-fixed-dt <s>`.

**Gates implemented**

| Gate | Measures | Result |
|---|---|---|
| Still pool | surface bias, rms, max column deviation, mean speed, water lost over 2 s | PASS |
| Isotropy | quadrant annulus medians: **mirror** (X+ vs X−, Z+ vs Z−) and **axis** (X vs Z) | PASS |
| Mass | endpoint drift and worst instantaneous drift over 10 s with the body in the water | PASS |
| Wave propagation | sustained front arrival at r = 0.5 m | PASS |

**Measured (both APIs)**

| Metric | D3D12 | Vulkan | Gate |
|---|---|---|---|
| Still-pool mean | −10.5 mm | −10.5 mm | ≤ 12 mm band |
| Still-pool rms | 0.1 mm | 0.1 mm | ≤ 5 mm |
| Still-pool mean speed | 2.4 mm/s | 2.4 mm/s | ≤ 10 mm/s |
| Water lost in 2 s | 0.693 % | 0.694 % | ≤ 0.80 % |
| Isotropy mirror | 0.65 mm | 0.01 mm | ≤ 3 mm |
| Isotropy axis | 10.3 mm | 10.4 mm | ≤ 16 mm early / 12 mm late |
| Impact time | 0.39 s | 0.39 s | — |
| Arrival at 0.5 m | +0.04 s | +0.04 s | 0.01–0.45 s |
| Mass endpoint drift | +0.007 % | +0.006 % | ≤ 0.05 % |
| Mass worst drift | +0.052 % | +0.054 % | ≤ 0.75 % |

Cross-backend agreement is within noise on every gate — which is the property that was missing
before, because the Vulkan gate was broken.

**Findings**

1. **The correction deficit is not constant.** The catalogue says "~300 cells every 15 frames,
   constant from t = 0". Measured at rest with **no body**: 202 cells at t = 0.05 s rising
   monotonically to 749 at t = 2.0 s, while the correction repays only ~174 cells per check. The
   pool therefore sinks at a steady **1.1 cm/s** (mean −1.5 mm at 0.2 s to −10.5 mm at 2.0 s,
   0.69 % of the water lost in 2 s). This is W-03 confirmed quantitatively, and it is why the
   still-pool bias gate is a *regression band* rather than the strict "must not sink" gate: a
   threshold tight enough to catch drift would fail today's branch. Stage 5b tightens it.
2. **X-vs-Z anisotropy is a property of the transport, not a bug.** Mirror symmetry is excellent
   (0.65 mm) but X and Z amplitudes differ by **10.3 mm** at r = 0.5 m, 0.3 s after impact. The
   alpha transport is operator-split and sweeps one axis at a time, so this is expected. The axis
   band exists to catch a regression and should shrink once the conservative scheme lands.
   *Corrected in Stage 5a: this was a test bug. The annulus centre truncated 24.999998 to cell 24,
   9 cm off the impact in Z, and the "axis" value compares the −Z half with the +Z half (each
   quadrant spans both axes). Centred, both halves agree within 0.2 mm (fp16) / 0.6 mm (R32F).*
3. **Arrival is much faster than shallow-water speed.** 0.04 s for 0.5 m implies ~12 m/s, not
   √(g·h) = 3.9 m/s. The near field right after impact is cavity collapse, not a gravity wave, so
   the lower bound only guards a false positive; the meaningful direction is a **stalled** front.
4. **Gate 2 as implemented cannot catch the `id.y` surface-kernel bug**, because it reads the alpha
   volume rather than the surface texture. That bug class needs gate 5 (surface-texture readback),
   which is Stage 1c — this is the concrete reason 1c exists rather than being optional.

**Two bugs found in the harness itself, both now guarded**

- The harness was constructing `FluidSettings` from its own defaults, which still carry
  `forcingAmplitude = 1.0` and `damping = 0.6`. A "still" pool therefore grew from 1.9 mm to
  34.6 mm of surface noise in two seconds with no body and no user forcing — the gate was
  measuring the synthetic sin/cos stir. Settings are now built from `WaterTunables`, exactly as the
  scene does. **This is also the demonstrated proof that a gate can fail:** with the synthetic stir
  present the still-pool gate fails on rms (21.9 → 34.6 mm) and mean speed (67 mm/s).
- The surface residual scales strongly with dt (rms 21.9 mm at 1/60, 19.3 at 1/120, 10.4 at
  1/200, 3.6 at 1/400), so the gate is pinned to **1/300 fixed** to measure surface shape rather
  than the solver's O(dt) residual.

**Exit** — gates 1, 2, 3 and 6 pass on both APIs and are recorded. **Stage 1c** adds gate 5
(surface-texture readback) and gate 4 (velocity at a moving boundary), which are the two that need
new readback APIs.

---

### Stage 1c — Remaining gates (W-12 gates 4 and 5) — **DONE**

**Scope delivered**

- **Gate 5 — surface-texture readback.** New `CS_FluidSurfaceToBuffer.hlsl` (Texture2D →
  `RWStructuredBuffer<float4>`) plus `FluidSimulation::ReadSurface`. Reads the texture the vertex
  shader actually displaces with, not the volume fraction — the volume cannot reveal a bug in the
  surface kernel itself.
- **Gate 4 — moving boundary.** New `FluidSimulation::ReadVelocity`. Body faces must carry the
  body's velocity; sampled deep-interior cells so the half-cell membership at the surface is not
  ambiguous.
- **α boundedness.** Count of cells outside [0,1], the direct target of the Stage 5b transport
  change.

**Measured (both APIs)**

| Metric | D3D12 | Vulkan |
|---|---|---|
| Boundary: body cells sampled | 47 | 47 |
| Boundary: worst face deviation | **0.00018 m/s** | 0.00018 m/s |
| Surface: median range along X | 4.5 mm | 4.4 mm |
| Surface: median range along Y | 2.2 mm | 2.2 mm |
| Surface: extreme value and position | −0.5576 m at x=56 y=24 | identical |
| Boundedness: cells outside [0,1] | **0** | **0** |

The directional probe is exact: ball dropped at x = +0.60 m (≈ column 56.7) puts the extreme at
**x = 56**, y = 24 against a centre of 25. A transposed mapping would put that offset on the Z
axis instead.

**Mutation proof — the gate really fails on the bug it exists for**

Reintroduced `id.z` in `CS_FluidSurface3D` (`if (id.x >= Width || id.z >= Depth)` and
`const int cz = int(id.z)`), rebuilt, ran:

```
surface texture  rowMedian=0.0016 m colMedian=0.0000 m  extreme=-0.0059 m at x=3 y=0 (centre 50,25)
ERROR surface texture is not a 2D field (0.0016 m along X, 0.0000 m along Y; need 0.0010 m in both)
FAIL: api=d3d12 failures=3
```

The across-Y median is **exactly zero** because every output row is a copy of grid column z = 0, and
the directional probe independently fails (extreme at x=3 instead of x=56). Restored the kernel,
rebuilt, ran: `PASS`, `colMedian=0.0022`, extreme back at x=56. This is the demonstration Stage 0
identified as missing from the original "verified" pass.

**Threshold calibration — GLM's 5 mm would have been wrong**

GLM proposed 5 mm on both axes. Measured medians are **4.5 mm along X and 2.2 mm along Y** on a
*correct* kernel, because a median over rows/columns is dominated by the far field where the
disturbance has decayed; a 5 mm threshold would fail a healthy solver. What matters is
discrimination: the bug produces **exactly 0** while still-pool noise gives ≈0.4 mm range over 50
samples, so 1 mm sits comfortably between them. This is the same class of mistake as the catalogue's
"constant ~300 cells" deficit — a threshold guessed rather than measured.

**Decision recorded** — Qwen argued against a CPU cross-check of the texture against a duplicated
elevation rule ("the risk is false negatives due to divergence… generally, no"); GLM wanted one at
a loose 5 mm tolerance. The directional probe covers the specific failure modes (wrong axis,
transposition) without duplicating the kernel rule on the CPU, so no cross-check was added. If a
wrong-integral bug appears later, it needs an analytic golden case rather than a duplicate rule.

**Exit** — all six gates pass on both APIs, and gate 5 is proven to fail on the exact bug class that
survived the earlier "verified" pass.

---

### Stage 2 — Cheap visible defects (W-01, W-08, W-13)

**Scope** (as planned)
- **W-01** — only set `FLUID_SURFACE` on the water instance once `TryInitialize` succeeded, and
  clear it on teardown. Removes the per-frame `GetShader miss` flood on GL/WebGPU.
- **W-08** — treat `j ≥ Height` as AIR in pressure/gradient/extrapolate instead of SOLID.
- **W-13** — delete `CS_FluidSphere3D.hlsl`, `InjectSphere`, `m_removedBuffer`,
  `BuildSpreadConstants`, the `fluid_sphere` registry entry and its pipeline creation, plus the
  unused `FluidSettings` fields. **Note:** that kernel carries the same `id.z` row bug the surface
  kernel had; deleting removes a latent trap.

**What actually had to change, and two deviations from the catalogue**

1. **The ceiling had to become a SETTING, not a global change.** Both agents predicted the risk:
   an unconditionally open top makes the +Y face of the top row a vent, so water can leave the
   domain and any test that assumes a closed box breaks. It did — the engine's synthetic
   `--fluid-selftest` (a 32×16×16 closed box, unrelated to the pool) failed with
   `velocity points into a wall face (max 0.630859 m/s)` at 8 pressure iterations. So the fix is
   `FluidSettings::openCeiling` (**default false**), opt-in per scene from
   `WaterTunables::openCeiling` (true for the Backyard pool), and both the pressure and gradient
   kernels branch on it via a new cbuffer field.
2. **Divergence needed no change.** The catalogue lists it, but on this staggered layout the +Y
   face of cell `(i,j,k)` *is* texel `(i,j,k).y`, already in range — there is no `j+1` texel to
   read. The lid came entirely from the gradient kernel's `IsSolid(b)` branch overwriting the face
   velocity with `SolidBoundaryValue() = 0`.
3. **Extrapolation needed no change.** It runs after the gradient and classifies the top face as
   solid, which means "do not extrapolate" — so it preserves the value the gradient just wrote.
   Treating it as an AIR face would have overwritten it with a neighbour average.
4. **A new cbuffer field is an R2 trap.** `FluidConstants` grew 64 → 80 bytes (`openCeiling` +
   3 pads, `static_assert` updated). Every one of the 17 fluid kernels declares the same five
   fields in the same order, and **the registry's per-binding `constant_count` had to go 16 → 20
   in all 16 entries at once.** With the struct grown but the registry left at 16, every single
   compute pipeline silently failed to create and the solver reported "resources are incomplete"
   with no underlying error — exactly the failure mode R2 warns about.

**Files** — `BackyardScene.{h,cpp}`, `BackyardSelfTest.{h,cpp}`, `WaterTunables.h`,
`FluidSimulation.{h,cpp}`, all 17 `CS_Fluid*.hlsl`, `compute_kernels.json`.

**Acceptance, as measured**

- **W-01**: `--api gl --scene 7` and `--api webgpu --scene 7` → **0 `[ERROR]` lines** (previously
  ~400 `GetShader miss` per 400 frames). Both log
  `[Backyard] Fluid solver unavailable; water renders as a flat plane with the ordinary material
  permutation (no FLUID_SURFACE)`. D3D12/Vulkan/D3D11 log
  `Water surface bound to solver texture (100x50), FLUID_SURFACE enabled` — so the bit is set
  exactly when the solver is up. All five backends: 0 errors.
- **W-08**: new **gate 6** in `BackyardSelfTest.cpp`. Heavy drop (density 3.0, 2.5 m) on the real
  pool grid; it probes the **+Y face velocity of a wet top-row cell**, which is the exact quantity
  the lid zeroed.
  - Open ceiling: `wet-top samples=15/60, top-face |v| max=0.7939 m/s` → PASS.
  - Ceiling closed (setting flipped to false, same binary path): `top-face |v| max=0.0000 m/s`
    **exactly** → `FAIL: the ceiling is a no-flux lid`. Mutation-proof through the whole chain
    tunable → settings → cbuffer → shader.
- **W-13**: build, `--fluid-selftest` (both APIs: PASS, wall penetration 0.000000 at 1, 8 and 50
  iterations), `--backyard-selftest` (both APIs PASS) and the scene unchanged. 26 → 25 kernels.

**Deviation — the catalogue's W-08 acceptance is not achievable as written.** It asks for "no α
accumulation in the top row". Measured: the top row reaches `alpha=1.000` and the peak column rise
is `+0.419 m` — the full 0.42 m of freeboard — *with the lid and without it, identically*. A
3x-density 0.25 m ball dropped 2.5 m into a 1.56 m deep pool genuinely overflows it, and the closed
domain has nowhere for the water to go. Filling the top row is therefore correct and cannot be the
failure signal; pinning against it is what is wrong. Gate 6 asserts the venting velocity instead,
and the top-row alpha is logged but not asserted. If the pool must not overflow, the fix is more
freeboard (Stage 4 / W-11 territory), not a solver change.

**Stage 2 numbers (unchanged from Stage 1c, so no regression):** still-pool rms 0.1 mm / meanSpeed
0.0024 m/s / volumeLoss 0.693%; isotropy mirror 0.00065 m axis 0.0103 m (D3D12) and mirror
0.00001 m axis 0.0104 m (Vulkan); mass endpoint drift +0.007% / worst +0.052%; boundary deviation
0.00018 m/s over 47 body cells; surface medians 4.5 mm (X) / 2.2 mm (Y), extreme −0.5576 m at x=56;
α violations 0.

**Exit** — three independent small wins plus one new gate; no change to the numerical scheme's
interior operator.


---

### Stage 3 — Rendering correctness (W-19, W-09, W-10)

**Scope**
- W-19 is **done** (`fde8c70b`): covered surface columns are inpainted in `CS_FluidSurface3D` and
  gate 7 guards it. Do not undo it while touching the surface kernel; gate 7 must stay green.
- Per-column static floor height texture (CPU-built from the static mask) so absorption uses the
  real depth over the steps instead of a constant 1.56 m. **DONE.**
- Depth test the refracted `SceneColorTex` lookup against `SceneDepthTex` so the ball and coping
  stop bleeding into the water. **DONE.**
- Blend the Fresnel normal toward the flat normal so crests change reflectivity without dark
  patches. **DONE.**
- W-10: a depth-only draw of the displaced water gives post effects a surface to see. **DONE**
  (details in 3b below).

**Files** — `FS_Mesh.hlsl`, `RenderMesh.cpp` (new texture slot — remember the per-slot `if`
branch, bug 18 in the record), `BackyardScene.cpp`, render graph JSON if a new target is needed.

**Acceptance** — A/B back-buffer dumps from one snapshot at t = 2.0 s: steps visibly lighter than
the deep end; no ball colour in the water; depth target contains the water surface. 0 errors on
D3D12/Vulkan/D3D11. Frame-time cost of the extra draw reported. For W-10, the "water mesh
wireframe" overlay must sit on the depth-only surface (same displacement), and gates 7 and 8 stay
green.

**Exit** — water optics match the geometry; no new passes disabled.

---

#### Stage 3a — W-09 water optics (done)

**What changed**

1. **Per-column floor depth.** `BackyardScene::BindFloorHeightTexture` builds a `width x depth`
   RGBA32F texture from the *authored* wall mask — floor Y = `basinMinY + solidRunFromBasinFloor *
   cellSize` — and binds it at **t24** (`FluidFloorTexture`), with `RenderMesh::Draw` naming the slot
   (bug 18). `FS_Mesh` then computes `columnDepth = waterPlaneY + elevation - floorY`, nearest-texel
   `Load` on purpose (bilinear across a step edge invents a ramp that never existed). The old
   `WaterOptics5.y` constant survives as the fallback when no texture is bound, gated by a new
   `WaterOptics5.w` flag (`WaterTunables::floorTextureBound`). Logged range: floor Y −1.600…−0.340,
   so depth **0.300…1.560 m**.
2. **Refraction depth test.** `SceneIsNearerAt()` compares the depth at the refracted UV with this
   fragment's own depth and falls back to the unrefracted UV. Hard switch, not a blend (GLM): the
   occlusion boundary is a geometric edge and cross-fading two lookups is what smears the coping.
3. **Fresnel normal.** `dot(blendedNormal, eyeDir)` replaces `eyeDir.y`, where the blended normal is
   the **solver** height-field normal (not the presentation ripple layer) lerped 50 % toward flat.

**Two bugs found while verifying — both real, both mine**

* **`MaxPrimitiveTextures` was 24, and slot 24 is one past the end.** `SetTexture(tex, 24)` wrote out
  of bounds and `RenderMesh` read out of bounds; the shader got floorY = 0 for every column, so
  `columnDepth` collapsed to the 0.02 m clamp and the **whole pool** brightened uniformly (+8.1
  levels). Fixed by raising the limit to 28 with headroom. Without the A/B this would have shipped
  as "looks brighter, must be working".
* **`Pos.z / Pos.w` is NDC z in [−1,1], not the [0,1] depth `SceneDepthTex` stores.** Comparing the
  two silently made every occlusion test fail (the refraction fix measured *exactly* 0 changed
  pixels before this). `hposition.z` is the rasterised depth in [0,1] and is the correct value.

**Measured** (deterministic A/B: `--regressionFixedDt 0.0033 --dump-frame 600`, same sim state, so
the only difference is the shader):

| Region | before | after | delta |
|---|---|---|---|
| deep end (left) | 126.71 | 126.89 | **+0.18** (unchanged, 1.56 m either way) |
| steps (right) | 122.52 | 125.20 | **+2.68** (now tinted as shallow) |
| pool mid | 125.58 | 125.48 | −0.10 |
| dry deck / sky / house | — | — | ≤ 0.04 |

9,055 pixels differ >12, and the large diffs sit in x 490…932, y 483…625 — the step side of the
pool. 464k of 921k pixels are bit-identical, which is the determinism proof.

**Honest note on the refraction fix.** Isolating it (`v2-refract` vs baseline at frame 200) changed
**zero** pixels, and instrumentation showed why: occlusion *does* fire, but only where the
displacement is tiny. Near the ball the surface is flat (W-19 already inpainted it), so
`refractOffset ≈ 0` there; where the ripples are strong there is nothing in front to occlude. With
`refractionStrength` at its default 0.025–0.03 the artefact is therefore latent, not visible. The
fix is kept because it is correct and cheap and becomes active as soon as a crest displaces the
lookup onto the ball or coping — and because without it those pixels sample whatever happens to be
in front.

**Fresnel:** measurable but small on calm water (0.844 in the ball region, 0.378 across the pool at
frame 600; 1.507/0.159 at frame 200). It is the mechanism that lets crests change reflectivity.

**Verification.** Release x64 builds; `--backyard-selftest` and `--fluid-selftest` PASS on D3D12 and
Vulkan with numbers unchanged from HEAD; scene 7 → 0 errors on D3D12, Vulkan, D3D11, GL, WebGPU
(floor texture bound exactly when the solver is up).

**Exit** — W-09 done; W-10 (depth-only water for post effects) still open.

---

#### Stage 3b — W-10 water depth for post effects (done, with one honest gap) — **superseded in review**

> **Review correction (`706531f1`).** The pass described below was removed. The forward pass
> already writes the water into `Deferred:DEPTH` (`push: false`, `READ_WRITE`), identical pixel for
> pixel to this `WaterDepth` target (110,770 / 110,770 overlapping pixels on D3D12), so the extra
> pass only re-shaded the water (≈ 0.18 ms) and added water hidden behind opaque geometry. The
> "honest gap" was real and correctly reported: CoC was empty because Backyard ships with
> `dof_enabled: false` (and `aperture: 90` saturates CoC everywhere when it is on). CoC now samples
> the nearer of `GBuffer:DEPTH` and `Deferred:DEPTH`; verified with DOF on and aperture 5. Full
> numbers in remaining-work W-10. The two traps below are still true and worth knowing.

**What shipped.** A new render target `WaterDepth` (`color_count: 0`, `depth_format: F32`, screen
sized) and a new pass `Water Depth` right after `Forward Transparent`, which draws exactly one mesh
into it with `FORWARD_PASS`. `BackyardScene` dumps it as `RT_Dump_WaterDepth.ppm` for inspection.

**Two traps found while wiring it**

* **A forward-only subset can never draw in `RADIAL_DEPTH`, `GBUFFER` or `SHADOW_MAP`.**
  `ShouldDrawSubsetInPass` returns `!forwardOnly` for those three passes and `forwardOnly` for
  `FORWARD`, so the water is only ever drawn in the forward pass. The first attempt used
  `RADIAL_DEPTH_PASS` and produced a **completely empty** depth target; the signature has to be
  `FORWARD_PASS`.
* **`mesh_indices` must name the water, and a reordered asset list would silently break it.**
  `Backyard_Water` is the sixth asset (`mesh_indices: [5]`). `RebuildFluid` now logs an error if the
  water instance index is not 5, so a reorder fails loudly instead of drawing the ball into the
  depth map.

**Measured.** The depth target dump contains the water surface: **121,350 non-background pixels
confined to x 14…958, y 476…652** — the pool region, and nothing else. Cost of the extra pass,
median of 3 timed runs of 1200 frames at 1280×720 on D3D12: **6.884 s with it vs 6.669 s without =
+0.179 ms per frame (~3.2 % of a 5.6 ms frame)**. That is expensive for one mesh because the pass
runs the full `FS_Mesh` water shading and discards the colour; a depth-only fragment variant would
remove most of it (recorded as a follow-up).

**The honest gap — nothing consumes it yet.** The catalogue's fix also says "let the post passes
that need scene depth use the nearer of the two", and I could not verify that in this scene:

* `BackyardScene` **force-disables the DOF passes** (`SetPassEnabled("DOF", false)`, same for
  "DOF 2"), so depth-of-field cannot show the change;
* the `CoC` target, the natural intermediate, **dumps as all-zero** in this configuration — it is
  never written or is recycled before the dump, so an A/B on it proves nothing (I measured 0
  differing pixels with the water depth wired in, and 0 with it wired out: the test was measuring
  an empty target).

I therefore reverted the `FS_Quad` CoC change rather than ship shader arithmetic I could not
demonstrate working. Wiring a depth consumer is the remaining step, and it needs a DOF-enabled
scene to be verifiable.

**Verification.** `--backyard-selftest` PASS on D3D12 and Vulkan; scene 7 → 0 errors and the
`WaterDepth` RT created on D3D12, Vulkan, D3D11, GL and WebGPU.

---

### Stage 3c — Vulkan fluid self-test after Backyard initialisation (W-21)

**Scope** — find why `--scene 7 --api vulkan --fluid-selftest` fails when every other scene and
D3D12 pass, and fix the cause. The Backyard solver is initialised but never stepped before the
test, so look at what that initialisation leaves behind in the Vulkan driver's per-frame state.
Facts and the three diagnostics are in section 0, step 1; measurements and acceptance in
remaining-work W-21.

**Files** — expected `VulkanCompute.cpp` / `VulkanDriver.cpp` or `FluidSimulation.cpp`; the harness
(`App.cpp`) only if the investigation proves the sharing is harness-only.

**Exit** — the Vulkan fluid self-test passes under scene 7 and scene 0 with identical numbers.

---

### Stage 4 — Data-driven tunables (W-11)

**Scope**
- ~~Derive `gridWidth`/`gridDepth` from the layout~~ — **done in review** (one cubic cell size
  drives the grid; linked GUI sliders; `--backyard-cell-size`). See W-11 for the measurements.
- Add `alphaCompression`, `maxSubstepDt` and the volume-check interval to `WaterTunables` + GUI.
- Load `WaterTunables` from a `"water"` object in `BackyardScene.json` with glaze
  (`error_on_unknown_keys = true`), falling back to the C++ defaults.
- Fix the stale "Fifteen float4 groups" comment (it is 24).

**Files** — `WaterTunables.h`, `BackyardScene.cpp`, `BackyardScene.json`,
`FluidSimulation.cpp` (layout parsing).

**Acceptance** — editing one JSON value changes the run (show the example). Setting `cellSize` to
0.06 rebuilds 150×33×75 automatically and the still surface stays within ±3 mm of the authored
plane.

**Exit** — the "nothing hardcoded" requirement is measurably satisfied for the water; every later
stage can tune without a rebuild.

#### Stage 4 — W-11 (done)

**My earlier "BLOCKED" note in this section was wrong, and the correction matters.** I had concluded
that a 107-field `WaterTunables` broke `DayScene.cpp`'s glaze instantiation and that the struct
needed splitting. That was a bad diagnosis from a confounded experiment: the failing build had
*several* changes applied at once, and the culprit was not the field count.

**What actually happened.** Field count was never the problem. Adding one probe field (105) built
clean; adding all three real fields (107) built clean. The build only failed when **glaze reached
`DayScene.cpp` through a header** — `WaterTunables.h` or `SceneDescriptor.h` — where MSVC dies in
`glaze/util/parse.hpp` (`C3878`). Keeping glaze out of those headers fixes it, with no struct split
needed. The lesson is the same one this project keeps re-learning: isolate one variable per
experiment.

**What shipped**

1. **Three solver literals promoted to tunables.** `alphaCompression` (was a `FluidSettings` literal
   0.5), `maxSubstepDt` (was 1/120) and `volumeCheckInterval` (was a hardcoded 15 inside
   `FluidSimulation` with no setter at all) are now `WaterTunables` fields, wired into
   `MakeFluidSettings` and pushed live every frame in `OnUpdate` via two new setters
   (`SetAlphaCompression`, `SetVolumeCheckInterval`). Four GUI sliders added.
2. **`Scenes/BackyardWater.json`** — the whole tunable surface (101 settable keys) authored in JSON.
   Loaded by a **dedicated leaf translation unit**, [BackyardWaterJson.cpp](../../T850/DayScene/BackyardWaterJson.cpp),
   which is the only place glaze meets `WaterTunables`. That file owns the explicit
   `glz::meta<WaterTunables>`, so glaze never reaches `DayScene.cpp`.
3. Stale "Fifteen float4 groups" comment corrected to 24.

**Six keys are deliberately not settable, each documented in the meta**

| Key | Why |
|---|---|
| `gridWidth` / `gridHeight` / `gridDepth` | derived from `cellSize` + the pool layout; the scene writes them back |
| `waterPlaneY` | owned by `backyard_layout.json` |
| `freeboard` | owned by the same layout; `FluidSimulation` overwrites it, so a JSON value would silently do nothing |
| `floorTextureBound` | runtime state the scene sets when the floor texture binds |

**Deviation from the catalogue: the file is `Scenes/BackyardWater.json`, not a `"water"` object inside
`BackyardScene.json`.** Reason: the scene descriptor's parse is strict and owns that file's top-level
key set, so teaching it a `"water"` key means putting glaze (or a `glz::raw_json` member) in
`SceneDescriptor.h` — which is exactly what breaks `DayScene.cpp`. A separate file keeps both
properties. Editing it is one JSON edit, which is what the acceptance asks for.

**Strictness: glaze's own unknown-key check cannot be used here.** `glz::opts{.error_on_unknown_keys
= true}` needs a compile-time perfect hash, and this glaze version's seed search fails at 101 keys
(`json/read.hpp(1892)`: `static_assert(bool(hash_info<T>.type))`). Confirmed by GLM: no knob exists.
So the read is permissive and the keys are validated by hand against
`glz::reflect<WaterTunables>::keys` — a typo is still a hard error that names the key, which is the
property that matters (Qwen's objection to a permissive read was exactly this, and the manual check
answers it).

**Measured**

| Check | Result |
|---|---|
| Shipped file loads | `19 of 101 keys set, the rest keep their C++ defaults`, 0 errors |
| **One JSON edit changes the run** | `pressureIterations` 60 → 20: log reads `20 pressure iterations`, and the `[columns]` surface probe changes (`-3 -3 -2 …` → `-1 -0 +0 …`) |
| **Unknown key is a hard error** | injected `sorOmegaTypo` → `Unknown water key 'sorOmegaTypo' … Known keys are listed in the glz::meta`, then `Startup/runtime failure: … invalid water tunables file`, process exit code **1** |
| Missing file falls back | renamed away → `No water tunables file … using the C++ defaults`, 60 iterations, 0 errors |
| **Full key round-trip** | generated a file with all **101** keys at their C++ defaults → `101 of 101 keys set`, 0 errors |
| `--backyard-selftest` | PASS on D3D12 and Vulkan |
| `--fluid-selftest` (scene 7) | PASS on D3D12 and Vulkan |
| Scenes 0/1/6/7 × 5 APIs | **0 errors in all 20 combinations** |

**Note for later stages:** `BackyardSelfTest` builds its settings from `WaterTunables{}` defaults, not
from the scene's JSON. That is deliberate — the gates must not change when the scene file is tuned —
but it means a JSON edit is not visible in the self-test numbers, only in a scene run.

**Recommendation** — do route 1 as a dedicated stage (call it **Stage 4a, "split the water
tunables"**), then Stage 4 proper becomes trivial: six small metas, each with `error_on_unknown_keys
= true` working normally, and one JSON object per group. Route 2 is a fallback if the split proves
too invasive.

**What is already proven and can be reused** (reverted, not committed, because it does not build):
the three `WaterTunables` fields, the two `FluidSimulation` setters, the `MakeFluidSettings`
wiring, the `OnUpdate` push and the four GUI sliders were all written and are correct — they only
need the struct split to land first.

---

### Stage 4a — House roof (W-24)

**Scope** — flip the roof-slab and seam rotation sign in `build_house()`, add the two gable walls,
regenerate.

**Files** — `T850/scripts/blender/build_backyard.py` only.

**Acceptance** — remaining-work W-24.

**Exit** — pitched roof with the ridge highest; layout JSON unchanged.

---

### Stage 4b — Textured materials (W-23)

**Scope** — CC0 textures (ambientCG) with normal maps on house, walls, ground, patio, pool shell,
coping and pergola; metric UVs; embedded in the generated GLBs.

**Files** — new `T850/scripts/textures/fetch_backyard_textures.py`, `build_backyard.py`; no engine
code. If an engine change turns out to be necessary (e.g. missing mips), stop and report it rather
than widening the stage.

**Acceptance** — remaining-work W-23.

**Exit** — every non-water surface textured at a believable scale; five APIs clean.

---

### Stage 4c — Spawn more balls (W-22)

**Scope** — body list in `FluidSimulation`, body index in the wall mask, `ObjectConstants` as
header + per-body velocity (cap 8), sphere–sphere contact, spawn/clear GUI and JSON tunables.

**Files** — `FluidSimulation.h/.cpp`, `CS_FluidGradient3D.hlsl`, `CS_FluidObstacleVelocity3D.hlsl`,
`compute_kernels.json`, `BackyardScene.h/.cpp`, `WaterTunables.h`, `BackyardWaterJson.cpp`,
`Scenes/BackyardWater.json`.

**Acceptance** — remaining-work W-22. The default run (no spawned balls) must reproduce every
self-test number exactly.

**Exit** — up to 8 balls at once, all landing in the pool, floating or sinking by their density.

---

### Stage 4d — Per-ball PBR materials (W-25)

**Scope** — a data-driven palette of 32 CC0 PBR sets; each spawned ball (and the scripted ball)
takes a different one. Per-instance base colour, normal and packed metallic-roughness maps; ball
GLB gains UVs and tangents; a fetch/pack script produces 512² runtime textures; gate 10 proves the
palette and the assignment; a frame-dump probe proves the materials differ on screen.

**Files** — `Framework/Descriptors.h` (new `ShaderKey::INSTANCE_MATERIAL_MAPS` bit),
`Framework/src/scene/PrimitiveInstance.cpp` (`SetGlobalKey` merge), `Framework/src/scene/RenderMesh.cpp`
(instance-slot fallbacks for slots 0 and 6, normal slot 3 preferred when the bit is set, `finalKey`
propagation), `scripts/models/build_ball.py` (UVs, tangents, factors 1.0),
`scripts/textures/fetch_ball_materials.py` (new), `Scenes/BackyardBallMaterials.json` (new),
`DayScene/BackyardScene.h/.cpp` (palette load, lazy texture creation, per-ball assignment),
`DayScene/BackyardSelfTest.cpp` (gate 10), `scripts/validation/probe_ball_materials.py` (new),
`.gitignore` (`Assets/Textures/Ball/`), docs.

**Acceptance** — see remaining-work W-25. Additionally: gates 1–9 unchanged, self-tests PASS on
D3D12 and Vulkan, scene 7 (and scenes 0/1/6) 0 `[ERROR]` lines on all five APIs, and the same-session
fps delta reported for 0 / 7 / 32 balls.

**Risks** — the material factors are shared per subset, so every ball must be map-driven (any ball
without a map falls back to a flat matte-metal look, which is why the fetch step is mandatory).
Shader-permutation count grows by the ball variants only.

**Exit** — 32 balls spawn with 32 visibly different materials; `BackyardBallMaterials.json` lists
them; a missing texture file logs one warning naming the fetch script and does not abort the scene.

**Outcome** — done in `d5cd0c71`; the files actually touched are `PrimitiveBase.h`,
`PrimitiveInstance.h/.cpp`, `RenderMesh.cpp`, `build_ball.py`, `BackyardWaterJson.h/.cpp` (palette
loader, so no new build registration) and `BackyardScene.h/.cpp`. `Descriptors.h` is untouched.
See section 4, "Stage 4d, part 2".

---

### Stage 5a — 32-bit storage for α, pressure, divergence (W-02)

**Part 1 is done (`55974492`).** `ComputeStorageFormat::R32Float` exists; the registry parses
`r32float`, the SPIR-V reflection maps `SpvImageFormatR32f`, and each of the five backends resolves
a storage format in **one helper** instead of a per-site ternary. The binding checks now also compare
a 3D volume's texel format with the shader's declared storage format on D3D12 and Vulkan; that
mismatch was silent garbage before (undefined behaviour on Vulkan with no validation layers). The
compute self-test runs the same 3D workload as RGBA16F **and** R32F, and the R32F kernels write
`value + 1/3` with a `1e-4` tolerance, which fp16 cannot hold, so a backend that quietly stores 16-bit
fails: PASS on D3D12, Vulkan and D3D11 with `mismatches=0, visited=3927` on the 33×17×7 case.

**Part 2 is done** (section 4, "Stage 5a — W-02"). It had been held back because three calibrated
gates moved when α, pressure and divergence switched; the measurements below are the other agent's,
and section 4 explains each one. None was solver physics, and no limit was relaxed to pass:

| Gate | RGBA16F | R32F, as first measured | Cause | R32F now |
|---|---|---|---|---|
| early isotropy ("X vs Z", +0.30 s) | 10.7 mm | 29.2 mm | probe 9 cm off the impact in Z | Z mirror 0.5 mm (limit now 3 mm) |
| gate 7 `ring-far` | −1.2 mm | −17.1 mm | trapped air read as missing water | −4.9 mm (limit 15 mm) |
| gate 5 surface-texture Y median | 2.4 mm | 0.8 mm | the 1 mm limit leaned on fp16 noise | 0.7 mm (limit now 0.25 mm; the bug reads 0) |
| still-pool loss over 2 s | 0.693 % | 0.001 % | fp16 rounding | 0.001 % (limit now 0.05 %, was 0.80 %) |

**Original scope** — add `R32Float` to `ComputeStorageFormat`, the registry parser, the reflection map,
and every backend that maps or validates formats. `CreateVolume` takes a format; α, pressure and
divergence become R32F; velocity stays RGBA16F. Kernels that write them switch to
`RWTexture3D<float>` with `[[spv::format_r32f]]`; readers to `Texture3D<float>`. The clear kernel
needs an R32F permutation (it clears both kinds). Extend `ComputeSelfTest` with an R32F round
trip.

**Files** — `BaseDriver.h`, `ComputeKernelRegistry.cpp`, `ComputeReflection.cpp`,
`D3D11/D3D12/Vulkan/GLCompute.cpp`, `WebGPUDriver.cpp`, `RenderGraph.cpp`, `FluidSimulation.cpp`,
`compute_kernels.json`, all α/pressure/divergence kernels, `ComputeSelfTest.cpp`. Keep the CPU
output of `ReadVolumeFraction` (one float per voxel) unchanged: the self-test and
`FluidDebugRenderer` consume it.

**Acceptance** — compute self-test passes on D3D11/D3D12/Vulkan; fluid self-test passes. Report
the `VolumeCorrection` deficit before/after and surface rms at t ≈ 11 s.

**Exit** — 32-bit fields live on all compute backends. **Do not touch the transport scheme in
this stage.**

---

### Stage 5b — Conservative, bounded transport (W-03)

**Baseline measured 2026-10-31 at `74cdb7fc`** with `--backyard-mass-audit 60 --regressionFixedDt 0.0033
--dump-frame 3000` (scripted 0.25 m / 39.27 kg ball, 4.43 m/s impact), D3D12 and Vulkan agreeing to the
last digit because the run is deterministic:

| t | total (cells) | ref | deficit | bulk mean | bulk min | below 0.98 | interface width (mean / max / columns) |
|---|---|---|---|---|---|---|---|
| 0.21 s (before the drop) | 82 941 | 82 971 | **+30.2** | 0.9997 | 0.9991 | 0 of 76 304 | 0.00 / 0 / 0 |
| 0.61 s | 82 881 | 82 971 | +89.8 | 0.9995 | 0.8062 | 184 | 3.39 / 8 / 216 |
| 1.99 s | 82 946 | 82 971 | +24.8 | 0.9985 | 0.5798 | 1 229 | 2.51 / 13 / 3 013 |
| 3.97 s | 82 907 | 82 971 | +64.1 | 0.9977 | 0.5359 | 2 620 | 2.69 / 13 / 5 000 |
| **8.73 s (steady)** | **82 917** | 82 971 | **+53.8** | **0.9965** | 0.7502 | **4 056 of 76 276 (5.3 %)** | **3.49 / 13 / 5 000** |

The same audit with the shipped **120 sweeps** (scene 7, wind and ball on, D3D12; Vulkan agrees):

| t | total | ref | deficit | bulk mean | bulk min | below 0.98 | interface width (mean / max / columns) | div rms |
|---|---|---|---|---|---|---|---|---|
| 0.21 s | 82 966 | 82 971 | **+4.4** | **1.0000** | 0.9999 | **0 of 76 304** | 0.00 / 0 / 0 | 0.0000 |
| 8.13 s | 82 917 | 82 971 | +53.5 (all body) | 0.9969 | 0.7571 | 3 998 | 3.35 / 13 / 5 000 | 0.0313 |
| 8.33 s | 82 917 | 82 971 | +54.0 (all body) | 0.9968 | 0.7502 | 4 036 | 3.37 / 13 / 5 000 | 0.0318 |

So the **initialisation transient is gone** (30 → 4.4 cells, bulk exactly 1.0 at t = 0.21 s) and the
interface is a little sharper, but the **post-impact dilution is unchanged** — that part is the
transport's own clip under residual divergence during the splash, which is what the per-axis scheme
below has to fix.

The interface width is the number to watch for the transport itself: 3.49 cells on average with a
13-cell maximum, over all 5 000 columns of a pool whose surface should be 1–2 cells thick.

**Two measurement faults found and fixed before the transport work (2026-10-31).** (a)
`MeasureVolumeFraction` summed 106 304 float32 values in float, losing ~25 cells and inflating the
seed reference by the same amount; it now sums in `double`, and gate 1's honest still-pool loss is
0.013 % (was reported as 0.001 %). (b) The 30-cell early loss is **projection residual, not the
boundary and not upwind diffusion**: the per-cell diff shows −21.47 cells spread evenly over 48 112
cells with **zero** cells gaining, i.e. the `saturate()` clip — cells with net outflow lose α to
neighbours that are already full. The iteration sweep proves it (still pool, no ball, no wind):
deficit **+29.6 cells at 60 sweeps, +4.4 at 120, +0.1 at 240**, for D3D12 397 / 298 / 189 fps at
720p. So the transport conserves exactly *given a divergence-free field*, and W-03 has two levers:
the per-axis conservative dilation (no clip at all) and more sweeps once W-15 P2 makes them cheap.
The audit reports the divergence residual (`div rms`/`max`) and the saturated-cell count, so the
clip can be attributed in one line. **Also: compare the deficit against the body-adjusted target.**
At 8.73 s the ball floats with `submerged = 0.60`, so the correction's target is
`ref − 53.8 = 82 917` and total alpha sits exactly there: the "+53.8" is the displaced body volume,
not lost water.

**Sweeps raised to 120 on 2026-10-31** (`WaterTunables`, `Scenes/BackyardWater.json` and
`BackyardSelfTestOptions` together, so the gates validate the shipped setting). Same-session A/B at
720p with 0 balls: D3D12 **401.9 → 295.4 fps** (`scene.update` 1.53 → 2.45 ms), Vulkan
**391.6 → 274.2**; 30 balls 273.0 / 255.5. Gates improved rather than just passing: still-pool loss
0.013 % → **0.002 %**, mean offset −0.2 → **−0.0 mm**, `maxAbs` 0.3 → 0.1 mm. The float gates moved
toward their limits (`ring−far` −4.9 → −5.6 mm against 15, `covered min−ring` −15.9 → −17.3 mm
against 20) because the sharper projection draws a stronger meniscus; W-26 should recover that
margin.

**Acceptance** (unchanged from W-03) — deficit < 20 cells per 15 frames over 3000 frames, at rest
**and** after impact; mass drift ±0.05 %; surface rms ≤ 2.5 cm at t ≈ 11 s; bulk mean α ≥ 0.999 with
< 1 % of bulk cells below 0.98 before and 10 s after the impact; rings still render. Measured with
`--backyard-mass-audit`, not by eye.

---

### Stage 5b, attempt 1 — operator splitting was measured and rejected (2026-10-31)
**What was built.** `CS_FluidAlphaAdvectAxis3D.hlsl`: one axis per dispatch, three per substep with
the order alternating, every face flux a single number both cells use (exactly conservative) and a
donor/receiver limiter that caps each cell's outflow at its own α and its inflow at its headroom, so
α cannot leave [0, 1] and no `saturate()` is needed. Full host plumbing (axis in the constants'
`Iteration` slot, ping-pong between the two α volumes) and a JSON switch.

**What it measured** (same binary, one flag, deterministic, D3D12 = Vulkan, t ≈ 8.2 s after a
4.43 m/s impact):

| | deficit | bulk mean | below 0.98 | interface width | saturated cells |
|---|---|---|---|---|---|
| unsplit upwind (today) | +53.5 | 0.9969 | 3 998 | **3.35** | 47 636 |
| operator-split + limiter | +53.8 | 0.9950 | 4 777 | **10.67** | 343 |
| split, `alphaCompression` 1.0 | +47.4 | 0.9955 | 3 828 | **12.63** | 1 235 |

So the split path is **exactly as conservative** (deficit unchanged — it is the displaced body
volume) and **bounded** (343 cells at α ≥ 0.9999 rather than 47 636, i.e. nothing is being clipped at
1), but it is **three times more diffusive** and dilutes the bulk slightly more. Three sequential 1D
upwind passes per substep apply roughly three times the numerical diffusion of one unsplit 3D pass;
raising the compression term makes it worse, not better. It fails the acceptance on the metric that
matters and was reverted rather than shipped behind a switch.

**Transport sub-cycling, also measured.** Running the *existing* unsplit pass 1, 3 or 6 times per
substep (same projected velocity, dt divided, dispatches only — no extra pressure work) changed
nothing: interface 3.35 / 3.40 / 3.37 cells, bulk 0.9969 / 0.9967 / 0.9968, deficit +53.5 / +53.8 /
+53.5. The advection is not the diffusion source at this step size.

**What actually moves the metric: solver substeps.** Halving the substep length sharpens the surface
measurably, because the projection is then far more converged for the step it drives:

| `maxSubstepDt` | substeps at 180 fps | bulk mean | below 0.98 | interface width | div rms | D3D12 / Vulkan fps |
|---|---|---|---|---|---|---|
| 1/120 (shipped) | 1 | 0.9968 | 4 036 | 3.37 | 0.0318 | 295 / 274 |
| 1/360 | 3 | 0.9976 | 2 980 | 3.08 | 0.0095 | 111 / 58 |
| 1/720 | 6 | 0.9984 | 1 966 | **2.57** | 0.0038 | — |

That is the CFL/divergence lever, and it costs 3–6× the whole solver (each substep re-runs all 120
pressure sweeps), which is why it cannot be the fix.

**Conclusion — W-03 is re-scoped.** Mass is *not* the remaining problem: total α sits at the
body-adjusted reference to within 0.1 cells, and the correction is effectively idle. What the audit
calls "dilution" is air smeared into the bulk by the **first-order upwind flux**, i.e. a
distribution error, and no conservation or clipping change can touch it. The acceptance numbers
(bulk ≥ 0.999, interface 1–2 cells) need a **less diffusive flux**, which means interface
reconstruction. Two candidate designs, in order of expected value per line of code:

1. **Per-axis SLIC / Hirt–Nichols donor-acceptor flux** inside the existing unsplit kernel: decide
   per face whether the fluid sits against the face or at the far side from the two neighbour α
   values, then send `min(α_donor, cfl)` or `max(0, α_donor − (1 − cfl))` instead of `|u|·α_donor`.
   Cheap (a few loads), keeps one dispatch, and is the classic fix for exactly this smear. Needs a
   boundedness guard for the far-side case.
2. **Two-pass FCT on the same stencil**: pass 1 computes each cell's raw out/in sums into a scratch
   3D texture, pass 2 scales every face by `min(λ_donor, λ_in_receiver)`. Strictly conservative and
   bounded, but it changes only the clipping, not the diffusion, so on its own it will not move the
   acceptance numbers.

Do (1) first and measure with `--backyard-mass-audit` at t ≈ 8 s; keep (2) only if clipping shows up
again once the interface is sharp.

### Stage 5b, attempts 2 and 3 — a limited flux, not a better limiter (2026-10-31)

**Attempt 2 — SLIC / Hirt–Nichols donor-acceptor, rejected.** Replace the donated amount
`cfl * alpha_donor` with the geometric one — `min(alpha_donor, cfl)` when the fluid sits against the
face, `max(0, alpha_donor − (1 − cfl))` when it sits at the far side. Measured far worse: at
t ≈ 8.3 s the bulk fell to **0.9637** with **22 133** cells below 0.98 and the interface at **7.43**
cells (baseline 0.9968 / 4 036 / 3.37). Cause, visible in the audit's `min=0.5000`: the far-side
branch donates **nothing** whenever `cfl < 1 − alpha`, so every smeared cell freezes at its average
and the 0.5 band widens. Plain SLIC needs the fluid fraction to be geometrically known, not guessed
from two neighbours; guessing it stalls.

**Attempt 3 — van Leer / minmod limited face value, accepted.** Keep the single-flux conservative
form and replace only the value that gets advected:

```
d1 = a_donor - a_far,  d2 = a_receiver - a_donor
slope  = minmod(d1, d2)                       // 0 unless the three cells are monotone
a_face = clamp(a_donor + 0.5 * slope * (1 - cfl), 0, 1)
amount = min(cfl * a_face, a_donor)
```

Sharp front (1, 1, 0): slope 0, the full cell value advects, the front moves at flow speed. Smeared
front (1, 0.5, 0.25): slope negative, the reconstruction is *below* the cell average, less than the
average leaves and the profile steepens. Nothing can freeze because the formula is continuous in the
gradient. It is a bounded (minmod) and conservative (single face flux) scheme, and the existing
compression term stays as it was.

Measured on the same binary, deterministic, D3D12 = Vulkan:

| t ≈ 8.2 s after a 4.43 m/s impact | upwind (before) | SLIC (rejected) | **van Leer (now)** |
|---|---|---|---|
| deficit vs the *body-adjusted* target | +53.5 | +53.8 | **+53.8** (all body — transport loss ~0) |
| bulk mean | 0.9969 | 0.9637 | **0.9987** |
| cells below 0.98 | 3 998 | 22 133 | **852** (−79 %) |
| interface width (cells, per column) | 3.35 | 7.43 | **2.66** (−21 %) |
| cells at α ≥ 0.9999 | 47 636 | 42 115 | 51 708 |

All ten gates PASS on D3D12, Vulkan and D3D11, and every one that touches the surface improved:

| gate | before | after |
|---|---|---|
| boundedness (cells outside [0,1]) | 0 | **0** |
| isotropy mirror X / Z, +0.30 s | 1.50 / 0.72 mm | **0.01 / 0.00 mm** |
| isotropy mirror X / Z, +1.00 s | 1.14 / 0.28 mm | 0.82 / 0.28 mm |
| float `ring−far` | −5.6 mm | **−1.4…−2.1 mm** |
| float `covered min−ring` | −17.3 mm | **−13.8…−15.9 mm** |
| still pool mean / loss | −0.0 mm / 0.002 % | −0.0 mm / 0.002 % |
| mass drift | +0.008 % | +0.008 % |

Cost: **nothing measurable.** Same-session A/B on D3D12 at 720p with 0 balls: 284.6 fps before,
284.9 fps after (`scene.update` 2.632 → 2.604 ms). The three extra alpha loads per face are lost in
the noise of a 2.6 ms solver. Five APIs with 8 seeded balls: 0 errors; fluid self-test PASS on
D3D12 and Vulkan.

A compression sweep with the new flux confirms 0.5 remains the best setting (0.0 → interface 2.86 and
3 262 cells below 0.98; 0.75 → 2.96 / 2 732; 1.0 → 3.81 / 9 696), so no tunable changed.

**Acceptance status — met except two lines, both now marginal rather than wrong:**

| W-03 acceptance | result | status |
|---|---|---|
| deficit < 20 cells / 15 frames, at rest | +4.4 cells at t = 0.21 s | **met** |
| deficit after impact | total α sits on the body-adjusted target (the +53.8 is the displaced body) | **met** |
| mass drift ±0.05 % | +0.008 % | **met** |
| bulk mean α ≥ 0.999, before / 10 s after | 1.0000 / **0.9987** | short by 0.0003 after impact |
| < 1 % of bulk cells below 0.98 | 0 % / **1.1 %** | short after impact |
| interface 1–2 cells | 2.66 | short |
| rings still render, five APIs clean | 0 errors, float gate passes | **met** |

The three short lines all point at the same residue: the ~850 cells that remain diluted after the
splash. That is where W-07 and W-26 now take over — the next stage's displacement pass should stop
the footprint from deleting water in the first place, and removing W-26's trapped-air term once the
transport is sharper should recover the float margin.

**The original scope, superseded by attempts 1–3.** Replace the upwind + `saturate` clip with either
the Weymouth–Yue operator-split dilation scheme or a Zalesak-style flux limiter on the existing
unsplit form; keep the global correction as a safety net and log its deficit.

**Files** — `CS_FluidAlphaAdvect3D.hlsl` (+ possibly new per-axis kernels),
`compute_kernels.json`, `FluidSimulation.cpp`.

**Acceptance** — deficit < 20 cells per 15 frames over 3000 frames, at rest **and** after impact.
Self-test mass drift within ±0.05%. Surface rms at t ≈ 11 s ≤ 2.5 cm. Rings still render. Tighten
gate 3 of W-12 to the new threshold. Debug view "bulk water" mean α ≥ 0.999 with fewer than 1 % of
bulk cells below 0.98, before and 10 s after the impact.

**Exit** — mass loss is solved at the source, not patched by the correction.

---

### Stage 6a — Analytic body and cheap readback (W-05, W-04)

**Status: done** (`78d3f6f1`, `01f63e19` step 5, `3753a179` step 3). The exit criteria below are
met by a different design: the mask is restamped on the GPU (`CS_FluidStampBodies3D`) instead of
making the body analytic, and the correction's sums and deficit stay on the GPU
(`CS_FluidVolumeReduce3D`) instead of a 16-byte readback. The asynchronous readback is now in
`BaseDriver` (`RequestComputeReadback` / `ConsumeComputeReadback`, default `-1` / `false`, so the
other three backends keep their synchronous path), and the diagnostics buffer is created once,
cleared by the kernel itself through an `Iteration == 0xFFFFFFFF` sentinel. The original plan
follows for reference.

**Scope**
- **W-05** — the body becomes analytic in every kernel (`IsSolid` = static mask **or**
  `IsBodyCell`), so `UpdateWallMaskForBody` uploads the static mask only once at startup. The
  surface kernel must use the static mask only, or the surface rises over the submerged ball.
  Note the register pressure: `fluid_surface` already uses b1 for `GeometryConstants`, so the
  body constants need b2 there.
- **W-04** — one `CS_FluidReduce3D` pass produces α total, liquid-band headroom and liquid-band α
  into a small buffer; read back 16 bytes instead of 1.76 MB. Drop the "after" measurement
  outside debug. Persist the diagnostics buffer.

**Files** — every fluid kernel (`IsSolid`), `compute_kernels.json`, `FluidSimulation.{h,cpp}`,
new `CS_FluidReduce3D.hlsl`.

**Acceptance** — no "Fluid Wall Mask created" lines after startup; cavity depth ≥ 0.4 m,
submerged 0.60 at rest; self-test passes; frame-time max/p99 over 3000 frames before/after.

**Exit** — no per-substep mask upload, no full-volume readback every 15 frames.

---

### Stage 6b — Displace, don't delete; ball feels the water (W-07, W-06)

**Status: W-06 done** (`3753a179`); W-07 still open, attempt 1 rejected.

**Scope**
- **W-07** — a displacement kernel pushes α out of newly covered body cells into neighbours,
  preferring the body's velocity direction then upward, conserving the moved amount exactly.
  Attempt 1 (a gather, conservative up to receiver headroom) changed no global metric and failed
  gate 8 with a 0.034 m flicker against a 0.010 m limit, because a bobbing ball's footprint
  flickers across cell boundaries; the next design needs a local entry-rim probe first.
- **W-06** — done: `CS_FluidBodyLevel.hlsl` averages the surface over an annulus around the body
  (inner 1.05 r, outer 2 r + h) and `AdvanceOneSphere` floats on that level instead of the authored
  plane. The ball now settles oscillating around y = −0.05 … −0.08 m with `submerged` 0.54–0.63
  instead of being pinned. Optional drift and the `sphereHeaveDamping` retune are still open.

**Files** — new displacement kernel, `CS_FluidReduce3D.hlsl` (column average),
`FluidSimulation.cpp`, `WaterTunables.h`, `BackyardScene.cpp`.

**Acceptance** — deficit during the 0.3 s after impact drops by ≥ half vs baseline; impact rim
height increases; ball at rest submerged 0.60 ± 0.02; dropping again over running waves shows
`y` correlating with the local surface (show both series).

**Exit** — the entry rim is physical and the body is coupled both ways.

---

### Stage 7 — Solver cost (W-15)

**Scope** — measurement is done (W-15 table; the solver is 58–63 % of the frame). Implement the
engine-side findings P3 (D3D12 barrier batching), P4 (Vulkan descriptor-set cache), P5 (D3D12
per-dispatch CPU work), P7 (surface written in place) and P8 (unused template passes), one
commit each. P1 and P6 are done (`78d3f6f1`); P2 belongs to stage 5a. The W-15 profiling pass
shows the cost is now ≈ 127 dependent dispatches at ≈ 10 µs each, so P2 matters most and D3D12
barrier batching alone measured no gain.

**Files** — `D3D12Compute.cpp`, the Vulkan compute dispatch, `FluidSimulation.cpp`,
`BackyardScene_RenderGraph.json`. P3–P5 are engine-wide: also run `--compute-selftest` on all
APIs and a DayScene scene that uses compute post-processing.

**Acceptance** — `perf.ps1` before/after per item on D3D12 and Vulkan; all self-tests PASS; Stage 0
scene metrics unchanged. Note the profiler pitfall in W-15: solver GPU scopes are dropped.

**Exit** — the solver's cost is a known number, not an assumption.

---

### Stage 8 — Cleanup, record, platforms (W-14, W-16, W-17)

**Scope**
- **W-14** — deduplicate `FluidConstants` / `ObjectConstants` / the liquid threshold across the
  16 kernels. Check first whether the compute compile path resolves `#include`; if not, pass the
  threshold through constants and add a test that compares the cbuffer text of every fluid kernel.
- **W-16** — rewrite sections 6–8, 14 and 16 of the implementation record from section 2 of the
  catalogue and the `52490d7a` message; keep historical bugs, mark replaced fixes.
- **W-17** — run scene 7 and the fluid self-test on Android/Vulkan, Linux/Steam Deck and ARM64
  Windows; record results; file a task per failure.

**Acceptance** — build/self-test/scene unchanged after W-14; no statement in the record
contradicts the code; platform results recorded.

**Exit** — the branch is shippable and documented.

---

## 4. Stage log

Append measured results here per stage, so a cold session starts informed.

### Stage 0 — baseline (@ `5bc72eb1`)

Built and measured 2026-10-28, D3D12 and Vulkan, x64 Release, 1280×720, scene 7,
`--logLevel debug`, `--dumpSnapshot-seconds 20`. **0 `[ERROR]` lines in both scene runs.**

#### Confirmed baseline (D3D12), matching the catalogue

| Metric | Catalogue | Measured |
|---|---|---|
| Still pool surface rms (pre-impact, t=0.32 s) | 0.1–0.3 mm | **0.1 mm** (`min=-0.0023 max=-0.0015 mean=-0.0018 rms=0.0001`) |
| Mean speed pre-impact | ≈ 0.006 m/s | **0.0028 m/s** |
| Impact frame (t=0.57 s) | — | `min=-0.5702 max=+0.0756 rms=0.0377` |
| Surface rms at t≈11 s | ≈ 2.2 cm | **2.19 cm** (sample 51) |
| Hollow under the floating ball | ≈ −35 cm | **−0.341 m** at rest |
| Water over the steps at rest | ≤ +5 cm | **+4.1 cm** |
| Ball at rest | submerged 0.60 | **0.60** (`y=-0.074 vy=0.000 t=19.8`) |
| Mean speed at rest (t≈19.5 s) | 0.0035 m/s | **0.0026–0.0032 m/s** |
| Volume correction deficit | ≈ 300 cells every 15 frames | **215–355 cells, last 274, constant from t=0** |
| Alpha volume drift | −0.03 % | **+0.011 %** (see finding 3) |
| Fluid self-test D3D12 | PASS | **PASS** (`projection ratio 0.388` at 50 sweeps, `massConservation drift -0.00%`, `walls solidSpeedSum=0 maxWallPenetration=0`) |
| `sim/wall ratio` | 1.00 | **0.99–1.00** |

#### Findings that contradict the catalogue

1. **Vulkan fluid self-test FAILS.** `[FluidSelfTest] Step 109 failed on API=vulkan`,
   `FAIL: failures=1`. Root cause logged immediately before: `[Vulkan] AllocateDescriptorSets
   failed res=-1000069000 frame=1 cachedSets=0` — that HRESULT is `VK_ERROR_OUT_OF_POOL_MEMORY`.
   The 400-frame selftest exhausts the descriptor pool; every earlier gate
   (massConservation, projection, walls) passes identically on Vulkan. The catalogue's
   "PASS D3D12 and Vulkan" is wrong. Filed as **W-18**.
2. **The Vulkan *scene* is healthy.** Scene 7 ran 20 s with **0 `[ERROR]` lines**, ball at rest
   submerged 0.60, surface rms 2.79 cm. So this is a harness/pool-sizing defect, not a solver
   defect — but it means the Vulkan gate is currently untrustworthy.
3. **Alpha-volume drift is +0.011 %, not −0.03 %.** The catalogue figure is stale. Drift is
   measured over 600-frame windows (`sim/wall ratio = 1.00 (600 frames)`), which at this frame
   rate is ≈ 2 s, not ≈ 20 s — so it is sampled far more often than assumed.
4. **Correction headroom is 0 for the first corrections** (`t=0.12 s headroom=0`) while the
   deficit is already 355 cells, and headroom only rises to ≈ 3400 at t≈19.8 s. The correction
   cannot be putting water where it was lost; this corroborates W-03.
5. **D3D12 and Vulkan are not comparable at rest** (rms 0.0205 vs 0.0279). With real-time dt the
   two runs accumulate different sim time per substep. Cross-backend comparison needs fixed-step
   mode, which is only a tunable today, not CLI-exposed.

#### Baseline gaps (feed directly into Stage 1 / W-12)

These metrics are **not instrumentable today**, so no later stage can be checked on them:

| Missing metric | Why it matters | Stage that needs it |
|---|---|---|
| Wave propagation (front speed, amplitude vs radius) | The transport and storage stages change dispersion/dissipation; nothing measures it | 5a, 5b |
| Boundedness violations (α outside [0,1]) | The whole point of the conservative scheme | 5b |
| Surface rms **excluding the ball region** | Current rms is dominated by the −35 cm hollow, so it cannot detect solver flatness regressions | 2, 5b, 6b |
| Ball trajectory (impact time, rebound peak, settle time) | Body-coupling stages can converge to 0.60 while changing dynamics | 6a, 6b |
| Substep/CFL distribution (p50/p99, % at cap) | A perf regression can hide as fewer substeps and read as "faster" | 7 |
| Frame/GPU ms | Performance has no baseline | 7 |
| Per-column floor depth | Optics depth is a constant today | 3 |
| Deterministic fixed-step CLI switch | Needed for any repeatable A/B | 1 |

`--backyardNoBall` (needed for the still-pool gate) does not exist yet either; the pre-impact
sample works around it for now because the ball takes ≈ 0.45 s to reach the water.

### Stage 1a — W-18 Vulkan descriptor pool

**DONE.** Root cause: `BeginFrame` early-returns while a frame is open, and a headless loop never
closes it, so the pool was reset once and then accumulated. Fix recycles a *compute-owned* frame
at 6144 sets (75% of maxSets) with a `WaitForGPU()` guard. Vulkan self-test now `PASS`
(`meanSpeed=0.1341`, 3 recycles); Vulkan and D3D12 scenes unchanged, 0 errors.
See the Stage 1a section in §3 for the full measurement table.

### Stage 1b — W-12 gates

**DONE (gates 1, 2, 3, 6).** Measured on both APIs:

| Metric | D3D12 | Vulkan | Gate |
|---|---|---|---|
| Still-pool mean | −10.5 mm | −10.5 mm | ≤ 12 mm |
| Still-pool rms | 0.1 mm | 0.1 mm | ≤ 5 mm |
| Still-pool mean speed | 2.4 mm/s | 2.4 mm/s | ≤ 10 mm/s |
| Water lost in 2 s | 0.693 % | 0.694 % | ≤ 0.80 % |
| Isotropy mirror | 0.65 mm | 0.01 mm | ≤ 3 mm |
| Isotropy axis | 10.3 mm | 10.4 mm | ≤ 16 / 12 mm |
| Impact / arrival at 0.5 m | 0.39 s / +0.04 s | 0.39 s / +0.04 s | 0.01–0.45 s |
| Mass endpoint drift | +0.007 % | +0.006 % | ≤ 0.05 % |
| Mass worst drift | +0.052 % | +0.054 % | ≤ 0.75 % |

Key findings: the correction deficit is **not** constant (202 → 749 cells over 2 s at rest with no
body, repaying only ~174 per check) and the pool sinks 1.1 cm/s; X-vs-Z anisotropy of 10.3 mm is a
property of the operator-split transport, not a bug (*corrected in Stage 5a: an off-centre probe*).
See the Stage 1b section in §3.

### Stage 1c — gates 4, 5 and boundedness

**DONE.** Boundary face deviation 0.00018 m/s over 47 body cells; surface texture medians 4.5 mm
(X) / 2.2 mm (Y) with the extreme at x=56 for a ball dropped at x=+0.60 m; alpha violations 0.
Mutation test: reintroducing id.z made the across-Y median **exactly 0.0000 m** and the gate
failed with 3 failures; restoring it returned PASS. Thresholds calibrated to 1 mm because GLM's
suggested 5 mm would fail a correct kernel (measured medians are 4.5 and 2.2 mm).

### Stage 2 — W-01, W-08, W-13

Done. W-01: FLUID_SURFACE is now set only after `TryInitialize` succeeds (`SetWaterFluidFeature()`
in `RebuildFluid`), and cleared on teardown or when the solver is unavailable — GL and WebGPU go
from ~400 `GetShader miss` errors per 400 frames to **0**, and the water draws with the ordinary
material permutation. W-08: the open ceiling is a **setting** (`FluidSettings::openCeiling`,
default false, enabled from `WaterTunables` for the pool) because making it global broke the
engine's synthetic closed-box test (`velocity points into a wall face, 0.630859 m/s`). Only
pressure (Dirichlet `diag += 1`, not a theta-derived ghost when the row above has no alpha) and
gradient (the `IsSolid(b)` branch that zeroed the top face) needed changing — divergence never
read out of range here, and extrapolate's "solid" classification is what preserves the gradient's
value. New cbuffer field cost: struct 64 → 80 bytes and **every registry `constant_count` 16 → 20
at once**; without that all 16 compute pipelines fail silently. Gate 6 (heavy 3.0-density 2.5 m
drop, wet-top-row +Y face velocity): open `0.7939 m/s` → PASS, closed `0.0000 m/s` exactly → FAIL,
so the whole tunable → settings → cbuffer → shader path is mutation-proven. Catalogue acceptance
deviation: the top row legitimately fills to `alpha=1.000` and rise `+0.419 m` in *both*
configurations — a 3x-density ball into a 1.56 m pool overflows it — so the gate asserts venting
velocity, not top-row water content. W-13: `CS_FluidSphere3D.hlsl`, `InjectSphere`,
`m_removedBuffer`, `m_removedColumns`, `BuildSpreadConstants`, the `fluid_sphere` registry entry,
its pipeline, and the dead `FluidSettings` fields (`pressureScale`, `initialFill`,
`wetThreshold`) and `FluidSimulation::Reset` are gone; 26 → 25 kernels. All six gates plus gate 6
PASS on both APIs with Stage 1c numbers unchanged; `--fluid-selftest` PASS on both; five backends
0 errors on scene 7.

### Review of stages 0–2 (2026-10-28) — fixes applied by the reviewer

Re-run independently: all gates PASS on D3D12 and Vulkan, GL/WebGPU 0 errors. The reviewer
committed the changes below directly, so **pull `backyard_scene` (at or after `01992011`) before Stage 3**:

1. `05517b74` — the gradient kernel used an α-derived θ (≈ 0.5) for the open-ceiling face while
   the pressure kernel solves it with θ = 1, doubling the pressure step there. Gradient now uses
   ghost pressure 0. Gate 6 top-face |v| max **0.7939 → 0.1478 m/s** (still ≫ 0.01 threshold).
   Correction to the Stage 2 note above: the ball does **not** overflow the pool (0.065 m³ over
   40.5 m² = 1.6 mm); the +0.419 m is a local splash crown. Freeboard stays 0.42 m; expose it in W-11.
2. `fde8c70b` — W-19, the funnel around the floating ball. Covered surface columns are inpainted
   from the surrounding free surface; new gate 7. Before/after: covered texels −33.8 → −0.3 cm
   relative to the ring, ring −2.27 → −0.61 cm (D3D12) / −0.81 cm (Vulkan) relative to the far
   field. The scene's `[surface]`/`[columns]` lines now read the rendered texture, so the "Hollow
   under the floating ball ≈ −35 cm" row in the Stage 0 table no longer applies and the "surface rms
   excluding the ball region" gap is closed by gate 7.

3. `5c309572` — flicker follow-up to W-19: the first W-19 kernel used an α ≥ 0.5
   test to decide "body here", which flipped while the ball bobbed — 0.44 m frame-to-frame jumps next
   to the ball. Body detection is now mask-only with a continuous blend; new gate 8 (frame-to-frame
   jerk near the settling ball, limit 1 cm) measures 0.0066 m and fails on the old kernel.
4. `d38d9ade` — fluid debug view (tooling, no solver change): ImGui "Debug view" overlays for the
   displaced mesh wireframe, solver surface grid, liquid/partial/solid voxels, a velocity slice and
   the grid bounds. Option table in remaining-work section 4.5. Costs nothing while off.
5. `dec9d153` — W-11 item 3: the grid follows one cubic cell size (`FluidSimulation::DeriveGrid`); width,
   depth and cell-size sliders are linked and rebuild on release; `--backyard-cell-size <m>` runs
   the self-test on another grid. Default grid unchanged (100×22×50, all gates PASS).
6. `f7d831e9` — W-15 measured: the solver is 58 % (D3D12) / 63 % (Vulkan) of the frame; D3D12 is
   GPU-bound in it, Vulkan CPU-bound. Fixed the per-substep surface work and two log-only GPU
   stalls: 720p D3D12 191 → 219 fps, Vulkan 298 → 313 fps, results unchanged. Findings P1–P9 with
   expected gains are in W-15; frame-rate A/B script `scripts\validation\perf.ps1`.
7. `0fde8e10` — the debug view's voxel layers crashed D3D12: dynamic vertex buffers stream through
   a 16 MB per-frame ring, and "partially filled cells" drew the whole diluted pool (≈ 81k boxes,
   15.6 MB). Layers are now capped (8000 boxes, evenly strided), partial cells are interface-only,
   and a new "bulk water" line reports the dilution (see the second lead below).
8. `01992011` — debug view: velocity arrows for the whole water volume (speed-coloured, minimum
   speed filter, auto lattice step, 15 000-arrow cap). At rest ≈ 56k of 86k liquid cells still move
   faster than 5 mm/s.

Any change to the debug renderer must keep every dynamic upload bounded: test with all layers on
at 1440p on D3D12 and confirm 0 `Ring buffer overflow` lines.

**Lead for Stage 5b (W-03): the still-pool sink depends on where the waterline falls in a cell.**
Running the still-pool gate at several cell sizes (2 s, D3D12):

| Cell | Waterline cell fill = frac(1.56 m / h) | Mean at 2 s |
|---|---|---|
| 0.09 | 0.33 | −10.5 mm, still sinking |
| 0.06 | 0.00 | −3.0 mm, steady from 0.2 s |
| 0.075 | 0.80 | −0.4 mm, steady |
| 0.1216 | 0.83 | −0.4 mm, steady |

Only the grid whose still-water cell is **less than half full** sinks. A cell with α < 0.5 is AIR
to the pressure solve, so its water has no pressure support. Hypothesis, not proven: confirm it
first (e.g. move the authored water plane by a fraction of a cell at 0.09 m) before designing
the W-03 fix around it. The default grid is not changed to hide it.

**Second lead for Stage 5b: the bulk water is diluted.** The debug view's "bulk water" line (liquid
cells with no air neighbour, which should stay at α = 1) reads mean 0.995 before the impact and
**0.96 mean / 0.89 min with ≈ 100 % of bulk cells below 0.98** afterwards, on both APIs, and does
not recover. Consistent with the `saturate` clip turning residual divergence into one-way loss,
which the volume correction then refills in the bulk instead of at the surface. Details and the
new acceptance line are in W-03.

The backyard self-test now has **8 gates**; the no-ball flag is `--backyard-no-ball`. W-20 is not a
bug: `config.json` is read only with `--config`, so **always pass `--scene 7`** and check the log
contains `[Backyard]` lines.

### Stage 3 — W-09, W-10

W-09 done (3a): per-column floor depth, guarded refraction, blended Fresnel. W-10 done (3b): a
`WaterDepth` target and a "Water Depth" pass drawing the water with `FORWARD_PASS` (a forward-only
subset can never draw in RADIAL_DEPTH/GBUFFER/SHADOW_MAP). Measured: the depth dump holds 121,350
pixels confined to the pool; cost +0.179 ms/frame (~3.2%). Remaining: nothing consumes the depth
yet — DOF is force-disabled in this scene and the CoC target dumps all-zero, so the consumer could
not be verified and was deliberately not shipped.

### Review of Stage 3 (2026-10-29) — by the reviewer

Re-run independently at `cb80e299`: `--backyard-selftest` PASS on D3D12 and Vulkan; scene 7 0 errors
on all five APIs; floor texture logs depth 0.300…1.560 m.

1. **W-09 accepted.** Checked: `MaxPrimitiveTextures` 24 → 28 does not disturb skinning (bones at
   t24) or lightmaps (t25) — they bind outside the `Textures[]` array, and `RenderQuad` skips
   unnamed slots; `SceneIsNearerAt` derives the depth direction, which is correct under the
   engine's reverse-Z (depth clears to 0); the redeclared `fluidCellSize` is in its own scope.
2. `706531f1` — **W-10 redesigned.** The "Water Depth" pass duplicated `Deferred:DEPTH` (see the
   correction under 3b). Pass, target and the `mesh_indices: [5]` check removed; CoC (HLSL, GLSL,
   WGSL) now takes the nearer of slots 0 and 1. All three graphs that run CoC bind slot 1 — WebGPU
   rejects a declared-but-unbound texture and Vulkan's dummy is white, so "leave it unbound" is not
   an option. With DOF on: CoC-near changes in 30,870 texels exactly over the pool; DayScene and
   Minecraft (DOF on by default) 0 errors on all five APIs.
3. **W-21 found** (new task, Stage 3c): `--fluid-selftest` under `--scene 7` fails on Vulkan every
   time (mass drift −18 % … −100 %); under scenes 0, 1 and 6 it passes. Reproduced with Stage 3
   reverted, so it predates this stage. Remaining-work 4.2 now runs the fluid self-test with
   `--scene 0`.

**Lesson for every later stage:** before adding a render pass, dump what the existing targets
already hold. A forward pass that writes depth into its own target is a free depth buffer.

### Stage 3c — W-21

Done. **Root cause: uninitialised GPU volume memory, not frame ownership.**

The Stage 3 review's three diagnostics pointed at per-frame Vulkan state, and both consulting
agents ranked "the scene left a frame open" first. Both were wrong, and the diagnostics are what
showed it:

1. **Debug log, scene 7, Vulkan (failing):** no `Recycling the compute-owned frame` line anywhere —
   the descriptor-pool recycle never fires, so pool exhaustion is out. A temporary
   `RecycleOverflowingComputeFrame` diagnostic that logs when a compute dispatch runs inside a
   renderer-opened frame also **never fired**, so every dispatch was inside a compute-owned frame.
   Frame ownership is therefore not the cause either.
2. **Drain the scene's frame before the self-test** (`CompleteFrame(SubmitNoPresent)` +
   `WaitForGPU()` in `App.cpp`): **3 FAIL / 2 PASS in 5 runs**. Inconclusive, and it exposed the
   key fact the catalogue's table had hidden — **the failure is intermittent**, not 8/8. Two
   discrete outcomes: PASS at −0.00 % drift, or total loss (`7168 → 6`, −99.92 %).
3. **The decisive observation:** `seed` reads back perfectly (8192/8192 samples, `meanX=+1.0`) and
   the *first* step batch then destroys the field, while `--backyard-selftest` (which calls
   `ResetToRest()` before stepping) always passed — and the Backyard self-test's own comment
   already documented the reason: *"Seeding alpha alone leaves freshly created storage textures
   holding whatever was in GPU memory"*.

**The fix.** `FluidSimulation::TryInitialize` now calls `ResetToRest(driver)` once the solver is
ready, so every caller starts from a defined state: velocity, pressure, divergence and both alpha
volumes cleared by `CS_FluidClear3D`. Under scene 0/1/6 the allocator happens to hand back zeroed
memory so nothing showed; after the Backyard solver has created and seeded its own 100×22×50
volumes, the allocator hands back *its* contents, and a caller that only seeds alpha steps from
garbage momentum — hence divergence ×540 after one pressure iteration.

Fixed in the solver, **not** in the harness: any caller that creates a solver and steps it must get
a defined initial state. The temporary `App.cpp` drain and the driver diagnostic are reverted.

**Measured.**

| Configuration | Runs | Result |
|---|---|---|
| scene 7, Vulkan, before | 10 | 3 PASS / 7 FAIL; failures at −99.92 % or −18.21 % |
| scene 7, Vulkan, after | 6 | **6 PASS**, drift −0.00 % |
| scene 7, Vulkan, after, with the harness drain still in | 6 | 6 PASS (so the fix is not the drain) |
| scene 7, Vulkan, after, drain reverted | 6 | 6 PASS |
| scenes 0, 1, 6, 7 × Vulkan and D3D12, after | 8 | **8 PASS**, `meanSpeed=0.1086` (Vulkan) / `0.1083` (D3D12) |

Also verified: `--backyard-selftest` PASS on D3D12 and Vulkan with numbers identical to the Stage 2
baseline; scenes 0, 1, 6, 7 on D3D12, Vulkan, D3D11, GL and WebGPU → **0 errors in all 20
combinations**. Build needed a PCH delete (`Lib\VStuff\Framework\Release\x64\Framework.pch`) after
the headers changed — the documented C2011/C2375 trap, and this time it produced a *stale binary
that silently kept the old behaviour*, so the fix looked 50/50 until the rebuild was clean.

**Lesson for the catalogue.** An intermittent failure with two discrete outcomes is the signature of
reading uninitialised memory, not of a deterministic state bug. The earlier table's "8/8 FAIL" was a
sampling artefact.

### Stage 4 — W-11

Done. Three solver literals promoted (`alphaCompression` 0.5, `maxSubstepDt` 1/120, and the
volume-check interval 15 which had no setter at all), wired through `MakeFluidSettings`, pushed live
in `OnUpdate`, four GUI sliders. The tunable surface is authored in `Scenes/BackyardWater.json` and
loaded by a dedicated leaf TU (`BackyardWaterJson.cpp`) that owns the `glz::meta<WaterTunables>` —
glaze must not reach `DayScene.cpp` through a header, which is the actual MSVC limit. Six keys are
deliberately not settable (grid dims, waterPlaneY, freeboard, floorTextureBound), each documented in
the meta. Strictness is hand-validated against `glz::reflect::keys` because glaze's perfect hash
fails at 101 keys. Measured: shipped file sets 19/101 keys; `pressureIterations` 60 → 20 changes the
log line and the surface probe; an injected typo errors with the key name and exit code 1; the
missing-file path falls back to defaults; all 101 keys round-trip (`101 of 101 keys set`). Gates PASS
on both APIs and all 20 scene/API combinations log 0 errors. My earlier "blocked, field count"
diagnosis in this document was wrong and is corrected in the section above.

### Review of Stage 3c and Stage 4 (2026-10-29) — by the reviewer

1. **Stage 3c accepted.** The diagnosis (an intermittent failure with two discrete outcomes means
   uninitialised memory) and the fix in the solver rather than the harness are right.
2. **Stage 4 accepted**, including the separate `Scenes/BackyardWater.json` and the hand-rolled
   key validation. Checked that the 19 shipped values equal the C++ defaults and that the three
   promoted values equal the old literals, so the run is unchanged.
3. `399399be` — **Android build fixed.** `BackyardScene.cpp` calls `LoadBackyardWaterTunables`,
   defined only in `BackyardWaterJson.cpp`, which was missing from `cmake/AndroidBuild.cmake`. The
   registration validator does not cover Backyard files, so it still printed PASS. Also indented
   the three new GUI slider lines.
4. **Reported Vulkan slowdown: not from these stages.** HEAD measures D3D12 216 / Vulkan 176 fps, and
   Vulkan is 171–183 fps at every earlier commit tested, down to `f7d831e9`, which measured 313 on
   10-28. Environmental and still unexplained; the evidence and what was ruled out are in
   remaining-work W-15.

### Stage 4a — W-24

Done. Root cause was one sign, as the brief said: both roof slabs and all 26 standing seams used
`rot=(sign * angle, 0, 0)`. A positive X rotation lifts a point at +y, so each slab lifted its
**outer** edge and the roof was a V with the ridge cap floating over the valley. Now
`rot=(-sign * angle, 0, 0)` for both slabs and both seam sets, so the ridge-side edge rises.

Two gable prisms were added (`House_Gable_Left` / `House_Gable_Right`) because the corrected roof
exposes open triangles at `x = min_x` and `x = max_x` — the walls stop at the eave. Each is a closed
triangular prism (`from_pydata`, 6 verts, 5 faces, outward winding) with its outer face flush with
the wall face so the 0.4 m roof overhang covers its top edge. `from_pydata` rather than bpy.ops
because a triangle cannot come from the cube primitive.

**Measured.** The generator now prints the proof the acceptance asks for:

```
[house] House_Roof_Front world Z 3.152 .. 5.148 m (eave 3.2, ridge 5.1)
[house] House_Roof_Back  world Z 3.152 .. 5.148 m (eave 3.2, ridge 5.1)
```

Those are the slab's own 0.10 m thickness either side of the mid-plane, which spans exactly 3.20
(eave, with the 0.5 m overhang) to 5.10 (ridge). `Backyard_House.glb` went from **78 to 80 meshes**
(the two gables), `git diff backyard_layout.json` is **empty**, so the house extents and the pool
layout the solver reads are untouched. The frame-300 back-buffer dump shows a pitched roof with the
ridge highest at the centre and the eaves on the walls. Scene 7 logs 0 errors on D3D12, Vulkan,
D3D11, GL and WebGPU; both self-tests PASS on both APIs.

**Note for future asset runs:** `blender-launcher.exe` returns immediately and swallows console
output. Call `blender.exe` directly to see the `[house]` proof lines.

### Stage 4b — W-23

Done. Assets only — the engine already loaded glTF PBR textures, so nothing engine-side changed.

**Fetching.** New [fetch_backyard_textures.py](../../T850/scripts/textures/fetch_backyard_textures.py) with
a pinned table `{material: (ambientCG id, zip sha256)}`, downloading `_1K-JPG.zip` archives into the
uncommitted `T850/build/texture-cache/`, verifying each hash and extracting **Color, NormalGL,
Roughness and AmbientOcclusion when present**. NormalGL only: the archives also ship NormalDX, which
would invert every bump. Six surfaces: `Plaster001` (house walls), `CorrugatedSteel005` (roof),
`Concrete034` (patio), `Gravel043` (ground), `PavingStones150` (pool coping), `Plaster007` (yard wall).

Gotcha worth recording: **ambientCG answers 403 to clients with no User-Agent**, which is what
`urllib` sends by default. The script sets one. All six hashes are now pinned, so a changed upstream
file fails loudly instead of silently altering the look.

**Generator.** `material()` takes the texture entry and wires Image Texture → Base Color (through a
Mix/RGBA multiply tint where the scan is neutral grey), Image Texture → Roughness, and Image Texture →
Normal Map → Normal. `uv_world_box()` replaces `smart_project` for textured parts: per face, the
dominant world-normal axis picks the two world coordinates, divided by `tile_m`. That makes UVs
metric (a 1 m feature reads as 1 m on every box, whatever its size) — `smart_project`'s scale is
arbitrary per object and would tile differently on each box. Untextured parts keep `smart_project`.
Export now passes `export_tangents=True` and `export_image_format="JPEG"`; the water is exported with
`tangents=False` (no normal map, and tangents would only bloat its 41k-vertex mesh) and its UVs are
untouched — they are the solver mapping.

**Measured**

| Check | Result |
|---|---|
| `git diff backyard_layout.json` | **empty** — textures moved no geometry |
| GLB sizes | house 0.12 → **5.17 MB**, ground 5 KB → 5.13 MB, wall 6 KB → 3.07 MB, pool 24 KB → 1.80 MB (JPEGs embedded); water unchanged at 1.80 MB |
| glTF material check | `House_Stucco`: `baseColorFactor (1, 0.88, 0.74)` + baseColorTexture + normalTexture + metallicRoughnessTexture |
| KeyFlags | 77 of 128 material instances now read `baseColorMap=1 normalMap=1 tangents=1 metallicMap=1`; the other 51 are deliberately untextured (trim, glass, pergola) |
| Frame-300 dump | plaster, corrugated seams, concrete patio, gravel ground, paving coping all visible at believable scale |
| fps, same-session A/B, 3 runs × 1200 frames at 720p D3D12 | **187.5 → 177.2 fps (−10.3 fps, −5.5 %)** |
| Scenes 7, 1, 6 × 5 APIs | **15/15 zero errors** (GL and WebGPU decode the embedded JPEGs) |
| `--backyard-selftest`, `--fluid-selftest` | PASS on D3D12 and Vulkan |

**Known limitation:** occlusion maps are not wired (no `occlusionTexture` in the export). The
archives with AO provide one, but the exporter needs the "glTF Material Output" group; that is the
next step if ambient occlusion is wanted. Not hidden — reported.

**Note:** the house walls read grey-ish under the dusk lighting because the plaster scan is neutral;
the warm tint restores most of the sand colour but not all of it. A warmer plaster asset (e.g.
`PaintedPlaster017`) is the alternative if the owner prefers the reference photo's tone.

### Stage 4c — W-22

Done. The solver now holds a body list instead of one sphere, and the GUI has **Spawn ball** /
**Clear spawned balls** buttons.

**Design, as the catalogue specified.** Body *k* is stamped into the wall mask as `2u + k`; static
solids stay `1u`. Every existing mask reader only tests `!= 0`, so nothing else changed.
`ObjectConstants` (b1) became `uint BodyCount; uint3 pad; float4 BodyVelocity[8]` = **36 DWORDs**
(was 12), and both kernels now recover the body index with `mask - 2u` instead of testing a centre
and radius. The registry's `constant_count` for register b1 in `CS_FluidGradient3D` and
`CS_FluidObstacleVelocity3D` went 12 → 36 in the same commit — R2 again: with the struct grown and
the registry left at 12 the pipelines would fail to create silently. `kMaxBodies = 8` keeps the
gradient root signature at 62 of 64 DWORDs.

**Host.** `std::vector<FluidSphere> m_bodies` (always at least one, so `DroppedSphere()` stays valid);
`AddBody` / `RemoveBodiesFrom` (clamped so body 0, the scripted ball, can never be removed) /
`BodyCount` / `Bodies`. `AdvanceSphere` loops and then resolves sphere–sphere contacts — 28 pairs,
fixed `i < j` order, inverse-mass-weighted positional correction plus a normal impulse with the mean
restitution, two passes for chains. Stamping loops over every body and stamps `2u + k`; the
unchanged-footprint check now compares **each** body's cell AABB and the active count, because two
bodies moving in opposite directions can leave a union AABB unchanged. Substeps take the fastest
body; the volume correction sums every submerged body.

**Scene.** `m_ballPrimitive` is captured at asset load; each spawned ball shares it and gets its own
`PrimitiveInst`, welded to its body every frame. Placement comes from the solver's basin bounds (never
literals) with one cell of margin, radius and density drawn independently, the radius clamped to
≥ 1.2 × `cellSize`, a straight drop from `waterPlaneY + r + 0.5…2.0 m`, up to 32 rejection tries
against existing bodies. Eight new `WaterTunables` keys (`spawnMaxBalls`, `spawnRadiusMin/Max`,
`spawnDensityMin/Max`, `spawnHeightMin/Max`, `spawnSeed`) are in the `glz::meta` (key count 101 → 109)
and shipped in `BackyardScene`'s water JSON. `Reset simulation` clears the spawned balls. New test
hook `--backyard-spawn N` drops N balls at startup so the multi-body path can be exercised without
the GUI.

**New gate 9 — the acceptance GLM asked for.** Two bodies with *different* velocities, one step:

```
[BackyardSelfTest] multi-body  body0 cells=47 maskErrors=0 worst=0.00024 m/s |
                     body1 cells=21 worst=0.00015 m/s (mask 2 and 3)
```

That is the exact failure a single-ball run cannot see: a kernel still comparing `mask == 1u`, or an
off-by-one index handing one ball the other's velocity. PASS on D3D12 and Vulkan.

**Measured**

| Check | Result |
|---|---|
| Spawn 7 with the cap at 7 | 8 bodies, all positions inside the basin, radii 0.13–0.25 m, densities 0.36–1.54 | 
| `spawnSeed` reproducibility | seed 12345, two runs → byte-identical positions, radii, densities, masses |
| fps, same session, 1200 frames at 720p D3D12 | 0 extra **159.4** fps, 1 extra **152.7**, 7 extra **143.7** (−9.9 % for 7) |
| Scenes 0/1/6 and 7-with-2-spawned × 5 APIs | **20/20 zero errors** |
| Frame-300 dump | four spawned balls visible at different sizes and depths, each with its own ripple |
| `--backyard-selftest` (8 gates + gate 9) | PASS on D3D12 and Vulkan |

The fps delta with 7 balls is W-05's motivation: every footprint change re-uploads the whole mask.

**Note discovered while testing:** `T850/bin/x64/Release/Scenes` is a **junction** to
`T850/Assets/Scenes`, so the runtime reads the source tree directly. Editing either path edits the
same file — worth knowing before "syncing" a JSON twice.

**Design notes from the GLM/Qwen consultation (2026-10-29), to apply when the stage runs:**

* **The mask encoding is sound only if every reader is audited for equality, not truthiness.** Static
  solids stay `1u`, body `k` becomes `2u + k`. Any kernel that compares `mask == 1u` breaks
  (moving bodies would fail a "static wall" test); any kernel that *writes* the mask must preserve the
  encoding or bodies silently turn into static walls. Guard the lookup with `mask >= 2u + N` for
  stale masks after a body is removed — an out-of-bounds root-constant/SRV read is undefined on GPU.
* **A face between two body cells is ambiguous** (which body's velocity?) and never occurred with one
  body. It must be skipped as zero-flux: there is no fluid there.
* **Adjacent bodies create a thin fluid gap** with extreme pressure gradients — a resolution limit,
  not a logic bug. Spawn with a minimum gap of one cell rather than changing the solver.
* **Sphere–sphere contact:** 28 pairs, fixed `i < j` order, inverse-mass-weighted positional
  correction plus a normal impulse, 2–4 iterations for chains. Deterministic order and a PRNG seeded
  from `spawnSeed` are what make it reproducible; keep contact resolution entirely on the CPU.
* **Substeps:** max over bodies is correct, but the count jumps when a body enters or leaves. If that
  stutters, clamp it.
* **Per-substep order matters:** integrate bodies → resolve contacts → stamp the mask → upload →
  measure/correct volume → solve. Stamping after the pressure solve uses stale geometry; measuring
  before the stamp lags the correction by a substep.
* **The acceptance test must be multi-body.** Gate 7/8 passing with one ball does not exercise this.
  Spawn one nearly stationary and one fast ball: (1) the fast ball's footprint faces carry *its*
  velocity (no slip-through), (2) the stationary ball behaves exactly like the pre-change single-body
  path, (3) mask values around both read `2 + k`. Qwen adds: no sphere centre may violate the wall
  by more than one voxel over a long run.

### Water mirrored in Z (reviewer fix `8f222f76`, 2026-10-30)

**Symptom.** Spawned balls and their ripples/footprints were on different sides of the pool, as if
flipped on one axis.

**Cause.** The water mesh's UV `v` ran opposite to world Z. `build_water_surface()` authored
`v = j/nz`, and the Blender glTF exporter writes `V = 1 − v`, so the GLB had `v = 0` at z = −4.5 and
`v = 1` at z = −9.0 (checked by reading the file). The solver's surface texture has row 0 at
`basinMinZ` = −9.0. Every consumer that maps mesh UV to solver rows — vertex displacement in
`VS_Mesh`, the normal/foam/floor-depth lookups in `FS_Mesh`, the debug wireframe — drew the solver
mirrored about z = −6.75. The solver and the rendered balls use world coordinates and were right.
The scripted ball drops at z = −6.75, exactly on the mirror line, so the bug was invisible until
W-22 spawned balls off-centre. Because the debug wireframe reads the same UVs, it looked consistent
with the water and could not reveal it.

**Fix.** Author `v = 1 − j/nz` in the generator (so exported V grows with +Z); regenerate.
`BackyardScene::WaterUVMatchesSolver` checks the orientation when the water binds to the solver and
logs an error naming the generator for a mirrored mesh (proved to fire on the old GLB).

**Measured.** Seed 12345, 4 spawned balls, frame 600, D3D12: before, ball 2 (z = −8.49, near the
camera) had its ring drawn near z = −5.0 by the steps; after, every ring is centred on its ball.
Self-tests PASS on D3D12 and Vulkan (fluid meanSpeed 0.1083 / 0.1086, unchanged); scene 7 0 errors on
five APIs; `backyard_layout.json` unchanged. Visual side effect: the tiling normal-map drift now runs
the other way along Z in world space, because it is UV-driven; retune `normalDriftZ` /
`normalDrift2Z` only if it looks wrong against the wind.

### No ball cap (reviewer change `dc4f06e6`, 2026-10-30)

The owner asked for any number of balls. The 8-body cap came from D3D12 root constants (64 DWORDs
per root signature). Per-body velocities now reach `CS_FluidGradient3D` and
`CS_FluidObstacleVelocity3D` as `StructuredBuffer<float4> BodyVelocity` (t9), uploaded per dispatch
through a new engine feature: a `ReadOnlyBuffer` compute binding with inline data (D3D12 upload
ring as a root SRV, Vulkan CB ring, D3D11 immutable structured buffer). `ObjectConstants` is a
4-DWORD header. `kMaxBodies` and `spawnMaxBalls` are gone. Contacts keep the exact all-pairs loop up
to 32 bodies and use a deterministic uniform-grid broad phase above that. A crowded spawn stacks the
ball above whatever it would touch instead of failing. New **Spawn 10 balls** button.

Measured: seeded 4-ball frame 600 byte-identical to the previous build; 100 balls 0 errors on
D3D12, Vulkan and D3D11, all in the pool; self-tests unchanged (gate 9 included); scene 7 0 errors
on five APIs. fps at 720p, same session: D3D12 220 / 199 / 141 and Vulkan 315 / 300 / 222 for 0 / 7 /
100 balls. The slope is per-ball draws plus the whole-mask re-upload on footprint changes (W-05).

**Rule for later stages.** For small per-dispatch arrays (body lists, per-object parameters) use
the inline `ReadOnlyBuffer` binding, not a bigger root-constant block: D3D12 shares 64 DWORDs across
the whole root signature. Test spawn changes with `--backyard-spawn 100` as well as a few balls.

### Independent verification after the two review fixes (2026-10-30, local agent)

Re-checked both commits from the tip (`6064271b`) rather than trusting the write-ups above.

- **Build.** Green after deleting `Lib\VStuff\Framework\Release\x64\*.pch` (the inline-binding change
  touched `BaseDriver.h`). One transient `D8040` compiler crash on the retry; the second retry was
  green.
- **`8f222f76` (water mirrored in Z).** Read the regenerated `Backyard_Water.glb` directly: `v = 0`
  at engine z = −9.0 and `v = 1` at z = −4.5, which is the solver's row order. No
  "Water mesh UV is mirrored in Z" line at startup. The earlier measurement had already shown the
  *balls* were in the right place, so only the water could have been wrong.
- **`dc4f06e6` (no ball cap).** `--backyard-spawn 100` on D3D12, Vulkan and D3D11: 100
  `[Backyard] Spawned ball …` lines, 101 bodies, every ball inside the basin, 0 `[ERROR]` lines.
- **Gates.** `--fluid-selftest` and `--backyard-selftest` PASS on D3D12 and Vulkan with unchanged
  numbers, gate 9 included. Scenes 0/1/6 × five APIs and scene 7 × five APIs: 0 `[ERROR]` lines.

**New rules learned here.**

- **Check the shader before designing a texture path.** `METALLIC_MAP` samples a metallic-roughness
  texture (`metallic = PBRParams.x * .b`, `roughness = PBRParams.y * .g`), `GLOSS_MAP` reads `.r` and
  ignores the factor, and `OCCLUSION_MAP` is gated on a per-subset material flag — three facts that
  decide how Stage 4d has to be built.
- **A GLB written by hand may carry no UVs at all.** `Backyard_Ball.glb` has only `POSITION` and
  `NORMAL`, so a texture silently cannot bind; check `attributes` before assuming a mesh is
  texturable.

### Stage 4d, part 1 — the ball palette is in the cloud (2026-10-30)

The owner asked for the textures to live in Cloudflare R2 and for the cloud manifest to stay in
sync with the local side. What the buckets hold, measured today:

- `t850-textures`: 43 objects (root `manifest.json` + 42 textures, 481.7 MB).
- `t850-models`: 74 objects (root `manifest.json`, `runtime_assets.json` + 72 models).
- The **same** `manifest.json` bytes are uploaded to both buckets (one union manifest, 114 assets,
  each entry naming its bucket). There is no committed local copy of it; the committed
  `Assets/model-cloud-manifest.json` is the byte-identical twin of `runtime_assets.json`, which is
  the models-only subset the launchers read.
- The token in `C:\Users\camus\Documents\cloud.txt` is an account-scoped API token: bucket listing,
  object read, `PUT` and `DELETE` on `/accounts/{id}/r2/buckets/{bucket}/objects/{key}` all work.
  It is never copied into the repository. `web/cloudflare.local.json` stays absent, so the npm
  tooling keeps using `CLOUDFLARE_API_TOKEN`.

New tooling, both authoring-only:

- `scripts/textures/fetch_ball_materials.py` packs the 32 CC0 sets at 512² into
  `Assets/Textures/Ball/<id>/{Color.jpg, Normal.png, ORM.png}` (96 files, 16.78 MB) from pinned
  ambientCG archives. A corrupted archive aborts with a sha256 mismatch (negative-tested by
  flipping a byte in `Metal009_1K-JPG.zip`).
- `scripts/PushCloudTextures.ps1` is the first publish tool in the repo: dry run by default,
  `-Apply` to upload, `-Prune` opt-in. It treats the cloud manifest as the source of truth, aborts if
  the two bucket copies have drifted, changes only the entries for the scanned prefix, uploads
  objects before the manifest (and deletes before republishing the pruned manifest), verifies every
  upload by reading it back and comparing SHA-256, publishes to both buckets and re-verifies both,
  and adds `sha256` to **new** entries only (older entries stay size-only). A PowerShell JSON round
  trip of the current manifest is byte-identical, so publishing does not churn untouched entries;
  the only new top-level field is `manifestVersion`.

Measured run: 96 objects uploaded (16.78 MB), manifest 114 → **210 entries, 42 → 138 textures**,
`manifestVersion` 1, 110,459 bytes; both buckets verified identical; a re-run reports "already
current" and publishes nothing. `DownloadTextures.ps1` reports 138/138 ready, and deleting
`Ball/Marble016/ORM.png` made it re-download the file and verify the manifest's sha256.

**Rules learned here.**

- **Publish objects before the manifest, and verify the object rather than the status code.** The
  `ETag` returned to `Invoke-WebRequest` on a `PUT` is not reliable; reading the object back through
  the authenticated API and comparing SHA-256 is.
- **`r2.dev` propagates, it does not race.** A freshly stored key can take a minute or two to appear
  on the public hostname, so a per-object public `HEAD` immediately after upload is not a valid
  failure signal; verify through the API, then sample the public hostname at the end.
- **Never skip an upload on size alone.** New entries carry a `sha256`, so re-runs are genuinely
  idempotent; entries without one are compared by size and can only be forced with `-Force`.

### Stage 4d, part 2 — a random material on every ball (2026-10-30, reviewer, `d5cd0c71`)

**Asset.** `scripts/models/build_ball.py` now writes a spherified cube (16×16 quads per face, 1734
vertices, 3072 triangles) instead of a UV sphere. The balls never rotate and the camera looks down,
so a UV sphere's pinched pole would sit exactly where the viewer looks. Each face has a full 0..1 UV
square and the four side faces join seamlessly for tiling textures. The material declares
`baseColorTexture`, `normalTexture` and `metallicRoughnessTexture` as embedded 1×1 PNGs that
reproduce the old red rubber look, with every factor 1.0. Declaring the maps is the point: the glTF
loader then sets `DIFFUSE_MAP | NORMAL_MAP | METALLIC_MAP` and generates MikkTSpace tangents
(`GLTFMesh.cpp`, UV0 + normals present), so no tangent attribute and no key surgery are needed.
The JSON chunk is now space-padded as the glTF spec requires (it was NUL-padded; the engine
tolerated it, Python's `json` did not).

**Renderer.** `RenderMesh::Draw` bound material textures first and only fell back to the instance
(normal slot only), so a per-instance swap did nothing. `PrimitiveInst::InstanceMaterialMaps` (pushed
into `PrimitiveBase::m_instanceMaterialMaps` for one draw, then restored, like the textures) makes
instance slots 0, 3 and 6 win. It is a plain flag, not a `ShaderKey` bit, so it creates no
permutation and needs no precompile. Scenes that never set it are unchanged.

**Scene.** `LoadBackyardBallPalette` lives in `BackyardWaterJson.cpp` (the existing glaze leaf TU,
so no vcxproj/CMake/Android registration). Ids and map names must be plain names, because they
become path segments. Sets whose files are not on disk are dropped once at load with a message
naming `DownloadTextures.ps1`. A set's three textures are created on first use and destroyed in
`DestroyAssets`. The pick is a shuffle bag (every material once before a repeat) driven by its own
LCG seeded from the spawn seed, so `spawnSeed` still reproduces positions exactly. The scripted ball
also draws from the bag, and each spawn log line names its material.

**Verified.**

- `--backyard-spawn 32`, D3D12: 0 errors; 31 spawned + the scripted ball = 32 distinct materials;
  the frame dump shows chain mail, polished silver reflecting the sky, copper, marble, rock and cork,
  with no visible pole.
- `--backyard-spawn 100` on Vulkan and D3D11: 0 errors, all 32 materials used.
- Self-tests PASS on D3D12 and Vulkan; gate 9 is unchanged (`body0 cells=47 maskErrors=0
  worst=0.00024`). Scenes 7, 1 and 6 on five APIs: 0 errors. GL and WebGPU load the palette (the
  scripted ball wears it; there is no solver to spawn with). The full x64 solution, including
  T8ditor, builds.
- fps, D3D12 720p, same session: 100 balls with materials **140.6** against **147.2** with the
  placeholders (palette file hidden). The 600-frame windows overlap (132–148 against 131–148), and
  the recorded 100-ball baseline was 141. 0 balls: 215.5.

**Not done.** Gate 10 and `probe_ball_materials.py` from the plan. No per-ball AO (subset-gated),
no per-ball tint. A fresh clone without `DownloadTextures.ps1` shows the red placeholder balls and
logs `Ball palette: only 0 of 32 materials are on disk`.

**Rules learned here.**

- **Let the asset declare the maps and swap textures per instance; do not inject map bits.** The
  loader only builds a textured permutation, and tangents, for maps the material declares.
- **Material textures beat instance textures in `RenderMesh::Draw`.** A per-instance override needs
  the explicit opt-in.
- **A second RNG for cosmetic picks keeps seeded physics reproducible.**

### Pick and drag, PBR fixes, unattended runs (2026-10-30, reviewer)

**Wind** acts on the water only: `windX/Y/Z` feed the solver kernels' constants, the ball integrator
has no wind term, and the water applies no force back on a ball. Wind cannot move the balls.

**PBR fixes (`f0105518`, HLSL, GLSL and WGSL alike).**

- The deferred passes multiplied the sun's shadow-map term into every light, so point lights went
  dark inside the sun's shadow; it now gates directional light only.
- SSAO was multiplied into direct light; it now scales indirect (IBL/ambient) light only.
- `ShadowAccum` is `RGBA8` in every render graph: R = sun shadow, G = SSAO (it was their product
  in one `R8` channel). Dumps on all five APIs show R with hard 0 minima and G with soft minima.
- Generated tangents carry glTF handedness. glTF V runs down the image, so MikkTSpace fed raw
  glTF UVs returned the opposite sign, and normal-map bumps were inverted on meshes without
  `TANGENT` (the ball). The naive fallback got the same sign rule.

**Pick and drag (`f2501f8a`).** Hold **Ctrl**: the scene stops capturing the mouse (its
`AllowsMouseCapture` override), so the cursor is free even in the first-person camera. Ctrl + left
click on a ball holds it under the cursor; the wheel moves it nearer or farther; releasing the
button throws it with its last velocity. The cursor stays free while a ball is held. A click
without Ctrl is still the camera's. A held body (`FluidSphere::held`) skips gravity, buoyancy and
drag, and contacts treat it as infinitely heavy, so it shoves other balls.

**`--backyard-pick-test`** feeds a synthetic `InputManager` to the scene's own input path, so no OS
input is generated. Gates: a no-Ctrl click does not pick; Ctrl + click picks the ball under the
cursor; capture is freed; the dragged ball follows the cursor ray (0.003 m off) and pushes another
ball; release; re-grab; a final frame dump shows the ball held at a known pixel. Run it with
`scripts\validation\input_test.ps1` (`--unattended --regressionFixedDt 0.0033 --backyard-spawn 6
--backyard-pick-test`). PASS on D3D12, Vulkan and D3D11; GL and WebGPU SKIP (no solver). The D3D12
and Vulkan dumps show the held ball centred on the synthetic cursor.

**`--unattended` (`d74eb3a3`)** disables mouse capture and creates the window without activating
it. That exposed a latent bug: the D3D11 and D3D12 drivers took `GetActiveWindow()` instead of the
window they were given, which is null for a window that never got focus
(`CreateSwapChain` failed with `DXGI_ERROR_INVALID_CALL`). Both now read the HWND from the SDL
window. The 19-run matrix is 0 errors with the flag on every run.

**Rules learned here.**

- **Never drive the owner's real input from a test.** Use `--unattended` and in-process input.
- **`GetActiveWindow()` is not "my window".** Take the handle from the window you created.

### Performance pass and documentation audit (2026-10-30, reviewer)

**`78d3f6f1`: three stalls removed.** Numbers, method and the remaining cost breakdown are in
remaining-work W-15, "Profiling pass 2026-10-30". In short:

- **D3D12 float uploads wait no more.** `D3D12Texture::UpdateFloatData` stages the data in the
  frame's upload ring (`D3D12Driver::AllocateRingUpload`) and records the copy in the frame's
  command list; outside a frame it keeps the old blocking path. The point-light pass uploads two
  such textures per frame, so this was 3.1 ms of every D3D12 frame in every scene with point lights.
- **Volume correction without readback.** `CS_FluidVolumeReduce3D` plus a GPU-side deficit in
  `CS_FluidVolumeCorrect3D` (implementation record §10).
- **Wall mask restamped on the GPU.** `CS_FluidStampBodies3D` (implementation record §8.3).

Validation: both self-tests PASS on D3D12 and Vulkan, gate 9 identical, mass drift unchanged, the
19-run matrix 0 errors, and a D3D12 DayScene frame byte-identical between the old and new upload.
Result at 720p with 0 balls, same session: D3D12 222 → 292–305 fps, Vulkan 322 → 344–361 fps,
p99 ≈ 4 ms, 0 spikes.

**Documentation audit.** The engine documents now match the Framework changes since `706531f1`:

| Change | Document |
|---|---|
| `ShadowAccum` R = sun shadow, G = SSAO; how deferred lighting applies them | `rendering/cascaded-shadow-maps.md` |
| Inline `ReadOnlyBuffer` data; Vulkan 3D storage (the table said "not yet") | `rendering/compute-shader-implementation.md` |
| `UpdateFloatData` per API, D3D12 ring path | `rendering/textures-and-ibl.md` |
| Generated tangent handedness | `geometry/loading-geometry.md`, `Framework/src/utils/gltf/HANDOFF.md` |
| `PrimitiveInst::InstanceMaterialMaps` | `rendering/geometry-rendering-flow.md` |
| `--unattended`, `App::AllowsMouseCapture`, HWND from the SDL window | `development/runtime-configuration.md`, `architecture/platform-event-loop.md`, `input/camera-and-controls.md`, `debug/visual-regression.md`, `AGENTS.md` |
| Kernels, wall mask, correction, picking, tools | `scenes/backyard-water-simulation.md` |

**Rule.** A Framework change is not done until the engine document that describes it is updated in
the same commit or the next one.

### Stage 4d, part 3 — gate 10 and the frame probe (2026-10-30, local agent)

Stage 4d shipped without its proof. Both halves are now in, and both were negative-tested.

**Gate 10** (`BackyardSelfTest.cpp`, headless, runs with every `--backyard-selftest`). Three facts,
each one a separate failure message:

1. the palette lists at least 32 materials;
2. every set resolves on disk through `ResourceLocator` — the check names the first missing set and
   points at `scripts/DownloadTextures.ps1`;
3. every set **decodes on the running API** — one set at a time, created and destroyed, so the gate
   never holds 96 textures.

It then draws one full cycle from the **real** shuffle bag and asserts it is a permutation. The bag
moved out of `BackyardScene` into `BackyardWaterJson.{h,cpp}` as `BackyardBallMaterialBag` so the
scene and the gate run the same code instead of a copy; the LCG and its seeding are unchanged, so
material sequences are identical to before.

Measured: D3D12 and Vulkan `ball materials palette=32 onDisk=32 decoded=32 bagPermutation=ok`, both
self-tests still PASS with every other gate unchanged. Negative test: moving
`Assets/Textures/Ball/Cork001` aside gives exit 1 and `31 of 32 sets are on disk (first missing: set
32); run scripts/DownloadTextures.ps1`.

**The probe** (`scripts/validation/probe_ball_materials.py`) had to be redesigned once. The first
version projected each spawned ball into a frame dump and sampled its colour; that produced false
failures because two balls can overlap in screen space and two metals can legitimately look alike at
a handful of pixels. Comparing colours *between balls* was the wrong test.

The working test is an **A/B of the same frame**: one run with the palette, one with
`Scenes/BackyardBallMaterials.json` moved aside (the balls fall back to the GLB's red placeholder),
same `--backyard-spawn-seed`, same frame. Each ball's spawn position is projected with the engine's
own `camVP` from `snapshot.json`, and its patch must differ between the two dumps. A log line can
lie; a pixel that changes only because the palette exists cannot.

- Projection convention, measured rather than assumed: `snapshot.json`'s `camVP` is row-major and
  the engine uses row vectors, so `clip_j = Σ v_i · M[i][j]`. (The column-major reading put every
  ball in the sky.)
- The dump is frame 3: the balls have fallen 0.007 s, so they are still on their logged spawn
  positions.
- Measured: D3D12 and Vulkan both PASS with 33 bodies, 32 distinct materials, one expected repeat,
  and a **mean per-ball palette-vs-placeholder difference of 76.6 / 76.7** out of 255.

**New CLI hook.** `--backyard-spawn-seed <n>` overrides `spawnSeed` for a run, so a test can
reproduce a spawn layout without editing `Scenes/BackyardWater.json`.

**Rules learned here.**

- **Prove the rule and prove the pixels separately.** "32 distinct strings in a log" is not evidence
  that the renderer used them, and a colour comparison between balls is not evidence of a rule.
- **An A/B against a documented fallback is a cheap, honest probe.** Hide the input, re-run the same
  seed, and require the output to change where it should.

### Stage 5a — W-02

**Part 1** (`55974492`, local agent): the `R32Float` format on five backends and an exact R32F 3D
round trip in the compute self-test. **Part 2** (reviewer): the switch, after the local agent had
measured it, reverted it and handed over three hypotheses.

**The switch.** The five writer kernels (`CS_FluidSeedAlpha3D`, `CS_FluidAlphaAdvect3D`,
`CS_FluidVolumeCorrect3D`, `CS_FluidDivergence3D`, `CS_FluidPressure3D`) write `RWTexture3D<float>`
with `[[spv::format_r32f]]`; their registry bindings declare `r32float`; `CreateVolume` takes a
format; `CS_FluidClearFloat3D` clears the scalar volumes on reset. The packed pressure pass
added later, `CS_FluidPressureStore3D`, also writes `RWTexture3D<float>` with
`[[spv::format_r32f]]`. Readers are unchanged: they read
`.x` through `Texture3D<float4>`, and an R32F view returns `(r, 0, 0, 1)`. That also covers
`CS_FluidCopy3D`, so `ReadVolumeFraction` still returns one float per voxel.

**Why the gates moved, measured** (D3D12; Vulkan and D3D11 agree):

1. **The isotropy probe was off-centre.** `centreZ = uint((ball.z − basinMinZ) / cellSize)`
   evaluates 2.25 / 0.09f = 24.999998 → 24, so the annulus sat one cell toward −Z. The quadrant index
   is `(dx > 0) + 2 (dz > 0)`, so the "axis" value is the −Z half against the +Z half: the gate was
   reading the wave's radial profile at 0.56 m and 0.44 m. R32F's sharper wave turned that into "X up,
   Z down" (29.2 mm); fp16 gave 10.7 mm, which Stage 1b had recorded as operator-split anisotropy.
   Centred on the impact (fractional grid coordinates), fp16 measures mirrorX 0.06 mm / mirrorZ
   0.2 mm and R32F 0.76 / 0.5 mm at +0.30 s. The gate is renamed mirrorZ and shares the 3 mm
   limit. Quadrants span both axes, so it cannot measure X-vs-Z anisotropy at all.
2. **fp16 α diluted the whole pool; R32F leaves air only where a plunge put it.** Column dumps of the
   floating-ball test at 8 s: fp16 carries 0.55 cells of air below the surface band in *every*
   column, so all columns read low by the same amount and the surface looked flat. R32F carries
   0.003 cells far away but 0.10–0.21 cells within 0.3 m of the ball (air the plunge entrained, which
   has no buoyancy to leave). The free surface itself is flat, but the column integral counts that
   air as missing water and drew a 1.7–3 cm moat. `CS_FluidSurface3D` now counts air deeper than two
   cells as volume (ramped, continuous): ring −17.1 → −4.9 mm, covered 19.0 → 15.9 mm, flicker
   0.7 mm. Gate 7's limits are unchanged.
3. **Gate 5's 1 mm floor leaned on fp16 noise.** It catches a surface kernel that copies row 0 into
   every row, which makes the across-Y median exactly 0; R32F's correct kernel measures 3.0 mm / 0.7
   mm. The floor is 0.25 mm with the measurement next to it.
4. **Gate 1 is strict now.** The still pool no longer sinks (mean −0.2 mm, loss 0.001 % on three
   APIs), so its regression band (12 mm, 0.80 %) became 2 mm and 0.05 %, as its comment promised.

The other agent's third hypothesis ("α fp16 + pressure fp32 gives a +43 mm mound") was not pursued:
all three fields switched together pass, and that mixed configuration does not ship.

**The surface kernel was the biggest cost in the frame.** The first trapped-air version cost about
0.5 ms, which exposed that the kernel recomputed every column 9 times (once per tent tap, each with
up to 64 inpainting column walks beside a body). An 8×8 group now integrates its 10×10
neighbourhood once into `groupshared` memory; gate numbers are identical to the 0.1 mm.

| 720p, same session, `telemetry.ps1` | HEAD (fp16) | R32F only | R32F + tiled surface |
|---|---|---|---|
| D3D12, 0 balls: mean fps (p99) | 306.8 (4.62 ms) | 315.8 | **415.3 (3.79 ms)** |
| Vulkan, 0 balls | 353.4 (3.95 ms) | 368.4 | **402.3 (3.70 ms)** |
| D3D12, 30 balls | 266.7 (4.97 ms) | — | **377.0 (3.94 ms)** |
| Vulkan, 30 balls | 327.2 (4.39 ms) | — | **360.2 (3.88 ms)** |

Validation on the final binary: `--backyard-selftest` PASS on D3D12, Vulkan and D3D11 (all 10
gates); `--fluid-selftest` PASS on all three (meanX +0.0066, was +0.0201); `--compute-selftest`
exit 0 on all three; scene 7 with 8 balls on five APIs, 0 errors; material probe PASS.

**Rules learned here.**

- **A gate that moves when accuracy improves is suspect first.** Two of three were measuring the
  test or the old noise, not the solver.
- **Never truncate a physical position to a cell index for a probe.** Use fractional grid
  coordinates; float32 division lands just below integers.
- **Name a gate after what its arithmetic compares.** The "axis" gate compared −Z with +Z for two
  stages while its comment said X vs Z.
- **Profile a fix before calling it done.** The correct surface fix first cost 15 % of the frame.

### Stage 5b — W-03

Attempt 1 (operator splitting) measured and rejected; the stage is re-scoped to a less diffusive flux.
Numbers, tables and the two candidate designs are in section 3, "Stage 5b, attempt 1".

### Stage 6a — W-05, W-04

**Async readback and a persistent diagnostics buffer (`01f63e19`, `3753a179`).** `BaseDriver` grew
`RequestComputeReadback` / `ConsumeComputeReadback`, defaulting to "unsupported", so D3D11, GL and
WebGPU compile unchanged and fall back to the synchronous read. D3D12 keeps one READBACK-heap
resource per frame slot and Vulkan one host-visible VMA staging buffer; the hard part was frame
identity, since offscreen compute frames pin the back buffer and overwrite
`m_frameFencesValues[slot]` every frame. A monotonic `m_frameSerial` stored in the ticket and
incremented on every submission fixed it (now consumed against `m_framesInFlight` after the
frame's `WaitForFrameSlot`). Cost measured at under 1 % on four rows.

`ReadDiagnostics` no longer allocates: the buffer is persistent and `CS_FluidDiagnostics3D` clears
its own counters when `Iteration == 0xFFFFFFFF` (there is no buffer-write API). The mass audit is
the proof the clear happens — `div rms` decays monotonically instead of growing frame after frame.

### Stage 6b — W-07, W-06

**W-07 still open; W-06 landed (`3753a179`).** W-07 attempt 1 (gather displacement) was reverted:
it conserved what it moved but changed no global metric and failed gate 8 (0.034 m flicker vs
0.010), because a bobbing ball's footprint flickers across cell boundaries. Attempt 2 was an
analysis: the flicker is the *binary mask flip* itself, so the fix needs a per-cell solid fraction
across the mask and the transport — scoped in W-07, not started.

**Session 2026-10-31 (late): W-26 measured, W-06 steps 3–4, the probe.**

Order attempted was W-26 → W-06 → W-07 → W-16; W-26 and W-07 both ended as measurements rather than
changes, for opposite reasons (W-26 is still needed, W-07 needs a bigger design).

*W-26.* `TRAPPED_AIR_DEPTH_CELLS` set to 1000 (term identically zero), self-test on D3D12 and Vulkan:
`ring−far` −2.0/−1.4 → −7.4/−6.7 mm, `covered min−ring` −15.9/−13.8 → **−20.7**/−19.1 mm (limit 20),
band profile −0.9 −1.0 −0.8 → −1.8 −2.0 −1.7 cm, flicker 0.0005 → 0.0006 m, `submerged` and `y`
unchanged. The term was restored: it is worth 4.8 mm and the gate is decided by a ±0.8 mm
API-to-API spread, so relaxing it would hide water rather than measure it. What the numbers do say is
that **W-03's sharper flux did not reduce the moat** — it is body-deleted water, i.e. W-07.

*W-06 step 3.* `CS_FluidBodyLevel` returns Σu and Σw in the same `uint4` slot (annulus mean at the
shallower of the column's waterline row and the body's centre row), and `AdvanceOneSphere` applies
drag to `(v − flow)` and adds the flow back. Direction verified by forcing the flow to (+0.5, −0.25)
for one build: the body ended at the +X and −Z walls, exactly as forced; the override was removed
before the final build. Cost, same-session A/B, 720p, 0 balls: D3D12 **310.1 → 312.5 fps**, Vulkan
**291.9 → 295.5**.

*W-06 step 4.* Heave damping is measured, not tuned by feel. Settled window t = 5…10 s, scene 7,
`--backyard-ball-probe 30`: **0.15 → 18 mm** residual bob, 0.05 → 128 mm, 0.00 → 307 mm, with the
sampled level inside 4 mm of the plane over the same window. Kept at 0.15, now justified as the
radiation damping a one-way coupling cannot produce.

*New instrument.* `--backyard-ball-probe N` logs the body's position, velocity, sampled level,
`submerged`, sampled current and the radial surface profile (far, ring−far, covered min−ring, running
rim/moat extremes, eight bands) from the surface texture the renderer draws. It was needed because
the mass audit cannot see a 2 cm moat: that is why W-07 attempt 1 could not tell whether it had helped.

*Found and filed (W-27).* The wind tunables do nothing: `CS_FluidForces3D` drives rows above
`SurfaceLevel · Height` (21.1) while the pool is only filled to row ≈ 17, so wind touches only air.
8× `windX` left a scene-7 run bit-identical.

Verification on the final binary: `--backyard-selftest` PASS on D3D12, Vulkan and D3D11 (all ten
gates; float `far` −2.4/−2.8/−2.3 mm, `ring−far` −2.0/−1.4/−2.1 mm, `covered min−ring`
−15.9/−13.8/−13.8 mm, `submerged` 0.60 on all three — the D3D11 synchronous fallback included).

W-06 floats the body on the simulated surface. `CS_FluidBodyLevel.hlsl` averages the surface over
an annulus around body 0 (inner 1.05 r to stay outside the ball's own meniscus, outer 2 r + h to
stay inside the next body), one slot per thread group so there are no atomics and no clearing, in
fixed point at 1/1024 m, and `AdvanceOneSphere` uses `waterPlaneY + average`. **Four traps, all
found by measurement:** the surface texture holds a *delta* from the authored plane, so the plane
must be added back; the kernel is dispatched `(width, depth, 1)` so the row is `id.y` and using
`id.z` averaged row 0 and still looked plausible; the value arrives two or three frames late and
must be held between arrivals; and the annulus inner radius has to clear the ball's own meniscus or
the level chases its own depression.

Result: the ball settles oscillating around y = −0.05 … −0.08 m with `submerged` 0.54–0.63
(gate 6 reports 0.60), riding crests instead of standing on the authored plane. Perf A/B in the
same session (rebuild from a stash, 1 200 profiled frames, 720p): D3D12 287.3 → 287.7 fps and
Vulkan 268.9 → 268.1 at 0 balls; D3D12 262.7 → 261.3 and Vulkan 260.3 → 258.3 at 30 balls. The
298.6 / 280.6 fps recorded after P4/P5 came from an earlier session and today's baseline is 287.3,
which is exactly why the A side is rebuilt rather than quoted.

Still open: W-07 (the moat), W-27 (the wind tunable is inert), and W-16's remaining sections.

**W-06 step 3 (the body feels the current) and step 4 (heave damping), 2026-10-31.** The annulus
kernel now also returns the horizontal liquid velocity, so drag acts on `(v − flow)`; heave damping
0.15 was re-measured and kept (0.05 → 128 mm residual bob, 0.00 → 307 mm, shipped → 18 mm). Both are
recorded under W-06, with the A/B (D3D12 310.1 → 312.5 fps, Vulkan 291.9 → 295.5 at 720p, 0 balls).

**W-26 was measured and the term kept.** Setting `TRAPPED_AIR_DEPTH_CELLS` to 1000 costs 4.8 mm of
moat and pushes D3D12's gate 7 to 20.7 mm against a 20 mm limit (Vulkan 19.1). The transport was not
the culprit: the moat is water the body deletes, so the term waits for W-07. Table in W-26.

**W-07 attempt 2 was analysis, not code.** The cheap route ("displace only on footprint change,
distance-weighted") cannot pass gate 8, because the flicker comes from the *binary mask flip* — one
full cell of water changes hands in a single substep no matter how it is spread. The real fix is a
per-cell solid fraction (sub-cell coverage) in the mask, the transport and the seven kernels that
test `IsSolid`. Scoped in W-07; not started.

**New instrument: `--backyard-ball-probe N`.** The mass audit averages the whole pool and cannot see
a 2 cm moat, which is why both W-06's acceptance and W-07's first attempt were flying blind. The
probe logs, every N frames: the body's `y`, `vy`, `x`, `z`, `vx`, `vz`, the sampled level and plane,
`submerged`, the sampled current, and the radial surface profile (far-field level, ring−far, covered
min−ring, running `rimPeak`/`moatMin`, plus eight 10 cm bands). It reads the same surface texture the
renderer draws, runs headless, and needs no input.

### Review of the 2026-10-31 sessions (2026-11-01, reviewer)

Sixteen commits `6c2c8013`…`1e5fc267`: W-03 attempts 1–3, W-07 attempts 1–2, W-15 P4/P5/P7/P8, W-04
steps 3 and 5, W-06 steps 1–4, the ball probe. The measurements are careful and the rejected
attempts are recorded honestly. Found and fixed:

| Finding | Effect | Fix |
|---|---|---|
| Eight working-tree files rewritten in one second (11-01 00:02:24), each byte-identical to an older commit | Silently reverted the van Leer flux, W-06, `MassAudit`, P7 and ~1 000 doc lines | `git restore` from HEAD. Same stale-editor-buffer pattern as before: run `git status` first every session |
| `CS_FluidBodyLevel` packed negatives with `(uint)` | Every negative current and level offset was 0; the ball drifted +X/+Z and floated high. 0/30 → 16/30 negative samples after the fix | `asuint((int)round(...))` |
| Body-level wall-mask index `x + Width * z` | Tested a cell near the z = 0 wall, not the column | Waterline cell `x + Width * (row + Height * z)` |
| D3D12 `RequestComputeReadback` copied from `UNORDERED_ACCESS` | Debug-layer error 538 (`CopyBufferRegion` resource state) under `--d3d12debug` | Transition to `COPY_SOURCE` first; layer clean after |
| `ConsumeComputeReadback` ignored the ticket; the caller re-requested every frame | Answers could arrive out of order; a pending ticket was orphaned each frame | Ticket matched in both backends; one query in flight |
| Vulkan descriptor cache keyed inline data by CPU pointer | Latent stale read (safe today only because `TimeValue` changes per substep) | Inline-data dispatches are never cached |
| D3D12 P5 trackers not cleared after ImGui or the mid-frame screenshot reset | Latent: a matching dispatch would skip its PSO/heap bind | `D3D12Driver::InvalidatePipelineStateCache()` at both sites |

The fixes are faster, not slower: same session, 720p, 8 balls, D3D12 292.1 → 301.5 fps, Vulkan
268.8 → 275.2 (the body query no longer dispatches every frame). Validation on the final binary:
backyard and fluid self-tests PASS on D3D12, Vulkan and D3D11 (gate 7 unchanged); compute
self-test exit 0 on all three; scenes 7, 1 and 6 on five APIs, 0 errors; `--d3d12debug` scene 7
and self-test clean apart from the long-standing warning 1328.

Not changed, decision needed: `pressureIterations` 120 costs 26–30 % of the frame for ~25 cells of
still-pool loss per 2 s (brief, item 4). The engine compute document now describes the P4/P5 caches
(it did not, against the "Framework change ships with its doc update" rule).

**Rules learned here.**

- **Test a sign with data that has both signs.** Forcing the input in C++ skips the kernel that
  produced the bug.
- **A new readback path gets one `--d3d12debug` run.** NVIDIA tolerated the wrong resource state.
- **A bind cache needs every out-of-band binder to invalidate it.** Grep for direct
  `SetPipelineState` / `SetDescriptorHeaps` calls outside the driver before skipping binds.

### Fixes after the review (2026-11-01, reviewer)

| Fix | Measured |
|---|---|
| **W-06 for every body.** `CS_FluidBodyLevel` is one thread per body over an inline `(x, y, z, r)` list; one dispatch and one readback answer every ball, and answers are dropped if bodies were spawned or cleared since the request | 30 spawned balls: 31/31 bodies with a simulated level (−3.4 … +2.6 cm), currents up to 0.12 m/s |
| **W-27 wind.** The real cause was the gain (`ForcingAmplitude`, 0), not the row band. Wind is now surface stress `ρ_air · 1.3e-3 · \|U\| U` on the top wet face, found from α (forces kernel binds t2). Sliders ±20 m/s, units in the tunable | Scene 7, 20 s: wind 0 → ball x +0.001 m, flow +0.001; wind 10 m/s X → +0.013 m, flow +0.006 m/s |
| **Self-tests could pass on a broken solver.** A rejected kernel made `TryInitialize` fail and all three tests (fluid, backyard, pick) printed SKIP with exit 0. They now FAIL when the driver reports 3D compute storage | Wind-zeroed kernel (compiler dropped `AlphaIn`, layout mismatch): before SKIP/exit 0, after FAIL/exit 1 on both self-tests; GL and WebGPU still SKIP |
| Ball probe prints a third line with every body's level range and the largest current | — |

Gate 7 is sensitive to tiny perturbations: the default 0.7 m/s wind changes `covered min−ring` from
−15.9 to −11.3 mm on D3D12 (zeroing the wind restores −15.9). Enabling simulated buoyancy in the
self-test put Vulkan at −19.9 mm against 20 while the ball was still bobbing at 8 s, so the headless
query stays on the authored plane until W-06 step 4 is re-measured.

Validation on the final binary:
- Backyard and fluid self-tests PASS on D3D12, Vulkan and D3D11; `--compute-selftest` exit 0 on all
  three.
- The pick test passes on all three.
- Scenes 7, 1 and 6 on five APIs run with 0 errors.

**Rule learned here.** A test that SKIPs must ask the capability, not infer it from a failure.

### Stage 7 — W-15

_Pending._

### Stage 8 — W-14, W-16, W-17

**W-14 (2026-11-01, local agent): the include route is blocked, a guard test landed.** D3D12 calls
`IDxcCompiler3::Compile(..., nullptr, ...)` — no include handler — and Vulkan/GL/WebGPU compile one
source string per kernel, so a shared `.hlsli` needs an engine feature plus disk-cache coverage of
the included text. What shipped instead is `T850/scripts/validation/check_fluid_constants.py`: it
fails when a fluid kernel's cbuffer layout differs from the other copies, or when a registered
`constant_count` disagrees with the cbuffer's DWORD size (the silent-pipeline-rejection fault from
the implementation record). It compares sizes rather than names because word 15 is a deliberate
alias (`Padding0` / `ForcingAmplitude`). Negative-tested by breaking the tree twice and reverting.
`FluidConstants` is now copied into 20 kernels.

**Baseline platform matrix (2026-11-01, local agent).** `RunWindowsBuildMatrix.ps1` over
Win32/x64/ARM64 × Debug/Release: **6/6 cells build**, and the 4 runnable cells report 78/78 gameplay
tests each (312 PASS lines; the 12 `[ERROR]` lines are the suite's deliberate negative tests). Two
pre-existing breaks were found and fixed before the matrix could pass:

* **Win32 x86** build break in the Vulkan descriptor cache: `reinterpret_cast<uintptr_t>` on a
  `VkDescriptorSetLayout`, which is a pointer on 64-bit and a `uint64_t` on 32-bit. Replaced by a
  `HandleKey()` helper that copies the bits, so it compiles in both representations.
* **ARM64** could not build at all: the Dawn package metadata was missing (`SetupDawn.ps1
  -Architecture ARM64 -Mode Install` provisioned it; the packages were already in vcpkg).

Still to do for the PR: Android, Steam Deck and Web builds (`BuildWeb.ps1`), which need their own
toolchains.

**Launcher ball textures (2026-11-01, local agent).** Verified read-only: the live R2 manifest
(`…t850-textures.r2.dev/manifest.json`) lists 138 textures, **96 of them under `Textures/Ball/`**,
`Get-T850CloudTexturesStatus` reports 138/138 ready with 0 missing, and the 32 palette sets × 3 maps
are on disk. `T850/scripts/validation/check_ball_textures.ps1` now asserts all of that offline-or-
online without downloading or writing to R2, and fails when a single map is removed (tested). Gate
10's failure message now points at the launcher's Download Assets button as well as
`DownloadTextures.ps1`.

**W-06 step 4 re-measured after the sign fix** — table in W-06: 0.15 → 20 mm of settled bob,
0.05 → 81 mm, 0.00 → 243 mm, 0.40 → 7 mm. 0.15 stays.

**Pick test was failing; fixed (`32654174`).** The 2026-11-01 review reported the pick test passing on
all three APIs; it does not. `--backyard-pick-test` drives a synthetic `InputManager`, but DevLayer
also forwards the *physical* input to `Scene::OnInput` every frame, so `HandleBallDrag` saw the real
button up and ended the synthetic drag one frame after the grab. Both hold checks failed on D3D12,
Vulkan and D3D11. `OnInput` now returns early while the pick test owns the input (which is also the
owner's rule: an automated run must not react to the real mouse). After the fix: **PASS (0 failures)**
on all three, and the backyard self-test still PASSes.

Two false alarms worth recording, because both look like regressions and are not:

* The pick test needs `--backyard-spawn 2`; without it the first check fails with a clear message.
* `kSettleFrames = 600` is 600 *frames*, which under `--unattended` at ~300 fps is only 2 s, so the
  "settled" ball in that test is still riding the splash crest (`y = +0.09`). The interactive float
  height is fine: `--backyard-ball-probe 60` with two spawned balls shows `y` −0.066…−0.085,
  `level` −0.035…−0.050, `submerged` 0.58–0.62 from t = 4 s on.

**Item 4th done: WebGPU runs the solver (`09e004d8`, 2026-11-01).** Designed with Qwen first (the
layout/view/feature checklist and the Tint traps), then implemented in this order: volume creation →
layout/view dimension from the reflected `TextureDimension` → dispatch accepts `texture3D` → inline
buffers → batched submission. Milestones, in the order they were hit:

| Milestone | Before | After |
|---|---|---|
| `--compute-selftest` | 3D skipped (capability false) | **PASS**: RGBA16F and R32F, 1x1x1 / 9x5x3 / 33x17x7 |
| `--fluid-selftest` | SKIP | **PASS**: projection 0.596 → 0.211 at 50 iterations, walls 0, mass drift 0.00 % |
| `--backyard-selftest` | SKIP | **PASS**: ten gates, `ring−far` −1.7 mm, `covered min−ring` −11.3 mm, flicker 0.0005 m, `submerged` 0.60 |
| `--backyard-pick-test` | SKIP | **PASS** (0 failures) |
| scene 7, 8 balls, five APIs | WebGPU static pool | 0 `[ERROR]` lines with the solver live |

Three Tint defects had to be worked around in the *shaders*, and all three **abort the process**
rather than failing gracefully, which is why they looked like engine crashes:

1. `InterlockedAdd`/`InterlockedMax` on a vector component (`Result[0].x`) → ICE in
   `vector_element_pointer.cc`. Fixed by making every accumulator a flat `uint` array:
   `CS_FluidDiagnostics3D` (8 words, same host layout), `CS_FluidVolumeReduce3D` (`entry * 4 + word`),
   and the two volume self-test readers.
2. `isfinite`/`isnan`/`isinf` on a `float3` → the same ICE. The diagnostics kernel tests the exponent
   bits instead, which is exact.
3. A shader family name carrying `#permutation` is rejected by name resolution, so
   `CS_FluidSeed3D.hlsl#divergent` could not prepare. The driver now strips from `#`; the defines
   already carry the permutation into the cache key.

Two engine-side traps: one submission per dispatch ends in `std::bad_alloc` after ~100k dispatches
(headless runs never reach the frame end that clears the uniform ring), so the compute path owns one
encoder and submits every 64 dispatches; and inline `ReadOnlyBuffer` bindings have no WebGPU
equivalent, so the driver copies them into a transient buffer per dispatch.

Still open for the port: a WebGPU-vs-D3D12 frame-300 dump differs by mean |Δ| 24.8/255 (deferred) and
1.4/255 (back buffer), and by eye the WebGPU frame renders the pool as flat pale water with the balls'
submerged halves hidden, while D3D12 shows refraction and ripple shading — the fluid data is present
(`[Backyard][surface]` min/max −0.147/+0.174 m, `FLUID_SURFACE` enabled), so this is a water-pass
shading difference on WebGPU, not a solver one. Also untried: the browser/Emscripten build. The
OpenGL port (item 5th) is next.

**Resolved the same day (`a21bffa6`): it was the shader *flow*, not the driver or a missing
permutation.** Both APIs requested the same 73 permutations, drew the same key with no `GetShader`
miss, and built the same define string — but the native `auto` flow tried the hand-written
`Assets/Shaders/*.wgsl` twins first, and `FS_Mesh.wgsl`/`VS_Mesh.wgsl` (2026-10-23) have no
`FLUID_SURFACE` code at all, so the water was drawn without the solver path. Proof came from an
unconditional `return float4(1,0,1,1)` inside `#ifdef FLUID_SURFACE` (magenta on D3D12, blue on
WebGPU) and an `#error` guarded by the same define (fired on D3D12 only). `auto` now compiles the
HLSL first and falls back to the twin; the water shows waves, refraction and the balls under the
surface, and the deferred difference is 4.19/255. That also exposed two samplers sharing `s0` in
`FS_Mesh.hlsl`, which glslang mapped to binding 67 and WebGPU rejected; the fluid normal map now
uses the material sampler and the constants guard rejects duplicate sampler registers.
**Twins brought to parity (2026-11-05):** `FS_Mesh.wgsl`/`VS_Mesh.wgsl` now implement the
`FLUID_SURFACE` path, the Dawn shader probe passes all 10 tests including the recorded-permutation
parity cases, and scenes 3 and 6 are pixel-identical between `auto` and strict `wgsl`.

**Android and Steam Deck froze; three engine bugs (2026-11-02, reviewer).** The owner saw both
devices stuck on one frame while the logs showed the solver running, which the local agent read as
"the water settled". The screen really was frozen, and Windows Vulkan was frozen too:

| Bug | Cause | Fix | Measured |
|---|---|---|---|
| No Vulkan frame was presented while the Backyard ran, on every platform | The solver dispatches in `OnUpdate`, so compute opens the frame as `Offscreen` and `BeginFrame` never acquires; the renderer's `Clear()` sees a started frame. Before `d9078cc8` the driver presented the unacquired image anyway (NVIDIA tolerated it, Mali answered `OUT_OF_DATE`: the original black window); `d9078cc8` gated present on a real acquire, so nothing presented at all | `EnsureFrameSwapchainImage()` acquires at the frame's first backbuffer use and in `CompleteFrame` | The other agent's probe at HEAD: `acquired=0 present=0` on every frame (Windows and tablet). After: 1200/1200 presents on Windows, 600 by 20 s on the tablet with the FPS label and moving water, 600 on the Deck. Khronos validation over 300 frames: no acquire/semaphore/present errors |
| Every self-test flag on Linux ran the interactive scene | `LinuxFramework::OnCreateApplication` ran the loop and tore the app down before returning, so `main()` never reached `--compute/--fluid/--backyard-selftest` (inherited from master) | It returns after init, as `Win32Framework` does; T8ditor's Linux entry calls `UpdateApplication` and `OnDestroyApplication` | Deck: compute and fluid self-tests PASS |
| The Deck lost the GPU mid-self-test | A compute-opened frame was flushed only at 6144 descriptor sets; cached sets let one submit hold thousands of dispatches, over amdgpu's 5 s job timeout (`ring gfx timeout`, `VK_ERROR_DEVICE_LOST`). Every later readback was garbage: float `far=+1.0000`, 68 multi-body mask errors | `RecycleOverflowingComputeFrame` also flushes at 2048 dispatches, and never recycles a frame that acquired an image | Deck `--backyard-selftest` **PASS**, 0 gfx timeouts; float `far` −0.0025 vs Windows −0.0026, multi-body worst 0.00024 on both |

Windows regression after all three: backyard self-test PASS on Vulkan, D3D12 and D3D11; fluid and
compute self-tests PASS on Vulkan and D3D12; pick test PASS on Vulkan; scenes 1, 6 and 7 present
every frame on Vulkan with 0 errors.

**Still open on the devices (owner decision).** Both run the water in slow motion because the frame
time exceeds `maxDeltaTime` (1/30 s). Measured at info log level (debug adds a full GPU stall at
every volume check):

| Device, 1278×721 or 2960×1848 | Sweeps | fps | sim/wall |
|---|---|---|---|
| Steam Deck (RADV VanGogh) | 120 (desktop default) | ~10 | 0.31 |
| Steam Deck | 60 | 17.0 | 0.53 |
| Tablet SM-X920 (Mali), fullscreen | 60 (mobile cap) | 15.8 | 0.53 |

The tablet kept presenting for an hour (62,700 frames) after the fix. The water is calm there after
the opening drop because nothing else disturbs it: no time limit, the solver kept stepping
(alpha volume −0.001 % after an hour). Spawn or drop balls from Scene Controls (right triple-tap).
The same run exposed a slow mean-surface rise, filed as W-29.

The Deck GTK launcher (`steamdeck/T850DeckLauncher.py`) had no Backyard entry; added, and
`TestSteamDeckScripts.sh` asserts it. The Deck's installed desktop and Steam shortcuts still point
at an older checkout (`~/Code/T850-minecraft-atlas-test`), so re-run
`steamdeck/InstallSteamDeckLauncher.sh` from the checkout that should launch.

**Frozen waves: W-29 fixed, W-26 removed (2026-11-02, reviewer).** The owner saw the tablet pool
stop moving while staying wavy. The mass audit showed air entering the bulk after every splash and
never leaving (no bubble buoyancy), and W-26's trapped-air term drew each pocket as a fixed bump.
`CS_FluidAirRise3D` (a conservative vertical drift flux, 0.25 m/s) now lets it rise out, and the
W-26 term is gone. Gate 11 (30 s after the default drop) fails 3614 bulk cells / 3.36-cell interface
with the pass disabled and passes 24 / 1.16 with it; gate 7 improved from −11.3 to −2.2 mm. A 600 s
D3D12 run ends flat to ±1 mm. Details and the full table are in W-29's resolution.

Two backend bugs surfaced on the way and are fixed: WebGPU headless runs leaked a 1 MB uniform
buffer per 64 dispatches until `bad allocation` (submits now wait once eight are in flight), and
Vulkan's async readback could stay "pending" for minutes on a GPU-bound device because the fence it
polled was reset by `BeginFrame` (the Deck ball sat frozen at −0.117 m; the tablet ball bobbed on
rare jumps). The Deck reproduced the stale level in 2 of 2 runs before and 0 of 3 after.

Validation: backyard self-test PASS on D3D12, Vulkan, D3D11, WebGPU and the Steam Deck; fluid and
compute self-tests PASS on D3D12, Vulkan and WebGPU; pick test PASS on three APIs; scenes 7/1/6 on
five APIs with 0 errors. The tablet APK carries the new kernel precompiled; a long tablet run is
still to be repeated (the tablet slept during the attempt).

`kMobilePressureIterations` applies to Android and web only; the Deck is `OS_LINUX` and runs 120.
Next for 1d/1e: decide the Deck's cap, then profile the device frame (render resolution vs solver)
before touching the solver.

### PR preparation notes (2026-11-01/02, moved from section 0 on 2026-11-02)

Section 0 now holds only the remaining work ("PR plan — status and remaining work"). These notes
were the progress record there and are kept verbatim.

**Progress (2026-11-01/02, local agent).**

- **Baseline matrix done.** 6/6 Windows cells build, 78/78 gameplay tests per runnable cell. Two
  breaks were found and fixed: the Win32 Vulkan handle cast and the ARM64 Dawn metadata.
- **Launcher textures done.** The texture path is proven and guarded by a read-only script.
- **Cleanup partly done.** CLI flags are documented in `--help` and the runtime-configuration doc.
  W-14 is answered: no include handler, so a layout guard shipped instead.
- **WebGPU runs the whole solver** (`09e004d8`, water-parity fix `a21bffa6`).
- **Browser in progress.** Scene 7 is in `web/scenes.json` and in `BuildWeb.ps1`'s export list, and
  the export run reaches it.

**Owner decisions on 2026-11-02:**

- **OpenGL is in scope** and gets its own stage (W-28): the simulation must run on every supported
  backend, D3D11 included (it already does).
- **Mobile and web run a lower sweep count**: 60 instead of 120. Measured on D3D12 and Vulkan with
  `--backyard-iterations 60`, both PASS:
  - still-pool loss 0.002 % → **0.013 %**
  - still-pool `maxAbs` 0.1 → 0.3 mm
  - float `ring−far` −1.7 → −2.2 mm
  - `covered min−ring` −11.3 → −12.5 mm

  All inside the gate limits, so 60 ships as `WaterTunables::kMobilePressureIterations`, applied by
  `EffectivePressureIterations()` on `__EMSCRIPTEN__`/`OS_ANDROID` only.

**Browser progress (2026-11-02).** `BuildWeb.ps1` now produces a bundle:

- the emsdk bootstrap
- the shader export for `auto` and `spirv` (all scenes, 7 included)
- the Emscripten build (648 targets, the Backyard sources included)
- `T850WebSelfTests` 1/1

`build/web/site/scenes.json` lists scene 7, and `node web/server.mjs` serves 2117 assets plus 1813
shader packages. **Headless Chrome loads scene 7 and renders the pool**
(`web/test-firefox.mjs --browser chrome --headless`, passed, 882×492, σ 33.5).

Two problems came out of that run, both fixed:

- `SetupDawn.ps1` crashed under Windows PowerShell 5.1 when two VS hosts match (the array-vs-object
  `ConvertFrom-Json` trap).
- `server.mjs` skipped junctioned asset directories (`Textures/sky`, `Textures/LUT`), so the sky
  cubemap 404'd.

**WebGPU closed 2026-11-02** (second pass):

- **In-browser compute self-test: PASS.** The 180 s timeout was a stale assertion, not the engine.
  - `test-firefox.mjs` waited for `[ComputeSelfTest] PASS: arithmetic and odd-sized image kernels`.
    When the volumetric case landed, the message grew a clause ("…kernels **and volumetric storage
    textures**"), so the old substring no longer appears.
  - The harness now matches the stable `[ComputeSelfTest] PASS:` prefix and asserts that
    `[ComputeSelfTest] FAIL` is absent.
  - With that, both RGBA16F and R32F 3D volumes pass in Chrome in ~0.5 s, on the hardware adapter
    **and** with `--software-webgpu`. Dawn's software adapter supports 3D storage images, so no
    capability gate is needed.
- **Browser performance recorded** (headless Chrome, scene 7 with the solver, 60 sweeps, three 5 s
  samples from `window.t850.frames`):
  - **942×352: 124 / 140 / 140 fps**
  - **1262×532: 122 / 116 / 124 fps**
- **Release package verified** the way CI does it:
  - `BuildWeb.ps1 -AssetMode Cloud` (CloudAssets 151 routes)
  - `PackageWebRelease.ps1` under PowerShell 7 (it uses `Path.GetRelativePath`, which 5.1 lacks)
  - `ValidateWebReleasePackage.ps1` **PASS: 2002 files, 151 cloud routes**

  The zip carries 1813 shader packages, `scenes.json` **with scene 7**, and `previews/7.png`.
- **Launcher card verified.** `launcher.html` lists all 8 scenes with a 960×540 preview each. The
  Backyard preview (`web/previews/7.png`, captured from the browser) was missing; it is now
  committed.
- **Native WebGPU parity measured properly**, with `--regressionFixedDt 1/60`. The earlier
  24.8/255 came from comparing two real-time runs with different trajectories.
  - Mean difference: **−0.27/255** on the back buffer, −0.32 deferred, −0.24 HDR.
  - The water depth differs in 187 pixels, by ≤4/255.
  - The only cluster is the scripted ball: a 38×38 px box whose albedo differs by +23.7/255. This
    is a per-mesh material sampling difference, cosmetic, left for the visual pass.
- **Firefox not validated locally.**
  - Firefox 159 + geckodriver 0.37.1 abort marionette on startup ("Process unexpectedly closed
    with status 0").
  - A headless `--screenshot` run also hangs, and a Firefox instance is already running on this
    machine.
  - CI's `browser-webgpu` job drives Edge, so this is a local-environment gap. Re-check on a
    machine with a matching driver, or add Firefox to the matrix once WebGPU is on by default
    there.

### PR status review (2026-11-02, reviewer)

- **Deck build.** The CI-equivalent build at `4e22d5b0`
  (`BuildSteamRuntime.sh --configuration Release --with-editor`) links DayScene and T8ditor
  (98/98). The Linux main-loop change in `T8ditor/main.cpp` is now compiled on Linux.
- **New bug (section 0, item B).** The owner's Deck is an OLED (DMI `Galileo`/`Galileo`/`Valve`),
  and handheld detection matches only "steam deck" and "jupiter".
- **OpenGL facts measured** for W-28 (section 0, item A):
  - no SPIRV-Cross in vcpkg; the Vulkan SDK ships `spirv-cross.exe`
  - the packaged Tint has no GLSL writer
  - 27 kernels have no GLSL twin
  - `VS_Mesh.glsl`/`FS_Mesh.glsl` have no `FLUID_SURFACE` path, and GL's merged `CBuffer` has no
    `TimeParams`
  - GL `DispatchCompute` rejects 3D textures and inline buffers
- **Browser export is stale.** It dates from 13:26; the air-rise kernel landed at 20:10.
- **Resolved or closed:** W-06 step 4 was already re-measured (the status row is stale), and
  `m_surfaceCopyPipeline` is live code.
