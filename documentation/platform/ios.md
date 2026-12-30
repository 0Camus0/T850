# iOS Build and Run (Native Metal, Translator-Free)

Status: cross-compiled and bundle-verified 2026-12-30 on macOS 27.3.1 arm64
(Apple M5, Xcode 27.3 iPhoneOS/iPhoneSimulator SDKs, AppleClang 21, CMake
4.5.2, pinned vcpkg submodule). The device (`arm64-ios`) and simulator
(`arm64-ios-simulator`) bundles build, link, stage and sign; the app has not
been launched on a device or in a simulator on this host because the macOS
host has no CoreSimulator runtime and no attached device (see Known
limitations).

DayScene on iOS is **100% native Metal**: the app bundle contains the
hand-written `Assets/Shaders/*.metal` files and a Metal-only engine build
(`T850_METAL_NATIVE_ONLY=ON`) with no glslang, no SPIRV-Cross, no Vulkan and no
runtime shader translation code compiled in. The same engine runs through the
shared SDL3 `LinuxFramework` loop with `MetalDriver`, `MetalCompute` and
`ImGuiMetalBackend`.

Related documents: [native Metal shaders](../rendering/metal-shaders.md),
[macOS build and run](macos.md),
[runtime configuration](../development/runtime-configuration.md),
[documentation index](../README.md).

## Platform wiring

| Area | Implementation |
|---|---|
| CMake platform | `T850/CMakeLists.txt`: `APPLE AND CMAKE_SYSTEM_NAME STREQUAL "iOS"` branch. Requires `-DCMAKE_OSX_ARCHITECTURES=arm64`; sets `T850_VS_PLATFORM=iOS` (device, `bin/iOS/<Config>`) or `iOS-Simulator` (`bin/iOS-Simulator/<Config>`), `T850_VCPKG_TRIPLET=arm64-ios` or `arm64-ios-simulator`, `T850_PLATFORM_IOS=ON`, `T850_PLATFORM_MACOS=ON` (reuses the SDL/Metal source list and `LinuxFramework`), `T850_METAL_NATIVE_ONLY=ON` (forced), `T850_BUILD_EDITOR=OFF` (default) |
| Native-only option | `-DT850_METAL_NATIVE_ONLY=ON` (automatic on iOS, optional on macOS) defines `T850_METAL_NATIVE_ONLY=1` for Framework/FrameworkImGui/DayScene, drops `src/video/vulkan/*`, `ImGuiVulkanBackend.cpp`, glslang and SPIRV-Cross from the build, compiles out the translator in `MetalShaderTranslator.mm`/`MetalDriver.mm`/`MetalCompute.mm` and the Vulkan GPU-profiler backends |
| App bundle | `t850_apply_app`: `MACOSX_BUNDLE`, `MACOSX_BUNDLE_INFO_PLIST` = configured `T850/cmake/ios/Info.plist.in` (`CFBundleIdentifier=com.t850.dayscene`, `CFBundleName=T850 DayScene`, `MinimumOSVersion=@CMAKE_OSX_DEPLOYMENT_TARGET@` or 17.0, `UIDeviceFamily=[1,2]`, `UIRequiredDeviceCapabilities=[arm64, metal]`, `UILaunchScreen={}`, `UIRequiresFullScreen=true`, all four orientations, `UIApplicationSceneManifest` → `SDLUIKitSceneDelegate`) |
| Asset staging | `t850_stage_runtime` iOS branch: `copy_directory_if_different` of `Assets/{Shaders,Models,Fonts,Textures,Scenes,Layouts}` into `DayScene.app/<Asset>` (real files, not the macOS/Linux symlinks), `config.json` copied to the bundle root, then ad-hoc `codesign --force --sign - DayScene.app` (post-build) |
| Entry point | `Framework/Config.h` adds `OS_IOS` (`TARGET_OS_IPHONE` via `<TargetConditionals.h>`, on top of `OS_MAC`); `DayScene/App.cpp` includes `<SDL3/SDL_main.h>` under `OS_IOS`, so `main()` becomes `SDL_main` and SDL3's `SDL_RunApp`/`SDLUIKitSceneDelegate` runs it from `UIApplicationMain` when the window scene connects |
| Window/driver | `Framework/src/core/LinuxFramework.cpp` (compiled as ObjC++ on Apple platforms): iOS forces `GraphicsApi::METAL` and fullscreen, creates the SDL window with `SDL_WINDOW_METAL \| SDL_WINDOW_FULLSCREEN \| SDL_WINDOW_HIGH_PIXEL_DENSITY \| SDL_WINDOW_RESIZABLE`, and constructs `MetalDriver` directly (no `VulkanDriver` code compiled). `UpdateApplication` wraps every frame in `@autoreleasepool` (SDL's classic main runs the loop inside UIKit's outer run-loop pool, which only drains when `main()` returns, so autoreleased Metal/UIKit objects would otherwise accumulate forever; the same pool now covers macOS). iOS background lifecycle: `SDL_EVENT_WILL_ENTER_BACKGROUND` flushes GPU resources and pauses rendering (`SDL_Delay(16)` while still pumping events) until `SDL_EVENT_WILL_ENTER_FOREGROUND` |
| Paths | On iOS `OnCreateApplication` sets `ResourceLocator` base path from `SDL_GetBasePath()` (the `DayScene.app` resource dir, which is also where SDL sets the process cwd) and cache path from `SDL_GetPrefPath("T850", "DayScene")` (`Library/Application Support/T850/DayScene/` in the app container), so shader/nav-mesh/asset caches are writable outside the read-only bundle |
| Configuration | iOS launches without CLI arguments: `DayScene/App.cpp` loads `config.json` from the bundle root when no `--config` argument is present (compiled defaults otherwise: `api=metal`, `metalShaderFlow=auto`, `startScene=0`, 1280x720 → resized to the screen at window creation). The runtime config loader skips a UTF-8 BOM and accepts (ignores) the launcher-state keys `targetPlatform`, `architecture`, `configuration`, `androidDeviceSerial`, `webBrowser`, so the checked-in launcher `config.json` loads as-is (see Inputs and options) |
| Metal layer | `Framework/src/video/metal/MetalDriver.mm`: on iOS the layer's `contentsScale` is left at the native scale that SDL's `SDL_uikitmetalview` sets for `SDL_WINDOW_HIGH_PIXEL_DENSITY` (macOS keeps `contentsScale=1.0`); `displaySyncEnabled` is skipped (macOS-only API); `drawableSize` uses the pixel size from `SDL_GetWindowSizeInPixels`, and rotation/resize arrives as `SDL_EVENT_WINDOW_RESIZED`/`SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED` → `ResizeSwapchain` |
| ImGui | `ImGuiMetalBackend.mm` (`imgui_impl_metal` + `imgui_impl_sdl3`) — the same backend as macOS; `ImGuiVulkanBackend.cpp` is excluded in native-only builds |
| iOS-safe code | `XDataBase.cpp` skips `system("pause")` on iOS; `FrameworkImGui/CMakeLists.txt` keeps `ImGuiOpenGLBackend.cpp` (the iOS vcpkg imgui port enables `opengl3-binding` with `IMGUI_IMPL_OPENGL_ES3`) |
| vcpkg deps | `draco`, `joltphysics`, `recastnavigation`, `sdl3[core]`, `imgui[docking-experimental,metal-binding,opengl3-binding,sdl3-binding]`. The imgui port restricts `metal-binding` to `osx`; CMake overlays `ports/imgui` with `"supports": "osx \| ios"` and writes `arm64-ios`/`arm64-ios-simulator` triplets pinned to `iphoneos`/`iphonesimulator` and the deployment target (the stock community `arm64-ios` triplet does not pin the SDK and can build dependencies against `MacOSX.sdk`) |

## Native-only Metal mode

`T850_METAL_NATIVE_ONLY` removes the HLSL → SPIR-V → MSL translator while
keeping the native MSL pipeline:

- `MetalShaderTranslator.mm` compiles only the shared helpers, the native
  `.metal` preprocessor/parser (`PreprocessNativeMetal`, `ParseNativeThreadgroup`,
  `ParseNativeComputeStage`, `ParseNativeGraphicsStage`); the glslang,
  SPIRV-Cross and `Translate*` code is `#if !defined(T850_METAL_NATIVE_ONLY)`.
- `MetalDriver::CreateShaderAPI`/`MetalCompute` handle the no-translator case:
  `--shaderFlow metal`/`auto` require a native `.metal` twin and log
  `[Metal] Native shader '<path>' failed (<reason>)` (or
  `... has no native .metal twin ...`) on failure; `--shaderFlow spirv` is
  rejected at validation time with `Metal shader flow 'spirv' requires the
  SPIR-V translator, which is not compiled into this native-only
  (T850_METAL_NATIVE_ONLY) build; use auto or metal`.
- Inline/anonymous shaders (unnamed test fixtures) cannot be translated in
  this mode either; DayScene does not use them at runtime.
- On macOS the option can be used for a translator-free desktop build
  (`-DT850_METAL_NATIVE_ONLY=ON`); the arm64-osx vcpkg packages still carry
  their Vulkan/imgui-vulkan bindings, so the final link references
  `libvulkan.dylib` via the vcpkg rpath there. On iOS the vcpkg packages have
  no Vulkan features at all and the binary has no Vulkan/glslang/SPIRV-Cross
  symbols (verified with `nm`/`otool`).

Verified for the macOS native-only build (`build/macos-native-only`, outputs in
`bin/macOS-NativeOnly/Release`, Release, 2026-12-30): `--game-selftest
--shaderFlow metal` 78 PASS / 0 FAIL;
`--compute-selftest --api metal --shaderFlow metal` PASS; `--fluid-selftest
--api metal --shaderFlow metal` PASS; strict-metal scenes 1/7/8 via
`build/metal-port/native_flow_check.sh --flow metal` PASS (0 `[ERROR]`, 0
`source=translated`; scene 1 88 native, scene 7 112, scene 8 121; diffs vs
Vulkan baselines 0.00% / 0.48% / 51.85%); `--shaderFlow spirv` exits 1 with
the validation message above (also with `--config config.json`).

## Roots and prerequisites

- Host: arm64 macOS with a full Xcode install that contains the iOS SDKs
  (`/Applications/Xcode.app`; verify with
  `xcrun --sdk iphoneos --show-sdk-path` and
  `xcrun --sdk iphonesimulator --show-sdk-path`). Command Line Tools alone do
  not include the iOS SDKs.
- `~/.local/bin` on `PATH` (CMake, Ninja, pkgconf) as for
  [macOS](macos.md); vcpkg submodule initialised/bootstrapped.
- Deployment target: **iOS 17.0** (the native Metal translator-free path uses
  MSL 3.0 / Metal 3 argument buffers, available since iOS 16; the vcpkg iOS
  triplets are pinned to 17.0 and `Info.plist` `MinimumOSVersion` must match).
- vcpkg packages for iOS are installed automatically during CMake configure
  (`T850_AUTO_INSTALL_VCPKG_DEPS=ON`, the default) using a generated imgui
  overlay port and `arm64-ios`/`arm64-ios-simulator` overlay triplets under the
  build directory. The install is classic-mode per package so it does not
  prune the `arm64-osx` or other iOS triplet packages from
  `Librerias/vcpkg/installed`.

## Exact commands

Configure and build the **device** app (`iphoneos`, arm64) from the source
root (`T850/`):

```bash
export PATH="$HOME/.local/bin:$PATH"
cmake -S . -B build/ios-release -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DT850_BUILD_EDITOR=OFF
cmake --build build/ios-release --target DayScene -j 8
```

`T850_AUTO_INSTALL_VCPKG_DEPS=OFF` skips the vcpkg step if the iOS packages
are already installed. The **simulator** build (`iphonesimulator`, arm64) uses
a separate build directory and output platform name:

```bash
cmake -S . -B build/ios-simulator-release -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_SYSROOT=iphonesimulator \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
  -DT850_BUILD_EDITOR=OFF
cmake --build build/ios-simulator-release --target DayScene -j 8
```

`T850_PLATFORM_IOS`, `T850_PLATFORM_MACOS`, `T850_METAL_NATIVE_ONLY` and
`T850_BUILD_EDITOR` are set/forced by the iOS branch; `T8ditor` is not built
for iOS. Outputs:

```text
T850/bin/iOS/Release/DayScene.app            # device bundle
T850/bin/iOS-Simulator/Release/DayScene.app  # simulator bundle
T850/Lib/Release/iOS/libFramework.a, libFrameworkImGui.a
T850/Lib/Release/iOS-Simulator/libFramework.a, libFrameworkImGui.a
```

### Bundle layout

```text
DayScene.app/
  DayScene        # Mach-O arm64, LC_BUILD_VERSION platform IOS (or IOSSIMULATOR), minos 17.0
  Info.plist      # generated from cmake/ios/Info.plist.in
  config.json     # copied from T850/config.json; loaded at startup on iOS
  Shaders/        # all HLSL/GLSL/WGSL twins plus the 75 native .metal files
  Models/  Fonts/  Textures/  Scenes/  Layouts/
  _CodeSignature/ # ad-hoc signature written by the post-build codesign step
```

The iOS bundle copies the real asset directories (about 1.7 GB with the
current cloud Models/Textures), so the first build takes noticeably longer to
stage than macOS; incremental builds only copy changed files
(`cmake -E copy_directory_if_different`).

### Signing and installing

The post-build step ad-hoc signs the bundle (`codesign --force --sign -`), which
is enough for the simulator; pass `-DT850_IOS_ADHOC_SIGN=OFF` to skip it when you
sign externally or want faster relinks. For a device, re-sign with a development
identity and install with Xcode 15+ `devicectl` (or copy the bundle through
Xcode):

```bash
codesign --force --sign "Apple Development: <your team>" bin/iOS/Release/DayScene.app
xcrun devicectl device install app --device <device-udid> bin/iOS/Release/DayScene.app
xcrun devicectl device process launch --device <device-udid> --console com.t850.dayscene

# simulator (when a simulator runtime is installed)
xcrun simctl boot "iPhone 16"
xcrun simctl install booted bin/iOS-Simulator/Release/DayScene.app
xcrun simctl launch --console booted com.t850.dayscene
```

DayScene logs to the console (`[metal]` session tag, `source=native` per named
shader/kernel). Environment variables can be passed through
`xcrun simctl launch --console booted com.t850.dayscene` child env or Xcode's
scheme (e.g. `MTL_DEBUG_LAYER=1`).

## Inputs and options

iOS has no command line; runtime settings come from the bundled `config.json`
(same schema as desktop, see
[runtime configuration](../development/runtime-configuration.md)). The
checked-in `T850/config.json` is the Windows launcher's saved state and is
copied verbatim into the bundle, so with the current tree the iOS app starts
with:

| Field | Value in the bundled `config.json` | Effect on iOS |
|---|---|---|
| `api` | `"vulkan"` | Forced to Metal (`iOS backend is Metal-only; forcing Metal`; hidden at log level `error`). |
| `display.scene` | `7` | Backyard water scene (`Scenes/BackyardScene*.json`, models under `Models/Backyard/`). |
| `display.width` / `height` | `2560` / `1440` | Ignored for layout: the window is fullscreen with `SDL_WINDOW_HIGH_PIXEL_DENSITY`, so the drawable is the native pixel size of the display (`SDL_GetWindowSizeInPixels`); the descriptor defaults to 1280x720 until the window exists. |
| `devTools.logLevel` | `"error"` | Only `[ERROR]` lines are logged to the console. |
| `postProcessMode` | `"compute"` | Compute post-processing (native Metal compute kernels). |
| `metalShaderFlow` | absent → `"auto"` | Native `.metal` only in this build. Validation rejects `"spirv"` under `T850_METAL_NATIVE_ONLY` regardless of the config's `api` (the build always runs Metal, even though the launcher file says `"vulkan"`). |

To change the startup scene or log level, edit `T850/config.json` before
building or replace `DayScene.app/config.json` in the built bundle and re-sign
(`codesign --force --sign - DayScene.app`); if `config.json` is removed the
compiled defaults apply (scene 0 Sandbox with `Models/DamagedHelmet.glb`,
`api=metal`, `metalShaderFlow=auto`, log level `verbose`). Launcher-only keys
(`targetPlatform`, `architecture`, `configuration`, `androidDeviceSerial`,
`webBrowser`) are accepted and ignored, and a UTF-8 BOM is skipped, so
`DayScene --config config.json` works on macOS/Linux too.

- Touches are delivered by SDL3 as mouse events (single finger → mouse
  position/left button), gamepads through `SDL_INIT_GAMEPAD`
  (`NSBluetoothAlwaysUsageDescription` is set in `Info.plist`). Text input is
  started on demand by `imgui_impl_sdl3` when an ImGui text field is active
  (the unconditional `SDL_StartTextInput` at window creation would raise the
  software keyboard at launch, so it is skipped on iOS).

## Verification (2026-12-30)

Device bundle (`bin/iOS/Release/DayScene.app`):

- `vtool -show-build DayScene.app/DayScene`: `platform IOS`, `minos 17.0`,
  `sdk 27.3`, Mach-O 64-bit arm64.
- `otool -L`: system frameworks only (`Metal`, `QuartzCore`, `Foundation`,
  `UIKit` via SDL3, `CoreMedia`/`CoreVideo`/`CoreAudio`/`AudioToolbox`/
  `AVFoundation`/`CoreBluetooth`/`CoreGraphics`/`CoreMotion`/
  `GameController`/`OpenGLES` via SDL3/imgui, weak `CoreHaptics`, `libSystem`,
  `libc++`); no Vulkan/MoltenVK/glslang/SPIRV-Cross dylibs.
- `nm -u`: zero undefined `glslang`, `spirv`, `vk*`/`Vulkan` symbols;
  `nm -g`: `_SDL_main`, `_SDL_RunApp`, `_SDL_SetiOSEventPump`,
  `_OBJC_CLASS_$_SDLUIKitSceneDelegate`, `_OBJC_CLASS_$_SDLUIKitDelegate`
  present (matches `Info.plist`'s `UISceneDelegateClassName`).
- `plutil -lint` OK; `plutil -p` shows the keys listed in the table above;
  `codesign --verify --deep --strict` OK (`Identifier=com.t850.dayscene`,
  `Signature=adhoc`).
- Bundle contents: executable, `Info.plist`, `config.json`, `Shaders` (254
  entries incl. 75 `.metal`), `Models`, `Fonts`, `Textures`, `Scenes`,
  `Layouts`, `_CodeSignature`; no symlinks; 1.7 GB.

Simulator bundle (`bin/iOS-Simulator/Release/DayScene.app`):

- `vtool -show-build`: `platform IOSSIMULATOR`, `minos 17.0`, arm64;
  `nm -u` has no glslang/SPIRV/Vulkan symbols; `codesign --verify --deep
  --strict` OK.

Config loading: `--config config.json` (the documented desktop command) now
loads the checked-in launcher `config.json` on macOS too — `DayScene --config
config.json --api metal --shaderFlow metal --logLevel info --unattended
--dump-frame 2` exits 0 and logs `[SceneSetup] Built 'Backyard'` (scene 7)
with no `[config]` diagnostic, after skipping the file's UTF-8 BOM and
accepting the five launcher keys.

Cross-checks: the iOS vcpkg libraries were verified with `otool -l
LC_BUILD_VERSION`: `platform 2` (iOS) with `minos 17.0` in `installed/arm64-ios`
and `platform 7` (iOS simulator) in `installed/arm64-ios-simulator` (draco,
SDL3, imgui, Jolt, Recast, Detour). `T850_AUTO_INSTALL_VCPKG_DEPS=ON`
configure was exercised for the iOS device build; it installs from the binary
cache without removing the `arm64-osx` or simulator packages.

Not verified on this host: launching the app on a device or simulator (see
Known limitations). The macOS-hosted Metal driver, compute and native shader
paths shared by iOS were re-verified in the same tree with the default
`native_gate.sh` (PASS) and with the translator-free macOS build (see Native
Metal mode above).

## Stop conditions and failure classification

| Symptom | Classification/action |
|---|---|
| `CMake Error ... Could not find a package configuration file provided by "Jolt"` (or SDL3/draco/imgui) | CMake's iOS cross-compile mode roots `find_package` in the SDK sysroot; the top-level `CMAKE_FIND_ROOT_PATH` adds `${T850_VCPKG_STATIC}` — make sure `T850_VCPKG_TRIPLET` matches the build (`arm64-ios` vs `arm64-ios-simulator`; check `CMAKE_OSX_SYSROOT`). |
| `ld: building for 'iOS', but linking in object file (...arm64-ios/lib/libdraco.a...) built for 'macOS'` | A dependency was built with the stock community triplet (which can resolve `MacOSX.sdk`). Remove the package and reinstall with the overlay triplets (`build/ios-release/vcpkg-ios-triplets` or `build/ios-triplets` in the tree): `./vcpkg remove draco:arm64-ios --recurse && ./vcpkg install --triplet=arm64-ios ... --overlay-triplets=...`. |
| `clang++: error: no such file or directory: 'OpenGLES'` | The imgui port export split `-framework OpenGLES` into two list items; the top-level CMakeLists re-joins `-framework OpenGLES` on the `imgui::imgui` interface. Ensure the imgui package was built with `opengl3-binding`, `metal-binding`, `sdl3-binding` and the iOS overlay port. |
| `imgui_impl_opengl3.h file not found` | The iOS imgui package was installed without `opengl3-binding`; reinstall with `imgui[docking-experimental,metal-binding,opengl3-binding,sdl3-binding]:arm64-ios`. |
| `'displaySyncEnabled' is unavailable: not available on iOS` / `'system' is unavailable` | Guarded by `OS_IOS` in `MetalDriver.mm` and `XDataBase.cpp`; make sure `OS_IOS` is defined (`TARGET_OS_IPHONE` in `Config.h`) and `T850_PLATFORM_IOS=1` is in the target defines. |
| App exits at startup with `Metal shader flow 'spirv' requires the SPIR-V translator ...` | The bundled `config.json` sets `metalShaderFlow: "spirv"`; the iOS build is translator-free — use `auto` or `metal`. |
| `xcrun simctl ...: /Library/Developer/PrivateFrameworks/CoreSimulator.framework/...: No such file or directory` | The Xcode install has no simulator runtime (trimmed Xcode or Command Line Tools only). Install the iOS platform/runtime (`xcodebuild -downloadPlatform iOS` or full Xcode) to run in the simulator. |
| App launches but assets are missing (`Shaders/...` open failures) | Check the bundle contains the asset folders (`ls DayScene.app`) and the log shows `[LinuxFramework] iOS asset base path '.../DayScene.app', cache path '.../Application Support/T850/DayScene'` (paths must be inside the app bundle/container). |

## Known limitations

- Not run on a device or simulator on this host: `xcodebuild -version` works
  and both iOS SDKs are present, but `/Library/Developer` only contains
  CommandLineTools (no `CoreSimulator.framework`, no simulator runtimes), so
  `xcrun simctl` fails and no device is attached. Device/simulator runtime
  verification is the remaining step.
- Minimum iOS 17.0 (MSL 3.0 / Metal 3 argument buffers; vcpkg triplets pinned
  to 17.0). `T850_METAL_NATIVE_ONLY` builds have no `--shaderFlow spirv`.
- The bundle copies every asset directory (about 1.7 GB); no on-demand or
  cloud asset downloader is wired for iOS yet.
- No app icon or launch storyboard images (`UILaunchScreen` is an empty dict,
  so the launch screen is plain black). `UIRequiresFullScreen=true`; iPad
  Split View is not supported.
- Same Metal backend limitations as macOS: one frame in flight, MSL compiled
  at pipeline creation, no GPU timestamp profiling on Metal. Touch input is
  SDL3's mouse emulation (no multi-touch gestures, no on-screen keyboard
  configuration beyond SDL's default).
- `T8ditor` (and the `Levels`/editor workflows) are not built for iOS.
- `config.json` is the only runtime configuration source (no CLI arguments);
  changing it requires editing `T850/config.json` before building or replacing
  the bundle copy and re-signing. The checked-in file is Windows launcher
  state, so its startup scene is the launcher's last saved scene (currently 7,
  Backyard).

## Cleanup

Generated build products are untracked: `build/ios-*`,
`bin/iOS/`, `bin/iOS-Simulator/`, `Lib/<Config>/iOS/`,
`Lib/<Config>/iOS-Simulator/`. The iOS vcpkg triplets live under
`T850/Librerias/vcpkg/installed/arm64-ios{,-simulator}` and the overlay
port/triplets under `build/ios-release/vcpkg-ios-*`.

## Related documents

- [Native Metal shaders](../rendering/metal-shaders.md)
- [macOS build and run](macos.md)
- [Native Metal backend plan](../rendering/metal-backend-plan.md)
- [Runtime configuration](../development/runtime-configuration.md)
- [Shader management](../rendering/shader-management.md)
- [Documentation index](../README.md)
