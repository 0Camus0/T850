---
name: t850-metal-backend
description: "Use when building, running, debugging or changing the T850 native Metal backend on macOS or iOS: --api metal vs --api vulkan, --shaderFlow metal|spirv, MTL_DEBUG_LAYER=1, frames in flight and ring env vars, asynchronous readback delivery, cached-binding invalidation, compute/threadgroup rules, --target ios, or --profileGpu."
argument-hint: "State the platform (macOS or iOS target), backend/shader flow, scene or self-test, frames in flight, and whether the change is rendering, compute, resource lifetime or shader."
---

# T850 Native Metal Backend

Use this for any work on `Framework/{include,src}/video/metal/`,
`FrameworkImGui/src/ImGuiMetalBackend.mm`, `Assets/Shaders/**/*.metal`,
`--api metal` / `--shaderFlow metal|spirv`, or the macOS/iOS Metal runtime.
The Metal backend owns its own frame model, caches and readback timing; do not
apply Vulkan/D3D12 assumptions to it without reading the code.

Owners and documents to read first:

```text
Framework/include/video/metal/, Framework/src/video/metal/
FrameworkImGui/src/ImGuiMetalBackend.mm
documentation/platform/macos.md
documentation/platform/ios.md
documentation/rendering/metal-backend-plan.md
documentation/rendering/metal-shaders.md
```

## 1. Build

macOS Release build (CMake + Ninja, Apple Silicon/arm64 only):

```bash
cd T850
cmake -S . -B build/perf-metal -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DT850_ENABLE_GPU_PROFILING=OFF
cmake --build build/perf-metal --target DayScene T8ditor -j 4
```

Use a build directory name that identifies the work; do not reuse the Windows
or Deck build directories. Outputs are in `T850/bin/macOS/Release/` and are
staged with `config.json` and asset links. Run binaries from that directory.

For `--profileGpu`, configure a separate build with
`-DT850_ENABLE_GPU_PROFILING=ON` (default OFF); `--profileGpu` requires it and
the Metal strategy is `MetalGpuTimestampBackend` (`MTLCommonCounterSetTimestamp`
with `MTLCommandBuffer` whole-frame fallback). See
`documentation/rendering/gpu-timestamp-profiling.md`. Profiling-ON and
profiling-OFF binaries are different builds; do not mix them.

Native-only build (no glslang/SPIRV-Cross translator; always on for iOS):

```bash
cmake -S . -B build/macos-native-only -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DT850_METAL_NATIVE_ONLY=ON -DT850_BUILD_EDITOR=OFF
cmake --build build/macos-native-only --target DayScene -j 4
```

It writes to `bin/macOS-NativeOnly/Release`; `--shaderFlow spirv` is rejected.

## 2. Run Rules

GPU programs (DayScene, T8ditor, and validation scripts that drive them) go
through the crash-safe wrapper `T850/scripts/macos/run-safe.sh <seconds>
<program> [args...]`, which takes the GPU lock; from the output directory the
repository-relative form is `../../../scripts/macos/run-safe.sh`. Self-compiled
programs that do not use the GPU (`hlsl2spv`, parsers, unit checks, in any
folder) use `T850_LOCKED=1 T850/scripts/macos/run-safe.sh <seconds> <program>
...`: this skips the GPU queue while still loading the crash helper. Compilers,
Python, CMake, git and Apple tools start normally without `run-safe.sh`.
Environment variables go in front of the wrapper. Always pass `--unattended`
and an explicit `--scene` (or `--sceneFile`) to DayScene; small Objective-C
check programs also wrap `main` in `@try/@catch` and print the exception so an
uncaught `NSException` never opens a dialog:

```bash
cd T850/bin/macOS/Release
# once: build the crash helper dylibs into T850/build/metal-port/
../../../scripts/macos/BuildCrashStack.sh
MTL_DEBUG_LAYER=1 ../../../scripts/macos/run-safe.sh 120 ./DayScene \
  --api metal --scene 1 --width 1280 --height 720 \
  --dump-frame 120 --regressionFixedDt 0.0166666667 --unattended --logLevel info
```

- `run-safe.sh` sets `DYLD_INSERT_LIBRARIES` directly in the child immediately
  before it execs the program (and ignores the caller's value), because macOS
  strips `DYLD_*` when it starts its own tools (`timeout`, `perl`, `bash`, `sh`,
  `env`, `lockf`). Never use the old `DYLD_INSERT_LIBRARIES=... timeout -k 10
  120 ./DayScene ...` form: the helper never loads through `timeout`. Direct
  `DYLD_INSERT_LIBRARIES=<abs>/build/metal-port/crashstack-macos.dylib ./DayScene`
  works only when the program is started directly with no intervening tool.
- `run-safe.sh` takes the GPU lock itself (`lockf -k -t 1800
  /private/tmp/t850-gpu.lock`) and applies the time limit (exit 124), so do
  **not** wrap it in another `lockf` or `timeout`. Set `T850_LOCKED=1` when the
  process is already inside that GPU lock, or before `run-safe.sh` for a
  non-GPU self-compiled program (skips the GPU queue, keeps the crash helper).
  Do not run GPU work while someone measures performance.
- By default it exports `SDL_MAC_BACKGROUND_APP=1` and
  `SDL_WINDOW_ACTIVATE_WHEN_SHOWN=0` so test runs stay out of the Dock and
  foreground; set `T850_FOREGROUND=1` before the wrapper to launch a normal
  foreground app (use it when testing the engine's own `--unattended` hints).
- It also checks the program's linked libraries first (exit 67), exports
  `ASAN_OPTIONS`/`UBSAN_OPTIONS` with `detect_container_overflow=0` and
  `exitcode=77` (address/UB sanitizer builds end with 77 instead of aborting),
  and exits 99 when macOS still wrote a crash report for the program. Exit
  codes: 64 usage, 65 missing helper (run `BuildCrashStack.sh`), 66 not a
  program, 67 missing library, 124 time limit, 77 ASan/UBSan build ended, 99
  crash report written (stop and tell the lead). A crash prints
  `[CRASH] call stack:` and exits 128+signal (for example 134 for SIGABRT).
- Crash helper: source `T850/scripts/macos/crashstack.c`; build both variant
  dylibs into ignored `T850/build/metal-port/` with
  `T850/scripts/macos/BuildCrashStack.sh` (works from any directory), or from
  `T850/` with:
  ```bash
  mkdir -p build/metal-port
  clang -dynamiclib -mmacosx-version-min=14.0 \
    -o build/metal-port/crashstack-macos.dylib scripts/macos/crashstack.c
  xcrun --sdk iphonesimulator clang -dynamiclib \
    -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    -mios-simulator-version-min=17.0 \
    -o build/metal-port/crashstack-iossim.dylib scripts/macos/crashstack.c
  ```
  `run-safe.sh` loads `T850/build/metal-port/crashstack-macos.dylib` for every
  macOS run (exit 65 if missing; the message names `BuildCrashStack.sh`). The
  Simulator dylib is loaded with
  `SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=<abs>/T850/build/metal-port/crashstack-iossim.dylib`
  when launching through `xcrun simctl` (`scripts/ios/SmokeTestIOS.sh`
  auto-detects it). See `t850-crash-debugging`.
- `MTL_DEBUG_LAYER=1` enables Metal API validation; read its output before
  trusting a silent exit. Zero `[ERROR]` lines and an exit code of 0 are both
  required.
- **Check the real size before quoting any timing or resolution.** Read
  `[LinuxFramework] Metal runtime ready (WxH)` from the run log (logged before
  `CreateAssets`, so even `--dump-frame` runs have it), plus
  `[Metal] Driver initialized: device='...' (WxH)` and, for offscreen render
  targets, `[Offscreen] Created ... (WxH)`. Do not trust the requested
  `--width/--height` alone: a normal macOS window is clamped to the visible
  screen (for example requested 1920x1080 renders at 1710x985 and logs
  `[LinuxFramework] WARNING: requested window 1920x1080, got 1710x985`). On
  macOS `--offscreen` now creates a hidden window (`SDL_WINDOW_HIDDEN`, logged
  as `hidden=1`) at the exact requested pixel size, with no mismatch warning;
  use it for 1920x1080/3840x2160 captures and timings. The per-scene
  frame-overlap timing table in `metal-backend-plan.md` was measured at
  1710x985 (requested 1920x1080), not at 1920x1080.
- Run T8ditor the same way (`../../../scripts/macos/run-safe.sh 120 ./T8ditor
  --api metal --sceneFile Scenes/DayScene.t8scene --dump-frame 30 --unattended`).
  Add `--offscreen` to T8ditor (or DayScene) to get a hidden window at the exact
  requested size on macOS; verify the logged size as above.
- Remove generated `dumps_*`, `logs/`, `Shaders/.t8shadercache` from the
  source tree after runs unless they are evidence being kept.

### Backend and shader flow

- `--api metal` is the native Metal backend and the macOS default; `--api vulkan`
  selects MoltenVK (fallback/reference, reproduces through the Vulkan driver).
  Scene 8 PBF works on both since 2026-12-31: Vulkan shader module creation
  uses the shared SPIR-V type-name rename (`Framework/src/video/SpirvTypeRename.cpp`)
  when `VK_KHR_portability_subset` is enabled, so MoltenVK scene 8 frame 90 logs
  0 `[ERROR]` and `backyard8_regression.py --api vulkan` passes.
- `--shaderFlow auto` (default) loads the native `.metal` twin for the active
  target and falls back per shader to HLSL -> SPIR-V -> MSL.
- `--shaderFlow metal` is strict native MSL (0 `source=translated` expected);
  `--shaderFlow spirv` is strict translation (0 `source=native` expected). Both
  flows must be gated for shader changes; compare dumps with
  `scripts/compare_dumps.py`.
- iOS is translator-free: `--shaderFlow` is `auto` or `metal` only.
- `--target ios` on macOS selects the 32-byte GBuffer layout and
  `Shaders/targets/ios/` shaders; `--target macos` is the default. The target
  limit check and texture policy are logged at startup.
- `--profileGpu` requires the profiling-ON build; see
  `t850-profiling` and `gpu-timestamp-profiling.md` for the measurement rules.

### iOS simulator/device build

From `T850/` with Xcode iOS SDKs installed:

```bash
cmake -S . -B build/ios-simulator-release -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_SYSROOT=iphonesimulator \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DT850_BUILD_EDITOR=OFF
cmake --build build/ios-simulator-release --target DayScene -j 4
```

Simulator runs use `xcrun simctl launch --console --terminate-running-process
<udid> com.t850.dayscene --api metal --unattended --scene N ...`; pass
environment variables with `SIMCTL_CHILD_<NAME>`. The simulator is not a
device; record both separately. See `documentation/platform/ios.md`.

## 3. Metal Runtime Invariants

### Frames in flight and rings

- Default **2** frames in flight; `T850_METAL_FRAMES=1|2|3` overrides at driver
  start (values outside 1..3 are ignored). Startup logs
  `Frames in flight=N, per-slot rings const=... arg=...`. D3D12 and Vulkan follow
  the same default and style with `T850_D3D12_FRAMES=1|2|3` and
  `T850_VULKAN_FRAMES=1|2|3` (bad values log an error; out-of-range values clamp
  to 1..3); their three swapchain images stay. Vulkan default 2 puts scene 7's ball
  water level one frame earlier than `=3`/pre-change (like Metal; 6 % pixels,
  0.09 % >8/255): use `T850_VULKAN_FRAMES=3` for byte-identical scene 7 pictures.
- Each `FrameSlot` owns a **16 MiB constant ring** and a **4 MiB argument ring**,
  plus its transient and retired buffers. `WaitForFrameSlot()` (called by the
  framework before input and by `BeginFrame`, once per frame) waits only the slot
  it reuses (`WaitSlotCompletion`); a ring write outside a frame targets the next
  slot's ring (`EnsureRingSlotWritable`). Its wait is telemetry scope
  `gpu.frame_slot_wait`.
- `T850_METAL_LOG_RINGS=1` logs the largest ring use (`[Metal][RingPeak]`) every
  30 frames at `info`; a `Ring overflow` means the dummy slice is bound instead
  of stale data. Measure peaks before shrinking either ring.
- `MetalDriver::CommandBufferSerial()` advances for every new recording
  command buffer (including mid-frame flushes); `CompletedCommandBufferSerial()`
  only records that a command buffer was waited (including mid-frame flushes)
  and is **not** the readback delivery gate.
- `DestroyDriver()` (`FlushGPUResources`, `ReleaseMetalComputeState`,
  `DestroyShaders`) releases pending readback `MTLBuffer`s after the GPU is idle;
  a clean quit logs `ImGuiSystem Shutdown complete` before `Driver destroyed`.
  A quit during loading cancels promptly, runs `DestroyAssets()` and shuts ImGui
  down before the driver.

### Asynchronous compute readback (strict rule)

An asynchronous compute readback ticket is delivered **when its frame slot is
reused, never earlier and never by waiting**:

- `RequestComputeReadback` records the requesting frame slot
  (`CurrentFrameSlotIndex()`) and its wait/reuse generation
  (`FrameSlotWaitSerial(slot)`).
- `WaitSlotCompletion` advances that slot's generation only when the slot is
  retired by `BeginFrame`, `WaitAllSlots` or `EnsureRingSlotWritable`.
- `CommitCurrentCommandBufferAndWait` (mid-frame blocking `ReadComputeBuffer`,
  `CorrectVolumeFraction`, flushes), `SaveRTToFile` flushes and between-frame
  polls do **not** advance it. `ConsumeComputeReadback` returns false until the
  generation advances (or reports a command-buffer error status).
- Result: for a fixed readback schedule and log level the ticket arrives exactly
  `framesInFlight` frames later; seeded scene 7 is repeatable, and its picture
  depends on the frame count. Never fix a scene test by waiting in `Consume`.

### Resource lifetime and address caches

The draw path caches pointer addresses: pipeline (`encoderState.pipeline`),
depth state, bound vertex buffer, stage argument blocks, and argument-block
contents (textures/samplers/ring offsets) tagged with `bindingEpoch`. Therefore:

- Before releasing a GPU resource a draw may have bound (texture, sampler,
  render target, vertex or index buffer), call `InvalidateCachedBindings()` or
  clear the matching pending/cached pointer. `MetalVertexBuffer`/
  `MetalIndexBuffer::release()` clear `pendingVB`/`pendingIB` and invalidate;
  `MetalTexture::DestroySamplers`, texture replacement, `MetalRT::DestroyAPIRT`
  and `MetalComputeTexture3D::~` invalidate before freeing.
- `OnShaderDestroying` clears `encoderState.pipeline` like `ClearPipelineCache`;
  a destroyed PSO address must not be skipped by `DrawIndexed`.
- New render encoders and `CurrentRenderEncoder` (ImGui overlays) invalidate the
  full encoder state; compute -> render transitions reopen the pass with load
  and reapply state.
- Constants are copied to the slot's ring; `MetalConstantBuffer::Set` reuses a
  slice only within one `bindingEpoch`, and `UpdateFromBuffer`/
  `UpdateFromSystemCopy` start a new epoch. Argument blocks are re-encoded when
  any member value or the epoch changes.
- `MetalShader::DestroyAPIShader` clears `m_argCache` and the per-instance
  sampler-fallback bitmask; the bitmask is per shader instance/stage and covers
  sampler registers 0..31 (the legal register range).

### Compute and shader conventions

- HLSL is the source of truth; every engine shader has a hand-written `.metal`
  twin (90 shared + 4 target-specific `FS_Mesh`/`FS_Quad`). Runtime argument
  binding uses one Metal 3 argument buffer per stage with `[[id(i)]]` order from
  the emitted `T850Args`; `--shaderFlow metal` must find the twin.
- Compute kernels declare `// T850-THREADGROUP: x y z` in the raw `.metal`
  source; the driver parses it. Member suffixes use `compute_kernels.json`
  `binding_index`, not HLSL registers.
- Native graphics samplers bind by HLSL register `sN` (`Set`/`SetSampler`
  mirror D3D11/D3D12); unbound samplers fall back to the paired texture sampler
  then nearest, logging once per shader instance, stage and register. The
  translated `spirv` path keeps paired-texture bindings.
- MSL is compiled at pipeline creation (`newLibraryWithSource`); there is no
  precompiled `.metallib`/`MTLBinaryArchive` cache yet.

## 4. Checks and Gates

Run the smallest gate first, then the matching full gate:

| Change | Gate |
|---|---|
| Driver frame/cache/readback | `--game-selftest --api metal --shaderFlow metal` (78 PASS), `--compute-selftest --api metal`, `--fluid-selftest --api metal`, scenes 0/1/7 (`--dump-frame 90`, `MTL_DEBUG_LAYER=1`), `T850_METAL_FRAMES=1/2/3` repeat |
| Native shader `.metal` | `--shaderFlow metal` and `--shaderFlow spirv` on affected scenes; `python3 scripts/validation/check_shader_limits.py`; `python3 scripts/validation/check_sampler_registers.py` |
| Compute kernel / twins | `python3 scripts/validation/check_gl_twins.py`; `python3 scripts/validation/check_fluid_constants.py`; compute selftest; affected scene |
| Scene 7 water | `--scene 7 --backyard-selftest --api metal`; seeded repeatability (`--backyard-spawn-seed 1`); compare across `T850_METAL_FRAMES` |
| Scene 8 water | `--scene 8 --backyard-no-hud --backyard-start water --postProcessMode compute`; `python3 scripts/validation/backyard8_regression.py --api metal` |
| T8ditor | `--api metal --sceneFile Scenes/DayScene.t8scene --dump-frame 30 --unattended`, 0 `[ERROR]` |
| iOS target | `--target ios` on macOS (scene 1 metal), or the iOS simulator/device build above |
| Pre-commit | `python3 .github/skills/t850-change-self-check/scripts/check_change.py --base <base>` and `git diff --check` |

Report packed-offset, blank-dump and validation-layer evidence separately from
exit codes. State which platforms were not run (Windows/ARM64, Steam Deck,
physical iOS device, interactive resize/suspend) rather than implying coverage.

Related skills:

- `t850-build-run`
- `t850-gpu-resource-lifetime`
- `t850-crash-debugging`
- `t850-visual-regression`
- `t850-compute-kernel`
- `t850-profiling`
- `t850-error-triage`
- `t850-windows-remote-host`
