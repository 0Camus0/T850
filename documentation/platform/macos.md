# macOS Build and Run (Native Metal, MoltenVK fallback)

Status: verified 2026-12-29 on macOS 27.3.1 arm64 (Apple M5, AppleClang 21,
CMake 4.5.2, vcpkg pinned submodule, Vulkan Loader 1.4.341, MoltenVK 1.4.2,
SPIRV-Cross 1.4.341); re-verified 2026-12-30 (`native_gate.sh` PASS) after the
translator-free (`T850_METAL_NATIVE_ONLY`) and iOS build wiring landed (see
[iOS build and run](ios.md)).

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
  SDL3/Vulkan `LinuxFramework` path with Steam Deck. Scenes 0–7 and the
  self-tests pass; scene 8's PBF solver does not initialise on MoltenVK (see
  Known limitations), so use the native Metal backend for scene 8.

Platform detection is `OS_MAC` in `Framework/Config.h` (defined for
`__APPLE__ && __MACH__`); it selects `USING_VULKAN_ONLY` (the Vulkan-only build
layout that also compiles the Metal backend), the SDL window manager and
`LinuxFramework` (the shared SDL3 runtime loop).

## Native Metal backend (2026-12-29)

| File | Role |
|---|---|
| `Framework/include/video/metal/MetalDriver.h`, `Framework/src/video/metal/MetalDriver.mm` | `MetalDriver : BaseDriver`: device/queue/CAMetalLayer swapchain, frame command buffer, render passes per RT, buffers, textures/samplers, PSO cache, blend/depth/cull/topology mapping, argument-buffer encoding per draw, screenshots/readback, resize/flush |
| `Framework/include/video/metal/MetalShaderTranslator.h`, `Framework/src/video/metal/MetalShaderTranslator.mm` | HLSL → SPIR-V (glslang HLSL frontend, same configuration as `VulkanShader.cpp`/`VulkanCompute.cpp`) → MSL (`spirv_cross::CompilerMSL`, MSL 3.0, `argument_buffers`, Tier2); type-name rename pass (`OpType*` `OpName` gets `_t`) so SPIRV-Cross's struct/member name reuse no longer produces invalid MSL; parses the emitted `spvDescriptorSetBuffer0` into `ArgMember` tables |
| `Framework/include/video/metal/MetalCompute.h`, `Framework/src/video/metal/MetalCompute.mm` | compute pipelines, structured buffers, 2D/3D storage textures, dispatch, synchronous readback and async readback tickets |
| `FrameworkImGui/src/ImGuiMetalBackend.mm` | `ImGuiRendererBackend` for Metal (SDL3 + `imgui_impl_metal`; `MTLTexture` as `ImTextureID`) |
| `Assets/Shaders/*.metal` (75 files) | Hand-written native MSL twins of every engine shader (graphics + compute), compiled directly by the Metal backend; conventions in [native Metal shaders](../rendering/metal-shaders.md) |

Key conventions:

- Bindings use one Metal 3 argument buffer per stage (`spvDescriptorSetBuffer0`
  at `[[buffer(0)]]`). `ArgMember::id` (the `[[id(n)]]`) is assigned
  sequentially by SPIRV-Cross and is **not** the Vulkan binding; argument
  encoders are built from the member table with `index = id`, while engine
  slots map through `binding` (textures/samplers 0–31, UBOs 32 + slot).
- Samplers pair with their texture member (`pairedTexture`); UBO pointers point
  into a per-frame 256-byte-aligned constant ring; unbound textures fall back to
  a 1x1 white 2D / black cube dummy (NEAREST/CLAMP), matching Vulkan.
- Depth compare is `GreaterEqual` with depth cleared to 0.0; the depth
  attachment stays bound for all depth states, matching `VulkanDriver`.
- R8 single-channel textures use a Metal swizzle `(r,r,r,r)` to match Vulkan's
  R8_UNORM view swizzle; DXT textures are CPU-decompressed to RGBA8.
- `CAMetalLayer.displaySyncEnabled = NO` (mirrors the Vulkan backend's
  `IMMEDIATE` present preference). The driver keeps one frame in flight.

Verified on the native Metal backend (Release, Apple M5, 2026-12-29):

- Scenes 0–8 (`--dump-frame`, 0 `[ERROR]` lines): scene 1 backbuffer 0.00–0.05%
  different from the Vulkan baseline at tolerance 8, scene 7 ~0.4–0.5% (same
  outlier population as Vulkan-vs-itself), scene 8 renders the PBF water
  (`RT_Dump_FluidParticles` non-black; MoltenVK baseline is black).
- `scripts/validation/backyard8_regression.py --api metal`: PASS — 9/9 captures
  (pixel diff 0.000%–0.874% vs the D3D12 references) and both water-level
  checks (lake −0.0434 m, water −0.1683 m) pass.
- `--game-selftest`: 78 PASS, exit 0. `--compute-selftest --api metal`: PASS
  (arithmetic, storage images, 3D storage textures, particle depth, sampler
  lifetime). `--fluid-selftest --api metal`: PASS. `--scene 7
  --backyard-selftest --api metal`: 13 gates, `PASS: api=metal`.
- `MTL_DEBUG_LAYER=1` scene 0/1 and T8ditor runs: no validation assertions.
- T8ditor `--api metal --sceneFile Scenes/DayScene.t8scene --dump-frame 30`:
  exit 0, full editor UI over the Metal scene.
- Native shader flow (`--shaderFlow`, 2026-12-29): `native_check audit-all`
  363 passed / 0 failed / 0 missing (all 75 `.metal` files vs the translator and
  `compute_kernels.json` across 286 recorded graphics permutations, base/extra
  mesh/quad families and every compute kernel). Strict `--shaderFlow metal`
  (100% native, 0 `source=translated`): scenes 0–8 rc 0 with 0 `[ERROR]`,
  scene 1 backbuffer 0.00% (max 8) vs the Vulkan baseline, scene 7 0.50%, scene 8
  51.10%; strict-metal vs strict-`spirv` scene 1 dumps match (0.00%, max ≤2);
  `--game-selftest` 78 PASS, `--compute-selftest` PASS, `--fluid-selftest` PASS,
  scene 7 `--backyard-selftest` PASS, `backyard8_regression.py --shader-flow metal`
  PASS (9/9 captures + lake −0.0434 m / water −0.1687 m), T8ditor
  `--shaderFlow metal --dump-frame 30` rc 0 with 90 native / 0 translated
  shaders; `MTL_DEBUG_LAYER=1` clean; benchmark 1280×720 600 f avg 10.60 ms
  (94 fps), same as the translated path.
- `--benchmark --benchmarkFrames 600 --width 1280 --height 720`: 600 samples,
  exit 0, ~10.7–12.8 ms average (78–93 fps; single frame in flight, see Known
  limitations). Scene 0 interactive ~104–119 fps.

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
88/112/121 native shaders; diffs 0.00% / 0.48–0.50% / 51.5–51.9% vs the Vulkan
baselines); `--shaderFlow spirv` exits 1 with
`Metal shader flow 'spirv' requires the SPIR-V translator, which is not
compiled into this native-only (T850_METAL_NATIVE_ONLY) build; use auto or
metal` (for any `api`, including `--config config.json`, which requests
`vulkan`).

## Roots and prerequisites

- Host: arm64 macOS (Apple Silicon). The CMake platform branch accepts `arm64` only.
- Xcode Command Line Tools (provides AppleClang, SDK, `/usr/bin/git` and `python3`):
  `xcode-select --install`, then agree to the license once:
  `sudo xcodebuild -license accept`.
- User-level toolchain (`~/.local/opt`, symlinks in `~/.local/bin`):
  CMake, Ninja, pkgconf and MoltenVK (dylib + `MoltenVK_icd.json`). No Homebrew
  and no sudo are needed:

  ```bash
  cd T850
  ./scripts/macos/SetupMacToolchain.sh
  ```

  The script also initialises the pinned `Librerias/vcpkg` submodule and
  bootstraps vcpkg. `~/.local/bin` must be on `PATH`.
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

```bash
cd bin/macOS/Release

# Scene 0 (Sandbox, DamagedHelmet) — bounded manual smoke (Metal)
./DayScene --api metal --scene 0 --width 640 --height 360 --unattended --logLevel info

# Scene 1 (DayScene, Sponza) deterministic frame dump -> dumps_metal_f120_*/
./DayScene --api metal --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Same scene with strict native MSL (--shaderFlow metal) or strict translation (spirv)
./DayScene --api metal --shaderFlow metal --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
./DayScene --api metal --shaderFlow spirv --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info

# Gameplay/terrain/navigation self-tests (expected: 78 PASS, exit 0)
./DayScene --game-selftest

# Compute self-test (SSBO arithmetic, storage images, 3D storage textures)
./DayScene --compute-selftest --api metal --unattended

# Backyard water self-test (scene 7, 13 gates)
./DayScene --scene 7 --backyard-selftest --api metal --unattended --logLevel info

# Scene 8 (PBF particle fluid) capture
./DayScene --unattended --api metal --scene 8 --backyard-no-hud --backyard-start water \
  --width 960 --height 540 --regressionFixedDt 0.0166667 --postProcessMode compute \
  --dump-frame 90 --logLevel info

# Scene 8 regression (9 captures + 2 water-level checks vs D3D12 references)
python3 scripts/validation/backyard8_regression.py --api metal \
  --day-scene bin/macOS/Release/DayScene

# DayScene benchmark, 600 measured frames at 1280x720
./DayScene --api metal --scene 1 --benchmark --benchmarkFrames 600 \
  --benchmarkOutput benchmark_macos.json --width 1280 --height 720 \
  --unattended --logLevel info

# Vulkan/MoltenVK fallback
export VK_DRIVER_FILES="$HOME/.local/opt/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json"
./DayScene --api vulkan --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
```

`--benchmarkMatrix` still schedules D3D11/D3D12 runs; on macOS those requests
map to the Vulkan fallback, not Metal.

## Inputs and options

All DayScene flags are unchanged; see
[runtime configuration](../development/runtime-configuration.md). Useful
macOS-specific environment variables and switches:

| Variable / switch | Purpose |
|---|---|
| `--api metal` / `--api vulkan` | Native Metal (default) or MoltenVK fallback. |
| `--shaderFlow auto` / `metal` / `spirv` | Metal shader source flow: native `.metal` first with translator fallback (default), strict native MSL, or strict HLSL→SPIR-V→MSL translation. T8ditor accepts the same flag. |
| `VK_DRIVER_FILES` (or `VK_ICD_FILENAMES`) | Only for `--api vulkan`: points the Vulkan Loader at `MoltenVK_icd.json`. |
| `MTL_DEBUG_LAYER=1` | Metal API validation for native Metal runs. |
| `T850_METAL_DUMP_ARGS=1` | Log the translated argument-buffer tables (`ArgMember` lists) per shader. |
| `VK_LOADER_DEBUG=error,warn` | Loader diagnostics when no Vulkan device is found on the fallback path. |
| `MVK_CONFIG_LOG_LEVEL=1` | Quieter MoltenVK startup banner (`[mvk-info]` extension list). |

## Outputs and success criteria

- Scene 1 frame dump: one `dumps_metal_f120_<timestamp>/` (or
  `dumps_vulkan_...` for the fallback) directory with 18 `RT_Dump_*.ppm` files.
  The Metal backbuffer matches the Vulkan baseline at tolerance 8 (0.00–0.05%
  changed pixels; only the SSAO channel of `ShadowAccum` differs slightly).
- Scene 7 dump: 7 RTs; backbuffer within ~0.5% of the Vulkan baseline.
- Scene 8 dump: 7 RTs; `RT_Dump_FluidParticles` is non-black on Metal
  (mean ~44), the backbuffer shows the pool water surface; the MoltenVK
  fallback leaves particles/water black. (`RT_Dump_WaterDepth` in scene 8 is
  the Deferred depth attachment and is black on both APIs; the screen-space
  water uses `FluidParticles`/depth buffers.)
- `--game-selftest`: 78 `PASS` lines and exit 0.
- `--compute-selftest --api metal`: `[ComputeSelfTest] PASS` and exit 0.
- `--fluid-selftest --api metal`: `[FluidSelfTest] PASS`, exit 0.
- `--scene 7 --backyard-selftest`: `[BackyardSelfTest] PASS: api=metal`
  (13 gates; ~2–4 minutes as each step does GPU readbacks).
- `backyard8_regression.py --api metal`: `RESULT: PASS` — all 9 captures plus
  both level checks (lake −0.0434 m, water −0.1683 m).
- `--benchmark`: JSON with 600 frame samples, exit 0. Native Metal measures
  ~10.7–12.8 ms average (78–93 fps) at 1280x720; the Vulkan/MoltenVK fallback
  measures 5.9–8.2 ms (122–168 fps) because it overlaps 3 frames in flight.
- T8ditor: loads `Scenes/DayScene.t8scene` on Metal (default) or Vulkan,
  renders the full editor UI, dumps 10 RTs at `--dump-frame 30`, and exits 0.

## Stop conditions and failure classification

| Symptom | Classification/action |
|---|---|
| `[Metal] ... vkCreateInstance`-style startup failure | Native Metal: check `MTL_DEBUG_LAYER=1` output; the device/layer log line is `[Metal] Driver initialized: device='...' layer=CAMetalLayer ...`. |
| `[Metal] Shader ... translation failed` / `newLibraryWithSource failed` | HLSL→SPIR-V or SPIR-V→MSL problem; the translator logs the glslang/SPIRV-Cross/Metal compiler text. Try `T850_METAL_DUMP_ARGS=1` and see `MetalShaderTranslator.mm`. |
| `vkCreateInstance failed` / no Vulkan device (fallback) | ICD not found: check `VK_DRIVER_FILES` points at `MoltenVK_icd.json` beside `libMoltenVK.dylib`. |
| `SDL_Vulkan_CreateSurface failed` (fallback) | MoltenVK library not loadable by SDL3; verify `libMoltenVK.dylib` sits next to the ICD json. |
| `cmake: command not found` | `~/.local/bin` missing from `PATH`; run `SetupMacToolchain.sh`. |
| `xcrun: error: invalid active developer path` or Xcode license message | License not agreed / no Command Line Tools: `sudo xcodebuild -license accept`. |
| Scene 8 PBF solver fails / black water on `--api vulkan` | Known MoltenVK argument-buffer MSL naming collision; use `--api metal` (default). |
| `--benchmarkNoPresent` without `--profileGpu` appears to hang | Shared DayScene quirk on every platform: the offscreen no-present fast path waits for the exit path; bound it with a timeout or combine with `--profileGpu`. |

## Known limitations

- Native Metal keeps one frame in flight and waits for the previous command
  buffer at `BeginFrame`; that is why the benchmark average is below the
  MoltenVK 3-frames-in-flight number. Overlapping 2–3 frames is future work.
- Precompiled MSL / `MTLBinaryArchive` persistence is not implemented yet; MSL
  is compiled at pipeline creation via `newLibraryWithSource` (runtime Metal
  compiler), so first use of a shader costs compile time.
- GPU timestamp profiling (`--profileGpu`) has no Metal backend yet; the CPU
  profiler works. `--profile` GPU backend returns no GPU samples on Metal.
- DXT textures are CPU-decompressed to RGBA8 (Vulkan uses BC formats on some
  paths); visual comparison passes within tolerance.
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
  as a translator-free Metal target (cross-compiled and bundle-verified; see
  [iOS build and run](ios.md)).
- MoltenVK fallback (`--api vulkan`): scene 8's PBF solver does not initialise
  (MoltenVK's Metal3 argument-buffer MSL names the block struct after its first
  SSBO member, e.g. `struct Positions` + member `Positions`, so
  `vkCreateComputePipelines` fails for the PBF/fluid kernels); scene 7 is the
  working water path on the fallback. The native Metal translator fixes the
  naming with its type-name rename pass.
- `GetProcessRAM_MB()` in `Log.cpp` still reads Linux `/proc/self/status`, so
  macOS log lines show `[0MB]`.
- The window does not request `SDL_WINDOW_HIGH_PIXEL_DENSITY`; on Retina
  displays the swapchain stays at the requested logical size.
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
