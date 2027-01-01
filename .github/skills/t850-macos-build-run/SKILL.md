---
name: t850-macos-build-run
description: "Use when building, configuring, running or testing T850 on macOS (arm64): toolchain and vcpkg setup, Debug/Release and editor builds, native-only builds, starting scenes, --api metal and --api vulkan (MoltenVK), --shaderFlow, self-tests, scene 8, pictures, or expected macOS errors. Read this before t850-metal-backend internals."
argument-hint: "State configuration (Debug/Release), build directory, scene or self-test, API and shader flow, and whether cloud assets are downloaded."
---

# T850 macOS Build and Run

This skill owns macOS build and run commands. Backend internals (frames in
flight, rings, readback, binding caches) live in `t850-metal-backend`.
Crash stacks and `run-safe.sh` exit codes live in `t850-crash-debugging`.

All commands below start at the repository root unless a `cd` is shown.
Several agents on one machine share one lock with `lockf`: one build and
one Simulator at a time. Commands below show the plain form; wrap them
in that lock when agents share the machine. Never build into
`build/metal-port` (that holds the crash-helper dylibs).

## 1. Toolchain and dependencies

macOS arm64 only. The CMake branch accepts `arm64` only. Full Xcode is
needed (from the App Store or developer.apple.com, installed in
`/Applications`): the Command Line Tools alone are not enough, because
`BuildMacRelease.sh` selects Xcode through `t850_select_xcode` and
stops if none is found. From the repository root:

```bash
# Install full Xcode from the App Store or developer.apple.com first.
sudo xcodebuild -license accept
bash T850/scripts/macos/SetupMacToolchain.sh
export PATH="$HOME/.local/bin:$PATH"
```

`SetupMacToolchain.sh` installs user-level CMake, Ninja, pkgconf and MoltenVK
into `$HOME/.local/opt` (links in `$HOME/.local/bin`) and initialises the
pinned `Librerias/vcpkg` submodule. The CI helper `T850/scripts/macos/ci_env.sh` pins Xcode 27.3
in CI (`GITHUB_ACTIONS`: exact 27.3, preferring
`/Applications/Xcode_27.3.app`); locally it accepts 27.3 or newer
(compared numerically, so 27.10 is newer than 27.3; one warning only when
newer than 27.3) and stops older versions with "27.3 or newer". It sets
macOS minimum 14.0; `BuildMacRelease.sh` calls it.

vcpkg packages install during CMake configure (`T850_AUTO_INSTALL_VCPKG_DEPS`,
default ON, `arm64-osx` triplet): draco, glslang, joltphysics,
recastnavigation, spirv-cross, vulkan-headers, vulkan-loader,
vulkan-memory-allocator, `sdl3[vulkan]`, imgui with the metal binding, and
imguizmo when the editor is built. MoltenVK is not a vcpkg port at the pinned
commit; the setup script installs the official release. If `vcpkg` is missing
or at the wrong revision, run from the repository root:

```bash
bash T850/scripts/macos/PrepareVcpkg.sh --help
bash T850/scripts/macos/PrepareVcpkg.sh
```

Cloud assets are not in a clean clone. Scenes that need them fail with
`Models/SponzaEsc.glb` / texture `not found, loading checker` errors and
exit 1. Download them once from the repository root:

```bash
python3 T850/steamdeck/DownloadCloudAssets.py
```

`--check-only` verifies without downloading (exit 2 when files are
missing, 0 when all are present; trust the script output). Self-tests
do not need cloud assets.

## 2. Build Debug, Release and the editor

The script builds both `DayScene` and `T8ditor` (`T850_BUILD_EDITOR=ON`) and
stages `config.json` plus asset links beside the binaries in
`T850/bin/macOS/<Config>/`. Start at the repository root:

```bash
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release
bash T850/scripts/macos/BuildMacRelease.sh --configuration Debug
```

Options: `--build-dir DIR` (default `T850/build/macos-release`), `--jobs N`
(default 3, capped at 3 on GitHub Actions), `--deployment-target VER`
(default 14.0), `--clean`. Use a separate build directory per
configuration. Native-only build (no glslang/SPIRV-Cross translator;
always on for iOS):

```bash
cmake -S T850 -B T850/build/macos-native-only -G Ninja -DCMAKE_BUILD_TYPE=Release -DT850_METAL_NATIVE_ONLY=ON -DT850_BUILD_EDITOR=OFF
cmake --build T850/build/macos-native-only --target DayScene -j 4
```

It writes `T850/bin/macOS-NativeOnly/Release/DayScene`. `--shaderFlow spirv`
is rejected there: the message names `T850_METAL_NATIVE_ONLY` and says to
use `auto` or `metal`. A profiling build is a separate configure with
`-DT850_ENABLE_GPU_PROFILING=ON` (see `t850-apple-performance`); it still
writes to `T850/bin/macOS/<Config>/`, so rebuild the normal configuration
afterwards if you need that binary again.

### Launcher (`T850Launcher.app`)

Build the SwiftUI launcher (arm64, macOS 14.0, ad-hoc signed; sources in
`T850/macos/launcher/`; uses the compact scene catalog
`T850/scripts/scenes.json`):

```bash
bash T850/scripts/macos/BuildMacLauncher.sh
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --selftest
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --print-command
bash T850/scripts/macos/TestMacScripts.sh
python3 T850/scripts/validation/check_scene_catalog.py
```

Inside the source tree the app has source mode: macOS or iPhone Simulator,
Debug/Release, BUILD/REBUILD/CANCEL with a live build output panel calling
`BuildMacRelease.sh` / `BuildIOS.sh --simulator-only` (`--clean` for REBUILD), settings in its
own UserDefaults, and a Download Assets button (`DownloadCloudAssets.py`).
RUN on macOS uses `bin/macOS/<Config>/DayScene` in that folder and says
"Build first (click BUILD)" when it is missing; RUN on Simulator calls
`scripts/ios/RunIOSSimulator.sh --app bin/iOS-Simulator/<Config>/DayScene.app --
<args>` (uses an already booted Simulator, else boots iPhone 17e once and
leaves it booted; never a second). Scene 4 defaults to
`Scenes/Q3/q3dm6_mod_3_jolt.t8scene` (same as Windows);
`Scenes/HeightmapExample.t8scene` stays in the scene-file list. In the release
zip the same app sits next to `T850.sh` and runs only, starting `T850.sh`
(`--download-only` for Download Assets). Closing the window during a build or
download asks once and stops the whole process group. For headless checks,
`--selftest` covers every control/argument and `--print-command` prints the
exact command (both modes; `--print-command --editor`, `--scene N`,
`--platform simulator`, `--configuration Debug` work too).

## 3. Start scenes

Build the crash helpers once (any directory):

```bash
bash T850/scripts/macos/BuildCrashStack.sh
```

### Scenes 0-8

Scene order is fixed in `T850/DayScene/Application.cpp` (0 Sandbox,
1 DayScene, 2 Quake3Mock, 3 RagdollEditor, 4 SceneTemplate, 5 VoxelScene,
6 MinecraftScene, 7 Backyard VOF water, 8 Backyard8 PBF water). All nine
run on macOS Metal and in the iOS Simulator (see `t850-ios-build-run`).

| Scene | Needs | Notes |
|---|---|---|
| 0 Sandbox | cloud assets (demo helmet `Models/DamagedHelmet.glb`) | Demo helmet by default. |
| 1 DayScene | cloud assets (Sponza model and textures) | Exits 1 without them. |
| 2 Quake3Mock | `--sceneFile Scenes/Q3/q3dm6_mod_3.t8scene` for the real level | Bare `--scene 2` loads the demo helmet instead. |
| 3 RagdollEditor | cloud assets (demo helmet `Models/DamagedHelmet.glb`) | `--sceneFile` for authored content. |
| 4 SceneTemplate | `--sceneFile` | No CLI default file: the launcher defaults scene 4 to `Scenes/Q3/q3dm6_mod_3_jolt.t8scene` (same as Windows; starts/draws on Metal); `Scenes/HeightmapExample.t8scene` is still selectable in the launcher. Bare `--scene 4` is blank. |
| 5 VoxelScene | nothing | |
| 6 MinecraftScene | nothing | |
| 7 Backyard (VOF water) | `--backyard-spawn-seed 1` for repeatable pictures | Without a seed, the spawn/material RNG state differs between runs (ball spawn and material state); the VOF solver itself repeats, SSAO noise can differ. |
| 8 Backyard8 (PBF water) | `--backyard-start water` (or `lake` / `balls`) | Default start mode is `lake` (`startMode: 2` in `Backyard8Fluid.json`); use `water` for captures. |

### Look at it

From the output directory, plain, no wrapper:

```bash
cd T850/bin/macOS/Release
./DayScene --scene 8
```

It stays open until closed. Add the table arguments above for scenes
that need them (for example `--sceneFile` for scenes 2 and 4).
The editor starts the same way:

```bash
./T8ditor --sceneFile Scenes/DayScene.t8scene
```

Return to `T850/` with `cd ../../..` or to the repository root with
`cd ../../../..`.

### Automatic run

From the output directory, run GPU programs through `run-safe.sh` (it
sets the crash helper in the child and applies the time limit). Pass
`--unattended` and an explicit `--scene`; environment variables go in
front of the wrapper. Do not wrap it in another `lockf` or `timeout`.

- Stop a program only by the process number you saved when you started it. Never `pkill`, `killall`, or `kill` with the result of `pgrep -f`: the same words can be in the command line of another agent, the server, or a user's program. `run-safe.sh` starts the program as its child; to signal it, take the child of the saved process number (`pgrep -P <saved number>`) and check its name with `ps` before the kill.
- Delete a folder whose path comes from an option or environment variable only through `t850_remove_dir` in `ci_env.sh` (it refuses empty, relative or `..` paths, `/`, home, the repository root, `T850/`, their parents, git-tracked folders, and `.git` or git metadata folders, comparing resolved real-case paths).

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 120 ./DayScene --game-selftest --unattended
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 1 --width 1280 --height 720 --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
MTL_DEBUG_LAYER=1 ../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --compute-selftest --api metal --unattended
../../../scripts/macos/run-safe.sh 120 ./DayScene --fluid-selftest --api metal --unattended
../../../scripts/macos/run-safe.sh 180 ./DayScene --unattended --api metal --scene 8 --backyard-no-hud --backyard-start water --postProcessMode compute --dump-frame 90 --logLevel info
../../../scripts/macos/run-safe.sh 120 ./T8ditor --api metal --sceneFile Scenes/DayScene.t8scene --dump-frame 30 --unattended
```

Expected on a Release build with cloud assets downloaded: `--game-selftest`
exits 0 with 78 `PASS` and 0 `FAIL` lines; scene 1 dumps log
`RT dump complete` with 18 PPM dumps and 0 `[ERROR]` lines; compute and fluid
self-tests exit 0; scene 8 dumps 7 PPM dumps with 0 `[ERROR]` lines; T8ditor
dumps 10 PPM dumps. Dump counts are PPM counts; the directories also
contain `snapshot.json` (+1 file). A bare automatic run with no
`--dump-frame` runs until the `run-safe.sh` time limit (exit 124).

Scene 8 regression (from `T850/`, the script drives DayScene itself):

```bash
python3 scripts/validation/backyard8_regression.py --api metal --day-scene bin/macOS/Release/DayScene
```

It runs nine captures plus two water-level checks against
`scripts/validation/backyard8_references.json`. Scene 8 never repeats
exactly: frame 300 allows a 5-pixel bounding-box difference and a
single one-pixel miss at that limit happens by chance, so repeat the
check several times before looking for a bug.

The release gate script runs the self-test plus the shader checks:

```bash
bash T850/scripts/macos/TestMacRelease.sh --configuration Release --expected-pass 78
bash T850/scripts/macos/TestMacRelease.sh --configuration Debug --expected-pass 78 --day-scene "$PWD/T850/bin/macOS/Debug/DayScene"
```

The second command needs an absolute `--day-scene` path (the script checks
it from the current directory). Its final PASS line still says "macOS
Release tests" even for Debug; trust the exit code, not the wording.

For a bounded engine-side timing run, `--benchmark` exits on Apple hosts
and writes a `benchmark_stats_*.json` beside the binary:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --benchmark --benchmarkFrames 60 --unattended --logLevel error
```

Verified on a Release build: exit 0, JSON with `frameCount: 60` and
`finishReason: "fixed_frame_count"`. For GPU timestamps and frame
measurement rules see `t850-apple-performance` and `t850-profiling`.

## 4. Metal and Vulkan (MoltenVK)

`--api metal` is the native Metal backend and the macOS default.
`--api vulkan` selects MoltenVK and needs the ICD path. From
`T850/bin/macOS/Release`, plain:

```bash
export VK_DRIVER_FILES="$HOME/.local/opt/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
./DayScene --api vulkan --scene 8
```

Without the export, `--api vulkan` fails with `SDL window creation
failed: Installed Vulkan Portability library doesn't implement the
VK_KHR_surface extension`. The automatic form goes through
`run-safe.sh` with `--unattended` and `--dump-frame` as in section 3.
Check the log line `[LinuxFramework] Vulkan runtime ready (WxH)` (or
`Metal runtime ready`). Shader flows:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow metal --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow spirv --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow metal --target ios --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
```

`auto` (default) tries the native `.metal` twin first, then falls back per
shader to HLSL -> SPIR-V -> MSL. `metal` is strict native (0
`source=translated` expected). `spirv` is strict translation (0
`source=native` expected). `--target ios` on macOS selects the 32-byte
GBuffer layout and `Shaders/targets/ios/` shaders; check
`target='ios' ... shaders=target` in the log. Flow details and twin rules
live in `t850-metal-shaders`; frame and readback rules live in
`t850-metal-backend`.

Window size: a normal macOS window is clamped to the visible screen and the
log warns `[LinuxFramework] WARNING: requested window WxH, got AxB`. Use
`--offscreen` for an exact-size hidden window:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 180 ./DayScene --api metal --scene 1 --offscreen --width 1920 --height 1080 --dump-frame 1 --unattended --logLevel info
```

Verify the logged `Metal runtime ready (1920x1080)` and `hidden=1` before
quoting a resolution.

## 5. Pictures

Frame dumps land in `dumps_metal_f<N>_<timestamp>/` beside the binary
(18 PPM dumps for scene 1, 7 for scene 8, 10 for the T8ditor run above;
each directory also holds `snapshot.json`).
Compare two dump directories with:

```bash
python3 T850/scripts/compare_dumps.py --help
python3 T850/scripts/compare_dumps.py REFERENCE_DIR CANDIDATE_DIR
```

Replace the two directories with real dump paths. Start from the
repository root, or run `python3 scripts/compare_dumps.py` from `T850/`.
Clean generated `dumps_*` folders from the source tree after a run unless
they are evidence you keep. Generated `Shaders/.t8shadercache` and `logs/`
are the same.

## 6. Expected errors

| Symptom | Cause to check first |
|---|---|
| `run-safe: crash helper missing ... exit 65` | Run `BuildCrashStack.sh` first. |
| `run-safe` exits 124 | Time limit hit. A bare scene run is expected to hit it. |
| `run-safe` exits 99 | macOS wrote a crash report; stop and report it. |
| Scene 1 exits 1, `SponzaEsc` not found | Cloud assets missing; run the downloader in section 1. |
| `Metal shader flow 'spirv' requires the SPIR-V translator` | Native-only build; use `auto` or `metal`. |
| `GPU timestamp profiling is not compiled into this build` | `--profileGpu` on a build without `-DT850_ENABLE_GPU_PROFILING=ON`. |
| Xcode version error from `ci_env.sh` | Install full Xcode 27.3 or newer (CI: exact 27.3) or set `T850_XCODE_DEVELOPER_DIR`. |
| `T850Launcher.app` says it cannot find `T850.sh`, or a launched DayScene/T8ditor exits at once | Quarantine/Gatekeeper (possibly translocation from a browser-downloaded zip): allow the blocked item in **System Settings → Privacy & Security** with **Open Anyway**, or run `xattr -dr com.apple.quarantine T850-macOS-arm64-Release` (or `xattr -d com.apple.quarantine DayScene T8ditor T850.sh T850Launcher.app lib/*.dylib`). Do not disable Gatekeeper; the launcher resolves the original folder via `SecTranslocate...` and shows these steps with exit code/last output if `T850.sh` cannot be found. |

## Tested / not tested

Tested: Debug and Release builds of DayScene and T8ditor, native-only
build, all nine scenes on Metal and MoltenVK, self-tests,
shader flows, scene 8 regression, the release scripts, and the native
launcher (`BuildMacLauncher.sh`, `--selftest`, `--print-command`, package
and source fixtures, `RunIOSSimulator.sh` fake-simctl cases).
Not tested: physical iPhone behaviour (that is `t850-ios-build-run`),
Windows and Steam Deck builds, and interactive window resize/suspend.

Source: [macOS build and run](../../../documentation/platform/macos.md),
[Metal backend plan](../../../documentation/rendering/metal-backend-plan.md),
[T850 macOS scripts](../../../T850/scripts/macos/BuildMacRelease.sh).
