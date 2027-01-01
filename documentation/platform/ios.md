# iOS Build and Run (Native Metal, Translator-Free)

Status: verified 2026-12-30 on arm64 macOS (Apple M5, Xcode 27.3
iPhoneOS/iPhoneSimulator SDKs, AppleClang 21, CMake 4.5.2, pinned vcpkg
submodule). Both the device (`arm64-ios`) and simulator (`arm64-ios-simulator`)
targets build from empty build directories, link, stage and sign, and the
simulator app was launched on an iPhone 17e Simulator device.
Argument forwarding, the bundled `cmake/ios/config.json` load and
`Application Support` dump/log paths were confirmed by run. On the iPhone 17e
Simulator, scenes 0, 1 and 4 draw undistorted (scene 1 also under
`MTL_DEBUG_LAYER=1`; scene 4 with `Scenes/HeightmapExample.t8scene` under
`MTL_DEBUG_LAYER=1`) using the 32 B/px `ios` target with edge-clamped depth
borders. On the iPhone 17 Simulator, scenes 0, 1 and 2 ran on this code, with
scene 0 also tested in landscape and rotated while running. No physical
iPhone or iPad has been tested. Full scene 0–8 coverage on the Simulator
remains open (see Verification and Known limitations).

DayScene on iOS is **100% native Metal**: the app bundle contains the
hand-written `Assets/Shaders/*.metal` files (with the target-specific
`Assets/Shaders/targets/` files) and a Metal-only engine build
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
| Asset staging | `t850_stage_runtime` iOS branch: `copy_directory_if_different` of `Assets/{Shaders,Models,Fonts,Textures,Scenes,Layouts}` into `DayScene.app/<Asset>` (real files, not the macOS/Linux symlinks), the bundle's own default `config.json` copied from `T850/cmake/ios/config.json` (not the desktop `T850/config.json`) to the bundle root, then ad-hoc `codesign --force --sign - DayScene.app` (post-build) |
| Entry point | `Framework/Config.h` adds `OS_IOS` (`TARGET_OS_IPHONE` via `<TargetConditionals.h>`, on top of `OS_MAC`); `DayScene/App.cpp` includes `<SDL3/SDL_main.h>` under `OS_IOS`, so `main()` becomes `SDL_main` and SDL3's `SDL_RunApp`/`SDLUIKitSceneDelegate` runs it from `UIApplicationMain` when the window scene connects |
| Window/driver | `Framework/src/core/LinuxFramework.cpp` (compiled as ObjC++ on Apple platforms): iOS forces `GraphicsApi::METAL` and fullscreen, creates the SDL window with `SDL_WINDOW_METAL \| SDL_WINDOW_FULLSCREEN \| SDL_WINDOW_HIGH_PIXEL_DENSITY \| SDL_WINDOW_RESIZABLE`, and constructs `MetalDriver` directly (no `VulkanDriver` code compiled). `UpdateApplication` wraps every frame in `@autoreleasepool` (SDL's classic main runs the loop inside UIKit's outer run-loop pool, which only drains when `main()` returns, so autoreleased Metal/UIKit objects would otherwise accumulate forever; the same pool now covers macOS). iOS background lifecycle: `SDL_EVENT_WILL_ENTER_BACKGROUND` flushes GPU resources and pauses rendering (`SDL_Delay(16)` while still pumping events) until `SDL_EVENT_WILL_ENTER_FOREGROUND` |
| Paths | `ResourceLocator::ConfigureiOSDefaultPaths()` (`OS_IOS` only) sets the base path from `SDL_GetBasePath()` (the `DayScene.app` resource dir, read-only) and the cache path from `SDL_GetPrefPath("T850", "DayScene")` (`Library/Application Support/T850/DayScene/` in the app container). It is called early in `DaySceneMain` before config/log/dump handling and again in `LinuxFramework::OnCreateApplication` after `SDL_Init`. Frame dumps (`FrameDumper::BuildDumpDir` → `ResolveCachePath`) and log files (`DaySceneMain` → `ResolveCachePath`) go under that writable cache path, never the bundle |
| Configuration | CLI arguments work on iOS (same options as the Mac build). Precedence is compiled defaults → bundled `T850/cmake/ios/config.json` → CLI. `DaySceneMain` normalises `argv` through `GetIOSLaunchArguments` (`NSProcessInfo` fallback), loads the staged `config.json` via `ResourceLocator::ResolveFilePath` when `--config` is absent, then applies `ApplyCommandLine`; `ResolveConfigPath` also resolves relative `--config` paths against the bundle. Under `OS_IOS`, `main` is `std::exit(DaySceneMain(...))` so `simctl launch --console` terminates when the loop returns (see Inputs and options) |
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
--api metal --shaderFlow metal` PASS; strict-metal scenes 1/7/8 (`--api metal
--shaderFlow metal`) PASS (0 `[ERROR]`, 0 `source=translated`; scene 1 88
native, scene 7 112, scene 8 121; scene 1/7 dump diffs vs Vulkan baselines
0.00% / 0.48%). Scene 8's reference is `scripts/validation/backyard8_regression.py`:
native and translated Metal differ by 0.3%, the same as two runs of one build;
on macOS Vulkan/MoltenVK is not a valid reference for scene 8 (MoltenVK rejects
the `CS_FluidSplat`, `CS_FluidResolve` and `CS_FluidClear` pipelines with
`vkCreateComputePipelines` result -3, and the engine draws the graphics fallback
with 627 errors in its log). `--shaderFlow spirv` exits 1 with the validation
message above (also with `--config config.json`).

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
  config.json     # copied from T850/cmake/ios/config.json (iOS defaults; see Inputs and options); loaded at startup on iOS unless --config overrides it
  Shaders/        # all HLSL/GLSL/WGSL twins, 86 shared .metal files, plus targets/ and include/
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
xcrun devicectl device process launch --console --device <device-udid> com.t850.dayscene --scene 3

# simulator: pick an available device (for example iPhone 17e) and derive its UDID.
# Run from the source root (T850/). Every run is --unattended, explicit --scene,
# and bounded (e.g. --dump-frame).
UDID=$(xcrun simctl list devices available | awk -F '[()]' '/iPhone 17e/ {print $2; exit}')
APP=bin/iOS-Simulator/Release/DayScene.app

xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"

xcrun simctl launch --console --terminate-running-process "$UDID" com.t850.dayscene \
  --api metal --unattended --scene 3 --logLevel info --dump-frame 10

xcrun simctl launch --console --terminate-running-process "$UDID" com.t850.dayscene \
  --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene \
  --logLevel info --dump-frame 10

xcrun simctl launch --console --terminate-running-process "$UDID" com.t850.dayscene \
  --api metal --unattended --scene 2 --sceneFile Scenes/Q3/q3dm6_mod_3.t8scene \
  --logLevel info --dump-frame 10
```

Tokens after the bundle id reach `main(argc, argv)` verbatim, so the same
options as the Mac build work (`--api`, `--scene`, `--sceneFile`, `--config`,
`--dump-frame`, …). Check the output log for `[App] iOS launch arguments`,
`[App] iOS bundle='…'`, `[FrameDumper] iOS dump directory '…'` (see Inputs
and options), then retrieve the container:

```bash
DATA=$(xcrun simctl get_app_container "$UDID" com.t850.dayscene data)
ls "$DATA/Library/Application Support/T850/DayScene"   # logs/T850.log, dumps_metal_f…/
```

DayScene logs to the console (`[metal]` session tag, `source=native` per named
shader/kernel). Environment variables can be passed through
`SIMCTL_CHILD_<NAME>=...` on `xcrun simctl launch` or Xcode's scheme
(e.g. `MTL_DEBUG_LAYER=1`).

## Inputs and options

CLI arguments work on iOS, with the same options as the Mac build (see
[runtime configuration](../development/runtime-configuration.md)).
Precedence: compiled defaults → bundled `config.json` → CLI arguments
(`DaySceneMain` loads the config first, then `ApplyCommandLine` overrides
it). `--config <path>` works too; relative paths resolve against the bundle
as well as the executable directory (`ResolveConfigPath`).

The bundle ships its own iOS default configuration from
`T850/cmake/ios/config.json` — not the desktop `T850/config.json`, which is
Windows launcher state:

```json
{
  "api": "metal",
  "metalShaderFlow": "auto",
  "postProcessMode": "compute",
  "display": {
    "width": 1280,
    "height": 720,
    "fullscreen": true,
    "scene": 7
  },
  "devTools": {
    "logLevel": "info",
    "logToFile": true,
    "logFile": "logs/T850.log"
  }
}
```

| Field | Value in the bundled `T850/cmake/ios/config.json` | Effect on iOS |
|---|---|---|
| `api` | `"metal"` | Matches the Metal-only, translator-free iOS build. |
| `metalShaderFlow` | `"auto"` | Native `.metal` first with translator fallback; the translator is compiled out, so this is native-only in practice. Validation still rejects `"spirv"` under `T850_METAL_NATIVE_ONLY`. |
| `display.scene` | `7` | Backyard water scene — the populated startup scene the previous bundled launcher file ended up selecting on iOS. Override with `--scene N`. |
| `display.width` / `height` | `1280` / `720` | Descriptor defaults only: the window is fullscreen with `SDL_WINDOW_HIGH_PIXEL_DENSITY`, so the drawable is the native pixel size of the display (`SDL_GetWindowSizeInPixels`). The literal LinuxFramework size check logs `[LinuxFramework] WARNING: requested window WxH, got AxB` when the descriptor differs from the drawable; `--offscreen` does not hide the fullscreen iOS window. |
| `display.fullscreen` | `true` | Also forced in `LinuxFramework` on iOS. |
| `devTools.logLevel` | `"info"` | Startup bundle/cache/config/log/dump path lines are emitted on the console and in the log file. |
| `devTools.logToFile` / `logFile` | `true` / `"logs/T850.log"` | Persistent log under the writable cache directory (see Paths below). |
| `postProcessMode` | `"compute"` | Compute post-processing (native Metal compute kernels). |

`T850/config.json`'s launcher-state keys (`targetPlatform`, `architecture`,
`configuration`, `androidDeviceSerial`, `webBrowser`) are still accepted and
ignored if a desktop config is passed with `--config`, and a UTF-8 BOM is
skipped. To change the startup scene or log level for a build, edit
`T850/cmake/ios/config.json` and rebuild, or replace `DayScene.app/config.json`
in the built bundle and re-sign (`codesign --force --sign - DayScene.app`);
if `config.json` is removed, the compiled defaults apply (scene 0 Sandbox
with `Models/DamagedHelmet.glb`, `api=metal`, `metalShaderFlow=auto`, log
level `verbose`).

### Default scene content on iOS

Scenes 2 (Quake3Mock) and 3 (RagdollEditor) load the demo helmet
(`Models/DamagedHelmet.glb`, the `g_config.modelPath` default) unless a
`--sceneFile` gives them real content; scene 4 (SceneTemplate) is blank
without a scene file. Use real bundled content for gates:

- `--scene 2 --sceneFile Scenes/Q3/q3dm6_mod_3.t8scene` (the Quake level)
- `--scene 4 --sceneFile Scenes/HeightmapExample.t8scene`

Relative `--sceneFile` paths resolve through the bundle base path
(`ResourceLocator`), so they work even though the process cwd is not relied
on for config/asset lookup.

### Writable app directory

The bundle is read-only, so frame dumps, logs and caches go to
`Application Support/T850/DayScene` via `SDL_GetPrefPath("T850", "DayScene")`.
`DaySceneMain` logs the resolved paths at startup (`logLevel: info` in the
bundled config makes them visible):

```text
[LinuxFramework] iOS asset base path '…/DayScene.app', writable cache path '…/Application Support/T850/DayScene'
[App] iOS bundle='…/DayScene.app', writable cache='…/Application Support/T850/DayScene', config='…/DayScene.app/config.json' (loaded=1)
[App] iOS log file '…/Application Support/T850/DayScene/logs/T850.log'
[App] iOS launch arguments (N): …
[FrameDumper] iOS dump directory '…/Application Support/T850/DayScene/dumps_metal_f<frame>_<timestamp>' (writable cache '…')
```

Retrieve them on the Simulator with
`xcrun simctl get_app_container <udid> com.t850.dayscene data` and look under
`Library/Application Support/T850/DayScene/`. Note the bundled iOS default
`display.scene` is 7, so a bare launch dumps/logs from Backyard unless a CLI
`--scene`/`--sceneFile` overrides it.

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
- Bundle contents: executable, `Info.plist`, `config.json`, `Shaders`
  (recursive copy, including the 86 shared `.metal` files plus
  `targets/{macos,ios}/` and `include/`), `Models`, `Fonts`, `Textures`,
  `Scenes`, `Layouts`, `_CodeSignature`; no symlinks; 1.7 GB.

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

Simulator runs (iPhone 17e, 2026-12-30): both iOS targets built from empty
build directories, rc 0; each bundle's `config.json` was byte-identical to
`cmake/ios/config.json`, `plutil -lint` OK, `codesign --verify --deep
--strict` OK, `vtool` showed platform IOS / IOSSIMULATOR, minos 17.0, sdk
27.3, and `otool -L` showed no Vulkan/MoltenVK/glslang/SPIRV dylibs with
`_SDL_main`/`_SDL_RunApp` symbols. Installed and launched with
`xcrun simctl launch --console --terminate-running-process "$UDID"
com.t850.dayscene --api metal ...`:

- Scenes 0, 1 and 4 draw undistorted on the Simulator and run with 0
  `[ERROR]` lines under `MTL_DEBUG_LAYER=1` (`--unattended`, explicit
  `--scene`, bounded by `--dump-frame 5`; scene 4 uses `--sceneFile
  Scenes/HeightmapExample.t8scene`).
- Start upright (drawable 1170×2532, camera aspect 0.4620853), start
  landscapeLeft and landscapeRight (drawable 2532×1170, camera aspect
  2.1641026), and mid-run rotation both ways twice (`portrait ->
  landscapeLeft -> portrait -> landscapeRight -> portrait`) were run for
  scenes 0, 1 and 4 with `MTL_DEBUG_LAYER=1`: each rotation logs
  `MetalDriver::ResizeSwapchain` (1170×2532 ↔ 2532×1170), exits 0 with 0
  `[ERROR]` lines, and `snapshot.json`'s camera `aspect_ratio` equals the
  dumped image aspect. The round helmet and sun halo stay round in both
  orientations.
- `--scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info
  --dump-frame 5` selects `target='ios'` (32 B/px, `shaders=target`), logs
  `texture policy bcDirect=0 floatCube=RGBA16F border=edge`, writes 16 PPM
  dumps, `RT_Dump_GBuffer_Emissive.rgba` and `snapshot.json` (18 files) to
  the container and exits 0 with 0 `[ERROR]` lines and no validation
  assertion.
- `--scene 4 --unattended --dump-frame 5 --width 640 --height 360
  --logLevel info` logged the 14 launch arguments,
  `config='config.json' (loaded=1)`, the bundle/cache paths and the iOS log
  file path, and wrote `logs/T850.log` in the container.
- `--scene 4 --sceneFile Scenes/HeightmapExample.t8scene` loaded the bundled
  scene (`[SceneFile] Loaded Scenes/HeightmapExample.t8scene (1 objects, 1
  cameras, 1 lights)`) from the bundle path.
- Forcing `--target macos` on the Simulator fails the startup limit check
  with `limit=maxColorBytesPerPixel needed=36 available=32`, logs the device
  failure and stops before creating assets/targets. There is no
  `MTLSamplerBorderColorOpaqueWhite` debug-layer abort: Apple5/6 and the
  Simulator clamp depth borders to the edge with no border-colour descriptor.

On the iPhone 17 Simulator, scenes 0, 1 and 2 ran on this code, and scene 0
was also run in landscape and rotated while running. No physical iPhone or
iPad has been tested. Simulator runs cover the iPhone 17e scenes 0, 1 and 4
and the iPhone 17 scenes 0, 1 and 2 above; full scene 0–8 Simulator coverage
remains open. The macOS-hosted Metal driver, compute and native shader paths
shared by iOS were re-verified in the same tree with the default macOS
self-tests and strict-metal scene gates (PASS) and with the translator-free
macOS build (see Native Metal mode above).

## Pipeline target

The default target on iOS is **`ios`**, selected when no `--target` / JSON
`"target"` is given:

- Metal only (`--api metal` is forced), flows `auto`/`metal` only — `spirv`
  is refused because the native-only build has no translator and HLSL does
  not pack emissive. Apple targets are refused on non-Apple platforms.
- GBuffer `gbuffer`: **7 attachments, 32 bytes/pixel** — the only change
  from the 36-byte default layout is COLOR4 (`RGBA8` packed emissive
  instead of `RGBA16F`); depth stays `F32`.
- Required limits, checked once at Metal startup against the Apple
  GPU-family table: argument-buffer tier 1, 7 colour attachments,
  **32 B/px**, **16 samplers/stage**, **31 textures/stage**, **31
  buffers/stage**, 16384-byte threadgroup memory, 64 MiB buffer length.
  A failure logs
  `[Metal] Target '<name>' limit check failed ...: limit=<field>
  needed=<n> available=<n>` and exits before creating targets; forcing
  `--target macos` on the Simulator therefore fails with
  `limit=maxColorBytesPerPixel needed=36 available=32`.
- Texture policy is resolved once at startup (BC direct when supported,
  float cubes `RGBA16F` when 32-bit float filtering is absent, border
  colour below) and logged once with the limits.
- Border policy: `MTLSamplerBorderColorOpaqueWhite` needs Apple7+, so
  Apple5/6 devices and the Simulator clamp depth borders to the edge with
  filtering unchanged and no border-colour descriptor — `MTL_DEBUG_LAYER=1`
  runs clean. `T850_METAL_FORCE_BORDER_EDGE=1` is a Mac-side test override
  and does not change the iOS edge default.
- Target shaders: `macos` and `ios` use
  `Assets/Shaders/targets/<target>/{FS_Mesh,FS_Quad}.metal` (the target's
  `targetShaders`); shared bodies live in `Assets/Shaders/include/*.inc`.
  A missing target shader is a hard error naming target, shader and exact
  path, and the startup log shows `shaders=target` (see
  [native Metal shaders](../rendering/metal-shaders.md#shared-includes-and-target-shaders)).
- Emissive packing on `ios`: COLOR4 is `RGBA8` with packed HDR emissive
  (shared exponent in alpha). `FS_Mesh` writes the packed value; `FS_Quad`
  fetches the texel unfiltered and decodes it in the two deferred passes
  (`DEFERRED_PASS`, `DEFERRED_LDR_PASS`). Values above 1.0 are preserved
  (decoded range up to 65536, input channels clamped to 65504, 8-bit
  mantissa per channel), and a cleared target (`0,0,0,0`, exponent byte 0)
  decodes to exactly zero.

### Camera, rotation and viewport

`g_config.width`/`height` and the scene cameras follow the real drawable
pixel size at startup and on every resize/rotation: `LinuxFramework` takes
`SDL_GetWindowSizeInPixels` before creating scenes and on
`SDL_EVENT_WINDOW_RESIZED` / `SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED`, and
`MetalDriver::ResizeSwapchain` updates the drawable. The actual drawable size is
also logged in `[LinuxFramework] Metal runtime ready (WxH)` before assets are
created, and a requested descriptor that differs from it emits the literal
window-size warning described in the `display.width`/`height` row above. An upright drawable
(for example 1170×2532 on the iPhone 17e Simulator) therefore gets aspect
1170/2532, not the 1280×720 launch default, and `snapshot.json` records the
same ratio. On an upright phone (aspect < 1), scene cameras treat the
authored camera `Fov` as horizontal and derive the vertical FOV from it
(`2 * atan(tan(Fov / 2) / aspect)`), so the picture is not stretched; the
authored `Fov` value stored in scene profiles and saved cameras is
unchanged. `aspect >= 1` keeps the existing vertical-FOV behavior.

### Scene-profile fallback on iOS

As on macOS, Windows-saved scene profiles apply on iOS when no
`ios`-platform profile exists: Windows profiles with no `gpu_family` and
no `gpu_name_contains` are eligible (architecture ignored), scoring below
an `ios` profile and above a no-platform/shared profile. The `<scene>`
profile log names the applied profile and the fallback; a warning is
logged when a scene file has profiles but none applies. `--sceneProfile`
is unchanged.

### Simulator verification

Verified on the iPhone 17e Simulator (Release, 2026-12-30): both iOS targets
build from empty build directories (`arm64-ios`, `arm64-ios-simulator`) and
stage/sign with a bundle byte-identical `config.json`; scenes 0, 1 and 4
draw undistorted. With `MTL_DEBUG_LAYER=1` (crash helper passed through
`SIMCTL_CHILD_`), `--api metal --unattended --scene 4 --sceneFile
Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5` selects
`target='ios'` (32 B/px, `shaders=target`), logs `texture policy bcDirect=0
floatCube=RGBA16F border=edge`, writes 16 PPM dumps, the raw
`RT_Dump_GBuffer_Emissive.rgba` sidecar and `snapshot.json` to the container
and exits 0 with 0 `[ERROR]` lines and no validation assertion; scenes 0 and
1 also run clean under `MTL_DEBUG_LAYER=1`, and start/rotation runs for
scenes 0, 1 and 4 keep the camera aspect equal to the drawable. Forcing
`--target macos`
on the Simulator fails the startup limit check with
`limit=maxColorBytesPerPixel needed=36 available=32`, logs the device
failure and stops before creating assets/targets. On the iPhone 17 Simulator,
scenes 0, 1 and 2 were run on this code; scene 0 was also run in landscape
and rotated while running. No physical iPhone or iPad has been tested; full
scene 0–8 coverage remains open.

Simulator commands use the derived device variable from the available
devices list (no literal UDID):

```bash
UDID=$(xcrun simctl list devices available | awk -F '[()]' '/iPhone 17e/ {print $2; exit}')
```

## CI builds, packages and Simulator smoke test

The GitHub Actions job `ios` (`.github/workflows/build.yml`, runner
`xcode-27`, Xcode 27.3 pinned via
`/Applications/Xcode_27.3.app/Contents/Developer`) builds both Release targets
from the pinned vcpkg checkout with
`T850/scripts/ios/BuildIOS.sh --configuration Release --jobs 3` (default 3
parallel jobs; `--jobs` above 3 is capped to 3 only when `GITHUB_ACTIONS` is
set). For each
bundle it runs `plutil -lint Info.plist`, checks `config.json` equals
`cmake/ios/config.json`, `codesign --verify --deep --strict` (CMake ad-hoc
signs both bundles; no signing identity), and `vtool -show-build` (device
platform `IOS`, Simulator `IOSSIMULATOR`, both `minos 17.0`), then packages
`T850-iOS-Simulator-Release.zip` and
`T850-iOS-Device-Release-unsigned.zip`. Each zip contains `DayScene.app/` with
`DayScene`, `Info.plist`, `config.json` and tracked `Shaders/`, `Models/`,
`Fonts/`, `Textures/`, `Scenes/`, `Layouts/` (the zips do not include the
repository `LICENSE`, matching the Windows, Web, Android and Steam Deck
packages, which do not carry it either). The device artifact explicitly
includes `unsigned` in its name because it is ad-hoc signed only and must be
re-signed with an Apple Development identity
(`codesign --force --sign "Apple Development: <team>" DayScene.app`) before
`devicectl` installation. Local commands:

```bash
bash T850/scripts/ios/PrepareVcpkg.sh
bash T850/scripts/ios/BuildIOS.sh --configuration Release --jobs 3
bash T850/scripts/ios/SmokeTestIOS.sh \
  --app T850/bin/iOS-Simulator/Release/DayScene.app --timeout 120
```

`T850/scripts/ios/SmokeTestIOS.sh` derives a Simulator UDID dynamically from
`xcrun simctl list devices available` (preferring iPhone 17e), boots it,
installs the Simulator bundle, runs `xcrun simctl launch --console
--terminate-running-process` checks, then terminates, uninstalls and shuts
down a device it booted. Every step that acts on the device has a time limit
and setup, boot and launch log their duration: 90 s for the self-test
(`--launch-timeout`), 120 s for the scene (`--timeout`) and 300 s each for
boot, boot wait and install (`--setup-timeout`). CI passes 420, 600 and 900 s
because a hosted machine can need many minutes for a first boot, and with `CI`
set the script first runs `simctl runtime dyld_shared_cache update --all`. The
self-test launch is repeated once only if it hit its limit without printing a
single test line.
It runs `--game-selftest --unattended` (requires exactly 78 PASS and 0 FAIL)
and tracked-assets scene 4 (`--api metal --unattended --scene 4 --sceneFile
Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5`, requiring the
scene to load, `RT dump complete`, and no unexpected `[ERROR]`; a clean
tracked-only bundle logs expected missing cloud sky/LUT texture fallbacks —
4 observed — which are counted and allowed). On a local Mac a Simulator crash
helper (`build/metal-port/crashstack-iossim.dylib`, built from
`scripts/macos/crashstack.c` with `scripts/macos/BuildCrashStack.sh`) can be
passed through `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES` when present
(`--crash-helper` / `--no-crash-helper` override). If the runner has no usable
Metal device (log shows `MTLCreateSystemDefaultDevice returned nil`, `No Metal
device available` or `Metal device initialization failed`), only the Metal
scene step is skipped with a `[SKIP] ...` log line and an explicit **SKIPPED**
GitHub step-summary entry; `--game-selftest` must still pass and the job stays
green without reporting the skip as PASS. Tagged releases publish
`T850-iOS-Simulator-Release.zip` and
`T850-iOS-Device-Release-unsigned.zip`; `ValidateReleasePackages.ps1` requires
the device zip name to contain `unsigned` and checks all `DayScene.app` entries.
See [CI and release packaging](../development/ci.md).

## Stop conditions and failure classification

| Symptom | Classification/action |
|---|---|
| `CMake Error ... Could not find a package configuration file provided by "Jolt"` (or SDL3/draco/imgui) | CMake's iOS cross-compile mode roots `find_package` in the SDK sysroot; the top-level `CMAKE_FIND_ROOT_PATH` adds `${T850_VCPKG_STATIC}` — make sure `T850_VCPKG_TRIPLET` matches the build (`arm64-ios` vs `arm64-ios-simulator`; check `CMAKE_OSX_SYSROOT`). |
| `ld: building for 'iOS', but linking in object file (...arm64-ios/lib/libdraco.a...) built for 'macOS'` | A dependency was built with the stock community triplet (which can resolve `MacOSX.sdk`). Remove the package and reinstall with the overlay triplets (`build/ios-release/vcpkg-ios-triplets` or `build/ios-triplets` in the tree): `./vcpkg remove draco:arm64-ios --recurse && ./vcpkg install --triplet=arm64-ios ... --overlay-triplets=...`. |
| `clang++: error: no such file or directory: 'OpenGLES'` | The imgui port export split `-framework OpenGLES` into two list items; the top-level CMakeLists re-joins `-framework OpenGLES` on the `imgui::imgui` interface. Ensure the imgui package was built with `opengl3-binding`, `metal-binding`, `sdl3-binding` and the iOS overlay port. |
| `imgui_impl_opengl3.h file not found` | The iOS imgui package was installed without `opengl3-binding`; reinstall with `imgui[docking-experimental,metal-binding,opengl3-binding,sdl3-binding]:arm64-ios`. |
| `'displaySyncEnabled' is unavailable: not available on iOS` / `'system' is unavailable` | Guarded by `OS_IOS` in `MetalDriver.mm` and `XDataBase.cpp`; make sure `OS_IOS` is defined (`TARGET_OS_IPHONE` in `Config.h`) and `T850_PLATFORM_IOS=1` is in the target defines. |
| App exits at startup with `Metal shader flow 'spirv' requires the SPIR-V translator ...` | The bundled `config.json` sets `metalShaderFlow: "spirv"`; the iOS build is translator-free — use `auto` or `metal`. |
| `xcrun simctl ...: /Library/Developer/PrivateFrameworks/CoreSimulator.framework/...: No such file or directory` | The Xcode install has no simulator runtime (trimmed Xcode or Command Line Tools only). Install the iOS platform/runtime (`xcodebuild -downloadPlatform iOS` or full Xcode) to run in the simulator. The Simulator is available with Xcode 27.3 / iOS 27.3; use an available device from `xcrun simctl list devices available` (for example iPhone 17e). |
| App launches but assets are missing (`Shaders/...` open failures) | Check the bundle contains the asset folders (`ls DayScene.app`) and the log shows `[LinuxFramework] iOS asset base path '.../DayScene.app', writable cache path '.../Application Support/T850/DayScene'` (paths must be inside the app bundle/container). |
| `simctl launch --console` does not return after `--dump-frame` | The `OS_IOS` `main` should `std::exit` when `DaySceneMain` returns; a hang means the loop is still running (e.g. no `--dump-frame`/quit path) — bound the run and check `[App] iOS launch arguments`. |

## Known limitations

- Simulator/iOS device limits: the `ios` target uses the 32 B/px GBuffer
  (COLOR4 `RGBA8`) because Apple5/6 devices and the Simulator cap colour
  attachments at 32 B/px; forcing `--target macos` fails the startup limit
  check. Depth borders clamp to the edge on Apple5/6 and the Simulator
  (no `MTLSamplerBorderColorOpaqueWhite`, which the debug layer rejects),
  so `MTL_DEBUG_LAYER=1` runs clean. The Simulator draws scenes 0, 1 and 4
  undistorted on the iPhone 17e (scene 1 also under `MTL_DEBUG_LAYER=1`;
  scene 4 with `HeightmapExample.t8scene` under `MTL_DEBUG_LAYER=1`) and
  scenes 0, 1 and 2 on the iPhone 17 Simulator (scene 0 also landscape and
  rotated while running); see Simulator verification above. No physical iPhone or
  iPad has been tested. Full scene 0–8 rendering remains untested on the
  Simulator.
- Minimum iOS 17.0 (MSL 3.0 / Metal 3 argument buffers; vcpkg triplets pinned
  to 17.0). `T850_METAL_NATIVE_ONLY` builds have no `--shaderFlow spirv`.
- The bundle copies every asset directory (about 1.7 GB); no on-demand or
  cloud asset downloader is wired for iOS yet.
- No app icon or launch storyboard images (`UILaunchScreen` is an empty dict,
  so the launch screen is plain black). `UIRequiresFullScreen=true`; iPad
  Split View is not supported.
- Same Metal backend limitations as macOS: MSL compiled at pipeline creation; Metal GPU timestamp profiling is opt-in
  (`T850_ENABLE_GPU_PROFILING=1`) and has not been run on iOS. Touch input is
  SDL3's mouse emulation (no multi-touch gestures, no on-screen keyboard
  configuration beyond SDL's default).
- `T8ditor` (and the `Levels`/editor workflows) are not built for iOS.
- The bundled `config.json` comes from `T850/cmake/ios/config.json`, not the
  Windows launcher state in `T850/config.json`; CLI arguments override it, so
  the file is not the only runtime configuration source. Changing defaults
  means editing `T850/cmake/ios/config.json` and rebuilding (or replacing the
  bundle copy and re-signing); the bundled default startup scene is 7
  (Backyard).
- Some debug-only relative write paths still resolve against the process cwd on
  iOS rather than the writable cache directory: benchmark output/report paths,
  runtime telemetry, the ImGui layout seed, and the `matrix_dump.csv` / F5
  `Logs/` dumps for scenes 0 (Sandbox), 2 (Quake3Mock) and 3 (RagdollEditor).
  Scene 4 (SceneTemplate) already writes `matrix_dump.csv` and its F5 `Logs/`
  under the writable cache directory. The main log, frame dumps and caches use
  `Application Support/T850/DayScene`.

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
