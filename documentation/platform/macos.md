# macOS Build and Run (Native Metal, MoltenVK fallback)

Status: verified 2026-12-29 on macOS 27.3.1 arm64 (Apple M5, AppleClang 21,
CMake 4.5.2, vcpkg pinned submodule, Vulkan Loader 1.4.341, MoltenVK 1.4.2,
SPIRV-Cross 1.4.341); re-verified 2026-12-30 (macOS self-tests and strict-metal
scene gates PASS) after the translator-free (`T850_METAL_NATIVE_ONLY`) and iOS
build wiring landed (see [iOS build and run](ios.md)); on 2026-12-31 MoltenVK
scene 8 (PBF water) and the unattended background/focus behavior were verified.

## Quick start

Prerequisites: arm64 macOS 14+ and full Xcode 27.3 or newer from the App Store or developer.apple.com (the Command Line Tools alone are not enough; GitHub Actions pins 27.3 exactly). From the repository root:

```bash
sudo xcodebuild -license accept
bash T850/scripts/macos/SetupMacToolchain.sh
export PATH="$HOME/.local/bin:$PATH"
python3 T850/steamdeck/DownloadCloudAssets.py
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release
```

`SetupMacToolchain.sh` installs CMake, Ninja, pkgconf and MoltenVK under `~/.local` and initialises the pinned vcpkg checkout; add the `PATH` line to your shell profile. The cloud download is optional: without it the self-tests and scene 5 work, while scenes that need cloud models or textures log missing files. The build writes `T850/bin/macOS/Release/DayScene` and `T8ditor`.

Start DayScene or the editor from the output directory:

```bash
cd T850/bin/macOS/Release
./DayScene --scene 8
./T8ditor --sceneFile Scenes/DayScene.t8scene
```

Full guide: [Roots and prerequisites](#roots-and-prerequisites), [Exact commands](#exact-commands).

macOS has two graphics backends:

- **Native Metal** (`--api metal`, the macOS default since 2026-12-29):
  `MetalDriver` in `Framework/src/video/metal/` presents through a CAMetalLayer
  (SDL3) and draws with Metal render and compute pipelines. Every engine shader
  has a hand-written native MSL twin (`Assets/Shaders/*.metal`); the driver
  compiles those directly with the Metal compiler (`--shaderFlow auto`, the
  default: native first, per-shader fallback to the HLSL → SPIR-V → MSL
  translator). `--shaderFlow metal` is strict native, `--shaderFlow spirv` is
  strict translation. No MoltenVK or Vulkan device is involved.
  `ImGuiMetalBackend` (`imgui_impl_metal` + `imgui_impl_sdl3`) provides the
  runtime GUI and T8ditor UI. Scenes 0–8 run on it, including scene 8 (Backyard
  8 PBF particle fluid). See [native Metal shaders](../rendering/metal-shaders.md).
- **Vulkan via MoltenVK** (`--api vulkan`, fallback and reference): shares the
  SDL3/Vulkan `LinuxFramework` path with Steam Deck. Scenes 0–8 and the
  self-tests pass, including scene 8's PBF particle water since 2026-12-31
  (shared SPIR-V type-name rename before shader module creation on devices
  with `VK_KHR_portability_subset`; see Known limitations).

Platform detection is `OS_MAC` in `Framework/Config.h` (defined for
`__APPLE__ && __MACH__`); it selects `USING_VULKAN_ONLY` (the Vulkan-only build
layout that also compiles the Metal backend), the SDL window manager and
`LinuxFramework` (the shared SDL3 runtime loop).

## Native Metal backend (2026-12-29)

| File | Role |
|---|---|
| `Framework/include/video/metal/MetalDriver.h`, `Framework/src/video/metal/MetalDriver.mm` | `MetalDriver : BaseDriver`: device/queue/CAMetalLayer swapchain, frame command buffer, render passes per RT, buffers, textures/samplers, PSO cache, blend/depth/cull/topology mapping, argument-buffer encoding per draw, screenshots/readback, resize/flush |
| `Framework/include/video/metal/MetalShaderTranslator.h`, `Framework/src/video/metal/MetalShaderTranslator.mm` | HLSL → SPIR-V (glslang HLSL frontend, same configuration as `VulkanShader.cpp`/`VulkanCompute.cpp`) → MSL (`spirv_cross::CompilerMSL`, MSL 3.0, `argument_buffers`, Tier2); shared `OpType*` `OpName` `_t` type-name rename pass (`Framework/include/video/SpirvTypeRename.h`, `Framework/src/video/SpirvTypeRename.cpp`, also called before Vulkan shader module creation on `VK_KHR_portability_subset` devices) so SPIRV-Cross's struct/member name reuse no longer produces invalid MSL; parses the emitted `spvDescriptorSetBuffer0` into `ArgMember` tables |
| `Framework/include/video/metal/MetalCompute.h`, `Framework/src/video/metal/MetalCompute.mm` | compute pipelines, structured buffers, 2D/3D storage textures, dispatch, synchronous readback and async readback tickets |
| `FrameworkImGui/src/ImGuiMetalBackend.mm` | `ImGuiRendererBackend` for Metal (SDL3 + `imgui_impl_metal`; `MTLTexture` as `ImTextureID`) |
| `Assets/Shaders/*.metal` and `targets/` (90 shared + 4 target-specific files) | Hand-written native MSL twins of every engine shader family (graphics + compute); `FS_Mesh`/`FS_Quad` have per-target files under `targets/<target>/`, compiled directly by the Metal backend; conventions in [native Metal shaders](../rendering/metal-shaders.md) |

Key conventions:

- Bindings use one Metal 3 argument buffer per stage (`spvDescriptorSetBuffer0`
  at `[[buffer(0)]]`). `ArgMember::id` (the `[[id(n)]]`) is assigned
  sequentially by SPIRV-Cross and is **not** the Vulkan binding; argument
  encoders are built from the member table with `index = id`, while engine
  slots map through `binding` (textures/samplers 0–31, UBOs 32 + slot).
- Samplers pair with their texture member (`pairedTexture`); UBO pointers point
  into the frame slot's 256-byte-aligned constant ring; unbound textures fall back to
  a 1x1 white 2D / black cube dummy (NEAREST/CLAMP), matching Vulkan.
- Depth compare is `GreaterEqual` with depth cleared to 0.0; the depth
  attachment stays bound for all depth states, matching `VulkanDriver`.
- R8 single-channel textures use a Metal swizzle `(r,r,r,r)` to match Vulkan's
  R8_UNORM view swizzle; DXT textures upload directly as BC1/BC2/BC3 when the
  device supports BC compression, otherwise they are CPU-decompressed to RGBA8.
- `CAMetalLayer.displaySyncEnabled = NO` (mirrors the Vulkan backend's
  `IMMEDIATE` present preference). The driver keeps two frames in flight by
  default (each frame slot owns a 16 MiB constant ring and a 4 MiB argument
  ring; `T850_METAL_FRAMES=1|2|3` overrides the count at startup). The MoltenVK
  fallback (`--api vulkan`) keeps three swapchain images and also limits queued
  frames to two by default (`T850_VULKAN_FRAMES=1|2|3`; bad values log an error
  and out-of-range values clamp to 1..3). Both wait for the frame slot before
  input is read through `BaseDriver::WaitForFrameSlot()` (telemetry scope
  `gpu.frame_slot_wait`), and `BeginFrame` reuses the same wait. With the Vulkan
  default of 2 frames in flight, scene 7 differs slightly from the pre-change
  picture and from `T850_VULKAN_FRAMES=3`: the ball gets its water level one frame
  earlier (6 % of pixels, 0.09 % >8/255), so compare scene 7 Vulkan pictures with
  `T850_VULKAN_FRAMES=3` (byte-identical to before) or expect that small diff.
  Vulkan scenes 0, 1, 2, 5 and 6 are identical with 2 or 3 frames in flight, and
  all six scenes (0, 1, 2, 5, 6, 7) are identical with 3.
- Asynchronous compute readback tickets are delivered when their frame slot is
  reused, never earlier and never by waiting (Vulkan/MoltenVK and Metal use
  per-slot wait generations; D3D12 delivers after `m_framesInFlight` completed
  frames once `WaitForFrameSlot` has run, never on a fence-status poll; pending
  readback staging buffers are released in `DestroyDriver()`); see
  [Frame overlap and per-draw work](../rendering/metal-backend-plan.md#frame-overlap-and-per-draw-work).
- Resize and minimise reset the tracked viewport and scissor to the new attachment size and the
  scissor is clamped to the live attachment (shrinking the window no longer aborts with Metal API
  validation on). A pipeline that fails to build is logged once and its draws are skipped; the
  first GPU command-buffer error is kept and reported by `MetalDriver::GetDeviceFailure()`.

Verified on the native Metal backend (Release, Apple M5, 2026-12-29):

- Scenes 0–8 (`--dump-frame`, 0 `[ERROR]` lines): scene 1 backbuffer 0.00–0.05%
  different from the Vulkan baseline at tolerance 8, scene 7 ~0.4–0.5% (same
  outlier population as Vulkan-vs-itself), scene 8 renders the PBF water
  (`RT_Dump_FluidParticles` non-black, mean ~44). Scene 8's reference is
  `scripts/validation/backyard8_regression.py`: native and translated Metal
  differ by 0.3%, the same as two runs of one build; MoltenVK now also renders
  scene 8 and passes the same regression since 2026-12-31 (frame 90 0
  `[ERROR]`; see Known limitations).
- `scripts/validation/backyard8_regression.py --api metal`: PASS — 9/9 captures
  (pixel diff 0.000%–0.874% vs the D3D12 references) and both water-level
  checks (lake −0.0434 m, water −0.1683 m) pass.
- `--game-selftest`: 78 PASS, exit 0. `--q3-collision-selftest`: PASS
  (20,000 grouped/linear sweeps, 0 differences; movement identical).
  `--compute-selftest --api metal`: PASS (binding rules, arithmetic, storage
  images, 3D storage textures, particle depth, sampler lifetime).
  `--fluid-selftest --api metal`: PASS. `--scene 7
  --backyard-selftest --api metal`: 13 gates, `PASS: api=metal`.
- `MTL_DEBUG_LAYER=1` scene 0/1 and T8ditor runs: no validation assertions.
- T8ditor `--api metal --sceneFile Scenes/DayScene.t8scene --dump-frame 30`:
  exit 0, full editor UI over the Metal scene.
- Native shader flow (`--shaderFlow`, 2026-12-29): native-shader audit
  0 failed / 0 missing (all native `.metal` files vs the translator and
  `compute_kernels.json` across 286 recorded graphics permutations, base/extra
  mesh/quad families and every compute kernel). Strict `--shaderFlow metal`
  (100% native, 0 `source=translated`): scenes 0–8 rc 0 with 0 `[ERROR]`,
  scene 1 backbuffer 0.00% (max 8) vs the Vulkan baseline, scene 7 0.50%
  (scene 8's reference is `scripts/validation/backyard8_regression.py`; native
  and translated Metal differ by 0.3%, the same as two runs of one build —
  Vulkan is not a valid scene-8 reference on macOS, see Known limitations);
  strict-metal vs strict-`spirv` scene 1 dumps match (0.00%, max ≤2);
  `--game-selftest` 78 PASS, `--compute-selftest` PASS, `--fluid-selftest` PASS,
  scene 7 `--backyard-selftest` PASS, `backyard8_regression.py --shader-flow metal`
  PASS (9/9 captures + lake −0.0434 m / water −0.1687 m), T8ditor
  `--shaderFlow metal --dump-frame 30` rc 0 with 90 native / 0 translated
  shaders; `MTL_DEBUG_LAYER=1` clean; benchmark 1280×720 600 f avg 10.60 ms
  (94 fps), same as the translated path.
- `--benchmark --benchmarkFrames 600 --width 1280 --height 720` (scene 1,
  on-screen): measured after the private sampled-texture change at 9.08 ms
  average, 8.82 ms median, 11.57 ms p95 (600 frames, exit 0; earlier
  measurements were ~10.7–12.8 ms). Scene 0 interactive ~104–119 fps.
  See Known limitations for the remaining 16.7 ms first-few-hundred-frames
  observation.

### Translator-free (native-only) build

`-DT850_METAL_NATIVE_ONLY=ON` builds Framework/FrameworkImGui/DayScene without
the HLSL → SPIR-V → MSL translator: `src/video/vulkan/*` and
`ImGuiVulkanBackend.cpp` are excluded, glslang and SPIRV-Cross are not linked,
and `MetalShaderTranslator.mm`/`MetalDriver.mm`/`MetalCompute.mm` compile only
the native `.metal` path. `--shaderFlow auto`/`metal` require native `.metal`
twins; `--shaderFlow spirv` is rejected by config validation because there is
no translator. The iOS target always builds this way. The arm64-osx vcpkg
packages still carry their Vulkan/imgui-vulkan bindings, so the macOS
native-only executable still links `libvulkan.dylib` from the vcpkg tree, but
the engine's Vulkan driver and translator are gone.

```bash
cmake -S . -B build/macos-native-only -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DT850_METAL_NATIVE_ONLY=ON -DT850_BUILD_EDITOR=OFF
cmake --build build/macos-native-only --target DayScene -j 8
```

Native-only macOS builds write to their own output directories
(`bin/macOS-NativeOnly/<Config>`, `Lib/<Config>/macOS-NativeOnly`), so they do
not overwrite the default macOS build's binary and libraries. Run the binary
from `bin/macOS-NativeOnly/Release` (the staged asset links and `config.json`
are created there).

Verified on 2026-12-30 (Release, Apple M5): `--game-selftest --shaderFlow
metal` 78 PASS / 0 FAIL; `--compute-selftest` and `--fluid-selftest` PASS;
strict-metal scenes 1/7/8 PASS (0 `[ERROR]`, 0 `source=translated`,
88/112/125 native shaders; scene 1/7 diffs 0.00% / 0.48–0.50% vs the Vulkan
baselines, and scene 8 verified with `scripts/validation/backyard8_regression.py`
— native vs translated Metal 0.3%, same as run-to-run; the MoltenVK fallback
also passes scene 8 since 2026-12-31); `--shaderFlow spirv` exits 1 with
`Metal shader flow 'spirv' requires the SPIR-V translator, which is not
compiled into this native-only (T850_METAL_NATIVE_ONLY) build; use auto or
metal` (for any `api`, including `--config config.json`, which requests
`vulkan`).

## Pipeline targets

The default target on macOS is **`macos`**, selected when no `--target` /
JSON `"target"` is given. It keeps today's layout and behaviour:

- GBuffer `gbuffer`: 7 attachments, **36 bytes/pixel** (COLOR4 `RGBA16F`
  emissive), any backend (including `--api vulkan`) and all Metal flows
  `auto`/`metal`/`spirv`.
- Metal startup checks the target limits once (argument-buffer tier 1,
  7 colour attachments, 36 B/px, 16 samplers/stage, 31 textures/stage,
  31 buffers/stage, 16384-byte threadgroup, 64 MiB buffer length) and logs
  the active target and resolved texture policy once, e.g.
  `texture policy bcDirect=1 floatCube=RGBA32F border=white` on an
  Apple7+ Mac.
- Target shaders: `macos` and `ios` use
  `Assets/Shaders/targets/<target>/{FS_Mesh,FS_Quad}.metal` (the target's
  `targetShaders`), sharing bodies in `Assets/Shaders/include/*.inc`; the
  startup log shows `shaders=target`, and a missing target shader is a hard
  error naming target, shader and path. The `macos` target keeps COLOR4
  `RGBA16F` and samples it as before, so its output is identical to the
  shared-shader Metal path. `--target ios` on the Mac is also accepted and
  selects the 32-byte `ios` layout with `targets/ios` shaders; its COLOR4
  is `RGBA8` with packed HDR emissive (shared exponent), written by
  `FS_Mesh` and decoded by `FS_Quad`'s deferred passes via unfiltered texel
  fetch, so values above 1.0 are preserved and a cleared target decodes to
  zero.
- `--api vulkan` is unchanged with the default `macos` target: the target
  has no required backend, so the MoltenVK path uses the default layout
  exactly as before. `--target ios --api vulkan` / `--target ios
  --shaderFlow spirv` are refused at validation.
- Border policy: opaque-white border colour needs Apple7+; older Apple
  families and the Simulator clamp depth borders to the edge (filtering
  unchanged). `T850_METAL_FORCE_BORDER_EDGE=1` forces edge mode on the
  Mac and the startup log reports `border=edge`.
- On macOS, `g_config.width`/`height` keep their launch dimensions (a
  resized non-16:9 window does not re-sync `g_config` from the drawable); only
  iOS takes the viewport from the rotating drawable and exercises the
  upright-phone (aspect < 1) horizontal-FOV camera path (see
  [iOS build and run](ios.md#camera-rotation-and-viewport)).

### Scene-profile fallback on macOS

Scene sandbox profiles saved on Windows are reused on macOS: when no
`macos`-platform profile exists, `ScoreSceneProfileMatch` also considers
Windows profiles that have no `gpu_family` and no `gpu_name_contains`
(architecture is ignored, so x64 and ARM64 saves both apply). A Windows
fallback scores below a true `macos` profile and above a no-platform/shared
profile. The `<scene>` profile log names the applied profile and whether
it came through the fallback; if a scene file has profiles but none
applies, a warning is logged. `--sceneProfile` still forces a profile by
name and bypasses the fallback.

### Verification notes

Verified on the Release build (2026-12-30, before the later mesh-shader
`SV_Depth`/`NO_ALPHA_TEST` changes to `FS_Mesh`): `--game-selftest
--shaderFlow metal` 78 PASS; compute/fluid/backyard scene-7 self-tests
PASS; `check_shader_limits.py` (tracked manifest and batch/meta) and
`check_sampler_registers.py` PASS; native audit 0 failed/0 missing. Scenes 0–8 with
`--shaderFlow metal` under `MTL_DEBUG_LAYER=1` (`--regressionFixedDt`)
exit 0 with 0 `[ERROR]` and `source=native` counts unchanged; at that date
scenes 0–6 and seeded scene 7 dumps were byte-identical to the earlier
native-Metal build (except scene 7's random AO noise), scene 8 was within normal
run-to-run variation, and other RTs stayed within the run-to-run `rand()`
noise variation (the same build produces two noise sequence positions on
Mac). The later `FS_Mesh` depth-output and `NO_ALPHA_TEST` changes alter scenes
1/2 and seeded scene 7 by small deterministic pixel counts; the combined tree
is no longer byte-identical to the pre-mesh-shader-change Metal build. Scenes 2
(Quake3Mock) and 4 (SceneTemplate) with real scene files
(`Scenes/Q3/q3dm6_mod_3.t8scene`, `Scenes/HeightmapExample.t8scene`)
without `--sceneProfile` dump byte-identical to the forced Windows-profile
dumps (frame 30 and 300). Scene 1/6/7 with `--shaderFlow spirv` exit 0 with
`source=translated` counts unchanged. `T850_METAL_FORCE_BORDER_EDGE=1`
logs `border=edge`; with the same AO noise position its shadow delta is
13.10% of `ShadowAccum` pixels (max 41) and 4.00% of the backbuffer (max
6), with GBuffer and ShadowMap identical. `--target ios` on the Mac renders
with the 32 B/px layout and packed emissive COLOR4 (`targets/ios` shaders,
`shaders=target`); `--api vulkan` with the default `macos` target is
unchanged. At that date the same source built and run on Linux (Steam Deck,
Vulkan): scenes 0–7 dumps were bit-identical to earlier Deck runs, the Quake
start position was fixed, and `--game-selftest` reported 78 PASS. With the
final default `T850_VULKAN_FRAMES=2`, scene 7 differs from `=3`/pre-two-frame
runs (ball water level one frame earlier, see `T850_VULKAN_FRAMES` above); the
packed pressure solver also adds small RADV rounding differences even at `=3`
(see [Backyard water simulation](../scenes/backyard-water-simulation.md)).

Offscreen/window-size and T8ditor verification (2026-12-31, Release, Apple M5):
normal 1920x1080 Metal and Vulkan runs log `hidden=0`, one
`[LinuxFramework] WARNING: requested window 1920x1080, got 1710x985`,
`runtime ready (1710x985)` and dump a 1710x985 BackBuffer. `--offscreen` runs at
1920x1080 and 3840x2160 on Metal and MoltenVK log `hidden=1`, no warning,
`runtime ready` and `[Offscreen] Created 3 offscreen RTs` at the exact requested
size and dump exact BackBuffers for DayScene scenes 1/7/8 (MoltenVK scene 8
now renders water with 0 `[ERROR]`) and T8ditor (10 RTs, 0 `[ERROR]`).
Compute/fluid/backyard selftests still PASS, pick PASS/fail/conflict exit codes
are 0/1, `--logLevel warn` prints the unknown warning, and
`check_scene2_aspect.py --offscreen` passes 1920x1080 on Metal and MoltenVK.

## Roots and prerequisites

- Host: arm64 macOS (Apple Silicon). The CMake platform branch accepts `arm64` only.
- Full Xcode 27.3 or newer from the App Store or developer.apple.com (provides
  AppleClang, SDK, `/usr/bin/git` and `python3`; the Command Line Tools alone are
  not enough because `t850_select_xcode` in `T850/scripts/macos/ci_env.sh` stops
  when no Xcode is installed). Agree to the license once:
  `sudo xcodebuild -license accept`. GitHub Actions requires exactly Xcode 27.3;
  a developer Mac accepts 27.3 or newer (newer logs one warning and continues,
  older stops with `Xcode 27.3 or newer is required`).
- User-level toolchain (`~/.local/opt`, symlinks in `~/.local/bin`):
  CMake, Ninja, pkgconf and MoltenVK (dylib + `MoltenVK_icd.json`). No Homebrew
  and no sudo are needed:

  ```bash
  cd T850
  ./scripts/macos/SetupMacToolchain.sh
  ```

  The script also initialises the pinned `Librerias/vcpkg` submodule and
  bootstraps vcpkg. `~/.local/bin` must be on `PATH`. Environment overrides:
  `T850_MAC_TOOLCHAIN_PREFIX` (install root, default `$HOME/.local/opt`),
  `T850_MAC_TOOLCHAIN_BIN` (symlink directory, default `$HOME/.local/bin`) and
  `T850_MAC_TOOLCHAIN_DOWNLOAD` (download cache; default a `mktemp -d` directory
  removed on exit). It downloads CMake 4.5.2, Ninja 1.13.2, pkgconf 3.0.12 and
  MoltenVK 1.4.2; a cached download file is reused when non-empty, and an
  already-installed CMake.app/Ninja/pkgconf/MoltenVK ICD is not re-downloaded.
- vcpkg packages (installed automatically by CMake configure through the
  `arm64-osx` triplet when `T850_AUTO_INSTALL_VCPKG_DEPS=ON`): `draco`,
  `glslang`, `joltphysics`, `recastnavigation`, `spirv-cross` (native Metal
  translator), `vulkan-headers`, `vulkan-loader`, `vulkan-memory-allocator`,
  `sdl3[vulkan]`,
  `imgui[docking-experimental,vulkan-binding,opengl3-binding,sdl3-binding,metal-binding]`,
  and `imguizmo` when `T850_BUILD_EDITOR=ON`. MoltenVK is not a vcpkg port at
  the pinned vcpkg commit; the setup script installs the official release.
- Runtime cloud assets (models, textures, IBL caches): download them with the
  portable Python downloader (the same script the Steam Deck wrapper uses):

  ```bash
  python3 steamdeck/DownloadCloudAssets.py
  ```

## Exact commands

Configure and build from the source root (`T850/`):

```bash
export PATH="$HOME/.local/bin:$PATH"
cmake -S . -B build/macos-release -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DT850_PLATFORM_MACOS=ON \
  -DT850_BUILD_EDITOR=ON
cmake --build build/macos-release --target DayScene T8ditor -j 8
```

`T850_PLATFORM_MACOS` is set automatically on arm64 Apple hosts; passing it is
harmless. Use `-DCMAKE_BUILD_TYPE=Debug` and a separate build directory for
Debug builds. Outputs:

```text
T850/bin/macOS/<Config>/DayScene
T850/bin/macOS/<Config>/T8ditor
T850/Lib/<Config>/macOS/libFramework.a, libFrameworkImGui.a, libT8ditorCore.a
```

The build stages `config.json` and asset symlinks (`Shaders`, `Models`,
`Fonts`, `Textures`, `Scenes`, `Layouts`) beside the executables.

Run from the output directory (`T850/bin/macOS/Release`). The native Metal
backend is the default; `--api metal` is explicit, `--api vulkan` selects the
MoltenVK fallback:

Default scene content (verified in `DayScene/Application.cpp` scene order and
the scenes' `CreateAssets`): scene 2 (Quake3Mock) and scene 3
(RagdollEditor) load the demo helmet by default — both fall back to
`g_config.modelPath`, whose default is `Models/DamagedHelmet.glb`
(`Framework/include/core/Config.h`) — unless `--sceneFile` gives them real
content. Scene 4 (SceneTemplate) is blank without a scene file: it requires
an explicit `--sceneFile` or hosted scene document
(`SceneTemplate::InitVars` errors when the path is empty and `CreateAssets`
returns early). The macOS launcher defaults scene 2 to
`Scenes/Q3/q3dm6_mod_3.t8scene` and scene 4 to
`Scenes/Q3/q3dm6_mod_3_jolt.t8scene`, the same defaults as the Windows launcher
(the shared `scripts/scenes.json` catalog); `Scenes/HeightmapExample.t8scene`
stays selectable from the scene-file list. Use real content for gates:

GPU programs (DayScene, T8ditor, and validation scripts that drive them) go
through the crash-safe wrapper `T850/scripts/macos/run-safe.sh <seconds>
<program> [args...]`, which takes the GPU lock; from the output directory the
repository-relative form is `../../../scripts/macos/run-safe.sh`. Self-compiled
programs that do not use the GPU (`hlsl2spv`, parsers, unit checks, in any
folder) use `T850_LOCKED=1 T850/scripts/macos/run-safe.sh <seconds> <program>
...`: this skips the GPU queue while still loading the crash helper. Compilers,
Python, CMake, git and Apple tools start normally without `run-safe.sh`.
Environment variables go in front of the wrapper. Small Objective-C check
programs also wrap `main` in `@try/@catch` and print the exception so an
uncaught `NSException` never opens a crash dialog.
It sets `DYLD_INSERT_LIBRARIES` directly in the child immediately before exec
(macOS strips `DYLD_*` when it starts its own tools `timeout`, `perl`, `bash`,
`sh`, `env` or `lockf`, so `DYLD_INSERT_LIBRARIES=... timeout ... ./DayScene`
never loads the helper), uses `T850/build/metal-port/crashstack-macos.dylib`
(built from `T850/scripts/macos/crashstack.c` by
`T850/scripts/macos/BuildCrashStack.sh`), checks the program's linked libraries
first (exit 67), exports `ASAN_OPTIONS`/`UBSAN_OPTIONS`
(`detect_container_overflow=0`, `exitcode=77`), takes the GPU lock
`/private/tmp/t850-gpu.lock` (`lockf -k -t 1800`) unless `T850_LOCKED=1`, and
applies the time limit. Do not wrap it in another `lockf` or `timeout`; set
`T850_LOCKED=1` only when already inside that lock or before `run-safe.sh` for a
non-GPU self-compiled check program (skips the GPU queue, keeps the crash
helper). Exit codes: 64 usage, 65 missing helper (run `BuildCrashStack.sh`), 66
not a program, 67 missing library, 124 time limit, 77 ASan/UBSan build ended,
99 macOS wrote a crash report (stop and report). A crash prints `[CRASH] call
stack:` and exits 128+signal.

**Window size and `--offscreen`.** A normal macOS window is clamped to the visible
screen, so a requested 1920x1080 window renders at 1710x985 on the reference Mac
(the engine takes the actual pixel size from `SDL_GetWindowSizeInPixels`). On
macOS (non-iOS), `--offscreen` creates a hidden window (`SDL_WINDOW_HIDDEN`,
logged as `hidden=1`) at the exact requested pixel size, so 1920x1080 and
3840x2160 captures and timings render at the requested size and need no focus.
When the actual window pixel size differs from the requested size at creation,
the engine logs once `[LinuxFramework] WARNING: requested window WxH, got AxB`
(no warning when exact) and then uses the actual size. Every run, including
`--dump-frame`, logs `[LinuxFramework] Metal runtime ready (WxH)` (or
`Vulkan runtime ready`) with the actual size before assets are created. T8ditor
and `scripts/validation/check_scene2_aspect.py` accept `--offscreen`; Linux and
Steam Deck keep their normal window type with it, and iOS fullscreen always uses
the native drawable (logging the same warning when the requested descriptor
differs from it).

On macOS, `--unattended` sets `SDL_HINT_MAC_BACKGROUND_APP=1` and
`SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN=0` before `SDL_Init`, so DayScene and
automatic T8ditor modes (`--dump-frame`, self-tests, `--tutorial-step`) start
without a Dock icon and do not take focus. `run-safe.sh` exports the same two
hints by default for every wrapped run; set `T850_FOREGROUND=1` before
`run-safe.sh` (or run the binary directly) for a run without `--unattended` to
come to the front with a Dock icon.

```bash
cd bin/macOS/Release

# Build both crash-helper dylibs once into T850/build/metal-port/
../../../scripts/macos/BuildCrashStack.sh

# Scene 0 (Sandbox, DamagedHelmet) — bounded manual smoke (Metal)
../../../scripts/macos/run-safe.sh 60 ./DayScene --api metal --scene 0 --width 640 --height 360 --unattended --logLevel info

# Scene 1 (DayScene, Sponza) deterministic frame dump -> dumps_metal_f120_*/
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Exact-size offscreen capture: macOS creates a hidden window at the requested
# size (use --offscreen for 1920x1080 / 3840x2160, or a normal window clamps)
../../../scripts/macos/run-safe.sh 180 ./DayScene --api metal --scene 1 --offscreen \
  --width 1920 --height 1080 --dump-frame 1 --unattended --logLevel info

# Scene 2 (Quake3Mock) with the real Quake level — bare `--scene 2` loads the
# demo helmet instead. File: T850/Assets/Scenes/Q3/q3dm6_mod_3.t8scene.
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 2 --sceneFile Scenes/Q3/q3dm6_mod_3.t8scene \
  --width 1280 --height 720 --dump-frame 120 \
  --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Scene 3 (RagdollEditor) — bare `--scene 3` loads the demo helmet (default
# model); use a --sceneFile for authored content.
../../../scripts/macos/run-safe.sh 60 ./DayScene --api metal --scene 3 --width 640 --height 360 --unattended \
  --logLevel info

# Scene 4 (SceneTemplate) with real content — bare `--scene 4` is blank
# without a scene file. File: T850/Assets/Scenes/HeightmapExample.t8scene.
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 4 --sceneFile Scenes/HeightmapExample.t8scene \
  --width 1280 --height 720 --dump-frame 120 \
  --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Same scene with strict native MSL (--shaderFlow metal) or strict translation (spirv)
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow metal --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow spirv --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Gameplay/terrain/navigation self-tests (expected: 78 PASS, exit 0)
../../../scripts/macos/run-safe.sh 120 ./DayScene --game-selftest

# Compute self-test (SSBO arithmetic, storage images, 3D storage textures)
../../../scripts/macos/run-safe.sh 120 ./DayScene --compute-selftest --api metal --unattended

# Backyard water self-test (scene 7, 13 gates; allow at least 600 s)
../../../scripts/macos/run-safe.sh 600 ./DayScene --scene 7 --backyard-selftest --api metal --unattended --logLevel info

# Scene 8 (PBF particle fluid) capture
../../../scripts/macos/run-safe.sh 120 ./DayScene --unattended --api metal --scene 8 --backyard-no-hud --backyard-start water \
  --width 960 --height 540 --regressionFixedDt 0.0166667 --postProcessMode compute \
  --dump-frame 90 --logLevel info

# Scene 8 regression (9 captures + 2 water-level checks vs D3D12 references;
# the script starts DayScene itself)
python3 scripts/validation/backyard8_regression.py --api metal \
  --day-scene bin/macOS/Release/DayScene

# DayScene benchmark, 600 measured frames at 1280x720
../../../scripts/macos/run-safe.sh 180 ./DayScene --api metal --scene 1 --benchmark --benchmarkFrames 600 \
  --benchmarkOutput benchmark_macos.json --width 1280 --height 720 \
  --unattended --logLevel info

# Vulkan/MoltenVK fallback
export VK_DRIVER_FILES="$HOME/.local/opt/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
../../../scripts/macos/run-safe.sh 120 ./DayScene --api vulkan --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
```

`--benchmarkMatrix` still schedules D3D11/D3D12 runs; on macOS those requests
map to the Vulkan fallback, not Metal.

## macOS launcher (`T850Launcher.app`)

`T850Launcher.app` is a native SwiftUI launcher (arm64, macOS 14.0, no
third-party code, no Python in the window). Sources live in
`T850/macos/launcher/`; build it with `BuildMacLauncher.sh` (uses `swiftc` from
the same Xcode/SDK selection as the other scripts, its `Info.plist`, an
`AppIcon.icns` generated from `Resources/logo.png`, the shared
`scripts/scenes.json` catalog bundled as a resource, and an ad-hoc signature):

```bash
bash T850/scripts/macos/BuildMacLauncher.sh
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --selftest
T850/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher --print-command
```

One app, two modes chosen from where it lies:

- **Package mode** (next to `T850.sh` in `T850-macOS-arm64-Release/`): run
  only. Graphics API Metal/Vulkan (MoltenVK), Metal shader flow auto/metal/
  spirv, post-process compute/raster, scene 0–8 from `scripts/scenes.json`
  (scene 2 `Scenes/Q3/q3dm6_mod_3.t8scene`, scene 4
  `Scenes/Q3/q3dm6_mod_3_jolt.t8scene`, `HeightmapExample.t8scene` selectable;
  a missing Quake file/model shows a note and Download Assets next to the
  control), model, scene file, width/height presets, fullscreen, culling,
  scene-1 benchmark (single/matrix, 90 s), snapshot section, log level/log
  file, telemetry, Download Assets (progress and cancel), copyable command
  line, RUN and EDITOR. RUN/EDITOR/Download Assets start `T850.sh` (Download
  Assets uses `T850.sh --download-only`) so the writable data directory,
  tracked asset staging and cloud downloader stay in one implementation.
- **Source mode** (inside the source tree, e.g.
  `T850/bin/macOS/Launcher/T850Launcher.app`): adds platform macOS or iPhone
  Simulator, Debug/Release, BUILD, REBUILD, CANCEL and a live build output
  panel. Platform and Configuration are locked while a build runs and the
  result names the platform/configuration that was built. BUILD/REBUILD call
  `BuildMacRelease.sh` (macOS) or `BuildIOS.sh --simulator-only`
  (Simulator; `--clean` for REBUILD) from the source root; CANCEL stops the
  build process group, and the output panel follows new lines (scrolling to the
  end unless the user scrolled up). RUN on macOS starts
  `bin/macOS/<Config>/DayScene` in that directory and says "Build first (click
  BUILD)" when the runtime folder or executable is missing; RUN on iPhone
  Simulator calls
  `scripts/ios/RunIOSSimulator.sh --app bin/iOS-Simulator/<Config>/DayScene.app
  -- <args>` (uses an already booted Simulator, otherwise boots iPhone 17e
  first and leaves it booted; never a second one) and RUN waits while that
  start runs. If a clicked DayScene/Editor exits with an error the launcher
  shows the exit code and last output lines; a signal death is named (for
  example `DayScene crashed (SIGABRT, signal 6)`), and a quick exit without
  output or SIGKILL (137, direct or through `T850.sh`) also shows the
  Gatekeeper steps below. All launched-program monitors stay tracked. The
  status line, run message, download progress and command line stay between
  the scroll area and the buttons, always visible. Simulator-only
  restrictions: Metal only, shader flow auto/metal, no size/fullscreen,
  benchmark/telemetry hidden and no EDITOR (T8ditor is not built for iOS).
  Download Assets calls `steamdeck/DownloadCloudAssets.py --root <T850>` with
  the same progress/cancel panel. Closing the window while a build or download
  runs asks once, then stops the whole process group before quitting. The
  window opens at 920 x 820 (or the content size, clamped to the screen) as a
  single window.
- **Translocation / unknown location**: settings live in the app's own
  `UserDefaults` (never `config.json`); the app works from a read-only folder,
  with spaces in paths, offline and without models. A quarantined app may be
  started by macOS from a temporary read-only copy every time; the launcher
  resolves the original folder with `SecTranslocateIsTranslocatedURL` /
  `SecTranslocateCreateOriginalPathForURL` (`Security.framework`, loaded with
  `dlsym`, absence handled) and finds `T850.sh` there. If it cannot, it shows
  the Gatekeeper steps from
  [CI and release packaging](../development/ci.md#non-notarised-distribution-gatekeeper)
  (Open Anyway, or `xattr -dr com.apple.quarantine T850-macOS-arm64-Release`;
  it never removes the mark itself).
- `--selftest` checks every control-to-argument mapping in both modes/
  platforms, quoting, missing files, translocation resolution, settings
  persistence, scene 4's default, read-only/no-model cases, live build output
  and process-group cancel; `--print-command` prints the exact command for the
  detected mode (with optional overrides such as `--editor`, `--scene N`,
  `--platform simulator`, `--configuration Debug`). Both run in
  `TestMacScripts.sh` and the macOS CI job; `TestMacScripts.sh` also runs
  `scripts/validation/check_scene_catalog.py`.

## Inputs and options

All DayScene flags are unchanged; see
[runtime configuration](../development/runtime-configuration.md). Useful
macOS-specific environment variables and switches:

| Variable / switch | Purpose |
|---|---|
| `--api metal` / `--api vulkan` | Native Metal (default) or MoltenVK fallback. |
| `--offscreen` | macOS (non-iOS): hidden window at the exact requested `--width`/`--height` (no screen clamp, no focus); normal windows clamp to the visible screen and log a size warning when they differ. Linux/Deck keep their normal window type. See Window size above. |
| `--shaderFlow auto` / `metal` / `spirv` | Metal shader source flow: native `.metal` first with translator fallback (default), strict native MSL, or strict HLSL→SPIR-V→MSL translation. T8ditor accepts the same flag. |
| `VK_DRIVER_FILES` (or `VK_ICD_FILENAMES`) | Only for `--api vulkan`: points the Vulkan Loader at `MoltenVK_icd.json`. |
| `MTL_DEBUG_LAYER=1` | Metal API validation for native Metal runs. |
| `T850_LOCKED=1` | Set when already inside `/private/tmp/t850-gpu.lock`, or before `run-safe.sh` for a non-GPU self-compiled program: skips the GPU queue and keeps the crash helper. |
| `T850_FOREGROUND=1` | Before `run-safe.sh`: do not export the background/focus hints (`SDL_MAC_BACKGROUND_APP=1`, `SDL_WINDOW_ACTIVATE_WHEN_SHOWN=0`), so the program starts as a normal foreground app with a Dock icon. |
| `T850_METAL_FRAMES=1\|2\|3` | Number of frames in flight (default 2), for measurements. |
| `T850_VULKAN_FRAMES=1\|2\|3` | Queued frames in flight for `--api vulkan` (default 2; three swapchain images stay). Invalid values log an error and use 2; out-of-range values clamp to 1..3 and log an error. Use `=3` for byte-identical scene 7 Vulkan pictures to pre-two-frame builds; the default 2 puts the ball's water level one frame earlier (6 % pixels, 0.09 % >8/255, like Metal); other scenes 0, 1, 2, 5, 6 are identical with 2 or 3. |
| `T850_METAL_LOG_RINGS=1` | Log the largest use of the constant and argument rings every 30 frames (level `info`). |
| `T850_METAL_DUMP_ARGS=1` | Log the translated argument-buffer tables (`ArgMember` lists) per shader. |
| `--target NAME` | Pipeline target (`macos` default on Mac, `ios` also accepted). See Pipeline targets above. |
| `T850_METAL_FORCE_BORDER_EDGE=1` | Force clamp-to-edge depth borders on Apple7+ Macs (startup log reports `border=edge`). |
| `T850_METAL_DISABLE_BC=1` | Test only: force DXT textures through CPU decompression to RGBA8 instead of direct BC1/BC2/BC3 upload. |
| `T850_METAL_FORCE_HALF_CUBE=1` | Test only: force float cube maps to RGBA16F even on devices with 32-bit float filtering. |
| `VK_LOADER_DEBUG=error,warn` | Loader diagnostics when no Vulkan device is found on the fallback path. |
| `MVK_CONFIG_LOG_LEVEL=1` | Quieter MoltenVK startup banner (`[mvk-info]` extension list). |

## Outputs and success criteria

- Scene 1 frame dump: one `dumps_metal_f120_<timestamp>/` (or
  `dumps_vulkan_...` for the fallback) directory with 18 `RT_Dump_*.ppm` files.
  The Metal backbuffer matches the Vulkan baseline at tolerance 8 (0.00–0.05%
  changed pixels; only the SSAO channel of `ShadowAccum` differs slightly).
- Scene 7 dump: 7 RTs; backbuffer within ~0.5% of the Vulkan baseline.
- Scene 8 dump: 7 RTs; `RT_Dump_FluidParticles` is non-black on both Metal and
  MoltenVK (mean ~44), and the backbuffer shows the pool water surface on both.
  (`RT_Dump_WaterDepth` in scene 8 is the Deferred depth attachment and is black
  on both APIs; the screen-space water uses `FluidParticles`/depth buffers.)
  `scripts/validation/backyard8_regression.py` is the scene 8 reference and
  passes on both `--api metal` and `--api vulkan` (9 captures + 2 water-level
  checks; see Known limitations for the former MoltenVK naming failure).
- `--game-selftest`: 78 `PASS` lines and exit 0 (no window).
- `--compute-selftest --api metal`: `[ComputeSelfTest] PASS` and exit 0 (hidden window,
  `hidden=1` in the `[LinuxFramework] Window centred ...` log; normal runs log `hidden=0`,
  and `--offscreen` runs also log `hidden=1`).
- Window-size logs: normal macOS runs log `hidden=0` and, when clamped, one
  `[LinuxFramework] WARNING: requested window WxH, got AxB`; `--offscreen` runs log
  `hidden=1` with no warning when exact. `[LinuxFramework] Metal runtime ready (WxH)`
  (or `Vulkan runtime ready`) reports the actual size for every run, including dumps.
- `--fluid-selftest --api metal`: `[FluidSelfTest] PASS`, exit 0 (hidden window).
- `--scene 7 --backyard-selftest`: `[BackyardSelfTest] PASS: api=metal`
  (13 gates; ~2–4 minutes as each step does GPU readbacks; hidden window). Long loops log
  `[BackyardSelfTest] progress: stage=... step=N of M` at info about every 5 s; a close or
  SIGTERM stops cleanly with `[BackyardSelfTest] interrupted (...)`, no `PASS` line and exit
  130 (or 1 if a gate had already failed). A direct SIGTERM to DayScene lets that 130 through;
  `run-safe.sh`'s own time limit alarm still reports exit 124.
- `--backyard-pick-test` (no `--scene`/`--backyard-spawn`/`--backyard-spawn-seed` needed):
  selects scene 7, defaults `--backyard-spawn` to 6 and `--backyard-spawn-seed` to 1, logs
  `[BackyardPickTest] PASS`, writes its dump and exits 0 by itself; a failing pick/pad test
  also exits by itself with code 1 (PASS/SKIP exit 0). Explicit `--backyard-spawn N` and
  `--backyard-spawn-seed N` win (for example `--backyard-spawn 2` uses 2 and exits 0 or 1 as
  that run actually reports).
- `backyard8_regression.py --api metal` and `check_scene2_aspect.py --api metal`: `RESULT: PASS` /
  `PASS ... rc=0` — on macOS both run DayScene through `scripts/macos/run-safe.sh` via the shared
  `scripts/validation/macos_run_safe.py` helper, building the crash helper with
  `BuildCrashStack.sh` when missing (fallback direct run with a warning). No Python outer timeout
  is applied on the run-safe path (run-safe owns the limit and may wait up to 1800 s for the GPU
  lock); Windows/Linux/web keep their original timeout. The regression result is all 9 captures
  plus both level checks (lake −0.0434 m, water −0.1683 m).
- `--benchmark`: JSON with 600 frame samples, exit 0. Scene 1 on-screen after
  the private sampled-texture change measures 9.08 ms average, 8.82 ms
  median, 11.57 ms p95 at 1280x720 (earlier ~10.7–12.8 ms); the
  Vulkan/MoltenVK fallback measures 5.9–8.2 ms (122–168 fps) with 3 frames (measured before the queued-frame default became 2)
  in flight. No-present scene 1 measures 5.66 ms average (median 5.24 ms,
  p95 7.77 ms) with `--benchmarkNoPresent --benchmarkFrames 1200`, down from
  7.06 ms before the change (see Known limitations). Read
  `[LinuxFramework] Metal runtime ready (WxH)` before quoting a resolution:
  a normal 1920x1080 request clamps to 1710x985, while
  `--offscreen --width 1920 --height 1080` renders at 1920x1080. The
  per-scene frame-overlap table in
  [metal-backend-plan.md](../rendering/metal-backend-plan.md#frame-overlap-and-per-draw-work)
  was recorded at 1710x985 through a normal window (requested 1920x1080).
- T8ditor: loads `Scenes/DayScene.t8scene` on Metal (default) or Vulkan,
  renders the full editor UI, dumps 10 RTs at `--dump-frame 30`, and exits 0.

## CI, packaged releases and local build scripts

The GitHub Actions job `macos` (`.github/workflows/build.yml`, runner
`xcode-27`, Xcode 27.3 pinned exactly via
`/Applications/Xcode_27.3.app/Contents/Developer` to match the verified iOS
27.3 SDK and avoid runner default drift; local builds accept 27.3 or newer)
builds DayScene and T8ditor in Release
from the pinned vcpkg checkout with `T850/scripts/macos/BuildMacRelease.sh`,
runs the gate `T850/scripts/macos/TestMacRelease.sh` (exit 0, exactly 78 `PASS`
and 0 `FAIL`, plus `check_shader_limits.py` and `check_sampler_registers.py`;
DayScene runs through `run-safe.sh`, building the crash helper with
`BuildCrashStack.sh` when missing and falling back to a direct run with a
warning), packages `T850-macOS-arm64-Release.zip` with
`T850/scripts/macos/PackageMacRelease.sh`, verifies it with
`T850/scripts/macos/VerifyMacRelease.sh` (also `run-safe.sh` for the direct
clean-env self-test, same helper build/fallback), and uploads artifact
`T850-macOS-arm64-Release`. The same scripts run locally from a fresh clone
with an empty `T850/Librerias/vcpkg` folder (the pinned gitlink revision is
cloned and bootstrapped; default 3 parallel jobs, and `--jobs` above 3 is
capped to 3 only when `GITHUB_ACTIONS` is set):

```bash
bash T850/scripts/macos/PrepareVcpkg.sh
bash T850/scripts/macos/BuildMacRelease.sh --configuration Release --jobs 3
bash T850/scripts/macos/TestMacRelease.sh --configuration Release --expected-pass 78
bash T850/scripts/macos/PackageMacRelease.sh --configuration Release \
  --output T850/artifacts/macos/T850-macOS-arm64-Release.zip
bash T850/scripts/macos/VerifyMacRelease.sh \
  --package T850/artifacts/macos/T850-macOS-arm64-Release.zip
```

### Script options and environment variables

All scripts source `T850/scripts/macos/ci_env.sh` (run from the repository root as
`bash T850/scripts/macos/<script>.sh`; each resolves the repo roots itself):

| Script | Options and environment |
|---|---|
| `SetupMacToolchain.sh` | No options. `T850_MAC_TOOLCHAIN_PREFIX`, `T850_MAC_TOOLCHAIN_BIN`, `T850_MAC_TOOLCHAIN_DOWNLOAD` as above. |
| `PrepareVcpkg.sh` | `--no-bootstrap` (verify/clone the pinned vcpkg revision without bootstrapping the binary). Used by both macOS and iOS (`T850/scripts/ios/PrepareVcpkg.sh` delegates here). |
| `BuildMacRelease.sh` | `--configuration NAME` (or `--config`, default `Release`), `--build-dir DIR` (default `T850/build/macos-release`; relative paths resolve against `T850/`), `--jobs N`, `--deployment-target VER`, `--clean`. `--jobs` defaults to `T850_BUILD_JOBS` (default 3; must be a positive integer), is capped to 3 when `GITHUB_ACTIONS` is set, and is passed as `CMAKE_BUILD_PARALLEL_LEVEL`/`VCPKG_MAX_CONCURRENCY`. `--deployment-target` defaults to `T850_MACOS_DEPLOYMENT_TARGET` (default 14.0). Builds DayScene + T8ditor with `T850_PLATFORM_MACOS=ON`, `T850_BUILD_EDITOR=ON`. |
| `BuildMacLauncher.sh` | `--output PATH` (default `T850/bin/macOS/Launcher/T850Launcher.app`), `--configuration Release` (default) or `Debug`. Compiles `T850/macos/launcher/*.swift` with `swiftc` for arm64 macOS 14.0, adds `Info.plist`, `Resources/scenes.json` and `AppIcon.icns`, and ad-hoc signs the app. An existing output bundle is replaced only when its `CFBundleIdentifier` is the launcher's (`com.t850.launcher`); another app is refused without deleting its `Contents`. |
| `TestMacScripts.sh` | No options. Syntax-checks macOS/iOS scripts, runs the `T850.sh` fixture (including `--download-only` and Finder-`PATH`/`env -i` checks with fake Homebrew dirs), the Xcode-selection cases, `check_scene_catalog.py`, builds `T850Launcher.app` with `BuildMacLauncher.sh` (including `--output /`, source-root, empty and other-bundle refusals), runs `t850_remove_dir` refusal cases in a throwaway repo copy with a fake `rm`, tests `DownloadCloudAssets.py` SIGTERM cleanup, and runs `--selftest` / `--print-command` in read-only package, source-tree and translocation fixtures (spaces in paths), rejecting an unknown `--scene` id. |
| `TestMacRelease.sh` | `--configuration NAME` (default `Release`), `--expected-pass 78`, `--day-scene PATH` (default `T850/bin/macOS/<Config>/DayScene`). Runs `--game-selftest --unattended` through `run-safe.sh` when the crash helper is available (builds it with `BuildCrashStack.sh` if missing, else warns and runs directly), requires exactly `--expected-pass` PASS lines and 0 FAIL, then runs `check_shader_limits.py` and `check_sampler_registers.py`. |
| `PackageMacRelease.sh` | `--configuration NAME` (default `Release`), `--output PATH` (default `T850/artifacts/macos/T850-macOS-arm64-Release.zip`; relative paths resolve against the repository root), `--skip-moltenvk` (do not bundle `libMoltenVK.dylib`, `MoltenVK_icd.json` or `licenses/moltenvk.txt`; the package then has only the Vulkan loader and no MoltenVK fallback, so `VerifyMacRelease.sh`, which requires those three entries, will not accept it). Runs `BuildMacLauncher.sh` and includes `T850Launcher.app` in the staged package. |
| `VerifyMacRelease.sh` | `--package PATH` (required; relative paths resolve against the repository root). Reads `T850_MACOS_DEPLOYMENT_TARGET` (default 14.0) as the expected `minos`; executables and bundled `libvulkan.*.dylib` must equal it, other Mach-O files must be no newer. |
| `BuildCrashStack.sh` | No options except `-h`/`--help`. Always builds `T850/build/metal-port/crashstack-macos.dylib` (minimum `T850_MACOS_DEPLOYMENT_TARGET`, default 14.0) and `crashstack-iossim.dylib` (minimum `T850_IOS_DEPLOYMENT_TARGET`, default 17.0). |
| `T850.sh` (packaged launcher) | `--editor`, `--data-dir DIR` (default `$HOME/Library/Application Support/T850/DayScene` or `T850_MACOS_DATA_DIR`), `--no-download`/`--skip-assets`/`--offline`, `--download-only`/`--assets-only` (stage assets and print downloader progress, then exit without launching), `--reset-config`, `-h`/`--help`, `--` then App arguments. |

Shared helpers in `ci_env.sh`: `T850_XCODE_DEVELOPER_DIR` selects an Xcode
`Contents/Developer` directory (otherwise `/Applications/Xcode_27.3.app/Contents/Developer`,
then `/Applications/Xcode.app/Contents/Developer`). On GitHub Actions
(`GITHUB_ACTIONS` set) `xcodebuild -version` must report `Xcode 27.3` exactly;
locally `Xcode 27.3` or any newer version is accepted (versions compare as
numbers, so `27.10` is newer than `27.3`), a newer Xcode logs one warning with both
versions and continues, and an older one exits with `Xcode 27.3 or newer is
required`. `ci_env.sh` also sets `T850_XCODE_VERSION="27.3"` (the CI-pinned
version; the selection code uses the literal `27.3`, so setting this variable
does not select another Xcode). `T850_XCODE_APP_DIR` overrides the `/Applications`
Xcode search root for the script tests (default `/Applications`). `T850_IOS_DEPLOYMENT_TARGET` (default 17.0)
pins the iOS Simulator crash helper and is used by the iOS scripts and iOS doc.
Folder deletions of paths that come from options or environment variables use
`t850_remove_dir` in `ci_env.sh`, which refuses empty, relative or `..` paths,
`/`, home, the repository root, `T850/`, their parents, folders containing
git-tracked files, and `.git`/git metadata folders, comparing resolved
real-case paths (tests run those refusals in a throwaway repo copy with a
fake `rm`). `~/.local/bin` is prepended to `PATH` when present. `/opt/homebrew/bin` and
`/usr/local/bin` are appended at the end of `PATH` when they exist, so a
Finder-started `T850Launcher.app` (minimal `PATH`) can find Homebrew CMake,
Ninja and Python; the same rule is in `T850.sh` and the launcher's child
environment, and `T850_EXTRA_PATH_DIRS` (colon-separated) overrides the two
directories in script tests.

The package targets **macOS 14.0** (`CMAKE_OSX_DEPLOYMENT_TARGET=14.0`,
overlay triplet `VCPKG_OSX_DEPLOYMENT_TARGET=14.0`, verified with `vtool`:
DayScene/T8ditor and bundled `libvulkan.1.4.341.dylib` have `minos 14.0`;
bundled MoltenVK 1.4.2 has `minos 12.0`; MoltenVK always comes from the pinned
release archive and both the archive and `libMoltenVK.dylib` are verified by
SHA-256, so local and CI packages ship the same dylib). `T850_MACOS_DEPLOYMENT_TARGET`
and `--deployment-target` change the executables' target, but the overlay triplet
`T850/scripts/macos/vcpkg-triplets/arm64-osx.cmake` still pins
`VCPKG_OSX_DEPLOYMENT_TARGET=14.0`, and `VerifyMacRelease.sh` requires the
executables and bundled `libvulkan` to have `minos` equal to
`T850_MACOS_DEPLOYMENT_TARGET`; raise the triplet too if you package for a newer
minimum than 14.0.
`T850-macOS-arm64-Release.zip` extracts to `T850-macOS-arm64-Release/`
containing `DayScene`, `T8ditor`, `T850Launcher.app` (SwiftUI launcher: arm64,
minos 14.0, ad-hoc signed, `Contents/Resources/scenes.json` and
`AppIcon.icns`), `lib/libvulkan.1.4.341.dylib`,
`lib/libMoltenVK.dylib`, `lib/MoltenVK_icd.json`, `T850.sh`, `T850.command`,
`config.json`, `DownloadCloudAssets.py`, `.assets-version`, `LICENSE`,
`licenses/vulkan-loader.txt`, `licenses/moltenvk.txt`, tracked
`Assets/{Shaders,Models,Fonts,Textures,Scenes,Layouts}` and
`Assets/model-cloud-manifest.json`. All binaries and dylibs are ad-hoc signed
(`codesign --force --deep --sign -`); non-system dependencies use
`@rpath`/`@loader_path`, DayScene/T8ditor carry `LC_RPATH=@executable_path/lib`,
and no `/Users`, `/opt/homebrew` or build/vcpkg paths remain in Mach-O strings.
Heavy models/textures are not in the zip. `T850.sh` copies tracked assets and
`config.json` into the writable data directory
(`~/Library/Application Support/T850/DayScene`, or `--data-dir` /
`T850_MACOS_DATA_DIR`), runs `DownloadCloudAssets.py --root <data-dir>` and
starts DayScene/T8ditor with that directory as cwd, so logs, dumps,
`config.json`, shader/mesh caches and the cloud stamp never touch the package
folder (the package was verified from a read-only extraction). Launcher
options: `--editor`, `--data-dir DIR`, `--no-download` (offline; aliases
`--skip-assets` and `--offline`), `--download-only`, `--reset-config`; other
arguments pass through (`--game-selftest`, `--scene`, `--sceneFile`, ...).
The launcher passes `T850_CLOUD_DOWNLOAD_THREADS` (default 4) and
`T850_CLOUD_FRESH_SECONDS` (default 300) to `DownloadCloudAssets.py` and sets
`VK_DRIVER_FILES` to the bundled MoltenVK ICD.

The package is ad-hoc signed and not notarized, so macOS blocks its first
start after a download from the internet. Allow it in **System Settings →
Privacy & Security** with **Open Anyway**. Terminal users can instead remove
the download quarantine attribute once with
`xattr -dr com.apple.quarantine T850-macOS-arm64-Release` (or `xattr -d
com.apple.quarantine DayScene T8ditor T850.sh T850Launcher.app lib/*.dylib`),
then run `./T850.sh` (or open `T850Launcher.app` again). Do not disable
Gatekeeper. A browser-downloaded zip may make macOS start `T850Launcher.app`
from a temporary read-only copy every time (translocation), even when it is
next to `T850.sh`; the launcher resolves the original folder through
`SecTranslocateIsTranslocatedURL`/`SecTranslocateCreateOriginalPathForURL`
and runs `T850.sh` from there. If it cannot find `T850.sh`, or `DayScene`/
`T8ditor` is blocked when the launcher starts it, it shows the same steps (it
never removes the mark itself). A Developer ID Application certificate and
notarization would remove this step. Tagged releases publish
`T850-macOS-arm64-Release.zip`; see
[CI and release packaging](../development/ci.md) for runner pins, resource
measurements, skip semantics and release validation.

## Stop conditions and failure classification

| Symptom | Classification/action |
|---|---|
| `[Metal] ... vkCreateInstance`-style startup failure | Native Metal: check `MTL_DEBUG_LAYER=1` output; the device/layer log line is `[Metal] Driver initialized: device='...' layer=CAMetalLayer ...`. |
| `[Metal] Shader ... translation failed` / `newLibraryWithSource failed` | HLSL→SPIR-V or SPIR-V→MSL problem; the translator logs the glslang/SPIRV-Cross/Metal compiler text. Try `T850_METAL_DUMP_ARGS=1` and see `MetalShaderTranslator.mm`. |
| `vkCreateInstance failed` / no Vulkan device (fallback) | ICD not found: check `VK_DRIVER_FILES` points at `MoltenVK_icd.json` beside `libMoltenVK.dylib`. |
| `SDL_Vulkan_CreateSurface failed` (fallback) | MoltenVK library not loadable by SDL3; verify `libMoltenVK.dylib` sits next to the ICD json. |
| `cmake: command not found` | `~/.local/bin` missing from `PATH`; run `SetupMacToolchain.sh`. |
| `xcrun: error: invalid active developer path` or Xcode license message | License not agreed or full Xcode missing: install full Xcode (App Store or developer.apple.com) and run `sudo xcodebuild -license accept`. |
| Scene 8 PBF solver fails / black water on `--api vulkan` | Former MoltenVK argument-buffer MSL struct/member naming collision, fixed 2026-12-31 by the shared SPIR-V type-name rename when `VK_KHR_portability_subset` is enabled; check the startup `VK_KHR_portability_subset enabled` log line. |
| `--benchmarkNoPresent` without `--profileGpu` appears to hang | Shared DayScene quirk on every platform: the offscreen no-present fast path waits for the exit path; bound it with `run-safe.sh <seconds>` or combine with `--profileGpu`. |
| `[LinuxFramework] WARNING: requested window WxH, got AxB` | The actual drawable differs from the requested size (normal macOS window clamped to the visible screen, or fullscreen/iOS native drawable). On macOS use `--offscreen` for an exact-size hidden window; read `[LinuxFramework] Metal runtime ready (WxH)` for the size actually rendered. |
| `T850Launcher.app` cannot find `T850.sh`, or a launched DayScene/T8ditor exits at once or with SIGKILL | Gatekeeper/quarantine (possibly app translocation): allow the blocked item in **System Settings → Privacy & Security** with **Open Anyway**, or run `xattr -dr com.apple.quarantine T850-macOS-arm64-Release`. The launcher resolves a translocated app's original folder with `SecTranslocate...` and shows these same steps with exit code and last output lines when it cannot. Other signal deaths are named with the signal (for example `DayScene crashed (SIGABRT, signal 6)`). |

## Known limitations

- Static sampled textures now use `MTLStorageModePrivate`, uploaded through
  a batched staging blit (one shared staging buffer and one pending blit
  command buffer, committed without per-texture waits). The
  private-texture change was the larger measured cause of the scene 1 gap
  to MoltenVK: before it, scene 1 measured 7.06 ms against Vulkan's 4.35 ms
  (`--benchmark --benchmarkNoPresent --benchmarkFrames 1200` at 1280×720);
  after it, 5.66 ms average (median 5.24 ms, p95 7.77 ms) in one run, with a
  separate measurement at 5.43 ms average and repeated runs under background
  load varying upward — so read the 5.66 ms as a measured result, not a
  guaranteed bound. On-screen, scene 1 (`--benchmark --benchmarkFrames 600`)
  measures 9.08 ms average, 8.82 ms median, 11.57 ms p95 (earlier
  ~10.7–12.8 ms). The first-few-hundred-frames group of frames sitting at
  about 16.7 ms remains an open observation to investigate later. All of
  these numbers predate the two frames in flight; for newer ones see
  [Frame overlap and per-draw work](../rendering/metal-backend-plan.md#frame-overlap-and-per-draw-work).
- Precompiled MSL / `MTLBinaryArchive` persistence is not implemented yet; MSL
  is compiled at pipeline creation via `newLibraryWithSource` (runtime Metal
  compiler), so first use of a shader costs compile time.
- GPU timestamp profiling (`--profileGpu`) uses the Metal timestamp backend in
  opt-in `T850_ENABLE_GPU_PROFILING=1` builds (`MTLCommonCounterSetTimestamp`
  pass/kernel samples with `MTLCommandBuffer` whole-frame fallback; see
  [GPU timestamp profiling](../rendering/gpu-timestamp-profiling.md)); the CPU
  profiler works. `--profile` GPU backend returns no GPU samples on Metal.
- DXT textures upload directly as BC1/BC2/BC3 (`BC1_RGBA`/`BC2_RGBA`/
  `BC3_RGBA`) on devices with `supportsBCTextureCompression` (Mac) and are
  CPU-decompressed to RGBA8 only when the device lacks BC (e.g. simulator/
  phone GPUs without BC); visual comparison passes within tolerance. Float
  cube maps are RGBA32F on devices with 32-bit float filtering (Mac) and
  RGBA16F otherwise. The dynamic `CreateFloatTexture`/`UpdateFloatData`
  path is unchanged. Test overrides `T850_METAL_DISABLE_BC=1` and
  `T850_METAL_FORCE_HALF_CUBE=1` force the decompressed / half-cube paths
  for comparison.
- The SSAO channel of `ShadowAccum` differs from MoltenVK by a few levels
  (float depth reconstruction / cross-compiler ULP differences); backbuffer
  difference is within tolerance 8.
- `FD16` render-target depth is created as `Depth32Float` (PSO and attachment
  stay consistent).
- `--benchmarkMatrix` maps D3D11/D3D12 requests to the Vulkan fallback; it
  does not schedule Metal runs.
- T8ditor on Metal was verified for scene load, full UI, hosted GUI and
  `--dump-frame`; interactive editing (mouse/gizmo/docking) has not been
  exercised unattended.
- arm64 Apple Silicon only; x86_64 macOS is not configured. iOS is configured
  as a translator-free Metal target (cross-compiled, bundle-verified; iPhone
  17e Simulator scenes 0, 1 and 4 draw undistorted, and iPhone 17 Simulator
  scenes 0–8 all ran without errors on 31 December 2026 (Metal, self-tests
  included), scene 0 also landscape and rotated while running; no physical
  iPhone or iPad has been tested; see [iOS build and run](ios.md)).
- MoltenVK fallback (`--api vulkan`): before 2026-12-31 scene 8's PBF solver
  did not initialise. MoltenVK's Metal3 argument-buffer MSL names the block
  struct after its first SSBO member, e.g. `struct Positions` + member
  `Positions`, so `vkCreateComputePipelines` failed with result -3 for the
  `CS_FluidSplat`, `CS_FluidResolve` and `CS_FluidClear` pipelines and the
  engine drew the graphics fallback with errors. The shared `RenameTypeNames()`
  pass (`Framework/src/video/SpirvTypeRename.cpp`, also used by the native
  Metal translator) now renames type names to `<name>_t` in a copy of the
  SPIR-V used for module creation when `VK_KHR_portability_subset` is enabled;
  reflection and cached SPIR-V keep their original words, and other Vulkan
  drivers get byte-identical module words. Verified 2026-12-31 on MoltenVK
  1.4.2: scene 8 `--backyard-start water` frame 90 logs 0 `[ERROR]` and renders
  the PBF water (similar to Metal), `backyard8_regression.py --api vulkan`
  passes 9 captures + 2 water-level checks, scenes 0–7 Vulkan dumps are
  unchanged, and `--compute-selftest`, `--fluid-selftest` and
  `--scene 7 --backyard-selftest` pass with `--api vulkan`.
- `Log::GetProcessRAM_MB()` reports `task_info(TASK_VM_INFO).phys_footprint`
  on macOS and iOS (the value iOS memory limits account); Windows keeps
  `WorkingSetSize` and Linux keeps `/proc/self/status` VmRSS.
- The window does not request `SDL_WINDOW_HIGH_PIXEL_DENSITY`; on Retina
  displays the swapchain stays at the requested logical size. A normal macOS
  window is also clamped to the visible screen (requested 1920x1080 renders at
  1710x985 on the reference Mac); use `--offscreen` for exact 1920x1080 or
  3840x2160, which creates a hidden window at the requested pixel size and logs
  a warning if any actual window size differs from the requested one.
- Shader disk-cache artifacts under `Shaders/.t8shadercache` are per driver
  signature and rebuild on first run.

## Cleanup

Generated build products are untracked: `build/macos-*`, `bin/macOS/`,
`Lib/<Config>/macOS/`, `dumps_metal_*`, `dumps_vulkan_*`, `logs/`,
`Shaders/.t8shadercache`. `scripts/macos/SetupMacToolchain.sh` can be re-run
safely; remove `~/.local/opt/{CMake.app,MoltenVK,pkgconf}` and the matching
`~/.local/bin` symlinks to uninstall the user-level toolchain.

## Related documents

- [Native Metal shaders](../rendering/metal-shaders.md)
- [Native Metal backend plan](../rendering/metal-backend-plan.md)
- [iOS build and run](ios.md) — translator-free Metal bundle
- [Steam Deck build and deployment](steam-deck.md) — the shared SDL3/Vulkan path
- [Windows setup, build, and run](../development/windows-build-and-run.md)
- [Runtime configuration](../development/runtime-configuration.md)
- [Shader management](../rendering/shader-management.md)
- [Verification gates](../testing/verification.md)
- [Visual regression](../debug/visual-regression.md)
- [Documentation index](../README.md)
