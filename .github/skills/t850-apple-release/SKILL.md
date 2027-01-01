---
name: t850-apple-release
description: "Use when making, checking or publishing T850 Apple packages: macOS and iOS zip files, VerifyMacRelease, TestMacRelease, what the GitHub macos/ios jobs do, signing, Gatekeeper and notarisation. Use before tagging a release with Apple artifacts."
argument-hint: "State configuration, package path, and whether you need a local package, a verify pass, or the GitHub job result."
---

# T850 Apple Release

Apple packages are built by scripts, not by hand. Both are ad-hoc signed
and not notarised. The GitHub `macos` and `ios` jobs run on `xcode-27`
with exact Xcode 27.3 (locally 27.3 or newer). Local builds use the same scripts (see
`t850-macos-build-run` and `t850-ios-build-run`).

## 1. macOS package

Build first (see `t850-macos-build-run`), then from the repository root:

```bash
bash T850/scripts/macos/TestMacRelease.sh --configuration Release --expected-pass 78
bash T850/scripts/macos/PackageMacRelease.sh --configuration Release
bash T850/scripts/macos/VerifyMacRelease.sh --package T850/artifacts/macos/T850-macOS-arm64-Release.zip
```

`PackageMacRelease.sh` writes the zip to its default
`T850/artifacts/macos/T850-macOS-arm64-Release.zip` (`--output` overrides
it). Run `--help` on any script for its options.

`PackageMacRelease.sh` stages `DayScene`, `T8ditor`, bundled dylibs
(Vulkan loader plus pinned MoltenVK 1.4.2, hash-checked), tracked assets
and licenses, rewrites rpaths to `@executable_path/lib`, ad-hoc signs
every Mach-O, and zips `T850-macOS-arm64-Release/`. Its default output is
the same path used above.

`VerifyMacRelease.sh` unzips the package, checks required files,
`codesign --verify --strict`, relative rpaths, MACOS platform and
minos 14.0, no `/Users`, `/opt/homebrew` or build paths in strings, then
runs `--game-selftest` (78 PASS, 0 FAIL) from a read-only copy and via
the `T850.sh` launcher.

Rule for the string check: no path of the build machine and no vcpkg
path may appear in the program. The usual cause is a macro with
`__FILE__` expanded in a third-party header (the `T8_LOG` macros use
`__FILE__`); prefix-map flags in `BuildMacRelease.sh` cover the
engine's own files, so check the header and the build flags first
before blaming the script.

`T850.sh` (in the package) launches from a writable copy under
`Library/Application Support/T850/DayScene`; the package directory stays
read-only. `TestMacScripts.sh` covers the launcher fixture without a build:

```bash
bash T850/scripts/macos/TestMacScripts.sh
```

## 2. iOS packages

```bash
bash T850/scripts/ios/BuildIOS.sh --configuration Release
bash T850/scripts/ios/SmokeTestIOS.sh --help
bash T850/scripts/ios/TestIOSScripts.sh
```

`BuildIOS.sh` builds device and Simulator, validates bundles, and
writes `T850/artifacts/ios/T850-iOS-Simulator-Release.zip` and
`T850/artifacts/ios/T850-iOS-Device-Release-unsigned.zip`. The device zip
keeps `unsigned` in the name: the CMake ad-hoc signature is not a
development team identity. Re-sign with your own certificate before
installing on a device (commands in `t850-ios-build-run`).

`SmokeTestIOS.sh` removes the app from the Simulator at the start and
at the end (the `cleanup` trap on exit calls `remove_app`, which runs
`simctl terminate` and `simctl uninstall` for `com.t850.dayscene`);
the device itself stays booted if it was already booted. Re-install
the app before starting a scene by hand afterwards (see
`t850-ios-build-run`).

## 3. What the GitHub jobs do

From `.github/workflows/build.yml`:

| Job | Steps |
|---|---|
| `macos` | `PrepareVcpkg.sh --no-bootstrap`, `BuildMacRelease.sh --configuration Release --jobs 3`, `TestMacRelease.sh --configuration Release --expected-pass 78`, `PackageMacRelease.sh`, `VerifyMacRelease.sh`, upload `T850-macOS-arm64-Release` |
| `ios` | `PrepareVcpkg.sh --no-bootstrap`, `BuildIOS.sh --configuration Release --jobs 3`, `SmokeTestIOS.sh --app T850/bin/iOS-Simulator/Release/DayScene.app --setup-timeout 900 --launch-timeout 420 --timeout 600` (uses a booted Simulator if one is up, otherwise boots one and shuts that one down; `--device NAME_OR_UDID` picks one), upload both iOS zips |

The `release` job needs `macos` and `ios` (plus Windows, browser, Android
and Steam Deck) and runs only on `v*` tags. Tagged releases publish the
macOS zip and both iOS zips. `T850/scripts/ValidateReleasePackages.ps1`
requires the device zip name to contain `unsigned` and checks the required
`DayScene.app` entries: `DayScene`, `Info.plist`, `config.json` and at
least one file under each of `Shaders/`, `Models/`, `Fonts/`,
`Textures/`, `Scenes/` and `Layouts/`.

## 4. Signing and Gatekeeper

No Developer ID or notarisation is wired in yet: packages are ad-hoc
signed. On first launch macOS blocks the app; open it from
**System Settings -> Privacy & Security** with **Open Anyway**. Do not
disable Gatekeeper. Future notarisation needs a Developer ID Application
certificate, `codesign --options runtime --timestamp`, and
`xcrun notarytool submit --wait` ([CI and release packaging](../../../documentation/development/ci.md)).

Verify a signature by hand:

```bash
codesign --verify --strict T850/bin/macOS/Release/DayScene
codesign --verify --deep --strict T850/bin/iOS/Release/DayScene.app
```

## 5. Tested / not tested

Tested: `TestMacRelease.sh`, `PackageMacRelease.sh` and
`VerifyMacRelease.sh` on macOS (Verify passes, about 21.7 MB),
`BuildIOS.sh` and the
iOS smoke test, and `codesign` verification (iOS bundle reports
`Signature=adhoc`).
Not tested: a Developer ID signed or notarised package, installing
the device zip on a physical iPhone, and the tagged `release` job
end to end (needs a tag and the other jobs).

Source: [CI and release packaging](../../../documentation/development/ci.md),
[macOS build and run](../../../documentation/platform/macos.md),
[iOS build and run](../../../documentation/platform/ios.md).
