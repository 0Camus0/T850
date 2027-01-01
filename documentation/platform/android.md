# Android Build and Deployment

Status: verified against local Debug APK builds and arm64-v8a/x86_64 PR CI on 2026-08-30.

T850 Android is a Vulkan NativeActivity application built through Gradle externalNativeBuild/CMake. The maintained ABIs are `arm64-v8a` and `x86_64`.

## Fixed Toolchain Versions

| Tool | Version/configuration |
|---|---|
| JDK | 17+ |
| compile/target SDK | 35 |
| minimum SDK | 28 |
| Android build tools | 35.0.0 |
| NDK | 27.2.12479018 |
| CMake | 3.22.1 |
| C++ | C++23, exceptions and RTTI, static libc++ |
| renderer | Vulkan |

The default SDK root is `%LOCALAPPDATA%\Android\Sdk`.

## One-Time Setup

From the repository root:

```powershell
.\SetupAndroidToolchain.bat
```

The script can install JDK 17, Ninja, and Vulkan SDK through winget; downloads Android command-line tools; installs SDK platforms/tools, NDK, and CMake; downloads VMA; and installs Android vcpkg dependencies.

Options:

```powershell
.\SetupAndroidToolchain.bat --sdk D:\Android\Sdk
.\SetupAndroidToolchain.bat --skip-winget
.\SetupAndroidToolchain.bat --with-emulator
.\SetupAndroidToolchain.bat --android-abis arm64-v8a,x86_64
```

For an emulator, setup with `--with-emulator`; this adds the Android 35 Google APIs x86_64 image and x86_64 vcpkg dependencies.

Expected setup checks include:

```text
platform-tools/adb.exe
platforms/android-35/android.jar
platforms/android-28/android.jar
build-tools/35.0.0/aapt2.exe
ndk/27.2.12479018/source.properties
cmake/3.22.1/bin/cmake.exe
```

Set or persist `JAVA_HOME`, `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, and `VULKAN_SDK` when the setup output instructs you to do so.

## Building the APK on a Mac

The Gradle project in `T850/android/` also builds on macOS (Gradle wrapper 8.9, Android Gradle
Plugin 8.7.3). Run the commands from the repository root. They install Java 17 and the user-level
macOS tools (CMake, Ninja, pkgconf, MoltenVK, pinned vcpkg) under `$HOME/.local`, the Android SDK
command-line tools and SDK packages under `$HOME/Library/Android/sdk`, and set the environment
variables in the current shell.

Java 17 (Temurin) and the Android SDK command-line tools:

```bash
curl -fL -o /tmp/temurin17.tar.gz "https://api.adoptium.net/v3/binary/latest/17/ga/mac/aarch64/jdk/hotspot/normal/eclipse"
mkdir -p "$HOME/.local/opt" "$HOME/Library/Android/sdk/cmdline-tools"
tar xzf /tmp/temurin17.tar.gz -C "$HOME/.local/opt"
export JAVA_HOME="$(ls -d "$HOME"/.local/opt/jdk-17*/Contents/Home | head -n 1)"
export PATH="$JAVA_HOME/bin:$PATH"
curl -fL -o /tmp/android-cmdline-tools.zip "https://dl.google.com/android/repository/commandlinetools-mac-14742923_latest.zip"
unzip -q /tmp/android-cmdline-tools.zip -d "$HOME/Library/Android/sdk/cmdline-tools"
mv "$HOME/Library/Android/sdk/cmdline-tools/cmdline-tools" "$HOME/Library/Android/sdk/cmdline-tools/latest"
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
yes | sdkmanager --licenses
sdkmanager --install "platform-tools" "platforms;android-35" "build-tools;35.0.0" "build-tools;34.0.0" "ndk;27.2.12479018" "cmake;3.22.1"
```

`T850/android/app/build.gradle` sets `compileSdk 35`, `ndkVersion '27.2.12479018'` and
`minSdk 28`; the build needs build-tools 35.0.0 and 34.0.0 (Android Gradle Plugin 8.7.3 requests
34.0.0, and Gradle installs a missing build-tools version itself when the licenses are accepted)
and the SDK CMake package 3.22.1. `platform-tools` provides `adb`. `JAVA_HOME`, `ANDROID_HOME` and
`VULKAN_SDK` must be set again in every new shell.

vcpkg packages and the shader compiler (`glslangValidator` is not installed by the macOS setup
script; the vcpkg glslang `tools` feature builds it):

```bash
bash T850/scripts/macos/SetupMacToolchain.sh
export PATH="$HOME/.local/bin:$PATH"
cd T850/Librerias/vcpkg
ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.2.12479018" ./vcpkg install \
  'glslang[tools]:arm64-osx' vulkan-memory-allocator:arm64-osx \
  draco:arm64-android glslang:arm64-android joltphysics:arm64-android \
  recastnavigation:arm64-android \
  'imgui[android-binding,docking-experimental,vulkan-binding]:arm64-android'
mkdir -p "$HOME/.local/opt/glslang/bin" ../VulkanMemoryAllocator/include
ln -sf "$PWD/installed/arm64-osx/tools/glslang/glslangValidator" \
  "$HOME/.local/opt/glslang/bin/glslangValidator"
export VULKAN_SDK="$HOME/.local/opt/glslang"
cp installed/arm64-osx/include/vk_mem_alloc.h ../VulkanMemoryAllocator/include/
cd ../../..
```

`SetupMacToolchain.sh` initialises and bootstraps the pinned `vcpkg` submodule and installs
`pkg-config`, which vcpkg's `draco` port needs (`pkgconf` is linked in `~/.local/bin`). The
`glslang[tools]:arm64-osx` package provides
`installed/arm64-osx/tools/glslang/glslangValidator`; the symlink gives the
`$VULKAN_SDK/bin/glslangValidator` path the Gradle shader task resolves first (on Windows
`$VULKAN_SDK/Bin/glslangValidator.exe`; then `PATH`). A missing compiler fails the build with
`glslangValidator is required for T850 Android offline shader compilation`. The
`vulkan-memory-allocator:arm64-osx` header is copied to the ignored
`T850/Librerias/VulkanMemoryAllocator/include/vk_mem_alloc.h` on the Android CMake include path
(`SetupAndroidToolchain.bat` installs the vcpkg dependencies and VMA on Windows).

From `T850/android/`, build the `development` Debug APK for `arm64-v8a` with the `backyard` asset
profile (scenes 7 and 8 only):

```bash
cd T850/android
sh ./gradlew --no-daemon -Pt850AndroidAbis=arm64-v8a \
  -Pt850AndroidAssetProfile=backyard -Pt850VulkanValidation=false \
  assembleDevelopmentDebug
```

The Gradle properties map to the same settings as `BuildAndroid.bat`: `t850AndroidAbis`
(`arm64-v8a` by default; comma-separated for several ABIs), `t850AndroidAssetProfile`
(`physics-demo` default; `physics-demo|backyard|doom-porsche|q3-sandbox|models-full|full`),
`t850VulkanValidation` (`false` default), `t850VulkanValidationLayerDir` and
`t850AllowUnsignedRelease` (`false` default). The task `assembleDevelopmentDebug` is the
`development` flavor's Debug variant; the output is
`app/build/outputs/apk/development/debug/app-development-debug.apk`.

A Release Gradle task requires release signing properties (see [Release Signing](#release-signing))
or the Gradle property `-Pt850AllowUnsignedRelease=true`; without either Gradle fails with
`Release signing is not configured`:

```bash
sh ./gradlew --no-daemon -Pt850AndroidAbis=arm64-v8a \
  -Pt850AndroidAssetProfile=backyard -Pt850VulkanValidation=false \
  -Pt850AllowUnsignedRelease=true assembleDevelopmentRelease
```

The unsigned Release output is `app/build/outputs/apk/development/release/app-development-release-unsigned.apk`
(or `app-development-release.apk` when signing is configured). `T850_BUILD_WORKERS` overrides the
number of parallel shader-compile workers (default `availableProcessors - 1`; the `.bat` wrapper
sets the same variable for Windows). The Windows `BuildAndroid.bat` wrapper remains the full local
build tool on Windows; on a Mac run the Gradle wrapper directly.

To install the Debug APK on a USB-connected phone with USB debugging enabled, from
`T850/android/`:

```bash
adb install -r app/build/outputs/apk/development/debug/app-development-debug.apk
```

## Full APK Build

The authoritative local build wrapper is:

```powershell
.\T850\scripts\android\BuildAndroid.bat Debug
.\T850\scripts\android\BuildAndroid.bat Release
```

Android uses the separate native source list in `T850/cmake/AndroidBuild.cmake` rather than `Framework/CMakeLists.txt`. It explicitly registers Framework sources plus `ImGuiRendererBackend` implementations and `ProfilerGpuBackend`. Before an APK build, validate source registration from the source root:

```powershell
.\scripts\ValidateBuildRegistration.ps1
```

The same registration gate runs before the Android GitHub Actions matrix.

Default behavior:

- Debug configuration;
- `arm64-v8a`;
- incremental build;
- `physics-demo` development asset profile;
- Vulkan validation disabled;
- no install/launch.

Useful commands:

```powershell
# Clean ARM64 Debug
.\T850\scripts\android\BuildAndroid.bat Debug --clean

# Build, install, and launch on connected device
.\T850\scripts\android\BuildAndroid.bat Debug --install --launch

# Emulator ABI
.\T850\scripts\android\BuildAndroid.bat Debug --emulator --install --launch

# Multiple ABIs
.\T850\scripts\android\BuildAndroid.bat Release --abi arm64-v8a,x86_64

# Custom SDK and validation layers
.\T850\scripts\android\BuildAndroid.bat Debug --sdk D:\Android\Sdk --vulkan-validation

# CI/compile-only unsigned Release
.\T850\scripts\android\BuildAndroid.bat Release --allow-unsigned-release
```

All options:

```text
Debug | Release
--configuration Debug|Release
--sdk PATH
--abi ABI[,ABI...] | --abis ...
--asset-profile physics-demo|doom-porsche|q3-sandbox|models-full|backyard|full
--emulator
--vulkan-validation
--allow-unsigned-release
--clean
--install
--launch
```

`--launch` implies `--install`, force-stops `com.t850.engine`, then launches `com.t850.engine/.LauncherActivity`.

## Native Window and UI Lifecycle

Android still selects Vulkan at the platform composition boundary, but shared framework code does not downcast the active driver. `AndroidFramework` calls virtual `BaseDriver::SuspendWindowSurface()` and `ResumeWindowSurface(nativeWindow,w,h)` hooks; `VulkanDriver` owns swapchain/surface teardown and recreation.

`ImGuiSystem` creates `ImGuiVulkanBackend`, which pairs `ImGui_ImplAndroid` with `ImGui_ImplVulkan`. The backend owns native-window rebinding, Android event/stylus forwarding, renderer frame hooks, draw submission, and descriptor cleanup. Runtime UI installs a virtual `BaseDriver::SetPrePresentOverlayCallback()` instead of casting to Vulkan.

Surface resume order is:

1. update `ANativeWindow` dimensions;
2. set the driver's tagged native window;
3. call `ResumeWindowSurface()`;
4. rebuild pipeline objects;
5. rebind the ImGui backend to the current native window.

Verified in PR CI: both `arm64-v8a` and `x86_64` Release APK jobs pass. Local development and production Debug APK builds also pass; install/launch and performance still require a connected device or emulator.

`ResizeSwapchain` must not trust `VkSurfaceCapabilitiesKHR::currentExtent` while the
surface is still settling: DeX and some Android compositors report `0x0` during
recreation, and a 0x0 swapchain answers `VK_ERROR_OUT_OF_DATE_KHR` forever.
`ResolveSwapchainExtent` clamps to the ANativeWindow size and refuses zero-area
extents, and recreation is deferred until the surface reports a real size.

A frame must acquire its swap chain image before it presents. A scene that dispatches
compute in `OnUpdate` (the Backyard fluid solver) opens the frame as `Offscreen`, so
`BeginFrame` does not acquire; `EnsureFrameSwapchainImage` acquires at the frame's first
backbuffer use (`Clear`, `ClearBackbufferWithColor`, `EnsureBackbufferRenderPass`) or in
`CompleteFrame`. Without it Mali answered `OUT_OF_DATE` to every present of the
unacquired image (black window), and once present was gated on a real acquire the window
froze on its first frame while the simulation kept running. Desktop NVIDIA tolerated the
unacquired present, which hid the bug on Windows. A frame that never acquired does not
present.


## Asset Profiles

Development APKs filter `Assets/` to control package size:

Scene indices below are the `App::InitVars` registration order: 0 Sandbox,
1 DayScene, 2 Quake3Mock, 3 RagdollEditor, 4 SceneTemplate, 5 VoxelScene,
6 Minecraft, 7 Backyard, 8 Backyard8. "Scene descriptors" means the
`Scenes/**` files each scene loads first (`.json` descriptors, `.t8scene`
files and render graphs), as listed in `T850/android/app/build.gradle`.
A profile that omits a scene's descriptor can still launch that index, but
the scene cannot load its authored setup.

| Profile | Scenes included | Models / other assets |
|---|---|---|
| `physics-demo` (default) | All scene descriptors (`Scenes/**`): scenes 0–8 | Limited models only: DamagedHelmet, SkyBox, `Models/Q3/q3dm6.glb`, SponzaEsc, ragdoll metadata (`Models/RagdollEdits/**`), Doomslayer (both variants), rewind cyborg, Porsche, and `Models/Backyard/backyard_layout.json` only (no `Models/Backyard/*.glb`) |
| `doom-porsche` | All scene descriptors (`Scenes/**`): scenes 0–8 | Doomslayer (all-animations variant) plus its ragdoll metadata, and Porsche only |
| `q3-sandbox` | Scene 0's `Scenes/SandboxScene.json` + render graph and `Scenes/Q3/q3dm6*` (scene 2's `.t8scene` files and `.t8q3clip`) only. Scene 2's first-loaded control descriptor `Scenes/Quake3Mock.json` and render graph `Scenes/Quake3Mock_RenderGraph.json` are **absent**, so scene 2 has its Q3 scene/clip files but not its control descriptor/render graph. Scenes 1, 3, 4, 5, 6, 7, 8 descriptors are **not** included | `Models/Q3/q3dm6.glb`, Doomslayer, rewind cyborg, Porsche, and their ragdoll metadata |
| `models-full` | All scene descriptors (`Scenes/**`): scenes 0–8 | All supported model files (`Models/**/*.glb`, `.gltf`, `.bin`, `.fbx`, `.obj`), ragdoll metadata, and Q3 work manifests |
| `backyard` | Scenes 7 and 8 only: `Scenes/Backyard*.json` (both Backyard descriptors, render graphs, `BackyardWater.json`, `Backyard8Fluid.json`, `BackyardBallMaterials.json`). Scenes 0–6 descriptors are **not** included — in particular scene 5's `Scenes/VoxelScene.t8scene` is missing | `Models/Backyard/**`, `Textures/Backyard/**`, `Textures/Ball/**`, lens/LUT textures, and only `Textures/sky/CubeMap_SkyWater.dds` (not all sky cubemaps); ~80 MB APK |
| `full` | Entire source asset tree, so all scene descriptors (scenes 0–8) | All models and textures, except generated caches/exclusions (`.t8cache`, `.t8shadercache`, `*.t8mesh`, `*.dxbc`) |

Production flavor uses tracked runtime scene/shader/texture assets and metadata; cloud/download strategy supplies heavyweight payloads where applicable. It includes `Scenes/**` (all scene descriptors, scenes 0–8) plus ragdoll metadata, Q3 work manifests and `Models/Backyard/backyard_layout.json`, but **no `.glb` model files** — heavyweight models arrive via the cloud/download strategy.

Generated caches and build products are excluded from packaged assets.

### Missing scene file on Android

Launching a scene whose descriptor is not in the selected profile (for
example scene 5, VoxelScene, under `backyard`) no longer aborts with an
uncaught exception (`SIGABRT` / `std::terminate` from
`VoxelScene::InitVars`). `android_main` catches `std::exception` and any
other exception from config/desc setup, scene init, window/asset
creation, `OnUpdate` and teardown, then logs one summary `[ERROR]` line
naming the scene, the file it tried to load (the launched `sceneFile`,
or the scene's default descriptor when no file was set; `AndroidSceneIdentity.h`'s
`ResolveAndroidSceneIdentity()` maps scene indices 0–8 to their names and default
descriptors for this line; `T850/scripts/validation/android_scene_identity_test.cpp` is a host
test for that resolver) and the cause —
for scenes 1, 3, 7 and 8 an explicit `sceneFile` is reported even though
the scene throws on its fixed descriptor, whose path the detail usually
names. Expect two `[ERROR]` lines for a missing file, not one total: the
pre-existing `[SceneFile] Scene file not found or unreadable: …` from
the scene loader plus the `[Android] Scene 5 (VoxelScene) failed to
load 'Scenes/VoxelScene.t8scene': …` summary. After the summary,
`android_main` calls `ANativeActivity_finish` and pumps the
`android_native_app_glue` looper until `destroyRequested`, because the
glue `onStart`/`onPause`/`onStop` callbacks wait on `activityState`,
which only a looper poll updates — returning straight after `finish()`
would hang the activity. Driver, telemetry and thread-pool cleanup run
even when initialization threw (scene `DestroyAssets` runs while the
driver is still valid, and a partially created runtime is torn down in
`CreateVulkanRuntime`), and `OnDestroyApplication` is idempotent so
teardown is not repeated. `VulkanDriver::DestroyDriver` tolerates an
early `InitDriver` failure with either device global still null. Scenes
0–4 and 6 log a load error and continue as before; only scenes 5 and
7/8 throw from `InitVars`. This behavior is Android-only — desktop, iOS
and Web keep their existing entry-point handling. Pick a profile that
contains the scene you launch, or pass an explicit scene file that is
in the package.

## Shader Permutation Precompilation

Android has no runtime HLSL front end worth paying for at launch, so every
shader the scene can ask for is compiled to SPIR-V while the APK is assembled.

- `Assets/Shaders/shader_permutations.json` is the checked-in union of the
  graphics keys (`<name>.<KEY16>.spv`) and compute kernels
  (`<name>.<permutation>.spv`) used by the shipped scenes. Regenerate it with
  `DayScene --scene <n> --dumpShaderPermutations --shaderPermutationOutput <path>`
  and merge, never replace: dropping another scene's entries breaks that scene.
- `android/app/build.gradle` walks the union and emits
  `Assets/Shaders/spirv/*.spv` with `-DT850_VULKAN=1 -DT850_SPIRV=1`. The
  Backyard profile currently carries 286 graphics + 31 compute outputs.
- `VulkanShader` reads `<name>.<KEY16>.spv`, `VulkanCompute` reads
  `<name>.<permutation>.spv`; both fall back to glslang at runtime if an entry
  is missing, so a missing permutation costs startup time, not correctness.
- Shaders created without a permutation key (the `TextRenderer` HUD pair
  `VS_Text`/`FS_Text`) always compile from source and log at debug level.

Verify the cache is actually used by building with `LOG_LEVEL 2` and looking for
`[Vulkan][Compute] Precompiled SPIR-V hit` (one line per kernel) and zero
`Missing precompiled SPIR-V` lines.

## Fullscreen Behaviour

Both activities are declared `android:resizeableActivity="false"` and
`android:screenOrientation="landscape"`. On Samsung DeX a non-resizable activity
cannot be windowed, so the game task becomes `mode=fullscreen` and the surface
is the whole display (2960x1848 on the SM-X920 reference tablet) instead of a
freeform window. If a DeX desktop task is already minimized, launch is enough;
otherwise force the task out of the desktop with
`adb shell cmd statusbar click-tile com.sec.android.app.launcher/com.honeyspace.dexservice.DesktopModeTile`.


## Output APKs

The local wrapper builds the `development` flavor:

```text
T850/android/app/build/outputs/apk/development/debug/app-development-debug.apk
T850/android/app/build/outputs/apk/development/release/app-development-release.apk
```

An unsigned Release can be named `app-development-release-unsigned.apk`.

Gradle flavors:

| Flavor | Application ID | Label |
|---|---|---|
| `development` | `com.t850.engine` | T850 Vulkan |
| `production` | `com.t850.t8` | T8 |

Gradle's aggregate `assembleRelease` builds both flavors. CI stages the production Release output for publishing and can sign it from GitHub secrets.

## Release Signing

Local Release builds require signing unless `--allow-unsigned-release` is passed.

Accepted keys:

```text
T850_RELEASE_STORE_FILE or ANDROID_KEYSTORE_PATH
T850_RELEASE_STORE_PASSWORD or ANDROID_KEYSTORE_PASSWORD
T850_RELEASE_KEY_ALIAS or ANDROID_KEY_ALIAS
T850_RELEASE_KEY_PASSWORD or ANDROID_KEY_PASSWORD
```

Sources include Gradle properties, these ignored files, and environment variables:

```text
T850/android/signing.properties
T850/android/app/signing.properties
%USERPROFILE%/.android/t850-release-signing.properties
```

Example ignored local properties:

```properties
T850_RELEASE_STORE_FILE=C:/Users/me/.android/t850-release.keystore
T850_RELEASE_STORE_PASSWORD=replace-me
T850_RELEASE_KEY_ALIAS=t850-release
T850_RELEASE_KEY_PASSWORD=replace-me
```

`ConfigureAndroidReleaseSigning.ps1` is for generating/uploading GitHub Actions secrets through authenticated `gh`; it is not the normal local properties writer:

```powershell
.\ConfigureAndroidReleaseSigning.ps1 -Create
.\ConfigureAndroidReleaseSigning.ps1 -Create -GeneratePasswords
```

It uploads `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`. Back up the keystore and passwords permanently; losing them prevents updates to existing installs.

## Fast Native Repack

`BuildAndroidFastApk.ps1` rebuilds/strips the native `.so`, copies an existing APK as a template, replaces `lib/<abi>/libT850Android.so`, zipaligns, and signs with `%USERPROFILE%\.android\debug.keystore`.

```powershell
.\BuildAndroidFastApk.ps1 Debug
.\BuildAndroidFastApk.ps1 Release --install --launch
```

Use this for rapid local development only. A fast `Release` output is debug-keystore signed and is not a production release artifact.

Important options:

```text
--sdk PATH
--abi ABI[,ABI...]
--emulator
--template APK
--out APK
--install
--launch
--skip-native-build
--vulkan-validation
```

It requires an existing template APK. Run a full build first or pass `--template`.

Default outputs:

```text
app/build/outputs/apk/<variant>/app-<variant>-fast-signed.apk
```

## Launcher Install and Deploy

Run the WPF launcher from the source root:

```powershell
.\T850\scripts\Launcher.ps1
```

Select Android target. The launcher forces Vulkan, disables desktop resolution/fullscreen controls, and changes buttons to:

- `Install`: `adb install -r <apk>`;
- `Deploy`: force-stop and launch an already-installed `com.t850.engine` app with selected scene/model/dump/telemetry extras.

Deploy does not install. If the package is missing, use Install first.

The launcher requires a device in adb state `device` and can target a selected serial.

## Manual Device Checks

```powershell
$adb = "$env:ANDROID_HOME\platform-tools\adb.exe"
& $adb devices
& $adb install -r .\T850\android\app\build\outputs\apk\development\debug\app-development-debug.apk
& $adb shell am force-stop com.t850.engine
& $adb shell am start -n com.t850.engine/.LauncherActivity
```

Use `adb logcat` for native crashes and Vulkan validation output.

### Reproducible auto-run

`LauncherActivity` deduplicates auto-run intents by the intent URI (or an
explicit `RUN_ID`) and remembers the consumed key in preferences. Repeating the
same `am start` after force-stopping the app launches the launcher UI instead of
the scene. Pass a fresh `RUN_ID` for every run:

```powershell
& $adb shell am start -n com.t850.engine/.LauncherActivity `
    --ez com.t850.engine.extra.AUTO_RUN true `
    --ei com.t850.engine.extra.SCENE 7 `
    --ei com.t850.engine.extra.LOG_LEVEL 2 `
    --es com.t850.engine.extra.RUN_ID "run-$(Get-Random)"
```


## CI Behavior

GitHub Actions builds arm64-v8a and x86_64 Release APKs. It allows unsigned Gradle output during compile, then:

- signs when release secrets are available;
- uploads unsigned artifacts for non-tag builds when secrets are absent;
- requires signing secrets for `v*` release tags.

The tagged release job then runs `scripts/ValidateReleasePackages.ps1` against
the assembled artifacts. It opens each APK, verifies `AndroidManifest.xml`, the
ABI-specific `libT850Android.so` and packaged assets, and rejects filenames that
identify an unsigned release. This structural check does not replace install,
launch, logcat and frame-capture evidence on equipped hardware.

## Stop Conditions and Failures

| Failure | Classification/action |
|---|---|
| Android SDK/NDK path missing | environment prerequisite; run setup or pass `--sdk` |
| JDK or `glslangValidator` missing | environment prerequisite; install JDK/Vulkan SDK |
| vcpkg package missing/link error | source/dependency registration; verify CMake and setup triplet |
| Release signing missing | configure signing or use unsigned only for compile validation |
| no connected device | build may still pass; install/deploy cannot run |
| app installed but Deploy fails | inspect adb state, package ID, and Activity launch output |
| shaders/assets absent in APK | inspect selected asset profile and Gradle generated asset directory |
| Mali scene 8 heavy artifacts / flickering; engine log clean while app logcat shows 47-69 `VK_ERROR_DEVICE_LOST` in 10 s (~5-7/s) | Search the app's logcat for `VK_ERROR_DEVICE_LOST` first; switch PBF dispatches off in groups, then one at a time, until losses stop (the first bad dispatch was sort-cells). Cause is HLSL conditional arm/condition loads both sides; run `python3 T850/scripts/validation/check_compute_spirv.py --conditional-only`, check SPIR-V `OpAccessChain` indices, and see `t850-compute-kernel` |

## Related Documents

- [Windows setup and build](../development/windows-build-and-run.md)
- [Cloud assets](../development/cloud-assets.md)
- [Verification gates](../testing/verification.md)
- [Runtime configuration](../development/runtime-configuration.md)
