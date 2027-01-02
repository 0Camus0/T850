# Continuous Integration and Release Packaging

Status: verified locally 2026-12-30 on arm64 macOS (Apple M5, macOS 27.3.1,
Xcode 27.3 with iOS 27.3 SDK, CMake 4.5.2, Ninja 1.13.2, pinned
`T850/Librerias/vcpkg`); the Windows release validator was exercised with a
portable PowerShell 7 on the same host. A real GitHub Actions run is still
required to confirm the hosted `xcode-27` image, cache behaviour and Simulator
runtime.

Workflow: [`.github/workflows/build.yml`](../../.github/workflows/build.yml).
Triggers: pushes to `master` and `microsoft_webgpu_branch`, pull requests
against either branch, and `v*` tags.

## Jobs

| Job | Runner | Purpose / gates |
|---|---|---|
| `validate-build-registration` | `windows-latest` | MSBuild/CMake source registration, launcher routing, Minecraft atlas mappings |
| `build` | `windows-2022` (Win32/x64), `windows-11-arm` (ARM64) | Debug/Release matrix, gameplay self-test, WebAssembly bundle on x64 Release |
| `browser-webgpu` | `windows-2022` (x64), `windows-11-arm` (ARM64) | Native Edge WebGPU compute and device-loss recovery tests |
| `android` | `windows-latest` | `arm64-v8a` and `x86_64` Release APKs |
| `steamdeck` | `ubuntu-latest` | Steam Runtime build, launcher script test, `T850-SteamDeck-Release.tar.gz` |
| `macos` | `xcode-27` | macOS arm64 Release build of DayScene + T8ditor, native `T850Launcher.app` build/selftest/print-command, `TestMacScripts.sh`, 78-PASS self-test, shader audits, package + read-only/clean-env verification |
| `ios` | `xcode-27` | iOS Simulator + device Release builds, `plutil`/`vtool`/codesign checks, zips (also uploaded when the smoke test fails), bounded Simulator smoke test on the app's own log and dump files, failure-log artifact |
| `release` | `windows-latest` | Tag-only (`v*`): assemble release assets, validate packages, publish GitHub Release |

`macos` and `ios` each declare `permissions: contents: read` and use no
secrets. `release` keeps `permissions: contents: write`. New steps use only
`actions/checkout@v4`, `actions/cache@v4`, `actions/upload-artifact@v4` and
`actions/download-artifact@v4`; the existing Windows, Web, Android and Steam
Deck jobs are unchanged.

The workflow has eight jobs (plus matrix expansion): the Windows `build` matrix
is 6 jobs (Win32, x64, ARM64 × Debug/Release), `browser-webgpu` and `android`
are 2 jobs each, and `validate-build-registration`, `steamdeck`, `macos`, `ios`
and `release` are 1 job each (`release` only on `v*` tags).

## macOS runner and toolchain pins

`xcode-27` is GitHub's macOS 27.0.1 arm64 runner image (Apple M1, 3 cores,
7 GB RAM, 14 GB disk). It ships Xcode 27.0, 27.1 (default), 27.2 and 27.3 under
`/Applications/Xcode_27.N.app`, CMake 4.1.2 (and 3.31.5) and Ninja 1.13.2 on
`PATH`.

`T850/scripts/macos/ci_env.sh` pins **Xcode 27.3** explicitly with
`DEVELOPER_DIR=/Applications/Xcode_27.3.app/Contents/Developer` on GitHub
Actions (`GITHUB_ACTIONS` set). The reason is that 27.3 matches the verified
iOS 27.3 SDK used for the device/Simulator builds, while the runner's default
Xcode (currently 27.1) can drift between image updates. The helper verifies
the directory exists and that `xcodebuild -version` reports `Xcode 27.3`
exactly on Actions, failing clearly otherwise. On a developer Mac it accepts
Xcode 27.3 or any newer version (compared numerically, so 27.10 is newer than
27.3): a newer Xcode warns once and continues, an older one fails with
"Xcode 27.3 or newer is required". It prefers `/Applications/Xcode_27.3.app`
and then `/Applications/Xcode.app`; override with `T850_XCODE_DEVELOPER_DIR`.

Local toolchains may live in `~/.local/bin` (see
[`SetupMacToolchain.sh`](../../T850/scripts/macos/SetupMacToolchain.sh)); the scripts
prepend it to `PATH` and also use the runner's `cmake`/`ninja` on `PATH`.

Public repositories get free standard GitHub-hosted macOS runners with a
5-concurrent-job limit and 6 hours per job. The workflow runs at most two
macOS jobs at once (`macos`, `ios`); both scripts default to 3 parallel build
jobs, and only when `GITHUB_ACTIONS` is set is a larger `--jobs` capped to 3
(`--jobs 3`, `CMAKE_BUILD_PARALLEL_LEVEL=3`, `VCPKG_MAX_CONCURRENCY=3`). Local
runs keep a larger `--jobs` value. The 3-job cap keeps both CI jobs inside the
7 GB RAM / 14 GB disk runner envelope.

### Script environment variables

All macOS/iOS scripts source `T850/scripts/macos/ci_env.sh`; the full per-script
option lists are in [macOS script options](../platform/macos.md#script-options-and-environment-variables)
and [iOS script options](../platform/ios.md#script-options-and-environment-variables).

| Variable | Use |
|---|---|
| `T850_BUILD_JOBS` | Default parallel job count for `BuildMacRelease.sh` and `BuildIOS.sh` (`--jobs` overrides it; default 3; must be a positive integer; capped to 3 when `GITHUB_ACTIONS` is set). |
| `T850_MACOS_DEPLOYMENT_TARGET` | macOS minimum version (default `14.0`): `BuildMacRelease.sh` passes it as `CMAKE_OSX_DEPLOYMENT_TARGET`, `BuildCrashStack.sh` uses it as the helper minimum, `VerifyMacRelease.sh` requires the executables and bundled `libvulkan` to have exactly this `minos`. The arm64-osx overlay triplet still pins 14.0 (see macOS doc). |
| `T850_IOS_DEPLOYMENT_TARGET` | iOS minimum version (default `17.0`): `BuildIOS.sh` passes it as `CMAKE_OSX_DEPLOYMENT_TARGET` and checks each bundle's `minos` against it; `BuildCrashStack.sh` uses it for the Simulator helper minimum. |
| `T850_XCODE_DEVELOPER_DIR` | Explicit Xcode `Contents/Developer` directory for `t850_select_xcode`; without it the scripts prefer `/Applications/Xcode_27.3.app/Contents/Developer`, then `/Applications/Xcode.app/Contents/Developer`, and require `xcodebuild -version` to report Xcode 27.3 exactly on GitHub Actions (`GITHUB_ACTIONS` set) or Xcode 27.3 or newer locally (a newer version warns once and continues, an older one fails with "27.3 or newer is required"). |
| `T850_XCODE_VERSION` | Set to `27.3` by `ci_env.sh` (the CI-pinned version); the Xcode selection code uses the literal `27.3`, so setting this variable does not select another Xcode. |
| `T850_XCODE_APP_DIR` | Test-only override for the `/Applications` Xcode search root used by `t850_select_xcode` (default `/Applications`). |
| `T850_IOS_SIM_CRASH_HELPER` | Simulator crash-helper dylib path for `SmokeTestIOS.sh` (same as `--crash-helper`); when unset and `--no-crash-helper` is not passed, the script auto-detects `build/metal-port/crashstack-iossim.dylib`. `--no-crash-helper` disables only that auto-detection, not an explicit path. |
| `T850_IOS_SIM_CRASH_WAIT` | Seconds `SmokeTestIOS.sh` waits for a new `DayScene-*.ips` crash report after each launch (default `20`; whole seconds, tests override it). |
| `T850_IOS_SIM_CRASH_DIR` | Crash-report directory searched by `SmokeTestIOS.sh` (default `~/Library/Logs/DiagnosticReports`; test hook). |
| `T850_IOS_SMOKE_ARTIFACTS` | Failure artifact directory for `SmokeTestIOS.sh` (default `T850/artifacts/ios-smoke-failure`); the `ios` job uploads it as `T850-iOS-Smoke-Failure-Logs` when the smoke step fails. Only the script's own files are replaced there; foreign files in an existing folder survive. |
| `T850_MAC_TOOLCHAIN_PREFIX`, `T850_MAC_TOOLCHAIN_BIN`, `T850_MAC_TOOLCHAIN_DOWNLOAD` | `SetupMacToolchain.sh` install root, symlink directory and download cache (local toolchain setup, not used in CI). |

CI's `xcode-27` runner path is described below; local runs use the same
scripts and variables.

### Resource envelope

The macOS and iOS jobs were exercised locally from a clean copy of the working
tree with an empty `T850/Librerias/vcpkg` folder, cloning vcpkg at the pinned
revision with `-j 3`. Measured wall time, peak RSS and peak/final disk for the
macOS job were recorded in the table below; the 3-job cap keeps both jobs inside
the 7 GB RAM / 14 GB disk runner envelope.

| Local fresh-clone job | Wall time | Peak RSS | Peak disk | Final disk |
|---|---|---|---|---|
| `macos` (vcpkg install, Release build, gates, package, verify) | 353 s (5.9 min), cold vcpkg build from source | 1.18 GB max RSS | 2.27 GiB | 2.34 GiB |
| `ios` (vcpkg install, device + Simulator builds, package) | 320 s (5.3 min), cold vcpkg build from source (104 s with this Mac's vcpkg binary cache warm) | 1.22 GB max RSS | 2.13 GiB | 2.20 GiB |

The `macos` numbers sum the fresh-clone build (349 s), gates (0.7 s),
package (2.1 s) and package verification (1.5 s). The `ios` cold run used
`VCPKG_BINARY_SOURCES=clear` so both `arm64-ios` and `arm64-ios-simulator`
packages were compiled from source; the zipped Simulator and device bundles are
both about 7.9 MiB (tracked assets only). Both jobs used 3 parallel jobs and
stayed far inside the 7 GB RAM / 14 GB disk runner limits.

GitHub's `actions/cache` stores `T850/Librerias/vcpkg/installed` and
`T850/Librerias/vcpkg/downloads`, keyed on the workflow/scripts for
`macos-vcpkg-arm64-osx-` and `ios-vcpkg-`. The cache is an optimisation: a
cold run builds the same pinned packages from source.

## macOS CI (`macos` job)

Scripts live under `T850/scripts/macos/`; the workflow only invokes them:

```bash
# 1. Clone/verify the pinned vcpkg revision (before cache restore)
bash T850/scripts/macos/PrepareVcpkg.sh --no-bootstrap
# 2. Build the SwiftUI launcher and run the script/launcher fixtures, selftest
#    and print-command (both modes; no window)
bash T850/scripts/macos/BuildMacLauncher.sh
bash T850/scripts/macos/TestMacScripts.sh
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --selftest
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --print-command
# 3. Build Release with the arm64-osx overlay triplet (minimum macOS 14.0)
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release --jobs 3
# 4. Gate: --game-selftest must exit 0 with exactly 78 PASS and 0 FAIL;
#    check_shader_limits.py and check_sampler_registers.py must pass.
#    DayScene runs through scripts/macos/run-safe.sh; BuildCrashStack.sh builds
#    the crash helper when missing (a build failure warns and falls back direct)
bash T850/scripts/macos/TestMacRelease.sh --configuration Release --expected-pass 78
# 5. Stage, rpath-fix, ad-hoc sign and zip the runtime + T850Launcher.app
bash T850/scripts/macos/PackageMacRelease.sh --configuration Release \
  --output T850/artifacts/macos/T850-macOS-arm64-Release.zip
# 6. Audit the zip (otool/vtool/codesign/strings), run the packaged launcher
#    selftest/print-command and self-test DayScene from a read-only extraction
#    with a clean environment (direct DayScene run goes through run-safe.sh
#    with the same helper build/fallback) and via T850.sh
bash T850/scripts/macos/VerifyMacRelease.sh \
  --package T850/artifacts/macos/T850-macOS-arm64-Release.zip
```

`TestMacScripts.sh` also runs `T850/scripts/validation/check_scene_catalog.py`
(the shared `scripts/scenes.json` scene list agrees across Windows, Steam Deck,
macOS and web catalogs, and the Mac launcher bundles that file).

`BuildMacRelease.sh` uses the overlay triplet
`T850/scripts/macos/vcpkg-triplets/arm64-osx.cmake` with
`VCPKG_OSX_DEPLOYMENT_TARGET=14.0`, configures
`CMAKE_OSX_DEPLOYMENT_TARGET=14.0` and passes
`-ffile-prefix-map`/`-fdebug-prefix-map` flags so packaged Mach-O files carry
final LC_BUILD_VERSION `macos 14.0` and no `/Users`, build-directory or vcpkg
paths. The Artifact uploaded by the job is `T850-macOS-arm64-Release` (the zip).
Local prerequisites are a full Xcode 27.3 or newer install (CI pins Xcode 27.3
exactly; iOS SDKs are required by the iOS job; macOS only needs the macOS SDK)
and either `~/.local/bin` tools or `PATH` CMake/Ninja (see
`SetupMacToolchain.sh` for a home-free setup). `/opt/homebrew/bin` and
`/usr/local/bin` are appended at the end of `PATH` when they exist, so a
Finder-started `T850Launcher.app` (minimal `PATH`) finds Homebrew CMake, Ninja
and Python for builds, downloads and the Simulator script.

### macOS package contents

`T850-macOS-arm64-Release.zip` extracts to `T850-macOS-arm64-Release/`:

```text
DayScene, T8ditor              # arm64, LC_BUILD_VERSION minos 14.0, ad-hoc signed
lib/libvulkan.1.4.341.dylib    # vcpkg Vulkan loader, minos 14.0, rpath @executable_path/lib
lib/libMoltenVK.dylib          # MoltenVK 1.4.2 for --api vulkan (min macOS 12.0)
lib/MoltenVK_icd.json          # library_path ./libMoltenVK.dylib
T850.sh, T850.command          # launcher script and double-clickable wrapper
T850Launcher.app/              # native SwiftUI launcher (arm64, minos 14.0, ad-hoc signed;
                               # Contents/Resources/scenes.json + AppIcon.icns)
config.json                    # default macOS runtime config (Metal, scene 7)
DownloadCloudAssets.py         # Steam Deck cloud downloader (portable stdlib Python)
.assets-version                # content hash of the packaged tracked assets
LICENSE                        # repository license (MITNC-1.0)
licenses/vulkan-loader.txt     # Vulkan loader license (vcpkg share/vulkan-loader/copyright)
licenses/moltenvk.txt          # MoltenVK license (LICENSE from the pinned MoltenVK archive)
Assets/                        # tracked Shaders, Models, Fonts, Textures, Scenes, Layouts
Assets/model-cloud-manifest.json
```

`PackageMacRelease.sh` always uses the pinned MoltenVK 1.4.2 release archive
(`MoltenVK-macos.tar`, SHA-256
`f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e`), stops on
an archive mismatch, extracts `libMoltenVK.dylib` and verifies its SHA-256
(`aef00b13bcc808adf15b85bef9ae67393d92be7ed5dfe41cad16fa809e4a4c5f`), so a
local package and a CI package ship the same file. `VerifyMacRelease.sh`
requires `LICENSE`, `licenses/vulkan-loader.txt` and `licenses/moltenvk.txt`
(non-empty) and the launcher bundle entries (`T850Launcher.app/Contents/MacOS/T850Launcher`,
`Contents/Info.plist`, `Contents/Resources/scenes.json`, `Contents/Resources/AppIcon.icns`);
`ValidateReleasePackages.ps1` requires the same entries in the macOS zip. The iOS zips are unchanged: the other platform packages (Windows,
Web, Android, Steam Deck) do not carry the repository `LICENSE`, so the iOS
zips do not either.

All non-system dylib dependencies use `@rpath`/`@loader_path`; DayScene and
T8ditor have `LC_RPATH=@executable_path/lib`. Heavy cloud models/textures are
not in the zip: `T850.sh` copies the tracked `Assets/` into a writable data
directory (`~/Library/Application Support/T850/DayScene` by default, or
`--data-dir` / `T850_MACOS_DATA_DIR`), downloads missing heavy assets with
`DownloadCloudAssets.py`, and runs DayScene/T8ditor with that directory as
`cwd`. Logs, dumps (`dumps_metal_*`), `config.json`, the cloud stamp
(`Assets/.t850-cloud-assets.json`), and shader/mesh caches therefore never
modify the package folder, which may be read-only. Launcher options:
`--editor`, `--data-dir DIR`, `--no-download` (offline), `--download-only`
(stage assets and print the downloader's progress, then exit; used by the
app's Download Assets button), `--reset-config`;
remaining arguments pass to the executable (`--game-selftest`, `--scene`,
`--sceneFile`, ...). `T850Launcher.app` is the native SwiftUI launcher: next
to `T850.sh` it is in package (run-only) mode and starts `T850.sh` for RUN,
EDITOR and Download Assets; inside the source tree the launcher app itself is
built by `BuildMacLauncher.sh` and its BUILD/REBUILD buttons call
`BuildMacRelease.sh` / `BuildIOS.sh --simulator-only`; it runs scenes or the
iPhone Simulator through `scripts/ios/RunIOSSimulator.sh`. Its settings
live in its own UserDefaults, never in `config.json`; it works from read-only
folders, with spaces in paths, offline and without models. `--selftest` and
`--print-command` run headless. `VerifyMacRelease.sh` proves the layout by
running `env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=<tmp> ./DayScene
--game-selftest --unattended`, checking `T850Launcher.app`'s signature/files
and running `T850Launcher --selftest` and `--print-command`, and the
`T850.sh` launcher from a `chmod a-w` extraction.

### Non-notarised distribution (Gatekeeper)

Release packages are ad-hoc signed, not Developer ID signed or notarised. On another Mac, unzip the folder and allow the blocked item in **System Settings → Privacy & Security** with **Open Anyway**. Do not disable Gatekeeper. Terminal users can instead remove the download quarantine attribute once with `xattr -dr com.apple.quarantine T850-macOS-arm64-Release` (or `xattr -d com.apple.quarantine DayScene T8ditor T850.sh T850Launcher.app lib/*.dylib`), then run `./T850.sh` (or open `T850Launcher.app` again).

A browser-downloaded zip is quarantine-marked. macOS may then start
`T850Launcher.app` from a temporary read-only copy every time (app
translocation), even when the app sits correctly next to `T850.sh`; moving it
back does not help. The launcher resolves the original folder with
`SecTranslocateIsTranslocatedURL` and `SecTranslocateCreateOriginalPathForURL`
(`Security.framework`, loaded with `dlsym`; absence is handled) and uses
`T850.sh` from there. If no `T850.sh` can be found it shows the same steps as
the paragraph above (it never removes the mark itself and never runs `xattr`).
`DayScene` and `T8ditor` are marked too; if macOS blocks one when the launcher
starts it, the launcher shows the same steps with the signal or exit code and last output
lines. Verify signatures with `codesign --verify --strict DayScene T8ditor lib/*.dylib`
and `codesign --verify --deep --strict T850Launcher.app`.

Future notarisation requires a Developer ID Application certificate,
`codesign --options runtime --timestamp`, `xcrun notarytool submit --wait`, and
`xcrun stapler staple` (none are required for the CI package).

## iOS CI (`ios` job)

Scripts live under `T850/scripts/ios/` (and share `macos/ci_env.sh`):

```bash
bash T850/scripts/ios/PrepareVcpkg.sh --no-bootstrap
bash T850/scripts/ios/BuildIOS.sh --configuration Release --jobs 3 \
  --output-dir T850/artifacts/ios
bash T850/scripts/ios/SmokeTestIOS.sh \
  --app T850/bin/iOS-Simulator/Release/DayScene.app \
  --setup-timeout 900 --launch-timeout 420 --timeout 600
```

`BuildIOS.sh` configures and builds both targets (`--simulator-only` skips the
device target and its zip) from their own build
directories with the selected Xcode (CI pins 27.3 exactly; local builds accept
27.3 or newer) and iOS 17.0 minimum:
`iphoneos`/`arm64` (`bin/iOS/Release/DayScene.app`) and
`iphonesimulator`/`arm64` (`bin/iOS-Simulator/Release/DayScene.app`). CMake's
iOS overlay port/triplets install `arm64-ios` and `arm64-ios-simulator`
packages into the pinned vcpkg `installed/` tree. For each bundle the script
runs `plutil -lint`, compares `config.json` with `cmake/ios/config.json`,
`codesign --verify --deep --strict`, `vtool -show-build` (device platform
`IOS`, Simulator `IOSSIMULATOR`, both `minos 17.0`), and checks that only
system libraries are linked. CMake ad-hoc signs both bundles (no signing
identity). Zips are written as:

- `T850-iOS-Simulator-Release.zip` — `DayScene.app/` for the arm64 Simulator;
- `T850-iOS-Device-Release-unsigned.zip` — `DayScene.app/` for arm64 devices,
  ad-hoc signed and therefore explicitly named `unsigned` so nobody expects a
  direct device install without re-signing with an Apple Development identity
  (see [iOS build and run](../platform/ios.md)).

Each zip contains `DayScene.app/DayScene`, `Info.plist`, `config.json`,
`Shaders/`, `Models/`, `Fonts/`, `Textures/`, `Scenes/` and `Layouts/`, with
tracked assets only on a clean runner.

### Simulator smoke test and skip semantics

`SmokeTestIOS.sh` parses `xcrun simctl list devices available` once and logs the selected device
by name and UDID. With no `--device`, an already booted Simulator is used (the first booted
iPhone in list order, or the first booted device if no iPhone is booted) and nothing is booted
or shut down; only when none is booted does it choose a fresh-machine device (iPhone 17e first,
then the first iPhone with a number, then the first iPhone/iPad), boot it, and shut it down at
the end. Since the GitHub job starts with no booted Simulator, its behaviour is unchanged.
`--device NAME_OR_UDID` (name may contain spaces, e.g. `"iPhone 17"`; UDID match is
case-insensitive) picks a specific device: a booted match is used even when others are booted; a
not-booted match while another Simulator is booted stops with a clear error naming both devices
instead of booting a second; a not-booted match with none booted is booted and shut down at the
end; an unknown value errors before any boot. Only a Simulator the script booted is shut down.

```bash
bash T850/scripts/ios/SmokeTestIOS.sh \
  --app T850/bin/iOS-Simulator/Release/DayScene.app --device "iPhone 17"
```

It removes any previous copy of the app and installs `DayScene.app`, runs bounded
(scene `--timeout`, default 120 s; self-test `--launch-timeout`, default 90 s;
each setup step `--setup-timeout`, default 300 s; see "Time limits" below)
`xcrun simctl launch --console --terminate-running-process` checks, then
terminates and uninstalls the app at the end as well, so the app is not left installed on the
Simulator. On a local
Mac the simulator crash helper `build/metal-port/crashstack-iossim.dylib` is
passed through `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES` when present (ignored on
the clean runner, which has no `build/metal-port` tree; override with
`--crash-helper` / `--no-crash-helper` or `T850_IOS_SIM_CRASH_HELPER`). Build both helpers from
`T850/scripts/macos/crashstack.c` with `T850/scripts/macos/BuildCrashStack.sh`
(from `T850/`: `./scripts/macos/BuildCrashStack.sh`), or compile the Simulator
variant directly with
`xcrun --sdk iphonesimulator clang -dynamiclib -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" -mios-simulator-version-min=17.0 -o build/metal-port/crashstack-iossim.dylib scripts/macos/crashstack.c`.

The decision is based on the app's own file log in its container
(`Library/Application Support/T850/DayScene/logs/T850.log`, flushed after every
line) and the dump files, not on the `simctl launch` exit code or console text:
the Simulator console FIFO can lose its last block and `simctl launch` returns
0 even when the app dies. The script checks that the own-log lines are from
this launch, logs one `Console text was cut ...` line when only the console was
truncated, and waits up to 20 s (`T850_IOS_SIM_CRASH_WAIT`) after each launch
for a new `DayScene-*.ips` crash report in `~/Library/Logs/DiagnosticReports`
(`T850_IOS_SIM_CRASH_DIR`). A new report, an own log that ends earlier, or
missing/incomplete dump files fail the step and print the crash report's
exception and crashed thread plus the last 40 lines of the own log; the own
log, console logs and new crash reports are copied to
`T850/artifacts/ios-smoke-failure` and uploaded as
`T850-iOS-Smoke-Failure-Logs` when the smoke step fails. A launch whose
`simctl` output is the FIFO error 17 (`Unable to establish FIFO ... Error 17,
File exists`) is repeated once. The only other retry is the one for a launch
that never started the app.

**Launch that never started the app.** A shared GitHub machine can be stuck so
that `simctl launch` hangs and the app never starts. The script repeats a
launch for this reason only when all of these are true:

- the launch ended at its time limit (exit 142; no other exit code counts);
- the own log is byte for byte the copy that the script saved before this
  launch. The app appends to this log, so lines of the self-test do not count
  as lines of the scene launch. The script compares again after it has stopped
  the app, so a late first line counts too;
- the console text has no `[CRASH]` line and no line of the app;
- no new crash report appeared.

Everything else fails as before, because it can be a fault of the app. Before
the retry the script stops the app and checks that the Simulator answers
(`simctl get_app_container`). If it does not answer, the script shuts it down
and boots it again, but only when the script booted it. A Simulator that was
already booted is never shut down: if it does not answer, the run fails and
says so. There is at most one such retry per run. The log and the GitHub step
summary say that a retry was needed and why. If the app does not start in the
second launch either, the failure text says `the app never started; the
machine or Simulator was stuck`. If `simctl` reported a process id, the text
adds that a hang of the app before its first log line is possible too.

**Time limits.** `t850_run_bounded` in `macos/ci_env.sh` starts each command in
its own process group. At the limit the group gets `TERM` and 5 s later `KILL`,
so a command that ignores signals ends too, and so do its children. The helper
returns at most 10 s after the limit with exit code 142. Time in which the
machine sleeps counts. The log line `Limit of N s reached` says how many
seconds passed and for how many of them the machine was asleep. The next line
(`Simulator ...: exit=142, N s`) uses the normal clock of the machine. If it
shows many more seconds, the time was lost outside the command: for example,
that clock jumped after a pause of a virtual machine.

With the values of the workflow, everything after the decision to retry takes
at most 2560 s: stop 60, answer check 60, shutdown 120, boot 300, boot wait
600, self-test 420, scene 600, three crash report waits 60, cleanup 180, 100
for commands that end late and 60 for the rest. The script retries only when
this still fits into `--total-timeout` (default 5700 s, the 95 minutes of the
step), so at most 3140 s may have passed. After a stuck launch the
cleanup calls have a limit of 60 s instead of `--setup-timeout`.

1. `--game-selftest --unattended` must have 78 `[GameSelfTest] PASS` lines, 0
   `FAIL` lines and `Summary: 78 PASS, 0 FAIL` in the app's own log.
2. Scene 4 with tracked assets (`--api metal --unattended --scene 4
   --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5`)
   must show the scene load and `RT dump complete` in the own log, have all 18
   dump files (16 PPMs, `RT_Dump_GBuffer_Emissive.rgba`, `snapshot.json` for
   frame 5 scene 4) present and complete in the container, and log no
   unexpected `[ERROR]` lines. A clean checkout has only tracked assets, so
   scene 4 falls back to checker textures for the cloud-only sky/LUT DDS files;
   those `Texture '...' not found, loading checker` lines are counted and
   allowed (4 observed locally), any other `[ERROR]` fails.

If the Simulator has no usable Metal device, the scene 4 launch's own log has
`MTLCreateSystemDefaultDevice returned nil`, `No Metal device available` or
`Metal device initialization failed`; the script prints the matching line(s),
logs `[SKIP] iOS Simulator Metal smoke skipped: no usable Metal device ...`,
adds an explicit **SKIPPED** bullet to `$GITHUB_STEP_SUMMARY`, and exits 0 so
only that Metal step is skipped while the job stays green. A skip is never
printed or summarised as PASS; the self-test still has to pass, and any other
failure fails the job. The `ios` job uploads both iOS packages also when the
smoke step fails (`if: success() || failure()`, only when the build step
succeeded) so binaries from a failed run are still available, while the job
stays red.

## Release assembly and validation

On a `v*` tag, `release` downloads all artifacts, builds the Windows launcher,
and assembles `release-assets/` with:

- `T850-(Win32|x64|ARM64)-Release.zip` (Windows, unchanged);
- `T850-Web-Release.zip` (unchanged);
- `T850-Android-*.apk` (unchanged);
- `T850-SteamDeck-Release.tar.gz` (unchanged);
- `T850-macOS-arm64-Release.zip`;
- `T850-iOS-Simulator-Release.zip`;
- `T850-iOS-Device-Release-unsigned.zip`.

`T850/scripts/ValidateReleasePackages.ps1 -ReleaseDirectory release-assets
-RequireSignedAndroid` runs on `windows-latest` (Windows PowerShell 5.1,
`System.IO.Compression.ZipFile` for zips and `tar -tzf` for Steam Deck). It
requires exactly one macOS zip, one iOS Simulator zip and one iOS device zip
whose name contains `unsigned`, checks their entry patterns (executables, libs,
launcher, cloud manifest, `LICENSE`, `licenses/vulkan-loader.txt`,
`licenses/moltenvk.txt`, tracked assets; `DayScene.app/DayScene`,
`Info.plist`, `config.json`, asset folders), rejects unknown zip and non-zip
release assets, keeps the existing Windows/Web/Android/Steam Deck checks
unchanged, and writes `SHA256SUMS.txt`. `softprops/action-gh-release@v2`
publishes every file in `release-assets/`.

## Local validation commands

```bash
# Syntax and launcher fixture (no build)
bash T850/scripts/macos/TestMacScripts.sh
bash T850/scripts/ios/TestIOSScripts.sh

# Workflow syntax (actionlint ignores the real xcode-27 runner label it does
# not know about)
actionlint -ignore 'label "xcode-27" is unknown' .github/workflows/build.yml

# iOS package + simulator smoke without CI
bash T850/scripts/ios/BuildIOS.sh --configuration Release --jobs 3
bash T850/scripts/ios/SmokeTestIOS.sh --app T850/bin/iOS-Simulator/Release/DayScene.app --timeout 120
```

## What only a real GitHub run can confirm

- That the `xcode-27` image really provides `/Applications/Xcode_27.3.app`
  (Xcode 27.3 with iOS 27.3 SDK) and the expected `cmake`/`ninja` on `PATH`.
- `actions/cache` restore/save behaviour and timing for the arm64-osx,
  arm64-ios and arm64-ios-simulator vcpkg trees.
- The hosted runner's actual wall time, peak RSS and disk use (local clean-clone
  measurements are in the table above).
- Whether the runner has a usable Metal device in the iOS Simulator (if not,
  the smoke step must show `[SKIP]` and the job summary must say SKIPPED).
- Artifact upload/download size and release-asset assembly on `windows-latest`
  with the new macOS/iOS zips.

## Related documents

- [macOS build and run](../platform/macos.md)
- [iOS build and run](../platform/ios.md)
- [Cloud assets](cloud-assets.md)
- [Steam Deck build and deployment](../platform/steam-deck.md)
- [Windows setup, build, and run](windows-build-and-run.md)
- [Documentation index](../README.md)
