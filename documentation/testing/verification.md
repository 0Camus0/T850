# Verification and Release Gates

Status: commands and current self-test expectations verified on 2026-09-26.
Historical capture and PR-CI evidence retains the date stated in its section.

Use the narrowest gate that can falsify the change, then broaden according to blast radius. Do not report success from compilation alone when the change has a runtime or visual contract.

## Gate Selection

| Change | Minimum gate |
|---|---|
| one local implementation detail | owning project/file compile or focused runtime check |
| Framework API/source | x64 Debug full solution |
| gameplay/schema/physics/navigation | x64 Debug + ARM64 Debug + `--game-selftest` |
| renderer/shared scene behavior | x64 Release + focused visual capture/compare |
| new Framework source | MSBuild/CMake/filter registration audit |
| final milestone/release | x64/ARM64 Debug+Release, Release self-test, full visual matrix, platform builds |
| documentation | relative-link audit + `git diff --check` |

## Windows Build Matrix

For individual clean rebuilds from the source root:

```powershell
.\scripts\build.ps1 -Config Debug   -Platform x64
.\scripts\build.ps1 -Config Release -Platform x64
.\scripts\build.ps1 -Config Debug   -Platform ARM64
.\scripts\build.ps1 -Config Release -Platform ARM64
```

Run x86 when the change affects Win32 support:

```powershell
.\scripts\build.ps1 -Config Debug -Platform x86
```

Expected result: `BUILD SUCCEEDED` and exit code 0. `Rebuild` is the default action.

GitHub Actions uses the same script with `-Action Build`. Run the exact local Windows PR/CI matrix with:

```powershell
.\scripts\RunWindowsBuildMatrix.ps1
```

The local script runs registration validation, full-solution Win32/x64/ARM64
Debug+Release builds, verifies `DayScene.exe` and `T8ditor.exe` in every cell,
and runs the 78 self-tests for Win32/x64 Debug and Release. Local ARM64 remains
compile/link-only on an x64 host. GitHub Actions uses native `windows-11-arm`
runners for ARM64 and runs the same self-test suite in every Windows cell.

## Portable Browser Release

After a completed Release browser build, assemble and validate the same
cloud-backed archive produced by pull-request CI:

```powershell
.\scripts\PackageWebRelease.ps1 `
  -BundleDirectory .\build\web `
  -OutputPath .\artifacts\web\T850-Web-Release.zip
.\scripts\ValidateWebReleasePackage.ps1 `
  -Archive .\artifacts\web\T850-Web-Release.zip
```

Require nonempty HTML, JavaScript and Wasm runtime files, the lightweight scene
launcher, prepared shaders, tracked runtime metadata and a version-1 cloud route
catalog. Validation must reject credential-bearing/non-HTTPS routes and bundled
GLB, glTF, binary, DDS, IBL or ZIP payloads. Start the extracted candidate with
`node web/server.mjs --open --launcher`; require the launcher to report WebGPU
ready and launch a scene while heavy resources are served through `/assets/*`.
The aggregate tagged-release gate revalidates this ZIP before generating
`SHA256SUMS.txt` and publishing any release assets.

`ValidateWebReleasePackage.ps1` and `ValidateReleasePackages.ps1` use `Where-Object` script-block
filters (and sum entry lengths through `ForEach-Object` before `Measure-Object -Sum`) so a valid
release is accepted on Windows PowerShell 5.1 as well as PowerShell 7.

The same gate requires every Windows release ZIP to contain the validated
`web/` runtime. Exercise `Launcher_Release.ps1` through
`TestLauncherWebGPU.ps1 -Ui` and require Browser WebGPU to produce a Node command
containing `--launcher`. For an assembled-package smoke test, extract a Windows
ZIP, run `node web/server.mjs --launcher`, and require `/launcher.html`, its ES
module, COOP/COEP headers and `/assets/index.json` to load successfully.

## Scene Reload Memory Test

`--scene-reload-test <frames> <count>` exercises repeated `App::LoadScene`
transitions of the current scene. Run it from the executable output directory
with `--unattended` and `--logLevel info`:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 300 ./DayScene --api metal --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
../../../scripts/macos/run-safe.sh 300 ./DayScene --api vulkan --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
# scene 4 needs its scene file
../../../scripts/macos/run-safe.sh 300 ./DayScene --api metal --scene 4 \
  --sceneFile Scenes/DayScene.t8scene --unattended --scene-reload-test 30 8 --logLevel info
```

Each reload logs `[SceneReloadTest] reload=N/count ...` with process footprint,
live malloc, mesh-pool bytes (used/live/CPU staging/GPU), live mesh/material
assets and Jolt body/ragdoll counts. The final line is `PASS` (exit 0) only
when the last reload matches the first reload for all pool byte counts, asset
counts and body/ragdoll counts; otherwise it logs `FAIL` and exits 1. Every
scene load also logs one `[Memory] scene load end (...): pressure relief
<ms> ...` line. Run the sweep for every scene 0–8 on Metal and MoltenVK; live
malloc must stay flat within 5 MB from the second reload onward, and the
picture before and after a reload must be identical.

## Gameplay Self-Tests

Build x64, then run the matching executable:

```powershell
& .\bin\x64\Debug\DayScene.exe --game-selftest
& .\bin\x64\Release\DayScene.exe --game-selftest
```

Expected result: every line begins with `PASS` and process exit code is 0. Any `FAIL` or nonzero exit blocks the next milestone.

Quake BSP collision regression (real map; run from the output directory):

```powershell
& .\bin\x64\Release\DayScene.exe --q3-collision-selftest --unattended
```

Expected: `[Q3CollisionSelfTest] PASS`, `differences=0` over 20,000 sweeps and identical
grouped/linear movement over 360 frames, exit 0. Needs `Scenes/Q3/q3dm6.t8q3clip` in the asset
search path.

## Cross-Backend Compute Self-Test

Run the standalone arithmetic dispatch after an x64 build:

```powershell
& .\bin\x64\Debug\DayScene.exe --compute-selftest --d3d12debug
```

The command creates a minimal application without scene assets. It first compiles
`Shaders/CS_Arithmetic.hlsl`, dispatches over 96 integers, and validates structured-buffer
readback. It then runs paired image-write/image-read kernels at `1x1`, `7x5`, and
`257x129`; each pair writes an RGBA8 storage texture, samples it in a second dispatch,
writes packed pixels to a structured buffer, and checks every pixel on the CPU. Require three
`[ComputeImage] PASS` lines, final `PASS: arithmetic and odd-sized image kernels`, and exit
code 0. D3D12 remains the default; add `--api d3d11`, `--api vulkan`, `--api webgpu`, or
`--api gl` for the other implementations. Desktop GL requires an OpenGL 4.3+ context;
the 3.3 fallback is raster-only and correctly rejects this compute-only self-test.

To verify compute permutation recording and D3D12 artifact caching, add `--dumpShaderPermutations --shaderPermutationOutput <temporary-json> --logLevel debug`. Require a version-2 `compute_permutations` entry named `CS_Arithmetic.hlsl:CS:base` with a matching `key`, `kind=compute`, entry point `CS`, permutation `base`, and no defines. The graphics `permutations` section must contain only hexadecimal keys. Backend profiles are intentionally artifact metadata rather than source-permutation identity. On a cold D3D12 cache, require `CS stored`; on the next identical run, require `CS hit`.

The arithmetic workload is standalone-only; normal DayScene no longer records its diagnostic `Dispatch(2, 1, 1)`. Use `--compute-selftest` when validating structured-buffer compute and use the real God Rays dispatch for live PIX inspection.

DayScene's God Rays calculation uses compute on D3D11, D3D12, Vulkan, WebGPU, and desktop OpenGL 4.3+ when `--postProcessMode compute` is selected. At 1280x720, require `Pass 'God Rays' dispatched compute 160 x 90 x 1`. D3D12 PIX must show `CS_GodRays.hlsl Compute PSO`, two sampled depth textures, two samplers, and the `GodRaysCalc` storage UAV. `--postProcessMode raster` must suppress every graph compute pipeline on each supported API. Desktop GL below 4.3 and OpenGL ES must use the raster fallback.

Post-processing uses `--postProcessMode compute|raster`. `compute` selects every declared alternative for A/B testing, and `raster` suppresses all graph compute pipelines, including Minecraft TorchParticles. At 1280x720, forced compute requires 160x90 God Rays/blur/HDR dispatches and a 64x64 Bright dispatch. Shadow and bloom blur remain raster. On desktop GL 4.3+, forcing compute must create and dispatch every declared GL compute pipeline; older desktop GL and OpenGL ES must log the raster fallback. Matched D3D11, D3D12, Vulkan, WebGPU, and desktop GL replay comparisons should retain every intermediate target within tolerance 2; record and review any backend-specific final backbuffer variance.

All maintained render graphs must create and dispatch `CS_Bright` and `CS_HDRComposite` when compute is forced. Validate DayScene scenes 0-3 and 5-6 directly; SceneTemplate scene 4 requires an explicit `--sceneFile`. Also run T8ditor separately because it has its own CLI/parser and graph. D3D11, D3D12, Vulkan, WebGPU, and desktop GL 4.3+ shared-graph plus Minecraft smoke tests must dispatch both kernels; older desktop GL and OpenGL ES must log raster fallbacks, zero compute dispatches, and complete a nonuniform frame dump.

For visual parity, capture matched fixed-time compute and raster frames on D3D11, D3D12, and Vulkan and compare all targets with tolerance 2. The first three-backend comparison matched all 18 targets exactly on each API, including `RT_Dump_GodRays.ppm`. Also run an odd output size such as 1023x577 and require a `128 x 73 x 1` dispatch to exercise bounds checking.

### Manual God Rays compute/raster validation

Run from `bin/x64/Debug` with `--logLevel info` and a unique log per API/mode. Test `compute` and `raster` on D3D11, D3D12, Vulkan, WebGPU, and desktop GL 4.3+. For older desktop GL or OpenGL ES, request `compute` and require the logged raster fallback.

In every interactive run, press and release `G` once to open runtime controls, select `GodRays` in the Debug RT selector, and inspect the isolated target. Press and release `G` again to hide the controls while leaving the selected target visible. Compare the compute and raster images using the same camera and settings.

Expected compute log evidence on each supported API is pipeline creation followed by `Pass 'God Rays' dispatched compute 320 x 180 x 1 for 2560x1440 output`. `--postProcessMode raster` must report the graphics implementation and must not mention `CS_GodRays` or `dispatched compute`. Older desktop GL and OpenGL ES compute mode must report `using raster fallback on API=gl`.

For a PIX GPU capture, use D3D12 compute mode, hide the runtime controls after selecting the God Rays debug target, then capture a frame. Search Events for `Dispatch`; normal DayScene should contain the God Rays `Dispatch(320,180,1)`, not the standalone arithmetic `Dispatch(2,1,1)`. Select it and require Pipeline/State to reference `Shaders/CS_GodRays.hlsl Compute PSO`, root constants at `b0`, sampled scene/shadow depth at `t0`/`t1`, samplers at `s0`/`s1`, and the `GodRaysCalc` storage UAV at `u0`. A following UAV/resource barrier is expected. Missing standalone `Set*` rows in PIX Events is not a failure because Pipeline/State reconstructs the bound state at the selected dispatch.

For an external capture tool, add `--compute-selftest-wait 10`. The process waits ten seconds before and after the dispatch so a PIX timing capture can start and stop around the GPU work without adding the compute operation to a scene. The wait pumps window-close/SIGTERM events and logs progress every ~5 s at info; a close or SIGTERM ends the self-test cleanly with a `[ComputeSelfTest] interrupted ...` line, no `PASS` line and exit 130 (or 1 if a failure was already recorded). `--compute-selftest` (and the fluid/Backyard self-tests) create their window hidden (`SDL_WINDOW_HIDDEN`). The event pump, progress log and exit codes are provided by `t850::SelfTestEvents` (see [Diagnostics](../debug/diagnostics.md#selftestevents)).

Apple-only and shader gates that also run in CI, from the repository root:

```bash
python3 T850/scripts/validation/check_compute_spirv.py
python3 T850/scripts/validation/check_shader_limits.py
python3 T850/scripts/validation/check_sampler_registers.py
bash T850/scripts/macos/TestMacScripts.sh
bash T850/scripts/ios/TestIOSScripts.sh
```

`check_compute_spirv.py` exits 0 on PASS, 1 on an invalid shader or source-rule hit, and 77
(SKIP, never PASS) when `glslangValidator` or `spirv-val` is missing; the two Metal audits parse
the target limits from `RuntimeProfile.cpp` and the shader files under `T850/Assets/Shaders`.
The two script tests run `bash -n` over the macOS/iOS scripts: `TestMacScripts.sh` exercises
`T850.sh` against a fake read-only package, and `TestIOSScripts.sh` checks the relative `--app`
path, the bounded `simctl` calls, fake-`xcrun` device-selection cases and fake cases for the
own-log, dump-file, crash-report wait, FIFO error-17 retry and failure-output rules (no build or
Simulator run needed).

The suite currently has 78 checks. In addition to gameplay, scene, terrain, physics,
navigation, material, and lifecycle contracts, `T-COMPUTE-GRAPH-01` loads every maintained
render graph under strict parsing and rejects unknown keys, missing storage usage, read/write
feedback, invalid permutations, non-positive `compute_depth`, read-before-write
resources, and incomplete typed binding layouts. `T-NAV-02` verifies that queued,
completed and worker-in-flight navigation requests stay canceled after owner destruction.
`T-MINECRAFT-HOUSE-01` resolves ordered structure regions and verifies the floor, swapped
door/window openings, full-block roof center, 22-slab perimeter, and three supported torch
positions. `T-MINECRAFT-SURVIVAL-01` verifies five-heart contact-entry damage, one-heart
minute regeneration, death lockout, respawn reset, and glowing-white Herobrine settings.

Validate the authored Minecraft block-to-atlas contract without creating a graphics device:

```powershell
python .\scripts\verify_minecraft_atlas.py
```

Exercise live Minecraft enemy removal and expansion through the same path as the ImGui slider:

```powershell
.\bin\x64\Release\DayScene.exe --api d3d12 --scene 6 --minecraftEnemyCount 0 --dump-frame 240
.\bin\x64\Release\DayScene.exe --api d3d12 --scene 6 --minecraftEnemyCount 8 --dump-frame 240
.\bin\x64\Release\DayScene.exe --api d3d12 --scene 6 --minecraftEnemySpeed 6 --dump-frame 240
```

Require the matching `Enemy count changed` or `Enemy speed changed` line, `Enemy population ready: active=N capacity=8`, a complete dump, and no path-unavailable, stuck, or rendering errors.

Expected: the audited `terrain.png` SHA-256, 20 block definitions, and all 120 face mappings pass.

For graphics-backend strategy changes, also exercise ImGui and GPU profiling on every desktop API:

```powershell
& .\bin\x64\Debug\DayScene.exe --api d3d11 --scene 4 --profile --profileFrames 8
& .\bin\x64\Debug\DayScene.exe --api d3d12 --scene 4 --profile --profileFrames 8
& .\bin\x64\Debug\DayScene.exe --api vulkan --scene 4 --profile --profileFrames 8
& .\bin\x64\Debug\DayScene.exe --api gl --scene 4 --profile --profileFrames 8
```

Require an `ImGuiSystem initialized` line, a matching `Profiler initialized (API=..., GPU=...)` line, a profiler report, exit 0, and no validation/device errors.

Focused voxel visual gate:

```powershell
.\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Cases voxel-streaming -Apis d3d11,d3d12,gl,vulkan -Force -ContinueOnError
```

Expected: four captured entries, zero engine errors, and nonuniform 1280x720 backbuffers.

## Offscreen Overlays

After building, run the surface/offscreen regression from the source root:

```powershell
.\scripts\TestOffscreenOverlays.ps1 -Config Debug -Apis d3d11,d3d12,vulkan,gl,webgpu
.\scripts\TestOffscreenOverlays.ps1 -Config Release -Apis vulkan,webgpu -ProfileFrames 600 -Capture
.\scripts\TestOffscreenOverlays.ps1 -Apis webgpu -ShaderFlow wgsl
.\scripts\TestOffscreenOverlays.ps1 -Apis webgpu -ShaderFlow spirv
```

The script runs scene 1 at 640x360 with fixed delta and an explicit
`--profileFrames` limit, enforces a per-process timeout, and requires exit 0,
a populated report for exactly the requested frames, and no engine, profiler
or validation errors. `--frames` is not a supported exit limit. Every run uses
a new evidence directory under `%LOCALAPPDATA%/T850Profiles`; use
`-OutputDirectory` to choose one explicitly.

`-Capture` enables the timed `--offscreenDebug` path after overlays have been
rendered. It moves only that run's new dump directories into its evidence
folder, validates PPM dimensions/nonuniformity and creates PNGs for inspection.
If a run is too short to produce a timed capture it fails rather than claiming
visual coverage; use a fresh directory and a higher frame count. Inspect the
PNGs for intact scene content and readable overlay text. These checks do not
assert pixel parity between different APIs; use the real-driver fixture and
matched visual baselines for that claim.

On 2026-09-18 this gate reproduced and then closed Vulkan/WebGPU ImGui attachment
incompatibility on the shared offscreen ring. The WebGPU completion path now
also rotates the offscreen ring and emits its post-overlay debug captures.
Build-only browser/Android results are not browser/device overlay runtime tests.

## Offline glTF Validation

This does not create a graphics device:

```powershell
& .\bin\x64\Release\DayScene.exe --validateGltf Models/DamagedHelmet.glb
```

Use it after parser/accessor/material changes. Exit code 0 means the document loaded and structural/accessor checks completed.

## Runtime Smoke Test

Run from the output directory with a log and deterministic dump:

```powershell
Set-Location .\bin\x64\Release
.\DayScene.exe `
  --api d3d11 `
  --scene 4 `
  --sceneFile Scenes/DayScene.t8scene `
  --width 1280 --height 720 `
  --regressionFixedDt 0.0166666667 `
  --dumpSnapshot-seconds 1 `
  --logLevel info `
  --logFile logs/runtime-smoke.log
```

Expected:

- exit code 0;
- one new `dumps_d3d11_*` directory;
- `RT_Dump_BackBuffer.ppm` and `snapshot.json` exist;
- log has no `[ERROR]`, `device lost`, or failed submit lines.

The manifest-backed visual script is preferred for accepted regression evidence because it checks all of these conditions automatically.

## T8ditor Smoke Test

T8ditor is a GUI subsystem process on Windows; use `Start-Process -PassThru` and wait explicitly:

```powershell
Set-Location .\bin\x64\Release
$log = Join-Path $PWD 'logs/editor-smoke.log'
$args = @(
  '--api','d3d11',
  '--sceneFile','Scenes/Q3/q3dm6_mod_3_jolt.t8scene',
  '--width','1280','--height','720',
  '--dump-frame','30',
  '--logLevel','info','--logFile',$log
)
$process = Start-Process .\T8ditor.exe -ArgumentList $args -WorkingDirectory $PWD -PassThru
$process.WaitForExit()
if ($process.ExitCode -ne 0) { throw "T8ditor failed: $($process.ExitCode)" }
Select-String $log -Pattern '\[GameValidation\]|RT dump complete|\[ERROR\]'
```

Expected: scene validation runs, frame 30 produces ten render-target files for the current graph, and there are no engine errors. A known warning can be acceptable only when documented and reviewed.

## Visual Regression

See [Visual regression baselines](../debug/visual-regression.md) for full procedures.

Full candidate gate:

```powershell
.\scripts\build.ps1 -Config Release -Platform x64
.\scripts\CaptureVisualBaselines.ps1 -RunSet candidate -Force -ContinueOnError
.\scripts\CompareVisualBaselines.ps1 -Tolerance 2 -OutputPath .\VisualBaselines\final-comparison.json
```

Expected: capture reports `Failed=0`; comparison's final line reports `Comparison failures=0` with `compared>0` (and the expected `not_comparable` count), exit 0.

Do not overwrite `reference` unless an intentional visual change has been reviewed. `-Tolerance 2` is the established final-tree D3D11 quantization allowance; exact comparison remains the default.

## Telemetry Gate

Telemetry writes only on normal shutdown. For an automated dump plus telemetry check, launch with `--keepRunning`, wait for the dump, close the window normally, then inspect `logs/*_TIMESTAMP.json`.

Required gameplay counter names are documented in [Diagnostics](../debug/diagnostics.md).

## Build-File Registration Audit

Every maintained gameplay/terrain/mutable-mesh source must appear in MSBuild, filters, desktop/Steam CMake, and Android's separate CMake list. Run:

```powershell
.\scripts\ValidateBuildRegistration.ps1
```

This check is also a required GitHub Actions job before Windows, Android, and Steam Deck builds.

## Documentation Audit

From the repository root:

```bash
python3 T850/scripts/validation/check_doc_links.py
git diff --check
```

`check_doc_links.py` scans every `.md` (fenced code blocks skipped) and `.html` file under
`documentation/` for relative Markdown links/images and HTML `href`/`src` targets, skips external
schemes, protocol-relative URLs and `#anchor`-only links, and checks that each target exists
relative to the file (the `#fragment` is ignored for the file check). It prints `PASS documentation
links: N relative link(s) in M file(s)` and exits 0, or lists `FAIL path:line -> target` entries
and exits 1. `--root T850` is accepted for an explicit source root (the default is derived from
the script location). Both commands are also run before commits; see
[t850-change-self-check](../../.github/skills/t850-change-self-check/SKILL.md).

## Android Gate

From the repository root after toolchain setup:

```powershell
.\T850\scripts\android\BuildAndroid.bat Release --abi arm64-v8a
```

A local signed Release requires signing configuration. For compile-only CI-style validation:

```powershell
.\T850\scripts\android\BuildAndroid.bat Release --allow-unsigned-release --abi arm64-v8a
```

See [Android build and deployment](../platform/android.md).

## Steam Deck Gate

From the source root on a host with Podman:

```bash
./steamdeck/BuildSteamRuntime.sh --configuration Release --configure-only
./steamdeck/BuildSteamRuntime.sh --configuration Release
./steamdeck/PackageSteamDeckRelease.sh --configuration Release --skip-build
```

See [Steam Deck build and deployment](../platform/steam-deck.md).

## CI Matrix

`.github/workflows/build.yml` currently runs eight jobs (see
[CI and release packaging](../development/ci.md) for the runner pins, package contents and skip
semantics):

- `validate-build-registration`: MSBuild/CMake source registration, launcher routing, Minecraft atlas mappings;
- `build`: Windows Win32, x64, ARM64 crossed with Debug and Release (WebAssembly bundle on x64 Release);
- `browser-webgpu`: native Edge WebGPU compute and device-loss recovery tests on x64 and ARM64;
- `android`: arm64-v8a and x86_64 Release APK builds;
- `steamdeck`: SteamRT Release build, launcher script test, tarball package and `check_compute_spirv.py`;
- `macos`: Release DayScene + T8ditor build, 78-PASS self-test, shader audits, package and read-only/clean-env verification;
- `ios`: Simulator + device Release bundles, `plutil`/`vtool`/codesign checks, zips and bounded Simulator smoke test;
- `release` (tagged `v*`): Windows ZIPs, Android APKs, Steam Deck tarball, browser ZIP, macOS arm64 zip, iOS Simulator and unsigned device zips, compiled launcher and `SHA256SUMS.txt`.

Before a tagged release is published, `scripts/ValidateReleasePackages.ps1`
opens every assembled Windows ZIP, Android APK, macOS zip and iOS app zip,
lists every Steam Deck tarball, verifies the required executables, native
libraries, launcher/licence files and asset roots, rejects unsigned release
APK names and unknown release files, and writes `SHA256SUMS.txt`.

Android and Steam Deck runtime acceptance still requires equipped hardware.
Retain the device model, OS/driver version, package checksum, launch command,
exit result, validation log and a nonblank frame capture with the release
candidate; a hosted compile/package job is not a substitute for this evidence.

CI builds and verifies both `DayScene.exe` and `T8ditor.exe` in all six Windows cells. PR #33 run [33325073153](https://github.com/0Camus0/T850/actions/runs/33325073153) passed registration, Win32/x64/ARM64 Debug+Release, Android arm64-v8a/x86_64, and Steam Deck.

## Failure Classification

Report failures as one of:

- source/compile/link failure;
- runtime behavior failure;
- visual mismatch;
- missing required asset;
- hardware limit;
- environment/toolchain prerequisite;
- test infrastructure failure.

Do not call an environment prerequisite a source failure. Do not call a skipped case a passing case.

## Cleanup

Generated outputs are ignored. Remove only artifacts created by the current check:

```powershell
Remove-Item .\bin\x64\Release\dumps_* -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item .\bin\x64\Release\logs -Recurse -Force -ErrorAction SilentlyContinue
```

Preserve `VisualBaselines/reference` and any explicitly retained comparison report.

## Related Documents

- [Windows build and run](../development/windows-build-and-run.md)
- [Visual regression](../debug/visual-regression.md)
- [Diagnostics](../debug/diagnostics.md)
- [Android deployment](../platform/android.md)
- [Steam Deck deployment](../platform/steam-deck.md)
