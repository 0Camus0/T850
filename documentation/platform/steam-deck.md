# Steam Deck Build and Deployment

Status: editor build/package/launch contract updated on 2026-09-08; CI execution
must be checked on the pushed commit, not inferred from script tests.

Steam Deck/Linux uses Vulkan and the CMake build. The official reproducible build runs inside Valve's Steam Runtime `sniper` SDK container through Podman with Clang 16 and libc++.

The Steam build consumes `Framework/CMakeLists.txt`, `FrameworkImGui/CMakeLists.txt`, `DayScene/CMakeLists.txt`, and, with `--with-editor`, `T8ditor/CMakeLists.txt`. From a Windows source checkout, run `scripts/ValidateBuildRegistration.ps1` before handing the tree to a SteamRT host.

## Official Local Build

Prerequisites on a Linux host or Steam Deck:

- Podman;
- Git checkout with vcpkg available/clonable;
- internet access for container packages and vcpkg on first build.

From the source root:

```bash
./steamdeck/BuildSteamRuntime.sh --configuration Release
```

Configure only:

```bash
./steamdeck/BuildSteamRuntime.sh --configuration Release --configure-only
```

Build the separate T8ditor executable alongside DayScene:

```bash
./steamdeck/BuildSteamRuntime.sh --configuration Release --with-editor
```

Clean reproducible state first:

```bash
./steamdeck/BuildSteamRuntime.sh --configuration Release --clean
```

The script:

1. requires `podman`;
2. runs `registry.gitlab.steamos.cloud/steamrt/sniper/sdk:latest`;
3. installs Clang 16/libc++ and X11/Wayland/EGL development dependencies;
4. configures Ninja with `T850_PLATFORM_STEAM_DECK=ON`;
5. builds `DayScene` and, with `--with-editor`, `T8ditor`, unless configure-only;
6. copies `libc++.so.1`, `libc++abi.so.1`, and `libunwind.so.1` beside the executable.

Output:

```text
T850/bin/SteamDeck/Release/DayScene
T850/bin/SteamDeck/Release/T8ditor  # with --with-editor
T850/bin/SteamDeck/Release/libc++.so.1
T850/bin/SteamDeck/Release/libc++abi.so.1
T850/bin/SteamDeck/Release/libunwind.so.1
```

A missing Podman message is an environment prerequisite failure before CMake, not a source failure.

The Sniper SDK retains its Bullseye ABI. Bullseye LTS ended on 2026-08-31, and
the discontinued `bullseye-security`/`bullseye-security-debug` feeds now have expired
metadata. `PrepareSteamRuntimeApt.sh` comments only those suite entries inside the
disposable SDK container before APT runs; unrelated feeds are preserved. This does
not change the host OS, disable signature/expiry verification, or claim ongoing
Debian security support for the EOL build environment. Unexpected deb822 entries
fail explicitly for review. Keep the resulting application on a supported Steam
Runtime; do not deploy the development container as an operating system.

The SDK's Python is `3.9.2-1+deb11u7`, while the base Debian archive has an older
venv companion. The build fetches the exact matching Debian amd64 venv package
from Debian's immutable snapshot service,
pinned by SHA-256, instead of downgrading Python or trusting an expired APT index.
It rejects other SDK Python versions for review and smoke-tests venv/pip before
CMake. This is an EOL SDK compatibility pin, not a Python security upgrade.

The GitHub Actions Steam Deck job uses `--with-editor`, verifies both executable
outputs, and includes both in the `T850-SteamDeck-Release` artifact. Packaging with
`--with-editor --skip-build` rejects an absent editor instead of silently publishing
a runtime-only archive. The editor is an independent Linux binary, not a runtime
mode or a Windows executable. Existing x64 Linux/SteamRT dependencies are shared.

```bash
./steamdeck/PackageSteamDeckRelease.sh --configuration Release --with-editor --skip-build
bash ./steamdeck/TestSteamDeckScripts.sh
```

The script test uses mock executables and a temporary package to test routing,
required outputs, and archive contents. It does not substitute for a Linux compile
or a real desktop render test.

## Run on Steam Deck/Linux

Use the runtime wrapper:

```bash
./steamdeck/T850.sh --game-mode
./steamdeck/T850.sh --desktop
./steamdeck/T850.sh --editor --scene-file Scenes/RtsBlockout.t8scene
```

Game mode defaults to fullscreen 1280x800. Desktop defaults to windowed 1280x800. Both force Vulkan and load `steamdeck/config_steamdeck.json`.
`--editor` selects `T8ditor` and Desktop Mode, using the same libraries, assets and
configuration setup. It requires an editor-inclusive build/package.

Options:

```text
--game-mode
--desktop
--editor
--scene N
--scene-file PATH | --t8scene PATH
--model PATH
--log-level error|info|debug|verbose|trace|0..4
--profile
--benchmark
-- <additional DayScene arguments>
```

Examples:

```bash
./steamdeck/T850.sh --game-mode --scene 1
./steamdeck/T850.sh --desktop --scene 4 --scene-file Scenes/DayScene.t8scene
./steamdeck/T850.sh --desktop -- --telemetry --telemetryOutput logs/deck.json
```

The wrapper:

- sets `LD_LIBRARY_PATH` to the runtime directory;
- downloads cloud assets unless `T850_SKIP_ASSET_DOWNLOAD=1`;
- creates runtime asset symlinks for Shaders, Models, Fonts, Textures, Scenes, and Layouts;
- sets SDL controller/minimize environment values;
- executes DayScene from the source/package root.

Asset download worker count uses `T850_CLOUD_DOWNLOAD_THREADS` (default 7).

## Frame pacing and readback

Vulkan keeps three swapchain images and limits queued frames to **2** by
default. `T850_VULKAN_FRAMES=1|2|3` overrides the queued-frame count at driver
start; invalid values log an error and use 2, and out-of-range values clamp to
1..3 and log an error. With the default 2, scene 7 differs slightly from
`T850_VULKAN_FRAMES=3` and pre-two-frame builds (the ball gets its water level one
frame earlier: 6 % of pixels, 0.09 % >8/255), so a scene 7 Vulkan picture cannot be
compared byte-for-byte with one from before; `T850_VULKAN_FRAMES=3` is
byte-identical to before, and scenes 0, 1, 2, 5 and 6 are identical with 2 or 3
(all six scenes including 7 are identical with 3). `BaseDriver::WaitForFrameSlot()` waits for the frame slot
before the framework reads input (and `BeginFrame` reuses that wait, so a frame
waits at most once); its own telemetry scope is `gpu.frame_slot_wait`.
Asynchronous compute readbacks follow the strict slot-waited rule and pending
readback staging buffers are released in `VulkanDriver::DestroyDriver()` before
the VMA allocator is destroyed.

## Scene-profile fallback on Linux / Steam Deck

Scene sandbox profiles saved on Windows also apply on Linux and Steam
Deck: when no `linux`-platform profile exists, `ScoreSceneProfileMatch`
considers Windows profiles that have no `gpu_family` and no
`gpu_name_contains` (architecture ignored, so x64 and ARM64 Windows saves
both apply). A Windows fallback scores below a profile written for the
running platform and above a no-platform/shared profile — the same rule
as macOS/iOS. There is no separate `linux` pipeline-target row:
`RecommendedProfile` stays `pc/x64` (or `pc/arm64` by architecture), the
default `gbuffer` layout and limits are unchanged, and Windows/Android/Web
selection is unchanged. `--sceneProfile` still forces a profile by name.
The `<scene>` profile log names the applied profile and whether it came
through the fallback, and warns when a scene file has profiles but none
applies.

### Current Linux / Steam Deck verification

The cross-platform Metal work (pipeline targets, named GBuffer layouts,
target shaders, sampler-register binding) leaves the Linux/Steam Deck Vulkan
path unchanged. At that date the same source built and run on Linux (Steam
Deck, Vulkan) produced scene 0–7 dumps bit-identical to earlier Deck runs,
fixed the Quake start position, and passed `--game-selftest` (78 PASS). With
the final default `T850_VULKAN_FRAMES=2`, scene 7 differs from
`T850_VULKAN_FRAMES=3`/pre-two-frame runs (the ball's water level arrives one
frame earlier, see Frame pacing above), and the packed pressure solver adds
small RADV rounding differences from earlier Deck runs even at `=3` (see
[Backyard water simulation](../scenes/backyard-water-simulation.md)); scenes
0–6 are unchanged by the frame count.

## Scene 8 (Backyard8) Steam Deck quality levels

Scene 8 carries its own Deck tuning in `Assets/Scenes/Backyard8Fluid.json`
(`deck` block), separate from the scene 7 pressure-iteration cap in
`WaterTunables.h`. Three tuned levels — `quality`, `balanced`, `fast` — plus
`full` share the `android` block's override fields and apply only when the
device probe reports a Steam Deck. `full` selects the unmodified base profile
(no override); the tuned levels are listed in the table below. Start a level by
name:

```bash
./steamdeck/T850.sh --game-mode --scene 8 -- --backyard8-quality fast --unattended --logLevel info
```

Precedence is CLI `--backyard8-quality` > `T850_BACKYARD8_QUALITY` >
`deck.defaultQuality` (`quality`, the default). An invalid name exits 1 instead
of falling back silently. The levels differ by particle radius (quality 0.13 m,
balanced 0.145 m, fast 0.16 m), `restDensityScale` (0.8742, 0.8981, 0.904) and
`maxStepsPerFrame` (2, versus 3 in the base profile) at a shared
6 iterations / 2 substeps / 1/30 s step; smoothing, thickness, anisotropy and
whitewater stay at desktop base values because those settings cost or gain
nothing measurable. The base profile (`full`) uses 1/60 s steps with
`restDensityScale` 0.907 and `maxStepsPerFrame` 3. `restDensityScale` is an
optional level key:
absent keeps the solver value, and a present value must be finite and in (0, 2].

| Level | Spacing (m) | `restDensityScale` | Lake 1800 frames (m) | 1280x720 water frame time (ms) |
|---|---:|---:|---:|---:|
| `quality` (default) | 0.13 | 0.8742 | -0.0436 | 24.9 |
| `balanced` | 0.145 | 0.8981 | -0.0450 | 22.7 |
| `fast` | 0.16 | 0.904 | -0.0451 | 21.3 |
| `full` | 0.13 | 0.907 | -0.0440 | — |

The 1/30 s Deck step makes each substep twice as long as the base 1/120 s
substep, which compresses the pool (lake -0.1017 / -0.0617 / -0.0499 m before
calibration); `restDensityScale` compensates for it without a frame-time cost.
Frame times are the mean of 800 frames over three runs at 1280x720, start
`water`; lake levels were measured at 640x360, start `lake`, frame 1800, fixed
1/60 s, using `pbf_water_level.py --spacing <level spacing>`. The lower rest
density makes the `water` start settle at -0.143 / -0.139 / -0.128 m for
quality / balanced / fast (base `full` -0.170 m). To recalibrate after changing
a level's step, substeps, radius or solver settings, run
`python3 scripts/validation/backyard8_regression.py --api vulkan --day-scene bin/SteamDeck/Release/DayScene --deck-lake-levels`
(or the same with `--api metal --shader-flow metal` off-Deck) and adjust
`restDensityScale` until the lake height is -0.044 +/- 0.015 m. The normal
regression run passes `--backyard8-quality full` so a Deck validates the base
reference profile.

An override that changes `solver.particleRadius` scales `particles.radius` and
`particles.depthBias` by the same ratio (new solver radius / base solver
radius), so the rendered particle size follows the spacing and the render radius
slider edits the scaled value. Watch the `Deck profile quality=<name>` line
(including the applied rest density and draw radius) and the
`[Backyard8][timing] sim/wall` line (every 5 s, all devices) — a value below
1.00 means the simulation is in slow motion. `T850_BACKYARD8_FORCE_DECK=1`
exercises the Deck levels on a non-Deck host; `--backyard8-quality-selftest`
checks the mechanism without hardware.

## Windows-to-Deck Orchestrator

`LaunchSteamDeckSolution.bat` prepares a Windows host and a remote Deck over SSH.

Create ignored `deckConfig.json` beside the script:

```json
{
  "deckHost": "192.168.1.50",
  "deckUser": "deck",
  "deckRoot": "$HOME/Code/T850",
  "branch": "your-branch",
  "repoUrl": "https://github.com/0Camus0/T850.git"
}
```

Or pass host/user explicitly:

```powershell
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --setup-only
```

Common operations:

```powershell
# Prepare host and remote checkout/packages
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --setup-only

# Configure SteamRT CMake remotely
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --configure --setup-only

# Configure and build remotely
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --build --setup-only

# Copy local Assets/config.json
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --deploy-assets --skip-host --skip-deck --setup-only

# Install launcher and run
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --install-launcher --run-deck --skip-host --skip-deck --setup-only

# Desktop-mode run
.\LaunchSteamDeckSolution.bat --deck-host 192.168.1.50 --deck-user deck --run-desktop --skip-host --skip-deck --setup-only
```

### Update the Deck from a Windows working tree

`UpdateSteamDeck.ps1` is the direct development loop when the local changes are not committed or pushed yet. It packages `HEAD` plus local tracked and untracked overlays, excludes the vcpkg tree, updates a separate managed Deck directory, reuses dependencies from the base Deck checkout, runs the official SteamRT build, and refreshes desktop/Steam shortcuts.

Configure ignored `deckConfig.json` beside the script:

```json
{
  "deckHost": "192.168.1.50",
  "deckUser": "deck",
  "deckRoot": "/home/deck/Code/T850-minecraft-atlas-test",
  "baseDeckRoot": "/home/deck/Code/T850"
}
```

Then run from PowerShell:

```powershell
# Sync the current working tree, build SteamRT Release, and install shortcuts.
.\UpdateSteamDeck.ps1

# Also launch Minecraft as a supervised fullscreen Game Mode process.
.\UpdateSteamDeck.ps1 -Run

# Refresh source/assets and shortcuts without rebuilding.
.\UpdateSteamDeck.ps1 -SkipBuild
```

The managed `deckRoot` must differ from `baseDeckRoot`; the updater never resets or changes the branch of the base checkout. `-Desktop` changes the optional `-Run` launch to windowed 1280x800.

Remote setup requires Windows OpenSSH `ssh`/`scp` and key-based/no-password connectivity. When package setup is enabled, it may disable SteamOS read-only mode and run `sudo pacman`; review this before using it on a managed Deck.

Important switches:

```text
--deck-host, --deck-user, --deck-root
--branch, --repo, --configuration
--skip-winget, --skip-host, --skip-deck
--skip-deck-packages
--skip-deck-vcpkg (default), --install-deck-vcpkg
--skip-assets, --deploy-assets
--configure, --build, --with-editor
--install-launcher
--run-deck, --run-desktop
--no-pull
--setup-only
```

`--skip-deck` skips setup but explicit configure/build/deploy/run stages can still require Deck configuration.

## Package a Release

From the source root:

```bash
./steamdeck/PackageSteamDeckRelease.sh --configuration Release
```

Package an existing build:

```bash
./steamdeck/PackageSteamDeckRelease.sh --configuration Release --skip-build
```

Custom output:

```bash
./steamdeck/PackageSteamDeckRelease.sh --skip-build --output artifacts/T850-SteamDeck-Release.tar.gz
```

Default output:

```text
T850/steamdeck/package/T850-SteamDeck-Release.tar.gz
```

The tarball contains runtime binaries/libraries, launcher scripts, config, cloud downloader, available Assets subdirectories, and the model manifest. Runtime asset junctions/symlinks from the build output are removed before packaging so real package assets are used.

## Install Desktop/Steam Launcher

On the Deck checkout/package:

```bash
chmod +x T850/steamdeck/T850.sh T850/steamdeck/InstallSteamDeckLauncher.sh
T850/steamdeck/InstallSteamDeckLauncher.sh
```

The installer creates desktop/application launchers and can update Steam shortcuts using the supplied Python launcher tooling.

It installs three non-Steam library entries:

- **T850** for the default runtime;
- **T850 Minecraft** for `T850.sh --game-mode --scene 6`;
- **T850 Launcher** for the graphical scene/settings launcher.

The shortcut writer backs up `shortcuts.vdf` as `shortcuts.vdf.t850bak`. Restart Steam or switch back to Game Mode after installation so the Steam client reloads the shortcut database.

## CI Behavior

The Steam Deck GitHub Actions job:

1. installs Podman on Ubuntu;
2. validates shell/Python launcher syntax;
3. runs the SteamRT Release build;
4. verifies DayScene and the three bundled runtime libraries;
5. packages `T850-SteamDeck-Release.tar.gz`;
6. uploads the artifact and includes it in `v*` GitHub Releases.

## CMake Parity

Steam Deck does not consume Visual Studio project source lists. Every new Framework `.cpp` must be present in `Framework/CMakeLists.txt`. A Windows build passing does not prove Steam Deck linkage.

## Stop Conditions and Failures

| Failure | Classification/action |
|---|---|
| `podman is required` | environment prerequisite before configure |
| SteamRT image pull/apt failure | network/container environment |
| CMake cannot find a new game symbol | source omitted from CMake or dependency issue |
| missing libc++ beside DayScene | incomplete SteamRT build/package |
| SSH BatchMode fails | configure key-based SSH first |
| pacman/sudo fails | remote environment/SteamOS permissions |
| runtime misses assets | run wrapper, deploy/package assets, or inspect cloud download log |
| Vulkan startup fails | verify Deck drivers/Vulkan tools and inspect runtime log |

Tagged release assembly runs `scripts/ValidateReleasePackages.ps1`. For the
Steam tarball it verifies `DayScene`, `T8ditor`, libc++/libc++abi/libunwind and
`steamdeck/T850.sh`, then includes the archive in `SHA256SUMS.txt`. Archive
inspection does not replace a desktop/game-mode launch on real Deck hardware.

## Related Documents

- [Windows setup and build](../development/windows-build-and-run.md)
- [Cloud assets](../development/cloud-assets.md)
- [Verification gates](../testing/verification.md)
- [Runtime hosts](../runtime/runtime-hosts.md)
