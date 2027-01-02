---
name: t850-crash-debugging
description: "Use when T850 crashes, asserts, exits with a native exception code, shows Abort/Retry/Ignore, needs a CDB call stack, requires dump analysis, must run unattended under WinDbg/CDB, or needs the macOS/iOS Simulator crash helper ([CRASH] call stack)."
argument-hint: "State executable, arguments, configuration/platform (Windows CDB or macOS/iOS Simulator helper), and whether reproducing live or analyzing a dump."
---

# T850 Native Crash Debugging

Use this workflow for Windows native crashes and Debug CRT assertions (CDB), and for macOS/iOS Simulator crash stacks with the crash helper. Capture the stack before changing code.

## 1. Establish Paths

```powershell
$RepoRoot = git rev-parse --show-toplevel
$SourceRoot = Join-Path $RepoRoot 'T850'
$Output = Join-Path $SourceRoot 'bin\x64\Debug'
$Exe = Join-Path $Output 'DayScene.exe'
```

Run from the executable output directory so runtime assets and DLLs resolve.

## 2. Install and Locate CDB

```powershell
winget install --id Microsoft.WinDbg --exact `
  --accept-package-agreements --accept-source-agreements --silent

$Package = Get-AppxPackage Microsoft.WinDbg
$Cdb = Join-Path $Package.InstallLocation 'amd64\cdb.exe'
if (-not (Test-Path $Cdb)) { throw 'x64 CDB was not found' }
& $Cdb -version
```

Use `x86\cdb.exe` or `arm64\cdb.exe` only for a matching target architecture.

## 3. Prevent the CRT Assertion Dialog

DayScene and T8ditor call `t850::InstallUnattendedCrtReportHook()` at the first line of `main` in Windows Debug builds.

The hook is implemented in:

```text
Framework/include/debug/CrashDiagnostics.h
Framework/src/debug/CrashDiagnostics.cpp
```

Its CRT report hook handles `_CRT_ASSERT`, sets `*returnValue = 1` (Retry), and returns `TRUE`. This suppresses Abort/Retry/Ignore while preserving `_CrtDbgBreak()`, so CDB receives `0x80000003` immediately.

For another executable, call this before configuration, logging, threads, windows, or renderer initialization:

```cpp
int main(int argc, char** argv) {
  t850::InstallUnattendedCrtReportHook();
  // ...
}
```

Do not automate clicking Retry. Desktop-dialog automation is focus-sensitive and can hang unattended runs. Fix the process startup instead.

## 4. Reproduce and Capture the Stack

Build Debug first:

```powershell
Set-Location $SourceRoot
.\scripts\build.ps1 -Config Debug -Platform x64
```

Launch under CDB:

```powershell
Set-Location $Output
$SymbolCache = Join-Path $RepoRoot '.symbols'
$Symbols = "srv*$SymbolCache*https://msdl.microsoft.com/download/symbols;$Output;$(Join-Path $SourceRoot 'Lib\Debug\x64')"
$CdbLog = Join-Path $Output 'logs\crash-cdb.log'
$ProgramArgs = @(
  '--api','d3d11',
  '--scene','5',
  '--width','1280','--height','720',
  '--logLevel','debug',
  '--logFile','logs\crash-engine.log'
)
$ExceptionHandler = '.echo ===== APPLICATION EXCEPTION =====; .exr -1; .ecxr; r; kv; !analyze -v; q'
$CdbCommands = 'sxe -c "' + $ExceptionHandler + '" 80000003; ' +
               'sxe -c "' + $ExceptionHandler + '" av; g'

& $Cdb -g -G -lines -y $Symbols -logo $CdbLog `
  -c $CdbCommands `
  $Exe @ProgramArgs
```

`-g` skips CDB's loader breakpoint and `-G` ignores the normal process-termination breakpoint. The `sxe -c` handlers emit analysis only for a real CRT breakpoint or access violation. Do not append analysis commands after a plain `g`: a normal timed `exit(0)` would otherwise be mislabeled as an application exception.

Require these before diagnosing:

- `ExceptionCode` or assertion text;
- first application-owned frame;
- source file and line;
- at least five caller frames;
- engine log tail from the same process.

Ignore unrelated DLL loader messages unless they appear in the faulting stack.

## 5. Read the Important Stack Lines

```powershell
Select-String $CdbLog -Pattern `
  'APPLICATION EXCEPTION|ExceptionCode|Assertion|Access violation|STACK_TEXT|DayScene!|T8ditor!|FAILURE_BUCKET' `
  -Context 0,3
```

Classify common native exit codes:

| Code | Meaning |
|---|---|
| `0x80000003` | breakpoint, commonly Debug CRT/STL assertion |
| `0xC0000005` | access violation |
| `0xC0000409` | stack buffer overrun/fail-fast; on WebGPU, first read stderr for a Tint compiler abort (`t850-error-triage`) |
| `0xE06D7363` | unhandled MSVC C++ exception |

A missing frame dump after a timed capture is not itself a diagnosis. Check the native exit code and CDB stack.

For a confirmed WebGPU device-loss error, use the framework recovery harness
before treating the clean shutdown as an ordinary crash:

```powershell
.\DayScene.exe --webgpu-recovery-selftest --offscreen
.\DayScene.exe --webgpu-recovery-stress-selftest --offscreen
```

The default budget is three consecutive recreations. The stress case must
recreate three times, report exhaustion on the fourth injected loss, and exit
without an unhandled exception. Use CDB when teardown/recreation itself faults.

## 6. Analyze an Existing Dump

```powershell
$Dump = 'C:\path\DayScene.dmp'
& $Cdb -z $Dump -lines -y $Symbols `
  -c '.reload; !analyze -v; .exr -1; .ecxr; r; kv; q'
```

If symbols do not resolve:

```text
.sympath
!sym noisy
.reload /f DayScene.exe
lmvm DayScene
```

Verify that the PDB timestamp/GUID matches the executable that produced the dump.

## 7. Fix and Prove It

1. Fix the first invalid engine assumption, not the STL/CRT assertion site.
2. Add a defensive boundary check when malformed runtime state could recur.
3. Rebuild the same Debug target.
4. Rerun the identical CDB command without interaction.
5. Require normal process exit or the expected timed dump.
6. Search the new CDB log for assertion/exception markers.
7. Run the focused test and then the broader gate appropriate to the touched subsystem.

A successful unattended timed-dump proof looks like:

```text
CDB exit 0
RT_Dump_BackBuffer.ppm exists
snapshot.json exists
no Assertion / 80000003 / Access violation in CDB log
```

Check only the explicit marker for automated runs:

```powershell
$Exceptions = @(Select-String $CdbLog -Pattern '===== APPLICATION EXCEPTION =====')
if ($Exceptions.Count) { throw "CDB captured $($Exceptions.Count) application exception(s)" }
```

## 7b. Loading-cancel and VMA-leak checks

A quit that arrives while `CreateAssets()` is running can throw `LoadingCancelled` from a
`LoadingProgress` pump inside `CreateShader`/`CreateTexture`/`CreateRT` or a `ScopedStep`.
The hidden DayScene option `--loadingQuitAt N` (not in `--help`) reproduces that
deterministically: progress event N pushes the normal `SDL_EVENT_QUIT` (exactly like a
window close) through `LoadingProgress.cpp`, so `ProcessInput()` sets `m_alive=false` and
`RequestCancel()`; on Android (no SDL video queue) it calls `RequestCancel()` directly. N=0, or an
N larger than the scene's progress-event total, logs the total in `LoadingProgress::Clear()`
and then quits cleanly after loading (Clear raises the normal quit once if event N was not
reached). Drive it with the validation script, which runs every command through
`scripts/macos/run-safe.sh` from the executable output directory with `T850_LOCKED` unset:

```bash
python3 T850/scripts/validation/test_loading_quit.py \
  --scenes "0 1 2 3 4 5 6 7 8" --samples 5 --seconds 180
# targeted: --scenes "7" --samples 3 --log-dir ../loading-quit-logs
# exact steps / scene-file: --extra-quits "0:193,228 1:289" \
#   --scene-arg "2=--sceneFile Scenes/Q3/q3dm6_mod_3.t8scene"
```

The script first counts each scene's progress events (`--loadingQuitAt 0`), then samples
indices and requires exit 0, `[App] Loading cancelled by quit request`,
`ImGuiSystem] Shutdown complete`, `[Vulkan] Driver destroyed`, no VMA leak line, no assert and
no `VUID-`. A Debug Vulkan run aborts (crash helper exit 134) if a half-built object's
`Destroy()` leaks: VMA names allocations with `vmaSetAllocationName()`, and
`VMA_LEAK_LOG_FORMAT` (defined before `vk_mem_alloc.h` in `VulkanDriver.cpp`) logs
`[Vulkan][VMA] ...` via `T8_LOG_ERROR` in every build, so a leftover allocation appears in the
log and fails the script even in Release; Debug also keeps VMA's assert. D3D12/Metal do not
have the VMA report — use their validation/debug layers.

A Debug-only `Assertion failed: ... "Vulkan frame fence already signaled before submit"` (or
`[ERROR] [Vulkan] Frame fence already signaled before <path> submit: slot=...`) means
`WaitForFrameSlot`/`WaitForGPU`/`CompleteFrame` fence bookkeeping skipped a slot reset; it is a
real fencing bug, not noise. With the fix, `WaitForGPU()` clears `m_frameSlotWaited` only when
`!m_frameStarted` and it actually submitted empty fences.

## 7d. Scene reload memory regression

To reproduce a scene-reload leak or verify a reload fix without clicking any
menu, run the scene with the built-in reload test (from the output directory):

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 300 ./DayScene --api metal --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
../../../scripts/macos/run-safe.sh 300 ./DayScene --api vulkan --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
# scene 4 requires its scene file
../../../scripts/macos/run-safe.sh 300 ./DayScene --api metal --scene 4 \
  --sceneFile Scenes/DayScene.t8scene --unattended --scene-reload-test 30 8 --logLevel info
```

It calls `App::LoadScene` like the tour, waits `<frames>` rendered frames
between reloads, and logs `[SceneReloadTest] reload=N/count` with process
footprint, live malloc, mesh-pool used/live/staging/GPU bytes, mesh/material
asset counts and live Jolt body/ragdoll counts. Exit code is 1 when the last
reload differs from the first (or when `--scene-reload-test` arguments are
missing/invalid); 0 on `PASS`. Use it before/after a change as the reproduction
and the regression check; scene 1 must show one physics body and flat pool
bytes across reloads. Pressure-relief timing appears once per scene load in
`[Memory] scene load end (...)`.

## 7c. Mali Vulkan device loss from an out-of-bounds shader load

A Vulkan run that loses the device repeatedly and has no CPU crash stack can be a shader
out-of-bounds load, not a host bug. On the Android Mali tablet, scene 8 showed heavy
artifacts and flickering at once; the app's logcat had 47 to 69 `VK_ERROR_DEVICE_LOST`
messages in 10 seconds (about 5-7 per second), while the engine itself logged no `[ERROR]`
line. **First search the app's logcat for `VK_ERROR_DEVICE_LOST`**: the engine log can look
clean.

HLSL evaluates both sides of `?:`, `&&` and `||`: `cond ? a[i] : 0u` still loads `a[i]`
when `cond` is false. A conditional arm or condition such as `i < n ? counts[i] : 0u` or
`(lane & s) ? a[(lane & ~(s - 1u)) - 1u] : 0u` reads past the buffer or at `a[-1]`
(`0xFFFFFFFF`) on Mali; desktop GPUs often ignore it, so the same shader can render
normally elsewhere. `CS_PbfSortCells.hlsl`'s prefix scan did this in every group.

The cause was found by switching the PBF dispatches off in groups, then one after the
other, until the device losses stopped; the first bad dispatch was the sort-cells
(`CS_PbfSortCells`) dispatch. Check the shader path, not a CDB/crash stack: run
`python3 T850/scripts/validation/check_compute_spirv.py --conditional-only` (catches array
loads in `?:`/`&&`/`||`/`if`/`for`/`while` whose index shares identifiers with the guard
and lacks a visible clamp/mask), then compile the fixed kernel and inspect its SPIR-V:
the `OpAccessChain` index must come from `OpUMin`/`OpBitwiseAnd` (or a branch), not a raw
wrapping subtraction. Prefer selecting a valid index (`min(i, bins - 1u)`,
`(... - 1u) & 255u`) or using a real `if` branch; do not rely on the GPU ignoring the
unselected arm. See `t850-compute-kernel` for the HLSL rule and examples.

## 8. Reporting

Report:

- exception code;
- exact top application stack frames;
- root invalid assumption;
- files changed;
- identical CDB rerun result;
- focused build/test/dump result;
- any remaining backend-specific risk.

## 9. macOS and iOS Simulator Crash Helper

Build/run entry points: `t850-macos-build-run` and `t850-ios-build-run`.
On macOS and the iOS Simulator there is no CDB. Build the `crashstack` dylibs
from `T850/scripts/macos/crashstack.c` (the source is tracked; the dylibs are
ignored build output under `T850/build/metal-port/`). Run the script from the
repository root or anywhere:

```bash
T850/scripts/macos/BuildCrashStack.sh
```

Equivalent commands from `T850/`:

```bash
mkdir -p build/metal-port
clang -dynamiclib -mmacosx-version-min=14.0 \
  -o build/metal-port/crashstack-macos.dylib scripts/macos/crashstack.c
xcrun --sdk iphonesimulator clang -dynamiclib \
  -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -mios-simulator-version-min=17.0 \
  -o build/metal-port/crashstack-iossim.dylib scripts/macos/crashstack.c
```

**Standard way for macOS tests: `T850/scripts/macos/run-safe.sh`.** GPU
programs start through it: DayScene, T8ditor, and validation scripts that drive
them. Self-compiled programs that do not use the GPU (`hlsl2spv`, parsers, unit
checks, in any folder) use `T850_LOCKED=1 T850/scripts/macos/run-safe.sh
<seconds> <program> ...`: this skips the GPU queue while keeping the crash
helper. Compilers, Python, CMake, git and Apple tools start normally without
`run-safe.sh`. Environment variables go in front. Run from the output directory
(`T850/bin/macOS/Release`) for DayScene/T8ditor:

```bash
cd T850/bin/macOS/Release
MTL_DEBUG_LAYER=1 ../../../scripts/macos/run-safe.sh 120 ./DayScene \
  --api metal --scene 1 --unattended --dump-frame 90
# T8ditor and other programs use the same wrapper
../../../scripts/macos/run-safe.sh 120 ./T8ditor --api metal \
  --sceneFile Scenes/DayScene.t8scene --dump-frame 30 --unattended
```

`run-safe.sh` sets `DYLD_INSERT_LIBRARIES` in the child directly before exec
(so the helper actually loads), checks the program's libraries first, exports
`ASAN_OPTIONS`/`UBSAN_OPTIONS` (`detect_container_overflow=0`, `exitcode=77`),
takes the GPU lock `/private/tmp/t850-gpu.lock` (`lockf -k -t 1800`) unless
`T850_LOCKED=1` (set it when already inside that lock or for a non-GPU
self-compiled program to skip the queue), and applies the time limit. Do not wrap it in `lockf` or `timeout`. Why: macOS strips `DYLD_*`
whenever it starts its own tools (`timeout`, `perl`, `bash`, `sh`, `env`,
`lockf`), so `DYLD_INSERT_LIBRARIES=... timeout ... ./DayScene` never loads the
helper. Direct use works only when the program is started directly with no
intervening tool:

```bash
# macOS binary started directly (no timeout/perl/bash/env/lockf in between)
DYLD_INSERT_LIBRARIES="$PWD/../../../build/metal-port/crashstack-macos.dylib" \
  ./DayScene --api metal --scene 1 --unattended --dump-frame 90

# iOS Simulator through simctl (SmokeTestIOS.sh auto-detects this file)
SIMCTL_CHILD_DYLD_INSERT_LIBRARIES="<abs>/T850/build/metal-port/crashstack-iossim.dylib" \
  xcrun simctl launch --console --terminate-running-process <udid> com.t850.dayscene ...
```

Exit codes: 64 usage, 65 missing helper (run `BuildCrashStack.sh`), 66 not a
program, 67 missing library, 124 time limit, 77 ASan/UBSan build ended, 99
macOS wrote a crash report (stop and report; check
`~/Library/Logs/DiagnosticReports`). On a crash (SIGABRT, SIGSEGV, SIGBUS,
SIGILL, SIGTRAP, SIGFPE) the helper prints `[CRASH] call stack:` and the
backtrace to stderr and exits with `128+signal` (134 for SIGABRT, 139 for
SIGSEGV), so macOS writes no crash report and shows no dialog. Run from the
output directory so `dumps_metal_*`/`config.json` resolve beside the run and
the `[CRASH]` stack lands in the same place. Quick Objective-C checks also wrap
`main` in `@try/@catch` and print the exception so an uncaught `NSException`
never opens a dialog. `scripts/ios/SmokeTestIOS.sh`
picks up `build/metal-port/crashstack-iossim.dylib` automatically when present
(`--crash-helper` / `--no-crash-helper` override). The smoke test uninstalls
the app again at the end, so re-install it before a manual launch. For the
full run procedure, see `t850-macos-build-run` and `t850-ios-build-run`.

Related documentation:

- `documentation/debug/diagnostics.md`
- `documentation/debug/visual-regression.md`
- `documentation/testing/verification.md`
