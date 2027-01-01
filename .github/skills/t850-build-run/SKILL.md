---
name: t850-build-run
description: "Use when asked to set up, build, rebuild, run, test, configure, launch, download assets, validate glTF, smoke-test T8ditor, or diagnose Windows build/runtime failures in T850."
argument-hint: "State target platform/configuration, scene/model, and desired test or run."
---

# T850 Build and Run Workflow

This is a procedural skill. Execute commands; do not stop at a plan unless blocked by a missing toolchain.

## 1. Establish Roots

```powershell
$RepoRoot = git rev-parse --show-toplevel
$SourceRoot = Join-Path $RepoRoot 'T850'
Set-Location $SourceRoot
```

If `T850.sln` is absent, stop: the wrong root is selected.

## 2. Choose the Operation

### First-time Windows setup

From repository root:

```powershell
Set-Location $RepoRoot
.\LaunchSolution.bat --setup-only
```

For ARM64 provisioning:

```powershell
.\LaunchSolution.bat --arm64 --setup-only
```

Success: vcpkg setup and cloud downloads complete with exit 0. Stop on missing VS 2022/v143; do not use a newer ABI.

### Build

From source root:

```powershell
.\scripts\build.ps1 -Config Debug -Platform x64
```

Use Release or ARM64 only when required:

```powershell
.\scripts\build.ps1 -Config Release -Platform x64
.\scripts\build.ps1 -Config Debug -Platform ARM64
.\scripts\build.ps1 -Config Release -Platform ARM64
```

Expected: `BUILD SUCCEEDED`, exit 0. The default action rebuilds the full solution.

To use the same incremental action as GitHub Actions:

```powershell
.\scripts\build.ps1 -Config Debug -Platform x64 -Action Build
```

To run the exact six-cell Windows PR/CI matrix plus Win32/x64 self-tests:

```powershell
.\scripts\RunWindowsBuildMatrix.ps1
```

If memory is constrained:

```powershell
$env:T850_BUILD_WORKERS = '4'
```

### Download assets

From repository root:

```powershell
.\LaunchSolution.bat --assets-only
```

Or source root:

```powershell
.\scripts\DownloadModels.ps1 -RootDir . -MaxThreads 7
.\scripts\DownloadTextures.ps1 -RootDir . -MaxThreads 7
```

Success: `Models ready` / `Textures ready`. Do not treat unavailable required assets as test passes.

## 3. Run from Output Directory

Always set output as working directory:

```powershell
Set-Location (Join-Path $SourceRoot 'bin\x64\Release')
```

### DayScene examples

```powershell
.\DayScene.exe --api d3d11 --scene 0 --model Models/DamagedHelmet.glb
.\DayScene.exe --api d3d12 --scene 1 --width 1920 --height 1080
.\DayScene.exe --api d3d11 --scene 4 --sceneFile Scenes/DayScene.t8scene
```

Scene indices: 0 Sandbox, 1 DayScene, 2 Quake3Mock, 3 RagdollEditor, 4 SceneTemplate, 5 VoxelScene, 6 Minecraft, 7 Backyard.

Use `--help` instead of guessing a flag:

```powershell
.\DayScene.exe --help
```

### T8ditor examples

```powershell
.\T8ditor.exe --api d3d12 --width 1920 --height 1080
.\T8ditor.exe --api d3d11 --sceneFile Scenes/DayScene.t8scene
```

The launcher maps editor runs to D3D12/Vulkan on x64 and ARM64, and D3D11/Vulkan on Win32; direct CLI accepts D3D11/D3D12/GL/Vulkan.

### WPF launcher

```powershell
Set-Location $SourceRoot
.\scripts\Launcher.ps1
```

Use it for interactive build/run/config/device selection. For automated evidence, prefer direct scripts.

## 4. Tests

Add `--unattended` to every DayScene run an agent or script starts: the window is not
activated and the app never captures the mouse. Never move or click the real cursor or send
keystrokes; test input in-process (for example `--backyard-pick-test`).

On macOS GPU programs (DayScene, T8ditor, and validation scripts that drive them) go through
`T850/scripts/macos/run-safe.sh <seconds> <program> [args...]` with environment variables in
front (it is not wrapped in `lockf`/`timeout`; see `t850-crash-debugging`). Compilers, Python,
CMake, git and Apple tools start normally without `run-safe.sh`. Self-compiled programs that do
not use the GPU (`hlsl2spv`, parsers, unit checks, in any folder) use
`T850_LOCKED=1 T850/scripts/macos/run-safe.sh <seconds> <program> ...` to skip the GPU queue
while keeping the crash helper. `run-safe.sh` exports the background/focus SDL hints by
default; set `T850_FOREGROUND=1` before it for a foreground run with a Dock icon. Small Objective-C checks also wrap `main` in `@try/@catch` and
print the exception so an uncaught `NSException` never opens a dialog. The validation scripts
`backyard8_regression.py` and `check_scene2_aspect.py` run DayScene through run-safe
automatically on macOS via the shared `scripts/validation/macos_run_safe.py` helper and build
`build/metal-port/crashstack-macos.dylib` with `BuildCrashStack.sh` when missing (they print a
warning and fall back to a direct run if the helper cannot be built). On macOS the helper passes
no Python subprocess timeout when run-safe is used: run-safe owns the time limit and may wait up
to 1800 s for the GPU lock (Windows/Linux/web keep their original `timeout`).

On macOS `--offscreen` creates a hidden window at the exact requested `--width`/`--height`
(normal macOS windows clamp to the visible screen, e.g. requested 1920x1080 renders at
1710x985). T8ditor and `check_scene2_aspect.py --offscreen` pass it through; Linux/Steam Deck
keep their normal window type. Logs report the actual size in
`[LinuxFramework] Metal runtime ready (WxH)` and log one
`[LinuxFramework] WARNING: requested window WxH, got AxB` when a window's actual size differs
from the requested one. Use `--offscreen` for exact-size captures/timings and check the logged
size before quoting a resolution.

### Self-test windows, progress and exit codes

- `--compute-selftest`, `--fluid-selftest`, `--backyard-selftest` and
  `--webgpu-recovery-selftest` create their SDL window hidden (`SDL_WINDOW_HIDDEN`); a normal run
  stays visible (`[LinuxFramework] Window centred ... hidden=0` versus `hidden=1`).
  `--game-selftest` runs before framework startup and has no window.
- Long self-test loops pump window-close events and SIGTERM/SIGINT every few steps, log
  `[<Test>] progress: stage=... step=N of M` at info about every 5 s, and on a close/SIGTERM
  stop cleanly with `[<Test>] interrupted (<reason>) at step ...`, exit **130** when no gate
  failed (1 if a gate had already failed) and print no `PASS` line. `run-safe.sh` timeout alarm
  returns 124; direct SIGTERM to DayScene returns 130. Allow 600 s for `--backyard-selftest`.
- `--backyard-pick-test` selects scene 7 automatically, rejects a conflicting `--sceneFile`,
  defaults `--backyard-spawn` to 6 and `--backyard-spawn-seed` to 1, and finishes by itself
  after its dump (exit 0 PASS/SKIP, 1 FAIL); explicit `--backyard-spawn N` or
  `--backyard-spawn-seed N` wins, including small spawn counts that may fail.
  `--backyard-pad-test` selects scene 7, rejects a conflicting `--sceneFile`, keeps the
  default/raise-to-2 spawn rule, and exits 0 PASS/SKIP or 1 FAIL.
  `--backyard-restart-test N` requests a restart from the GUI phase every N frames (scene 8
  alternates Restart still / falling ball; scene 7 rebuilds the VOF solver) and applies it at
  the start of the next `OnUpdate`; use it with `--scene 8`, `--unattended --dump-frame M` and
  `--logLevel info` to check the deferred restart path without mouse input.
- `--logLevel` accepts only `error`, `info`, `debug`, `verbose`, `trace`, `0..4`; `warn` is not a
  level (an unknown value prints `[config] Unknown logLevel ...` and keeps the fallback). Use
  `--logLevel error` for timing runs.

### Gameplay suite

```powershell
& (Join-Path $SourceRoot 'bin\x64\Debug\DayScene.exe') --game-selftest
```

Expected current result: 78 registered checks pass, exit 0.
Any fail blocks completion. For external editor hosts, also use the
`t850-editor-extensions` skill and the external sample self-test/native workflow.

### D3D11 compute shader cache

From the repository root (`$SourceRoot` from section 1 is `T850`; define it here if you
skipped section 1):

```powershell
if (-not $SourceRoot) { $SourceRoot = (Resolve-Path .\T850).Path }
Set-Location $SourceRoot
pwsh .\scripts\validation\check_d3d11_compute_shader_cache.ps1
```

Clears `Shaders\.t8shadercache\d3d11` under `T850\bin\x64\Release`, then runs scene 8 twice with
`--api d3d11 --unattended --profileCpuOnly --profileFrames 120 --telemetry
--telemetryFrequencyFrames 1 --backyard-restart-test 20` (cold, then warm without clearing).
It reads the telemetry JSON and cache manifests: cold must compile (`shader.cache.misses > 0`,
`shader.compile > 0`); warm must report `shader.cache.misses = 0`, `shader.compile = 0`,
`shader.cache.hits > 0`, at least two `[Backyard8] Re-seeded:` log lines and `cs.dxbc`
manifests whose profile and driver signature carry `cs_5_0`, flags/config and the FXC version.
Expected last line: `[D3D11ComputeCache] PASS`, exit 0. Artifacts land under
`T850\build\diag\d3d11-compute-cache\`.

### Scene 8 Deck quality

```powershell
.\DayScene.exe --unattended --backyard8-quality-selftest
```

Expected: all checks PASS (31 lines on desktop, 29 under `OS_ANDROID`),
exit 0 — parsing including `full`, explicit-vs-JSON precedence (the env name
is folded into the explicit slot by `App.cpp`, so the self-test does not cover
env-vs-CLI itself), default `quality`, all Deck levels from
`Backyard8Fluid.json` (or the android block staying in force under
`OS_ANDROID`), `restDensityScale` application/default/validation, missing and
invalid level-key JSON checks, particle/depth-bias scaling, non-Deck base,
invalid-name rejection.
`--backyard8-quality <full|quality|balanced|fast>` selects a Deck level
(invalid names exit 1; `full` selects the unmodified base profile, default
`quality`); `T850_BACKYARD8_QUALITY` is the env fallback and
`T850_BACKYARD8_FORCE_DECK=1` forces Deck levels off-Deck.
Watch `[Backyard8][timing]` for sim/wall on scene 8 runs.

### Metal shader-flow checks (macOS)

Use `t850-metal-shaders` for the flow gates (`metal` strict native,
`spirv` strict translation, `--target ios` on the Mac) and
`t850-macos-build-run` for the build and run commands. In short: run the
same scene under both flows from `bin/macOS/Release`, require exit 0 and
zero `[ERROR]`, `source=native` only under `metal`, `source=translated`
only under `spirv`, and `target='ios' ... shaders=target` for the iOS
target run. Compare dumps with `t850-metal-shaders` section 4; match
`NOISE_RAW(4x4)` between baseline and candidate, and add
`--backyard-spawn-seed 1` for repeatable scene 7 dumps. Scene 2
(`q3dm6_mod_3`) exercises MASK cutout materials and scene 1 is all
OPAQUE; each material key prewarms only its own `NO_ALPHA_TEST` variant
(scene 1 logs only `noAlphaTest=1`; scene 2 logs both `noAlphaTest=0`
and `noAlphaTest=1` where keys are shared by MASK and OPAQUE/BLEND
materials; `--logLevel debug` logs `PSO created ... noAlphaTest=...`).

### Quake collision self-test

Run from the output directory (loads `Scenes/Q3/q3dm6.t8q3clip`):

```powershell
.\DayScene.exe --q3-collision-selftest --unattended
```

Expected: `[Q3CollisionSelfTest] PASS` and exit 0; it compares 20,000 grouped/linear sweeps
(0 differences) and 360 frames of Quake3 character movement on the real map.

### WebGPU recovery

The default consecutive recreation budget is 3. Override it with
`--webgpuRecoveryAttempts <1..10>`. Use `--webgpu-recovery-selftest` for one
recoverable loss and `--webgpu-recovery-stress-selftest` to prove three
recreations followed by clean exhaustion on the fourth loss. Stress replenishment exhaustion
exits 0; a window close/Escape/gamepad-back/SIGINT/SIGTERM interruption on Win32 logs
`[WebGPURecoverySelfTest] interrupted (<reason>)` and exits 130.

### Offline glTF

Run from output directory so dependencies are available:

```powershell
.\DayScene.exe --validateGltf Models/DamagedHelmet.glb
```

Expected: structural summary and exit 0.

### Runtime smoke

```powershell
.\DayScene.exe `
  --api d3d11 --scene 4 --sceneFile Scenes/DayScene.t8scene `
  --width 1280 --height 720 `
  --regressionFixedDt 0.0166666667 `
  --dumpSnapshot-seconds 1 `
  --logLevel info --logFile logs/runtime-smoke.log
```

Expected: new `dumps_d3d11_*`, backbuffer/snapshot, exit 0, no engine errors.

### T8ditor GUI smoke

Use explicit process wait:

```powershell
$log = Join-Path $PWD 'logs/editor-smoke.log'
$args = @('--api','d3d11','--sceneFile','Scenes/DayScene.t8scene','--dump-frame','30','--logFile',$log)
$p = Start-Process .\T8ditor.exe -ArgumentList $args -WorkingDirectory $PWD -PassThru
$p.WaitForExit()
if ($p.ExitCode -ne 0) { throw "Editor failed: $($p.ExitCode)" }
Select-String $log -Pattern '\[GameValidation\]|RT dump complete|\[ERROR\]'
```

## 5. Configuration Rule

DayScene reads JSON only with `--config PATH`:

```powershell
.\DayScene.exe --config config.json --api vulkan
```

Order: defaults, JSON root fields, nested JSON fields, CLI, validation. The launcher stores `config.json` state but launches with explicit CLI arguments.

## 6. Diagnose Failures

| Symptom | Next check |
|---|---|
| MSBuild missing | install a Visual Studio C++ host with v143; VS 2022 is preferred, while VS 2026 requires the v143 compatibility toolset |
| ARM64 compiler missing | install Host x64 to ARM64 tools |
| unresolved external, or Android `undefined symbol`, after a new file | `.vcxproj`, desktop CMake and `cmake/AndroidBuild.cmake` registration; run `check_change.py` (`t850-change-self-check`) |
| `Required Dawn package metadata is missing` | confirm the printed project path is the project you meant and the props file is missing there before running SetupDawn (`t850-error-triage`) |
| `Dawn setup changed (<file>)` | an unintended byte change, often only line endings: restore the bytes. After an intentional translator edit, rerun setup; it does not rebuild unchanged packages (`t850-error-triage`) |
| `--api gl`, `d3d11` or `d3d12` ignored on Linux | Linux and Android force Vulkan; use `t850-windows-remote-host` |
| newer MSVC ABI in vcpkg library | rerun setup and verify the v143 host/toolset pin; ARM64 CI also requires the tracked v143 overlay triplets |
| missing DLL | run from output dir and inspect post-build copies |
| missing asset | cloud status/dependency list; use resource-relative path |
| device lost/black frame | log + visual capture; do not accept image |
| native exception, assert dialog, unexplained exit | use `t850-crash-debugging`; capture CDB (Windows) or macOS/Simulator crash-helper stack before editing |
| config seems ignored | was `--config` supplied? check CLI override and `[config]` warnings |

## 7. Finish

For shared/game Framework changes, run at least x64 Debug and ARM64 Debug. For final work, run Debug+Release on both and Release self-tests.

Remove only generated smoke dumps/logs you created. Preserve accepted visual references.

Detailed docs:

- `documentation/development/windows-build-and-run.md`
- `documentation/development/runtime-configuration.md`
- `documentation/development/cloud-assets.md`
- `documentation/testing/verification.md`
