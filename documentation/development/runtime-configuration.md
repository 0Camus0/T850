# Runtime Configuration and CLI

Status: verified against `Config.h`, `ConfigRuntime.h/.cpp`, `DayScene/App.cpp`, and `Launcher.ps1` on 2026-09-14; Apple platform defaults, `--target`, `--shaderFlow`, scene 8 options and hidden test hooks checked against the source on 2026-12-31.

2026-09-22: `--shaderFlow auto` uses DXC/DXIL for native D3D12;
`--shaderFlow legacyHLSL` explicitly selects the previous D3DCompile/FXC/DXBC
path. WebGPU retains `auto|wgsl|spirv` source-flow selection.

2026-12-29: the Metal backend has its own `auto|metal|spirv` source-flow selection
(`--shaderFlow`, `metalShaderFlow`): `auto` prefers the native `Assets/Shaders/*.metal`
shaders and falls back to the HLSL -> SPIR-V -> MSL translator per shader; `metal` is
strict native; `spirv` is strict translation. See
[native Metal shaders](../rendering/metal-shaders.md).

## Configuration Precedence

DayScene starts from a fresh `Config` object every process. The effective order is:

1. hardcoded defaults from `Framework/include/core/Config.h`;
2. JSON loaded only when `--config <path>` is present;
3. nested JSON sections override same-purpose root JSON fields;
4. command-line arguments override JSON;
5. `ValidateConfig()` normalizes aliases, clamps invalid values, and disables inconsistent combinations.

On desktop platforms `config.json` is not loaded automatically. The launcher reads/writes it as launcher state but launches DayScene with explicit CLI arguments. To use the file manually:

```powershell
.\DayScene.exe --config config.json --api d3d12 --width 1920 --height 1080
```

Unknown JSON keys are rejected with a source-position diagnostic. Use documented field names and treat a failed config load as an authoring error. Two exceptions keep the checked-in launcher `config.json` loadable: a leading UTF-8 BOM is skipped, and the launcher-state keys (`targetPlatform`, `architecture`, `configuration`, `androidDeviceSerial`, `webBrowser`) are accepted and ignored by the runtime. On iOS the `config.json` bundled in `DayScene.app` (from `T850/cmake/ios/config.json`) is loaded automatically when `--config` is absent, and CLI arguments work there too, overriding it; see [iOS build and run](../platform/ios.md).

## Hardcoded Defaults

| Field | Default |
|---|---|
| API | `d3d11` on Windows; `metal` on Apple hosts (macOS and iOS); `webgpu` on Emscripten. Android and Linux/Steam Deck force Vulkan in their framework entry points. `--compute-selftest` defaults to `d3d12` on Windows, `vulkan` on Linux/macOS, `metal` on iOS/native-only builds unless `--api` is explicit. |
| Shader flow | `auto` (DXC for native D3D12; WGSL first with HLSL/SPIR-V fallback for WebGPU; native `.metal` first with HLSL/SPIR-V translator fallback for Metal) |
| Window | 1280x720, windowed |
| Scene | 0 (Sandbox) |
| Model | `Models/DamagedHelmet.glb` |
| Log level | 3 (`verbose`) |
| Culling | `full` |
| Post-process mode | `raster` |
| Profile frames | 300 |
| CPU-only profiler | false; `--profileCpuOnly` enables it with bounded profile exit |
| Captured-frame upload warning budget | 64 MB; `--telemetryUploadBudgetMB`, zero disables bytes threshold |
| Telemetry frequency | 60 frames |
| Telemetry output | `logs/perf_telemetry.json` |
| Benchmark/regression fixed delta | disabled (`0`) |

## Profiling Controls

Root JSON `profileCpuOnly` (also under `devTools`) selects CPU-only timing without
GPU queries. `telemetryUploadBudgetMB` is a root JSON field. `--benchmarkPaired`
enables the D3D12/WebGPU matrix subset at the requested resolution in submit-only
mode. Use [MeasureProfiling.ps1](../../T850/scripts/MeasureProfiling.ps1) for
finite alternating runs; its report distinguishes workload mismatch from a
timing conclusion. MSBuild `/p:T850EnableProfiling=0` and CMake
`-DT850_ENABLE_PROFILING=OFF` compile instrumentation out.

## Fluid Pressure Solver Selector

`T850_FLUID_PRESSURE_SOLVER` selects the scene 7 water pressure solve at solver creation:
`packed` (the default; also used for empty, unset or unknown values, the latter with an INFO
log) runs `CS_FluidPressureSetup3D`, `CS_FluidPressureSweep3D` and `CS_FluidPressureStore3D`
when the device can bind their storage resources; `legacy` forces the original
`CS_FluidPressure3D` ping-pong kernel. A device whose limits reject the packed bindings or
thread groups (4x4x4 Setup/Store, 64x2x2 Sweep), or whose packed resources fail to create,
falls back to the legacy kernel automatically. The
startup line `[Fluid] Pressure solver on <api>: packed (...)` or
`legacy (CS_FluidPressure3D)` records the chosen path. This is a process-start measuring
switch, not a scene setting.

## Frame queue depth (`T850_*_FRAMES`)

Frame-bound backends queue **2** frames by default and keep three swapchain
images on D3D12/Vulkan; only the queued-frame count changes:

| Variable | Backend | Values |
|---|---|---|
| `T850_METAL_FRAMES` | Metal | `1\|2\|3`, default 2; values outside 1..3 are ignored (unchanged behaviour) |
| `T850_VULKAN_FRAMES` | Vulkan (including MoltenVK) | `1\|2\|3`, default 2; non-numeric values log an error and use 2, out-of-range values clamp to 1..3 and log an error |
| `T850_D3D12_FRAMES` | D3D12 | `1\|2\|3`, default 2; non-numeric values log an error and use 2, out-of-range values clamp to 1..3 and log an error |

`BaseDriver::WaitForFrameSlot()` (called before `ProcessInput()` by the Win32 and
Linux framework loops; Android Vulkan waits in `BeginFrame()` after input and
WebGPU uses the no-op default) and `BeginFrame()` share the slot wait, so both
use the same queued count and a frame waits at most once; the early wait is
telemetry scope `gpu.frame_slot_wait` (kept pending until a telemetry-detailed
frame is active). `BaseDriver::FramesInFlight()` returns the active count
on every backend. Keep the same value across runs that are compared: switching
inside one run flatters the longer queue (see the `t850-profiling` skill). D3D12
delivers asynchronous compute readback after `m_framesInFlight` completed frames
once the frame's slot wait has run; a consume that runs before the next frame's
`WaitForFrameSlot` requires one extra frame, so `FramesInFlight() + 2` patience
covers all settings.

**Vulkan picture comparison:** the new default `T850_VULKAN_FRAMES=2` makes scene 7
differ slightly from `T850_VULKAN_FRAMES=3` and from pre-two-frame builds: the ball
gets its water level one frame earlier (the same arrival rule as Metal). The diff is
about 6 % of pixels, with 0.09 % differing by more than 8/255, so a scene 7 Vulkan
picture captured with the default can no longer be compared byte-for-byte with one
from before. `T850_VULKAN_FRAMES=3` is byte-identical to the pre-change picture.
Vulkan scenes 0, 1, 2, 5 and 6 are byte-identical with 2 and 3 frames in flight; all
six scenes (0, 1, 2, 5, 6, 7) are identical with `T850_VULKAN_FRAMES=3`.

## WebGPU Shader Flow

From the selected Windows x64 executable directory:

```powershell
.\DayScene.exe --api webgpu --shaderFlow auto --scene 4 --sceneFile Scenes/ForwardScene.t8scene
.\DayScene.exe --api webgpu --shaderFlow wgsl --scene 4 --sceneFile Scenes/ForwardScene.t8scene
.\DayScene.exe --api webgpu --shaderFlow spirv --scene 4 --sceneFile Scenes/ForwardScene.t8scene
```

`auto` is the unchanged default. `wgsl` requires handwritten WGSL for engine
shader requests; `spirv` requires HLSL -> glslang/SPIR-V -> Tint/WGSL. Strict modes
never fall back to the other source language. The choice does not change the
graphics API, scene or render graph, and does not affect native backend compilers.
Dawn and upstream ImGui/internal renderer utility shaders keep their own shader
implementation; this option selects the engine shader-source flow.

The root JSON field `webgpuShaderFlow` supplies the same setting when `--config`
is used; CLI overrides it. Values are case-insensitive. Unknown, empty or missing
CLI values fail before asset loading, rather than silently choosing `auto`.
Invalid configured values also fail validation unless a valid CLI override replaces
them. Unlike older recoverable config fields, invalid flow selection is fatal.

The Windows host applies the setting on every WebGPU driver creation through
`ChangeAPI`, before `InitDriver()` and `CreateAssets()`. Startup logs
`[WebGPU] startup shaderFlow=... (before asset loading)`; per-shader logs report
the actual successful flow and cache state. Source-language cache identities stay
separate. Both Windows launchers show a **Shader Flow** selector only for WebGPU:
**WGSL preferred (auto)**, **WGSL only (strict)** or
**SPIR-V (HLSL translation)**. They persist
`webgpuShaderFlow` and pass it explicitly on the next RUN; no engine rebuild is
needed, and changing the selection does not switch an already-running process.
Older launcher configs without a supported selection default to `auto`.
The Compile Shaders action also runs all three WebGPU flows. Strict `wgsl`
intentionally fails if a selected runtime path requests anonymous HLSL without a
paired WGSL source. No fixture is injected, and T8ditor does not use this CLI
parser or support WebGPU rendering.

## Metal Shader Flow (macOS / iOS)

From the output directory (`T850/bin/macOS/Release`):

```bash
./DayScene --api metal --shaderFlow auto  --scene 1 --width 1280 --height 720 --dump-frame 120 --unattended
./DayScene --api metal --shaderFlow metal --scene 1 --width 1280 --height 720 --dump-frame 120 --unattended
./DayScene --api metal --shaderFlow spirv --scene 1 --width 1280 --height 720 --dump-frame 120 --unattended
```

`auto` (default) loads the native `.metal` shader for the active target first
(`Shaders/targets/<target>/<Stem>.metal` for the target's `targetShaders`,
else `Shaders/<Stem>.metal`; hand-written MSL) and
falls back per shader to the HLSL -> glslang/SPIR-V -> SPIRV-Cross/MSL
translator with an INFO log line. `metal` is strict native (a missing/failing
`.metal` file is an error); `spirv` is strict translation and never loads
native files. Anonymous/inline shaders (no `.hlsl`/`.metal` file name) always
use the translator and log `source=translated (inline)`. The choice does not
change the graphics API, scene or render graph and does not require a rebuild.
Per-shader INFO logs report `source=native|translated`.

`--shaderFlow` sets both `webgpuShaderFlow` and `metalShaderFlow` for `auto`
and `spirv`; `metal` sets only `metalShaderFlow`; `wgsl`/`legacyHLSL` set only
`webgpuShaderFlow`. The root JSON fields `metalShaderFlow` / `webgpuShaderFlow`
supply the same settings under `--config`; CLI overrides them. Values are
case-insensitive; for `--api metal`, `metalShaderFlow` must be `auto`, `metal`
or `spirv`. Native-only builds (`T850_METAL_NATIVE_ONLY`, always on for iOS)
compile out the translator and reject `spirv` at validation time whatever
`api` requests (these builds always run Metal); on iOS the same fields come
from the `config.json` bundled in `DayScene.app` (from `T850/cmake/ios/config.json`),
overridden by CLI arguments. T8ditor's minimal CLI accepts `--shaderFlow` as well.
See [native Metal shaders](../rendering/metal-shaders.md) for the file
conventions and validation gates, and
[iOS build and run](../platform/ios.md) for the iOS bundle. The runtime
telemetry JSON `shaderFlow` field reports `metalShaderFlow` when the active
driver's API tag is `metal`, otherwise `webgpuShaderFlow`; benchmark reports
use the Metal flow name when the driver is Metal.

## WebGPU Device Recovery

The root `webgpuDeviceRecoveryAttempts` setting and
`--webgpuRecoveryAttempts <1..10>` select the consecutive full device/scene
recreation budget. The default is 3. One successful frame resets the count.
Recovery records `device.recovery.attempts`; exhausting the budget records
`device.recovery.exhausted` and shuts down cleanly.

`--webgpu-recovery-selftest` injects one loss. The developer-only
`--webgpu-recovery-stress-selftest` injects four consecutive losses and expects
three recreations followed by bounded exhaustion.

**Normal runtime selection works in `auto` and `spirv`; strict `wgsl` still has an anonymous-source limitation.**
The known DOF, CoC, shadow/SSAO, refraction and lightmap derivative-uniformity
failures were corrected on 2026-09-15. All 538 recorded/additional stages now pass
strict translation in both paths; all ten available runtime cases captured in
both `auto` and `spirv`. Native D3D12/Vulkan per-target before/after
checks are recorded in the shader notes. Strict `wgsl` still stops at anonymous
HLSL debug shaders without paired WGSL sources. Full rendering parity and broader
material coverage remain separate acceptance requirements. See
[shader flow and blockers](../rendering/shader-management.md#shader-flow-selection).

The initial strict-SPIR-V scene comparison exposed matrix translation and runtime
resource defects, including VoxelScene's missing environment binding. Those
defects are fixed; residual image differences are not silently treated as passes.
See the [runtime handoff](../rendering/webgpu-runtime-summary.md) for current
measurements, accepted exceptions, native checkpoint caveats and remaining work.

## Scene reload memory test

`--scene-reload-test <frames> <count>` reloads the current scene `<count>` times
through `App::LoadScene` (the same transition path used by the tour) and waits
`<frames>` rendered frames between reloads. It accepts every scene index 0–8;
scene 4 (`SceneTemplate`) still needs its usual `--sceneFile`. Missing or
non-integer arguments, or values outside `frames 1..1000000` / `count 1..10000`,
fail before startup with a diagnostic and exit code 1.

After every reload the test logs one `[SceneReloadTest]` line with:

- `processMB` (`Log::GetProcessRAM_MB()`: `phys_footprint` on Apple);
- `mallocLiveMB` (`malloc_zone_statistics().size_in_use` on Apple, `mallinfo2`
  on glibc; 0 where unavailable);
- `poolBytes` / `poolLiveBytes` / `poolStagingBytes` / `poolGpuBytes` from
  `MeshAssetCache::GetStats()`, plus live vertex/index pool counts;
- `assets` (`MeshAssetCache::Size()`) and `materialAssets`
  (`MaterialAssetCache::Size()`);
- `physicsBodies` / `ragdolls` (`JoltPhysicsSystem::GetLiveBodyCount()` /
  `GetLiveRagdollCount()`).

The last reload must match the first for every pool byte count, asset count,
material count, physics-body count and ragdoll count; otherwise the process
logs `[SceneReloadTest] FAIL` and exits 1 (0 on `PASS`). At the end of each
scene load `App::FinishSceneLoad()` calls `MeshAssetCache::SealPools()` (uploads
dirty pools and drops their CPU staging) and then the platform
`ReleaseFreeMemory()` once (Apple `malloc_zone_pressure_relief(nullptr, 0)`,
glibc `malloc_trim(0)`, no-op elsewhere), logging its elapsed milliseconds and
before/after footprint and live-malloc totals. It is never called per frame.
The T8ditor hosted Play load (`PlayScenePanel.cpp`,
`EnsurePlaySceneRuntimeLoaded`) runs the same one-shot `SealPools()` plus
`ReleaseFreeMemory()` hook and logs `[Memory] Play Scene load end`.

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 300 ./DayScene --api metal --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
../../../scripts/macos/run-safe.sh 300 ./DayScene --api vulkan --scene 1 \
  --unattended --scene-reload-test 30 8 --logLevel info
```

## Diagnostic test hooks

| Variable | Effect |
|---|---|
| `T850_CAMERA_INPUT_TEST` | When set, `LinuxFramework::ProcessInput()` (macOS, iOS, Linux, Steam Deck) injects a synthetic left-button drag into the SDL event queue: press at frame 10, motion (+2, +1) for frames 10–29 and release at frame 30. Run with `--unattended` so relative mouse mode is off; `--logLevel verbose` logs `[CameraMouse]`. |
| `T850_WEBGPU_FORCE_DEVICE_LOSS_FRAME` | Native Windows WebGPU only (ignored in the Emscripten/browser build): decimal frame number at which `WebGPUContext::BeginFrame()` logs `Injected device loss for recovery validation`, fails the context and destroys the device once per process; recovery then follows the `webgpuDeviceRecoveryAttempts` budget. Zero or an invalid value disables it. |

## Native D3D12 Shader Compiler Flow

Native D3D12 uses DXC and emits DXIL by default:

```powershell
.\DayScene.exe --api d3d12 --shaderFlow auto --scene 1
```

`auto` selects the highest Shader Model 6 profile reported by the adapter, up to
SM 6.6 in the current build. Graphics and compute use the same compiler helper,
DXC reflection, profile/version-qualified cache identity, `.dxil` bytecode, and
separate reflection artifacts. If the adapter does not expose Shader Model 6,
startup fails with guidance to choose the legacy path rather than silently
changing compilers.

The repository packages native DXC for x64 and ARM64. Win32 D3D12 requires
`--shaderFlow legacyHLSL`; validation rejects `auto` there with a named
diagnostic. D3D11 is unchanged.

The previous compiler remains available explicitly:

```powershell
.\DayScene.exe --api d3d12 --shaderFlow legacyHLSL --scene 1
```

`legacyHLSL` is case-insensitive, valid only with native D3D12, and uses
`D3DCompile`/FXC with `vs_5_0`, `ps_5_0`, and `cs_5_0` DXBC artifacts. DXC and
legacy cache identities cannot collide: default artifacts live under the
`d3d12` cache namespace and fallback artifacts under `d3d12-legacy`. Switching
flows does not evict the other flow's warm cache. Debug builds use
`d3d12-debug` and `d3d12-legacy-debug`, preventing `-Zi/-Od` artifacts from
colliding with optimized Release bytecode. Runtime logs identify the selected
flow, profile, and bytecode kind.

## JSON Shape

Root fields accepted by `RuntimeConfigJson` include:

```json
{
  "api": "d3d11",
  "webgpuShaderFlow": "auto",
  "webgpuDeviceRecoveryAttempts": 3,
  "width": 1280,
  "height": 720,
  "fullscreen": false,
  "scene": 0,
  "title": "T850 Project",
  "model": "Models/DamagedHelmet.glb",
  "sceneFile": "",
  "sceneProfile": "",
  "target": "",
  "postProcessMode": "raster",
  "gui": false,
  "logLevel": "verbose",
  "logFile": "",
  "d3d12Debug": false,
  "profile": false,
  "profileFrames": 300,
  "debugFrames": false,
  "keepRunning": false,
  "dumpEnabled": false,
  "dumpByFrame": false,
  "dumpFrame": -1,
  "dumpSeconds": -1.0,
  "replaySnapshotPath": "",
  "cullingMode": "full",
  "runtimeTelemetry": false,
  "runtimeTelemetryFrequencyFrames": 60,
  "runtimeTelemetryOutputPath": "logs/perf_telemetry.json"
}
```

Preferred nested sections are also accepted:

```json
{
  "api": "vulkan",
  "display": {
    "width": 1920,
    "height": 1080,
    "fullscreen": false,
    "scene": 4,
    "sceneFile": "Scenes/DayScene.t8scene",
    "sceneProfile": ""
  },
  "dump": {
    "enabled": false,
    "trigger": "frame",
    "frame": -1,
    "seconds": -1.0
  },
  "replaySnapshot": {
    "enabled": false,
    "path": ""
  },
  "devTools": {
    "gui": false,
    "logLevel": "info",
    "logToFile": true,
    "logFile": "logs/T850.log",
    "d3d12Debug": false,
    "profile": false,
    "profileFrames": 300,
    "cullingMode": "full",
    "benchmark": false,
    "benchmarkMatrix": false,
    "offscreen": false,
    "offscreenDebug": false,
    "glOffscreenFlushMode": "frame"
  },
  "telemetry": {
    "enabled": true,
    "frequencyFrames": 60,
    "outputPath": "logs/perf_telemetry.json"
  }
}
```

Launcher-only fields `targetPlatform`, `architecture`, `configuration`, `androidDeviceSerial` and `webBrowser` are accepted and ignored by DayScene but retained in launcher state.

If both `model` and `sceneFile` are supplied, a non-empty scene file wins and clears the model path. CLI `--model` clears the scene file; CLI `--sceneFile` clears the model.

## Pipeline target (`target` / `--target`)

A pipeline **target** — the Apple `macos`/`ios` rows plus the
existing `pc/*` and `android/*` rows — decides the named render-graph
layouts (see [render graph](../rendering/render-graph.md#named-colour-layouts)),
the GPU limits checked at Metal startup, the texture-format policy
(BC direct upload, float cube format, border colour), and target-specific
`.metal` shader files (`targetShaders`: `FS_Mesh`/`FS_Quad` on `macos`/`ios`).
It is distinct from `sceneProfile`: `--sceneProfile` selects a scene sandbox
profile and never changes the pipeline target.

- JSON: top-level optional `"target"` in `RuntimeConfigJson` (strict schema,
  so existing configs stay valid and unknown keys are still rejected; the
  checked-in desktop `T850/config.json` is not edited for this). CLI:
  `--target <name>`, normalised/validated against the target table in
  `ValidateConfig` (unknown values fail with
  `Unknown target '<v>'; expected <list>`).
- Defaults when unset: `macos` on macOS, `ios` on iOS, and on every other
  platform the existing recommended target computed without `sceneProfile`
  (Windows/Linux `pc/x64`/`pc/arm64`, Android `android/*`, Web `pc/base`
  or `pc/arm64`). Selection is logged once, e.g.
  `[Profile] target='ios' requested='auto' platform=ios arch=arm64
  gbuffer='gbuffer'(7 colors, 32 B/px) shaders=target backend=metal
  flows=auto,metal limits=...`. The startup line reports `shaders=target`
  when the target has target-specific `.metal` files (`macos`, `ios`) and
  `shaders=shared` for targets that use only the shared top-level files.
- Refusal rules (errors name target, backend and flow, checked against the
  effective backend after platform forcing and the normalised shader flow):
  `ios` requires the Metal backend and refuses `spirv` (flows `auto`/`metal`
  only — HLSL does not pack emissive); `macos` accepts any backend including
  `--api vulkan` and accepts `spirv`; Apple targets (`macos`/`ios`) are
  refused on non-Apple platforms; non-Apple targets accept any backend/flow.
- Limits: `macos` and `ios` require argument-buffer tier 1, 7 colour
  attachments, 16 samplers/stage, 31 textures/stage, 31 buffers/stage,
  16384 bytes threadgroup memory and 64 MiB buffer length, plus
  `maxColorBytesPerPixel` 36 (`macos`) / 32 (`ios`). The Metal driver checks
  these once at startup against the Apple GPU-family table; a failure logs
  `[Metal] Target '<name>' limit check failed ...: limit=<field>
  needed=<n> available=<n>` (for example
  `limit=maxColorBytesPerPixel needed=36 available=32` for `--target macos`
  on the Simulator) and reports the device failure before creating targets.
  On success it logs the limits and the resolved texture policy once, e.g.
  `... texture policy bcDirect=0 floatCube=RGBA16F border=edge;
  shaders=target` on the Simulator (`shaders=target` for `macos`/`ios`,
  `shaders=shared` otherwise).

## API, Logging, and Culling Aliases

Graphics API:

| Accepted | Normalized | Availability |
|---|---|---|
| `d3d11`, `dx11` | `d3d11` | Windows |
| `d3d12`, `dx12` | `d3d12` | Windows |
| `vulkan`, `vk` | `vulkan` | Windows, Linux/Steam Deck, macOS (MoltenVK fallback) |
| `gl`, `opengl` | `gl` | Windows (desktop GL) |
| `metal` | `metal` | Apple hosts only (macOS default, iOS); unknown elsewhere |
| `webgpu` | `webgpu` | Windows x64/ARM64 and Emscripten |

`IsKnownGraphicsApi` accepts `metal` only on Apple hosts and `webgpu` only on Windows x64/ARM64
and Emscripten; any other `api` value is adjusted back to the platform default by `ValidateConfig`
with a `[config] Adjusted api ...` warning on stderr.

Log levels: `error|0`, `info|1`, `debug|2`, `verbose|3`, `trace|4`.

Culling:

| Accepted | Mode |
|---|---|
| `enabled`, `enable`, `full`, `fullonload`, `on`, `1` | full on load |
| `lazy`, `deferred`, `2` | lazy |
| `disabled`, `disable`, `off`, `none`, `0` | disabled |

## DayScene CLI

Always prefer the binary's own help for the current list:

```powershell
.\DayScene.exe --help
```

### Renderer and Scene

```text
--config PATH
--api d3d11|d3d12|vulkan|gl|metal [|webgpu on Windows x64/ARM64 and Emscripten]
--shaderFlow auto|metal|spirv|wgsl|legacyHLSL
--width N --height N
--fullscreen
--scene N
--model PATH
--sceneFile PATH | --t8scene PATH
--sceneProfile NAME
--target NAME
--postProcessMode compute|raster
--orbitYaw RADIANS
--gui
```

Scene indices are 0 Sandbox, 1 Day, 2 Quake3Mock, 3 RagdollEditor, 4 SceneTemplate, 5 VoxelScene,
6 MinecraftScene, 7 BackyardScene and 8 Backyard8Scene. See
[Runtime hosts and scene selection](../runtime/runtime-hosts.md) for each host's inputs and scene 8
options (`--backyard8-quality`, `--backyard-start`, `--fluid-render`, `--pbf-*`).

`postProcessMode=compute` selects every `compute_if_supported` graph pass. `raster` selects the authored graphics draw or clear fallback, including Minecraft's transparent torch-particle target. `auto` is rejected. Desktop OpenGL enables compute only with an OpenGL 4.3 or newer context; older desktop GL and OpenGL ES use the retained fallbacks.

Scene 0 (Sandbox) and scene 3 (RagdollEditor) accept `--ragdollSyncOnce` (checked by the scene, not by `ConfigRuntime`): once the mesh and animation reference pose are ready, the scene enters skeleton edit mode if needed and runs `SyncRagdollCapsuleSymmetry()` once; it logs `[RagdollEdit] --ragdollSyncOnce waiting...` and gives up after 1200 frames.

### Dumps, Replay, and Diagnostics

```text
--dump-frame N
--dumpFrame N
--dumpSnapshot-frame N
--dumpSnapshot-seconds SECONDS
--debugFrames
--replaySnapshot PATH
--keepRunning
--unattended
--dumpMatrices N
--culling full|lazy|disabled
--cullingMode full|lazy|disabled   (alias of --culling)
--cullDisabled
--offscreen
--offscreenDebug
--glOffscreenFlushMode frame|wait|none
--dumpShaderPermutations
--recordShaderPermutations
--compileShaders
--shaderPermutationInput PATH
--shaderPermutationOutput PATH
--shaderCompileCancelFile PATH
--loadingQuitAt N            (hidden test hook, not listed in --help; see Diagnostics)
```

`--debugFrames` enables manual dump requests. A normal dump exits unless `--keepRunning` is present.
`--shaderCompileCancelFile PATH` is the `--compileShaders` (Windows only) cancel file: when the file exists, precompilation stops between permutations, prints `[ShaderPrecompile] cancelled after N permutations` and exits 1; the Windows launchers use it for their Cancel button. `--shaderPermutationInput PATH` selects the manifest (see [shader management](../rendering/shader-management.md)).
`--loadingQuitAt N` (hidden, documented in [Diagnostics](../debug/diagnostics.md#loadingprogress))
quits at the Nth loading progress event; `N=0` only counts progress events and quits after loading.

`--regressionFixedDt SECONDS` uses a fixed update delta with real-time pacing and suppresses live input/random startup variation for unattended deterministic captures. Use it for regression tooling, not ordinary gameplay.

`--unattended` is for any automated run on a machine someone is using: the window is created without taking focus (on macOS the app also sets `SDL_HINT_MAC_BACKGROUND_APP=1` and shows no Dock icon) and the mouse is never captured (no relative mode, no cursor confinement). It changes nothing else, so timing and output are the same as a normal run.

D3D11 and D3D12 take their swap-chain window from the SDL window they are given, not from `GetActiveWindow()`, which is null for a window that never received focus.

On macOS (non-iOS), `--offscreen` also creates the SDL window hidden (`SDL_WINDOW_HIDDEN`) so the requested `--width`/`--height` is the exact drawable pixel size: a normal macOS window is clamped to the visible screen (for example a requested 1920x1080 window becomes 1710x985), while the hidden offscreen window keeps 1920x1080 or 3840x2160. Linux and Steam Deck keep their normal window type with `--offscreen`; iOS always uses the fullscreen native drawable. T8ditor and `scripts/validation/check_scene2_aspect.py` accept `--offscreen` and pass it through. `check_scene2_aspect.py` starts scene 2 without `--sceneFile`, dumps a frame and requires `snapshot.json` `cam.aspect_ratio == width/height`; options `--day-scene PATH`, `--api VALUE`, `--shader-flow VALUE`, `--offscreen`, `--width 1280`, `--height 720`, `--frame 2`, `--timeout 120`. On macOS it runs DayScene through `scripts/macos/run-safe.sh`.

At window creation every LinuxFramework platform (macOS, iOS, Linux, Steam Deck) compares the requested size with `SDL_GetWindowSizeInPixels` and logs once `[LinuxFramework] WARNING: requested window WxH, got AxB` when they differ (no warning when they match), then uses the actual size. Fullscreen and iOS runs therefore log the warning whenever the drawable differs from the requested descriptor. The actual size is logged for every run in `[LinuxFramework] <Metal|Vulkan> runtime ready (WxH)` before assets are created.

### Self-test windows and interruption

Compute, fluid and Backyard self-tests run outside the interactive loop; they and the WebGPU
recovery self-test create their SDL window hidden (`SDL_WINDOW_HIDDEN`): on macOS and Linux
`[LinuxFramework] Window centred ... (video driver ..., hidden=1)` reports the flag, while a
normal run logs `hidden=0` and stays visible. The hidden window still owns the real Vulkan
(MoltenVK), Metal or D3D surface/swapchain. `--game-selftest` exits before framework startup and
creates no window.

The long self-test loops (`--backyard-selftest`, `--fluid-selftest`, `--compute-selftest` and
its `--compute-selftest-wait` pauses) pump SDL window-close events and SIGTERM/SIGINT every few
steps. At info level they log
`[BackyardSelfTest] progress: stage=drop step=180 of 900` (or the matching test tag) about every
five seconds, never more often. A close request or SIGTERM ends the test cleanly with
`[BackyardSelfTest] interrupted (SIGTERM) at step 36 of 900 (stage: drop)` (the matching tag for
the other self-tests), shuts the solver/driver down and returns **130** when no failure had been
recorded, or **1** when a gate had already failed; no `PASS` line is printed for an interrupted
run. `run-safe.sh`'s own time limit still exits **124**; a direct SIGTERM to DayScene lets the
inner exit code 130 through. `--webgpu-recovery-selftest` runs through the framework event loop:
on Win32 a window close, Escape, gamepad back or SIGINT/SIGTERM logs
`[WebGPURecoverySelfTest] interrupted (<reason>)` and exits 130 (clean stress-budget exhaustion
stays 0), with no `PASS` line; the browser harness reports by its completion log. On macOS, GPU
programs (DayScene, T8ditor, and validation scripts that drive them) start through
`T850/scripts/macos/run-safe.sh <seconds> <program> [args...]`; small self-compiled non-GPU check
programs use `T850_LOCKED=1` before the same wrapper to skip the GPU queue while keeping the
crash helper, and compilers/Python/CMake/git/Apple tools start normally. `run-safe.sh` exports
the background/focus SDL hints by default; set `T850_FOREGROUND=1` before it (or run the binary
directly) for a foreground run with a Dock icon. Environment variables go
in front (see `documentation/platform/macos.md`).

### Benchmark

```text
--benchmark
--benchmarkMatrix
--benchmarkOutput PATH
--benchmarkReport PATH
--benchmarkFinalFrameDump
--benchmarkFinalFrameDir PATH
--benchmarkSeconds N
--benchmarkFrames N
--benchmarkFixedDt SECONDS
--benchmarkHoldFrame N
--benchmarkNoPresent
```

Aliases (accepted by the same parser branches, and they enable benchmark mode like their primary spellings):

| Alias | Equivalent |
|---|---|
| `--benchmarkCaptureFinalFrame` | `--benchmarkFinalFrameDump` |
| `--benchmarkDumpFinalFrame` | `--benchmarkFinalFrameDump` |
| `--benchmarkFinalFramePath PATH` | `--benchmarkFinalFrameDir PATH` (also enables the final-frame dump) |
| `--benchmarkDuration N` | `--benchmarkSeconds N` |
| `--benchmarkDurationSeconds N` | `--benchmarkSeconds N` |
| `--benchmarkFrameLimit N` | `--benchmarkFrames N` |
| `--benchmarkFixedDelta SECONDS` | `--benchmarkFixedDt SECONDS` |

Benchmark matrix mode forces DayScene, D3D11 startup, 1920x1080, and onscreen start settings before the internal matrix runs.
`--benchmark` and `--benchmarkMatrix` are batch modes on Apple hosts: once the JSON (and matrix report) has been written, DayScene logs `[Benchmark] Complete; requesting normal quit` (or `Matrix complete; requesting normal quit`) and leaves through the normal quit path (so `OnDestroyApplication` still runs, flushing runtime telemetry and logs) with code 0 instead of staying on the final frame. On Windows, Linux, Android and Web it logs `... staying in the app` and stays on the final frame (on Windows the Benchmark Matrix results screen remains).
`--benchmarkHoldFrame N` freezes simulation and physics at runtime frame `N` by
setting their effective delta to zero while rendering and presentation continue
without the fixed-delta wall-clock pacer. The runtime logs the held frame, uncapped
state and its QPC-backed timestamp once. Combine it with `--regressionFixedDt`
for deterministic external GPU measurements; it is a benchmark control, not an
ordinary gameplay pause.
`--benchmarkNoPresent` forces the offscreen submit path and suppresses progress
presentation entirely. The completion marker is emitted only after `WaitForGPU`,
so its throughput includes the final queue drain and excludes DWM/swapchain pacing.

### Backyard Water (scenes 7 and 8) and the Fluid Solver

These are parsed by DayScene, not by `ConfigRuntime`. The two in-process input tests select
scene 7 automatically (a conflicting `--sceneFile` is an error); the other Backyard flags are
normally used with `--scene 7` or `--scene 8` (the self-tests run their own solver, then exit).
Every automated run also passes `--unattended`.

```text
--backyard-selftest                run the thirteen water gates, then exit
--backyard-selftest-frames N       frames per gate run
--backyard-no-ball                 run the gates without the scripted ball
--backyard-cell-size METRES        override the grid's derived cell size (debug)
--backyard-iterations N            run the gates at another platform's sweep count (60 = mobile/web/Deck)
--backyard-air-rise M_PER_S        run the gates at another air-rise speed (0 = old trapped air)
--backyard-substep-ceiling SECONDS longest substep for the gates (0.008333 = the old fixed 1/120 s)
--backyard-adaptive 0|1            force the fixed ceiling (0) or the measured CFL substeps (1);
                                   together with the ceiling this is how W-31's A/B was measured
--backyard-spawn N                 spawn N extra balls once the solver is ready
--backyard-spawn-seed N            fix the spawn and material RNG for a reproducible run
--backyard-start MODE              scene 8 start (balls|water|lake); no effect on scene 7
--backyard-pick-test               drive the pick/drag input path in-process, then exit
                                   (selects scene 7; defaults --backyard-spawn 6 and
                                   --backyard-spawn-seed 1; explicit values win)
--backyard-pad-test                drive the gamepad grab (RT/LS/LT) and the pad quick actions
                                   in-process with a synthetic pad, then exit
                                   (selects scene 7; defaults --backyard-spawn to 2 when unset or < 2)
--backyard-ball-probe N            log body 0 every N frames (see below)
--backyard-mass-audit N            log the W-03 mass audit every N frames
--backyard-restart-test N          request a GUI-phase restart every N frames: scene 8 alternates
                                   Restart still / falling ball, scene 7 rebuilds the VOF solver;
                                   applied at the start of the next OnUpdate after waiting for the GPU
--backyard8-quality full|quality|balanced|fast
                                   scene 8 Steam Deck quality level (CLI > T850_BACKYARD8_QUALITY
                                   > deck.defaultQuality; default quality; unknown names exit 1)
--backyard8-quality-selftest       check scene 8 level parsing/loader, then exit
--fluid-render splat|screen-space  scene 8 particle renderer (aliases splatting/screenspace/ss)
--fluid-config PATH                alternate scene 8 fluid JSON (default Scenes/Backyard8Fluid.json)
--pbf-iterations N  --pbf-substeps N  --pbf-radius M  --pbf-overflow M
--pbf-k N  --pbf-visc N  --pbf-gravity M  --pbf-maxvel M  --pbf-diagnostics N
--pbf-wind SPEED [HEADING]         scene 8 PBF solver overrides (heading in degrees, default 0)
--fluid-selftest                   run the solver self-test, then exit
--fluid-selftest-frames N          frames for the solver self-test
--fluid-iterations N               override pressure iterations for one run
--fluid-fixed-dt SECONDS           fixed solver step for a deterministic run
--fluid-dump-volume FRAME          dump the alpha/velocity volume at a frame
```

`--backyard8-quality-selftest` runs without a video driver and checks parsing/precedence, the
default level, the four shipped level names, `restDensityScale` validation and particle/depth-bias
scaling. `--backyard-restart-test N` requests the restart from the GUI phase every N frames; the
rebuild runs at the start of the next `OnUpdate` after `FlushGPUResources()`, never while the
current frame is being recorded. Scene 8's Steam Deck levels and Android profile are described in
[Backyard 8 screen-space fluid](../scenes/backyard8-screen-space-fluid.md#steam-deck-quality-levels).

`--backyard-pick-test` selects scene 7 and defaults `--backyard-spawn` to 6 and
`--backyard-spawn-seed` to 1 so a bare `--backyard-pick-test` is deterministic and passes; an
explicit `--backyard-spawn N` or `--backyard-spawn-seed N` wins (including small spawn counts
such as `--backyard-spawn 2`, which may fail). `--backyard-pad-test` still needs at least two
balls in view: when `--backyard-spawn` is omitted it defaults it to 2, and an explicit value
below 2 is raised to 2 with an info log. Both input tests reject `--sceneFile`, finish by
themselves right after their dump request (exit 0 for PASS/SKIP, 1 for FAIL; the requested
dump is still written before exit) and log `[BackyardPickTest] PASS|SKIP|FAIL` or
`[BackyardPadTest] PASS|SKIP|FAIL`.

`--q3-collision-selftest` is parsed with the early-exit tools: it loads the Quake map
collision clip, checks grouped vs linear `SweepBox` equality on 20,000 deterministic sweeps and
360 frames of `UpdateQuake3()` movement, then exits without starting the renderer.

**How many pressure sweeps run by default.** `WaterTunables::EffectivePressureIterations()` decides,
and it is the same call the headless gates use:

| Platform | Sweeps | Mechanism |
|---|---|---|
| Desktop Windows | the JSON value (120 by default) | — |
| Steam Deck | 60 | Run-time `utils::GetDeviceInfo().steamDeck` check (a Linux build, so a compile-time branch would also cap desktop Linux) |
| Android | 60 | Compile-time `kMobilePressureIterations` |
| Browser on a PC | the JSON value (120 by default) | `--webDevice pc` from the web shell |
| Browser on a phone or tablet, or with no `--webDevice` | 60 | `kMobilePressureIterations`, applied unless `GetDeviceInfo().webDevice` is `pc` |

The web shell passes `--webDevice phone|tablet|pc`, the class `web/touch-controls.js` computes for
the touch overlay (Windows and ChromeOS are PCs; Android, iPhone, iPad and touch Macs are phones,
or tablets when the shortest screen side is at least 600 CSS px). Any other value is a startup
error. Before 2026-11-07 every browser ran 60 sweeps; on a desktop that left the waves at about a
third of their height and every ball sitting in a dent ("fabric").

The Steam Deck OLED reports DMI `sys_vendor=Valve`, `product_name=Galileo`, `board_name=Galileo`; the
LCD reports `Jupiter`. `utils/DeviceInfo` owns that probe, and the input layer uses the same call for
its `Handheld detection:` line, so the two can no longer disagree. The scene logs the effective count
and the reason, e.g. `60 pressure iterations (Steam Deck cap)`, `(mobile cap)` on Android,
`(phone/tablet browser cap)`, or `(web cap, device unknown)`.

`--backyard-ball-probe` is the only instrument that sees a *local* defect: the mass audit averages
the whole pool, where a 2 cm moat around a 0.25 m ball is 7 cells out of 82 917. It prints two lines
per sample, read from the same surface texture the renderer draws:

```text
[Backyard][ball] t=8.13 y=-0.059 vy=+0.096 level=-0.018 plane=-0.040 submerged=0.62 flow=(+0.054 +0.122) xz=(+0.098 -6.652) vxz=(+0.018 +0.018)
[Backyard][ball] far=+0.0012 ring-far=-0.0167 covered min-ring=-0.0133 rimPeak=+0.0543 moatMin=-0.1464 bands(cm): -2.4 -2.3 -2.4 -1.6 -1.3 -1.2 -1.2 -1.0
```

`level` is the sampled water line and `plane` the authored one, so the coupling is visible directly;
`ring-far` and `covered min-ring` are the float gate's two comparisons recomputed per sample;
`rimPeak`/`moatMin` are running extremes so a transient crest or crater between samples is not
lost; `bands` is the profile in eight 10 cm radial bands, which separates a *moat* (a dip in bands
0–3) from the *crater* of an impact (dip in band 0, crest in bands 1–3).

### Logging, Profiling, and Telemetry

```text
--logLevel error|info|debug|verbose|trace|0..4
--logFile PATH
--d3d12debug
--profile
--profileFrames N
--minecraftDrawDistance N
--telemetry | --runtimeTelemetry
--telemetryFrequencyFrames N
--runtimeTelemetryFrequencyFrames N
--telemetryOutput PATH
--runtimeTelemetryOutput PATH
--autoStartRagdoll
```

The accepted log levels are `error`, `info`, `debug`, `verbose`, `trace` and `0..4` (the default
is `verbose`/3). `warn` is not a level: an unknown name prints
`[config] Unknown logLevel '...'; expected error, info, debug, verbose, trace or 0..4; using ...`
on stderr and keeps the fallback instead of silently accepting it; T8ditor prints the same
warning for its `--logLevel`. Use `--logLevel error` for timing runs (validation scripts do);
info/debug/verbose logging adds measurable overhead.

Telemetry output is working-directory relative unless an absolute path is supplied. It is written on normal framework shutdown. Direct `exit()` dump paths can bypass telemetry flush; use `--keepRunning`, then close the window normally when telemetry output is required.

### Early-Exit Tools

These run before renderer startup:

```powershell
.\DayScene.exe --game-selftest
.\DayScene.exe --q3-collision-selftest
.\DayScene.exe --validateGltf Models/DamagedHelmet.glb
.\DayScene.exe --dumpShaderPermutations --shaderPermutationOutput shader_permutations.json
```

`--game-selftest` returns 0 only when every gameplay test passes. `--q3-collision-selftest`
loads `Scenes/Q3/q3dm6.t8q3clip`, compares grouped and linear collision sweeps (20,000 cases)
and 360 frames of Quake3 character movement, and returns 0 only on equality. `--validateGltf`
returns nonzero when parsing or structural validation fails. The standalone compute, fluid,
Backyard and WebGPU-recovery self-tests return 0 on PASS/SKIP/completion and 1 on failure; an
interrupted run (window close or SIGTERM/SIGINT) logs `<tag> interrupted (...)` instead of
`PASS` and returns 130 when no failure had been recorded, or 1 when a gate had already failed
(see “Self-test windows and interruption”).

## Validation Rules

`ValidateConfig()` currently enforces:

- known graphics API;
- width/height in 1..16384;
- non-negative scene index;
- non-empty title;
- one valid model or scene file path string;
- log level 0..4;
- positive profile frame count;
- non-negative telemetry frequency and benchmark limits;
- finite non-negative benchmark fixed delta;
- finite regression fixed delta in 0..1;
- valid dump trigger/value combinations;
- `offscreenDebug` only when `offscreen` is enabled.

Adjusted values produce `[config] Adjusted ...` on stderr.

## T8ditor CLI

T8ditor has a separate minimal parser and defaults to D3D12:

```text
--api d3d11|d3d12|vulkan|gl[|metal on Apple hosts]
--shaderFlow auto|metal|wgsl|spirv|legacyHLSL
--width N --height N
--mesh PATH
--sceneFile PATH | --t8scene PATH
--dump-frame N | --dumpFrame N
--offscreen
--unattended
--logFile PATH
--logLevel error|info|debug|verbose|trace|0..4
--d3d12debug
--postProcessMode compute|raster
```

T8ditor defaults to D3D12 on Windows and Metal on Apple hosts. `--api metal` is accepted on Apple
hosts only; elsewhere it is ignored and the default API is used. `--shaderFlow` maps like DayScene
(`auto`/`spirv` set both flows, `metal` only `metalShaderFlow`, `wgsl`/`legacyHLSL` only
`webgpuShaderFlow`); an invalid value prints `Invalid shader flow ...` and exits 2.
`--offscreen` on macOS uses a hidden window at the exact requested size (see `--offscreen` above); Linux/Deck keep the normal window type.
T8ditor also accepts `--terrain-editor-selftest`, `--editor-extension-selftest` and
`--tutorial-step <step>` (which run unattended); `--dump-frame`, self-tests and tutorial steps set
`--unattended` automatically so they stay off the Dock and out of the foreground on macOS.

The developer launcher maps D3D11/D3D12 editor launches to D3D12 on x64 and ARM64, but to D3D11 on Win32 because that ImGui triplet omits the D3D12 backend. GL/Vulkan selections map to Vulkan. Direct T8ditor invocation accepts all four Windows APIs when the selected backend is available in that build. T8ditor accepts the same `--logLevel` words as DayScene and also prints `[config] Unknown logLevel '...'` on stderr for an unknown value, keeping its previous level.

## Working Directory

Run from the executable output directory so copied DLLs, config, and asset junctions resolve:

```powershell
Set-Location F:\T850\T850\bin\x64\Release
.\DayScene.exe --scene 4 --sceneFile Scenes/DayScene.t8scene
```

Use resource-relative paths (`Models/...`, `Scenes/...`). Do not hardcode repository-absolute paths into runtime source or authored scenes.

## Related Documents

- [Windows setup, build, and run](windows-build-and-run.md)
- [Runtime hosts and scene selection](../runtime/runtime-hosts.md)
- [Diagnostics](../debug/diagnostics.md)
- [Visual regression](../debug/visual-regression.md)
