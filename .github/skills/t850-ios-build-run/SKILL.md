---
name: t850-ios-build-run
description: "Use when building, installing, starting, logging or testing T850 on iOS: Simulator build/install/start/pictures/rotation/self-tests/smoke test, device build and signing with your own certificate, what is not tested (physical iPhone), or iOS-only errors. Use the already-booted Simulator device and leave it booted."
argument-hint: "State Simulator or device, configuration, scene or self-test, and whether your own signing certificate is available."
---

# T850 iOS Build and Run

iOS is Metal only, translator-free, and has no editor. The bundle identifier
is `com.t850.dayscene`. Minimum iOS is 17.0. Xcode 27.3 is pinned in
CI; locally 27.3 or newer is accepted (see `t850-macos-build-run`).
`T850/scripts/macos/ci_env.sh` is the same helper the macOS scripts use.

All commands start at the repository root unless a `cd` is shown.
Several agents on one machine share one lock with `lockf`: one build and
one Simulator at a time. Use the already-booted Simulator device and
leave it booted: do not `boot` or `shutdown` a device for a check that
can run on the booted one. Boot one only if none is booted.

## 1. Build Simulator and device

A full Xcode install with the iOS SDK and a Simulator runtime is needed
(from the App Store or developer.apple.com; not only the Command Line
Tools). Check that both SDKs are present:

```bash
xcrun --sdk iphoneos --show-sdk-path
xcrun --sdk iphonesimulator --show-sdk-path
```

`BuildIOS.sh` builds both targets, validates each bundle (`plutil -lint`,
`codesign --verify --deep --strict`, `vtool` platform and minos), and writes
two zips under `T850/artifacts/ios/`:

```bash
bash T850/scripts/ios/BuildIOS.sh --configuration Release
```

Options: `--jobs N` (default 3), `--device-build-dir DIR` (default
`T850/build/ios-release`), `--simulator-build-dir DIR` (default
`T850/build/ios-simulator-release`), `--output-dir DIR`, and
`--deployment-target VER` (default 17.0). Outputs:

```text
T850/bin/iOS/Release/DayScene.app            (device, platform IOS, minos 17.0)
T850/bin/iOS-Simulator/Release/DayScene.app  (Simulator, platform IOSSIMULATOR, minos 17.0)
```

Both bundles are ad-hoc signed by CMake (`codesign --force --sign -`,
`T850_IOS_ADHOC_SIGN`, default ON). The device zip is named
`...-unsigned.zip` because an ad-hoc signature is not a development team
identity. If `vcpkg` is missing, run from the repository root:

```bash
bash T850/scripts/ios/PrepareVcpkg.sh --help
bash T850/scripts/ios/PrepareVcpkg.sh
```

iOS CMake forces `T850_METAL_NATIVE_ONLY=ON` and `T850_BUILD_EDITOR=OFF`,
so there is no `--shaderFlow spirv` and no `T8ditor` on iOS.

## 2. Simulator: install, start, log, picture

Open the Simulator window first. In Xcode 27 the Simulator window
belongs to the app DeviceHub:

```bash
open -a DeviceHub
```

Use the `booted` device directly: `xcrun simctl` takes `booted` as the
device for install, launch and IO. Only boot one if
`xcrun simctl list devices booted` shows none:

```bash
xcrun simctl install booted T850/bin/iOS-Simulator/Release/DayScene.app
xcrun simctl launch booted com.t850.dayscene --scene 8
xcrun simctl launch --console --terminate-running-process booted com.t850.dayscene --game-selftest --unattended
```

The `--scene 8` launch stays open so you can look at it. The
`--console --terminate-running-process` form is for bounded runs.

Self-test expectation: exit 0, 78 `PASS` and 0 `FAIL` lines. A Metal
scene dump (scene 4 needs its scene file) on the booted device:

```bash
SIMCTL_CHILD_MTL_DEBUG_LAYER=1 xcrun simctl launch --console --terminate-running-process booted com.t850.dayscene --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5
```

Take a picture of the booted device (writes a PNG):

```bash
xcrun simctl io booted screenshot /tmp/t850-ios.png
```

All nine scenes (0-8) run on the iPhone 17 Simulator without errors;
scene 8 also runs in landscape (2622x1206) without errors. `--width` /
`--height` do not rotate the iOS drawable; rotation comes from the
Simulator window (see section 3). Scenes 2 and 4 need `--sceneFile`
(see the scene table in `t850-macos-build-run`); scene 7 needs
`--backyard-spawn-seed 1` for repeatable pictures; scene 8 needs
`--backyard-start water` for captures.

Pass environment to the app with `SIMCTL_CHILD_<NAME>=...` on the launch
command. `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=<absolute path to
build/metal-port/crashstack-iossim.dylib>` loads the crash helper; build it
with `bash T850/scripts/macos/BuildCrashStack.sh`. In a clean clone scene 4
logs checker-texture `[ERROR]` lines for cloud-only sky/LUT files; those are
expected. Expect `RT dump complete` and a log line with
`target='ios' ... shaders=target`.

Find the app container (read-only bundle; dumps and logs go to the
writable cache path) and list the dumps:

```bash
DATA=$(xcrun simctl get_app_container booted com.t850.dayscene data)
ls "$DATA/Library/Application Support/T850/DayScene"
ls "$DATA/Library/Application Support/T850/DayScene" | grep dumps_metal
```

`DATA` and the dump folder contain a device-specific container ID from the
host; keep them out of repo text. Dump folders are named
`dumps_metal_f<N>_<timestamp>/` (16 PPM dumps for the scene 4 run
above; the directory also has `snapshot.json` and
`RT_Dump_GBuffer_Emissive.rgba`, 18 files on disk).

`SmokeTestIOS.sh` does the same shape of check (install, self-test, scene
4, bounded calls) and uses an already-booted Simulator first. Only if no
device is booted does it choose and boot one, exactly as the GitHub job
does, and it shuts down only a device it booted itself. Pass
`--device NAME_OR_UDID` to pick one device by name or UDID: if that device
is not booted but another one is, the script stops with a clear message
instead of booting a second device. If two devices are already booted and
no `--device` is given, it takes the first iPhone and names it in the log.
The script removes the app from the Simulator at the start (`remove_app`
before install) and again at the end (the `cleanup` trap on exit calls
`remove_app`, which runs `simctl terminate` and `simctl uninstall` for
`com.t850.dayscene`): the device stays booted, but the app is gone.
Anyone who starts a scene by hand afterwards must install it again
first (`xcrun simctl install booted ...`, as in section 2).

```bash
bash T850/scripts/ios/SmokeTestIOS.sh --app T850/bin/iOS-Simulator/Release/DayScene.app --timeout 120
bash T850/scripts/ios/SmokeTestIOS.sh --device "iPhone 17" --app T850/bin/iOS-Simulator/Release/DayScene.app
bash T850/scripts/ios/TestIOSScripts.sh
```

The first form needs no `--device`; the second picks one device by
name or UDID when a specific device is wanted.

If a launch reaches its time limit and nothing shows that the app started,
the script repeats it once per run and says so in the log and the summary.
`the app never started; the machine or Simulator was stuck` means that this
did not help. Restart your own Simulator by hand in that case: the script
never shuts down a device that it did not boot. The exact rules and limits
are in [CI](../../../documentation/development/ci.md#simulator-smoke-test-and-skip-semantics).

## 3. Rotation

There is no rotation flag on the launch command. Rotation arrives as a
window resize: `LinuxFramework` reads the real drawable pixel size on
`SDL_EVENT_WINDOW_RESIZED` / `SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED` and
`MetalDriver::ResizeSwapchain` updates the drawable. To check rotation,
start the app in the Simulator, rotate the Simulator window (Simulator app
menu), and watch the console log for
`[Metal] ResizeSwapchain AxB -> CxD` (the log does not print
`Metal runtime ready (WxH)` again after a rotation; that line appears
once at start), then re-run a bounded `--dump-frame` launch. The bundle
allows all four orientations (`cmake/ios/Info.plist.in`).

## 4. Device and signing

A device also needs a development provisioning profile for the
bundle ID, Developer Mode on the iPhone, and iOS 17.0 or newer on
the iPhone. Steps (Apple, "Running Your App on Simulated or
Physical Devices", "Create a Development Provisioning Profile",
"Turn On Developer Mode on a Device"):

1. Build the device bundle: `bash T850/scripts/ios/BuildIOS.sh
   --configuration Release`.
2. In Xcode, open **Settings > Apple Accounts** and add your Apple
   Developer Program or personal Apple Account. Connect and unlock
   the iPhone, tap **Trust**, and pair it (Device Hub can pair
   devices).
3. On the iPhone, open **Settings > Privacy & Security > Developer
   Mode** (it appears after pairing or connecting to Xcode), turn
   the switch on, tap **Restart**, then tap **Enable** and enter
   the passcode; tap **Trust** and enter the passcode if asked.
4. Create a development provisioning profile for the bundle ID.
   Xcode automatic signing does this when you choose your team and
   run on the device. This CMake build has no Xcode project, so
   alternatively create the profile in your developer account:
   **Certificates, Identifiers & Profiles > Profiles > + > iOS
   App Development**, select the App ID (register it if needed),
   select your development certificate and the iPhone (register
   its UDID first), then **Generate** and **Download** the
   `.mobileprovision` file.
5. Sign the bundle, embed a manually created profile, and install
   and launch with Xcode 15+ `devicectl`. Replace the identity,
   `TEAMID` and `<device-udid>` with your values
   (`security find-identity -v -p codesigning` lists your
   identities):

```bash
APP=T850/bin/iOS/Release/DayScene.app
PROFILE=~/Downloads/T850_Development.mobileprovision
cp "$PROFILE" "$APP/embedded.mobileprovision"
cat > /tmp/T850.entitlements <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>application-identifier</key>
  <string>TEAMID.com.t850.dayscene</string>
  <key>com.apple.developer.team-identifier</key>
  <string>TEAMID</string>
  <key>get-task-allow</key>
  <true/>
</dict>
</plist>
PLIST
codesign --force --sign "Apple Development: <your name> (<TEAMID>)" --entitlements /tmp/T850.entitlements "$APP"
codesign --verify --deep --strict "$APP"
xcrun devicectl device install app --device <device-udid> "$APP"
xcrun devicectl device process launch --console --device <device-udid> com.t850.dayscene --scene 3
```

Bundle ID: `T850/CMakeLists.txt` sets
`MACOSX_BUNDLE_GUI_IDENTIFIER "com.t850.dayscene"`. If another
developer team owns that identifier, change that line to your own
unique reverse-DNS bundle id before building and use your bundle
id wherever `com.t850.dayscene` appears above. Verify a bundle
before installing (`plutil -lint "$APP/Info.plist"`,
`vtool -show-build "$APP/DayScene"`).

These steps have never been tried on a real iPhone. Simulator
results are not device results; report them separately.

## 5. Tested / not tested

Tested: Simulator builds (device and Simulator bundles), all nine
scenes on the iPhone 17 Simulator, scene 8 in landscape, self-tests,
scene 4 dumps, and the smoke test.
Not tested: physical iPhone or iPad (device GPU, rotation and
background behaviour), device signing with a personal certificate
and provisioning profile, Developer Mode, and iPad layouts /
external displays.

## 6. Expected errors

| Symptom | Cause to check first |
|---|---|
| `Simulator app not found: .../T850/bin/missing/DayScene.app` | Relative `--app` resolves from the repository root; build first. |
| `Metal shader flow 'spirv' requires the SPIR-V translator` | iOS has no translator; use `auto` or `metal`. |
| `limit=maxColorBytesPerPixel needed=36 available=32` | `--target macos` forced on a device/simulator that caps colour at 32 B/px; use the default `ios` target. |
| `simctl launch --console` does not return | No `--dump-frame`/quit path; bound the run. |
| No usable Metal device | Only the Metal scene step is skipped; `--game-selftest` must still pass. Do not report a skip as a pass. |

Source: [iOS build and run](../../../documentation/platform/ios.md) and
[the iOS scripts](../../../T850/scripts/ios/BuildIOS.sh).
