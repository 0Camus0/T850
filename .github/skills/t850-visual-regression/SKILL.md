---
name: t850-visual-regression
description: "Use when asked to capture screenshots or render targets, create/replay frame dumps, generate visual baselines, compare PPM dumps, diagnose image differences, or verify D3D11/D3D12/GL/Vulkan/WebGPU rendering in T850."
argument-hint: "State case/scene, APIs, reference or candidate, dimensions, and whether exact comparison is required."
---

# T850 Visual Dump and Comparison Workflow

Use one of two workflows. Raw dumps diagnose one run; manifest baselines provide acceptance evidence.

## Roots and Prerequisite

```powershell
$RepoRoot = git rev-parse --show-toplevel
$SourceRoot = Join-Path $RepoRoot 'T850'
Set-Location $SourceRoot
.\scripts\build.ps1 -Config Release -Platform x64
```

Default capture executable is `bin\x64\Release\DayScene.exe`.

## A. Raw FrameDumper Diagnosis

Run from output directory:

```powershell
Set-Location .\bin\x64\Release
.\DayScene.exe `
  --api d3d11 `
  --scene 4 `
  --sceneFile Scenes/DayScene.t8scene `
  --width 1280 --height 720 `
  --dumpSnapshot-seconds 5 `
  --logLevel info --logFile logs/dump.log
```

Frame trigger alternative:

```powershell
.\DayScene.exe --api d3d12 --scene 1 --dump-frame 300
```

Output directory:

```text
dumps_<api>_f<frame>_<YYYYMMDD_HHMMSS>/
  RT_Dump_BackBuffer.ppm
  RT_Dump_<target>.ppm
  snapshot.json
  trace.json    # only when render tracing is compiled/enabled
```

A normal dump exits. Add `--keepRunning` to continue and allow repeated manual dumps.

### Replay

```powershell
.\DayScene.exe `
  --api d3d11 --scene 4 --sceneFile Scenes/DayScene.t8scene `
  --replaySnapshot .\dumps_d3d11_f300_TIMESTAMP\snapshot.json
```

Replay restores captured camera/light/render state, warms up three frames, then dumps. It is not complete gameplay save-state replay.

### Manual dump success check

Require:

- exit 0;
- one new dump directory;
- `RT_Dump_BackBuffer.ppm` exists and has expected dimensions;
- image is nonblank/nonuniform;
- snapshot exists;
- no `[ERROR]`, device lost, submit failure, or fatal line.

Do not rely on process exit alone.

Scene 8 Deck captures: start each level by name
(`--backyard8-quality full|quality|balanced|fast`, or
`T850_BACKYARD8_QUALITY` / `T850_BACKYARD8_FORCE_DECK=1` off-Deck) and
confirm the `Deck profile quality=<name>` log line matches the capture
before comparing pixels — the tuned levels seed different particle counts
and use different `restDensityScale` values, so a level mix-up reads as a
regression. The default is `quality`; `full` is the unmodified base profile
used by the reference captures. `backyard8_regression.py` passes
`--backyard8-quality full` to its captures and lake/water checks, and its
`--deck-lake-levels` mode checks only the settled lake height of `quality`,
`balanced` and `fast` (target -0.044 +/- 0.015 m, each with its real
particle spacing). The override scales `particles.radius` and
`particles.depthBias` with `solver.particleRadius`, so the drawn particle
size follows the spacing.

### macOS exact-size captures

A normal macOS window is clamped to the visible screen (a requested 1920x1080 window renders at 1710x985). On macOS pass `--offscreen` (to DayScene, T8ditor, or `scripts/validation/check_scene2_aspect.py --offscreen`) to create a hidden window at the exact requested size for 1920x1080 or 3840x2160 captures. Verify the PPM header dimensions and `[LinuxFramework] Metal runtime ready (WxH)` in the log; a one-time `[LinuxFramework] WARNING: requested window WxH, got AxB` means the run rendered at the actual `AxB` size, not the requested one. Linux/Steam Deck keep their normal window type; iOS fullscreen uses the native drawable. Build/run commands for these captures live in `t850-macos-build-run` and `t850-ios-build-run`; shader-flow picture gates live in `t850-metal-shaders`.

## B. Manifest Visual Regression

### Reference

Create once before a reviewed change:

```powershell
Set-Location $SourceRoot
.\scripts\CaptureVisualBaselines.ps1 `
  -RunSet reference `
  -Force `
  -ContinueOnError
```

Do not overwrite an accepted reference during ordinary fixes.

### Candidate

```powershell
.\scripts\CaptureVisualBaselines.ps1 `
  -RunSet candidate `
  -Force `
  -ContinueOnError
```

Defaults:

- APIs: D3D11, D3D12, GL, Vulkan;
- 1280x720;
- five simulation seconds;
- fixed 1/60 delta with real-time pacing;
- timeout 240 seconds per case;
- output `VisualBaselines/<RunSet>`.

WebGPU is supported but is not part of the four-API default. Add
`-Apis d3d11,d3d12,gl,vulkan,webgpu` explicitly and record
`-ShaderFlow auto|wgsl|spirv` when WebGPU evidence is required.

### Focused candidate

```powershell
.\scripts\CaptureVisualBaselines.ps1 `
  -RunSet candidate `
  -Cases scene-template-day `
  -Apis d3d11,d3d12 `
  -Force
```

Available cases:

```text
sandbox
day
quake3
ragdoll-editor
scene-template-q3-jolt
scene-template-q3
scene-template-day
scene-template-nexus
voxel-streaming
```

Focused runs preserve unrelated manifest entries.

### Capture parameters

```text
-RunSet reference|candidate
-Apis d3d11,d3d12,gl,vulkan
-Cases <ids>
-Width N -Height N
-DumpSeconds FLOAT
-FixedDeltaSeconds FLOAT
-TimeoutSeconds N
-ExePath PATH
-OutputRoot PATH
-ReplayFromRunSet reference|candidate
-Force
-KeepRawDumps
-ContinueOnError
```

`-ReplayFromRunSet` uses each matching case/API `snapshot.json` and changes mode to `snapshot_replay`.

## Capture Rejection Rules

The script fails or marks invalid when:

- executable is missing;
- output directory exists without `-Force` (stops before writing a manifest; existing manifest untouched);
- process times out or exits nonzero;
- no new dump directory appears;
- backbuffer is missing (`no_backbuffer`);
- PPM dimensions differ (`wrong_size`);
- engine logs contain `[ERROR]`, fatal error, device lost, or failed Vulkan submit;
- image standard deviation is below 1.0 (uniform/black-like image).

It records executable SHA-256, image SHA-256/stats, Git state, GPU info, logs, snapshot, case args, status, and skip reason.

Skips are not passes:

- `skipped_hardware_limit`: Q3 Vulkan on adapters whose detected memory is below 4 GiB. The
  capture script reads `HardwareInformation.qwMemorySize` (64-bit bytes) from the display-class
  registry keys under
  `HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\<nnnn>`,
  chooses the largest adapter and falls back to `HardwareInformation.MemorySize`; it does not use
  the 32-bit-capped `Win32_VideoController.AdapterRAM`. Unknown adapter memory runs the case
  instead of skipping, and the manifest records `AdapterMemoryBytes`/`AdapterMemorySource`;
- `skipped_missing_assets`: declared required files absent.

The manifest merges with an existing `manifest.json` for the same run set: new records replace
the record for the same `Case`/`Api` pair, while records for pairs not recorded now (unselected
`-Cases`/`-Apis`, or pairs after an early stop) survive; a first run writes only new records and
`-Force` replaces the captures it runs. The manifest statuses also include:

- `replay_missing`: the `-ReplayFromRunSet` snapshot is absent; manifest written (replacing that
  pair, preserving unrun pairs), script stops non-zero (even with `-ContinueOnError`);
- `no_backbuffer`: the new dump has no `RT_Dump_BackBuffer.ppm`; `wrong_size`: the PPM dimensions
  differ from `-Width`/`-Height`. Both increment the failure count and write the manifest before
  throwing without `-ContinueOnError`; with `-ContinueOnError` they continue to the next case and
  the final summary exits 1.

The capture and compare scripts work in both Windows PowerShell 5.1 and PowerShell 7: the
capture reads the process handle before waiting so `ExitCode` is populated in 5.1, and timeout
stops the started process tree by saved PID (`taskkill /PID <pid> /T /F`, `Kill()` fallback)
rather than `Process.Kill($true)`. The tree-stop function sets
`$ErrorActionPreference = 'Continue'` locally so `taskkill` stderr cannot become a terminating
`NativeCommandError` in Windows PowerShell 5.1, and waits at most 10 s; if the process is still
running it warns and records `Process <pid> is still running after tree stop.` in the timeout
record. The manifest is written with the timeout/failed/invalid-capture record before the script
throws, so `-TimeoutSeconds 0` without `-ContinueOnError` still leaves `manifest.json` with
`Status=timeout` and exits non-zero.

## Compare Full Matrix

Exact default:

```powershell
.\scripts\CompareVisualBaselines.ps1
```

Established final-tree D3D11 quantization allowance:

```powershell
.\scripts\CompareVisualBaselines.ps1 `
  -Tolerance 2 `
  -OutputPath .\VisualBaselines\final-comparison.json
```

Focused:

```powershell
.\scripts\CompareVisualBaselines.ps1 `
  -Cases scene-template-day `
  -Apis d3d11,d3d12 `
  -Tolerance 2
```

Other gates:

```text
-MaximumDiffPercent FLOAT
-MaximumAverageChannelDelta FLOAT
-ReferenceRoot PATH
-CandidateRoot PATH
```

Final line:

```text
[baseline] Comparison failures=<n> compared=<n> not_comparable=<n> missing_candidate=<n>
```

Success is `Comparison failures=0` with `compared>0`, exit 0. Reference non-captured entries
(`skipped_*`, `failed`, `timeout`, `invalid_capture`, `replay_missing`, `no_backbuffer`,
`wrong_size`) are counted in `not_comparable` with the status in `ReferenceStatus` and do not
fail while `compared>0`. A non-captured candidate is
`missing_candidate` with `CandidateStatus`; `different` and `missing_candidate` pairs increment
`failures`. If nothing was compared (`compared=0`) the run fails (`failures` is at least 1 and
exit code is 1); the JSON report records `Failures`, `Compared`, `NotComparable`,
`MissingCandidate` and `NoComparisons`.

When changing the baseline scripts, run both shells (x64 Release built first):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Cases voxel-streaming -Apis d3d11 -Force -OutputRoot .\build\baseline-ps51
pwsh -NoProfile -File .\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Cases voxel-streaming -Apis d3d11 -Force -OutputRoot .\build\baseline-ps7
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\CompareVisualBaselines.ps1 -ReferenceRoot .\build\baseline-ps51\candidate -CandidateRoot .\build\baseline-ps7\candidate -OutputPath .\build\baseline-ps51-vs-ps7.json
pwsh -NoProfile -File .\scripts\CompareVisualBaselines.ps1 -ReferenceRoot .\build\baseline-ps51\candidate -CandidateRoot .\build\baseline-ps7\candidate -OutputPath .\build\baseline-ps51-vs-ps7-pwsh.json
```

Expected: `ExitCode=0`/`Status=captured` and `Failed=0`; both comparisons print
`Comparison failures=0 compared=1 not_comparable=0 missing_candidate=0`, exit 0. `-TimeoutSeconds 0`
exercises the timeout tree stop (`manifest.json` `Status=timeout`, exit 1); the manifest is
written before the throw even without `-ContinueOnError`.

## Compare Arbitrary Dump Directories

```powershell
python .\scripts\compare_dumps.py REF_DIR CAND_DIR
python .\scripts\compare_dumps.py REF_DIR CAND_DIR --tolerance 2 --json
python .\scripts\compare_dumps.py REF_DIR CAND_DIR --tolerance 2 --report REPORT_DIR
```

Report mode writes HTML plus PPM heatmaps. Metrics include changed pixels/percent, maximum channel delta, average changed-pixel delta, average channel/luminance delta, and RGB averages.

Compare the same target, scene, resolution, frame/state, and API. Cross-API comparison is diagnostic, not the regression acceptance gate.

### Edge-pixel counts for fragment-depth changes

`compare_dumps.py` reports changed pixels/percent and `max_channel_delta`. When a change
removes or moves fragment depth output (`SV_Depth`/`gl_FragDepth`/`frag_depth`), also count
how many pixels exceed 2/255 and 8/255: read both P6 PPMs (`P6 W H 255`), compute
`m = max(|dR|, |dG|, |dB|)` per pixel, and report changed (`m > 0`), `m > 2`, `m > 8`,
maximum `m`, and percent of total pixels for `RT_Dump_BackBuffer.ppm` and the intermediates
(`GBuffer_Depth`, `ShadowMap_Depth`, `ShadowAccum`, `Deferred`, `HDR_Final`). Match the
`NOISE_RAW(4x4)` line between baseline and candidate on macOS Metal, use
`--backyard-spawn-seed 1` for repeatable scene 7 dumps, and compare a repeated reference
run for nondeterministic scene 8. For alpha-mask variants (`ShaderKey::NO_ALPHA_TEST`),
confirm cutout/MASK materials keep the discard branch and stay identical; opaque/BLEND
scenes keep identical depth and shadow-map depth but can show small scattered
shader-reassociation G-buffer deltas (report changed, >2 and >8 counts; scene 2
`q3dm6_mod_3` has MASK materials, scene 1 is all OPAQUE).

## Difference Diagnosis

1. Compare snapshot camera/frame/light/scene properties.
2. Confirm executable hashes and args in manifests.
3. Check logs before pixels.
4. Identify first differing render target when raw dumps are retained.
5. Use report heatmaps.
6. Classify pattern:
   - depth edges: projection/depth/raster state;
   - normal-dominant: TBN/normal map;
   - broad low-amplitude drift: precision/quantization;
   - sparse high-amplitude: raster/depth threshold;
   - final only: exposure/tone map/bloom/composition.
7. Reproduce twice from the same binary before blaming the code change.
8. On macOS Metal, check the `NOISE_RAW(4x4)` log line (SSAO noise texture) when two runs differ only in `ShadowAccum`, `Deferred`, `Bloom` and `HDR_Final`: code outside the engine (observed: libdispatch) can call `rand()` once between SSAO kernel setup and noise generation, shifting the noise sequence and all four targets while `GBuffer` and `ShadowMap_Depth` stay identical. Match/compare that line or repeat until it matches before attributing the difference to the change.

Do not loosen tolerance until same-binary nondeterminism has been eliminated and the remaining bound is measured/reviewed.

Scene 7 (Backyard water) varies in a normal run: the scripted ball material uses a time seed
unless `--backyard-spawn-seed 1` is passed, and real frame times change the simulation. With
`--backyard-spawn-seed 1 --regressionFixedDt 0.0166666667` the water is repeatable on one
machine and one API (readbacks are delivered only after their frame slot wait and follow
FramesInFlight on D3D12/Vulkan/Metal, so their order is fixed; adaptive substeps stay on; never
edit `Scenes/BackyardWater.json` for a test). Compare `T850_FLUID_PRESSURE_SOLVER=legacy`
with the default packed solve on the same binary across all six PPMs: on a Mac they must be
identical, and a difference is a real finding, not noise. On other compilers the packed and
legacy solvers use the same arithmetic and order but can differ by rounding, which grows in a
moving simulation (RADV frame 120 differs slightly in all six targets; from a fresh identical
state 50 iterations change 136/32768 velocity values by at most 3.05e-5; each solver alone
repeats exactly); there compare `--fluid-selftest --fluid-dump-volume <dir>`: `iter1/after`
must be identical, while later folders (after 60 full steps) may differ.

SSAO is separate: on macOS and Linux global `rand()` is shared with other code in the process,
so `NOISE_RAW(4x4)` and the SSAO kernel can differ between runs (the kernel can differ alone).
Then only the lighting targets differ; GBuffer and WaterDepth must always match. For lighting
targets repeat the run and compare runs with the same `NOISE_RAW(4x4)`.

Scene 8 is not repeatable across runs either (the same SSAO noise state plus the fluid's
in-cell atomic order and secondary-particle ring); its gate is `backyard8_regression.py`
(nine cover/bbox/mean captures and the lake/water water-level checks; it always passes
`--backyard8-quality full` for the base reference, while `--deck-lake-levels` checks the
three tuned Deck levels' lake height against -0.044 +/- 0.015 m with each level's real
particle spacing), not byte equality.
The sorted PBF path writes anisotropy/whitewater/diffuse by original particle id from the
sorted arrays and refreshes them after `CS_PbfCull` with `CS_PbfSortedSync`; the grid
fallback (`[PBF] Sorted-by-cell path unavailable`) keeps the old kernels and must pass the
same gate. A regression here is a real finding; check the log for which path ran.

`MTL_SHADER_VALIDATION=1` changes the scene 7 picture (up to 108 of 255 in BackBuffer), the
same way for the old and new solver and repeatably; compare only runs with the same validation
setting (`MTL_DEBUG_LAYER=1` alone does not change it).

`--backyard-start` only acts on scene 8; on scene 7 use only `--backyard-spawn-seed 1` and,
for dropped balls, `--backyard-spawn 6`.

The render graph caches unchanged shadow-depth passes with a small per-frame key part and
a large mesh/material part rebuilt only when the small part matches the previous frame.
Scene 8's static sun shadow pass is skipped after its inputs settle, but its
shadow-dependent targets must still match the reference dump because skipping preserves the
target contents without a clear/push/pop; on scenes that dump `ShadowMap_Depth`, that
target must also match. The first frame after loading or resizing redraws, and after a
small-part change (a moving caster, light camera, bone pose or geometry revision) the
first still frame also redraws once to rebuild/store the large part before subsequent
still frames keep. Scenes whose light, caster, camera, material, resolution or quality
setting changes must redraw their shadow map; a material change while still is caught by
the large-part comparison. Confirm cache state with `render.pass.shadow_kept` telemetry or
the `[RenderGraph] Shadow depth map kept` log when a dump differs only in shadow-dependent
targets.

## Cleanup

The harness removes raw dump directories unless `-KeepRawDumps`. It retains curated case directories/manifests.

Generated data is ignored. Remove only your temporary report/run sets. Preserve:

```text
VisualBaselines/reference/
VisualBaselines/candidate/   # when final evidence is requested
VisualBaselines/final-comparison.json
```

Detailed docs:

- `documentation/debug/visual-regression.md`
- `documentation/debug/diagnostics.md`
- `documentation/testing/verification.md`
