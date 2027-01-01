---
name: t850-compute-kernel
description: "Use when adding, changing, debugging or validating a T850 compute kernel or a render-graph compute pass: new CS_*.hlsl kernel, compute_kernels.json entry, compute_resources / compute_buffers schema, storage format, binding registers, constants builder, dispatch extent, GLSL twin, or a compute pass that silently falls back to graphics."
argument-hint: "State the kernel name, its bindings (b/t/s/u registers), whether it needs a constants builder, its dispatch extent (render target or compute buffer), and the target backends."
---

# T850 Compute Kernel and Compute Pass

A compute kernel is not "done" when the shader compiles. Four independent registries must agree,
and each one fails in a different, quiet way. This workflow exists because getting them out of
sync costs a rebuild cycle per mistake.

Use this for any work that touches:
`Assets/Shaders/CS_*.hlsl`, `Assets/Shaders/compute_kernels.json`,
`compute_resources`/`compute_buffers` in `Assets/Scenes/*_RenderGraph.json`, or the
`pipeline_configurator` / `constants_builder` callbacks in `ComputeKernelRegistry.cpp`.

## The Four Registries That Must Agree

| # | Registry | File | Failure mode if wrong |
|---|---|---|---|
| 1 | Kernel source | `Assets/Shaders/CS_*.hlsl` | `[Vulkan][Compute] Shader parse failed` |
| 2 | Kernel manifest | `Assets/Shaders/compute_kernels.json` | `Kernel '<x>' is not registered` — and one bad entry aborts the **whole** manifest |
| 3 | Constants layout | `cbuffer` in HLSL vs `constant_count` in manifest vs host struct | `does not declare the kernel's complete binding layout`, or silent garbage |
| 4 | Graph pass | `Assets/Scenes/<Scene>_RenderGraph.json` | `using graphics implementation` fallback, with only one ERROR line |

## 1. Write the Kernel Against the Engine's Conventions

Read an existing kernel of the same shape first — do not invent the preamble.

- Texture-splat / per-pixel accumulate: `Assets/Shaders/CS_TorchParticles.hlsl`
- Volume + atomic reduce: `Assets/Shaders/CS_FluidVolumeReduce3D.hlsl`
- Particle buffer stages: `Assets/Shaders/CS_Pbf*.hlsl`

Required conventions:

```hlsl
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(N, 0)]]
#endif
```

- One constant buffer per kernel, at `b0`, matching the host struct **field for field**.
- **No buffer or texture as a function parameter in HLSL.** Pass indices/values, not
  `StructuredBuffer<...>`, `RWStructuredBuffer<...>`, `Buffer<...>`, `Texture*` or
  `SamplerState` parameters: read the global binding instead. glslang without optimisation
  emits invalid SPIR-V for a buffer parameter (VUID-VkShaderModuleCreateInfo-pCode-08737);
  `check_compute_spirv.py` catches it.
- **HLSL evaluates both sides of `?:`, `&&` and `||` — never put an invalid index in an
  arm/condition.** A load such as `cond ? a[i] : 0u` executes `a[i]` even when `cond` is
  false; `i < n ? buf[i] : 0u` and `a[(i & ~(s - 1u)) - 1u]` can read past the end or at
  `a[-1]`. Desktop GPUs often ignore it, while Mali faults and resets the Vulkan queue: the
  Mali tablet showed heavy artifacts and flickering in scene 8 and 47-69
  `VK_ERROR_DEVICE_LOST` lines in 10 s of logcat (~5-7/s), with no `[ERROR]` in the engine
  log. Search the app's logcat for `VK_ERROR_DEVICE_LOST` first; switching PBF dispatches
  off in groups, then one at a time, traced it to the sort-cells dispatch
  (`CS_PbfSortCells`). Select/clamp/mask the index before loading so every arm is in range,
  or use a real `if` branch. Example (the PBF prefix scan):

  ```hlsl
  const uint countIndex = min(i, bins - 1u);
  const uint v = i < bins ? Counts[countIndex] : 0u;
  const uint srcIndex = ((lane & ~(s - 1u)) - 1u) & 255u;
  const uint srcVal = (lane & s) != 0u ? a[srcIndex] : 0u;
  ```

  Check the generated SPIR-V, not just the HLSL: the `OpAccessChain` index must come from
  `OpUMin` / `OpBitwiseAnd` (or a branch), not a raw subtraction that wraps. The source rule
  in `check_compute_spirv.py` (also runnable alone with `--conditional-only`) flags an array
  load inside `?:`/`&&`/`||`/`if`/`for`/`while` whose index shares identifiers with the
  guard but has no visible `min`/`max`/`clamp` or trailing numeric mask. Mirror the bound
  index in the hand-maintained `.metal` twin and regenerate the GLSL twin with
  `scripts/shaders/generate_gl_compute_twins.py`.
- `RWStructuredBuffer` only — scalar atomics only. `InterlockedAdd` on a vector component
  crashes Tint's SPIR-V reader (WebGPU) and has no fallback.
- Never use `isfinite`/`isnan`/`isinf`, scalar or vector: they lower to `OpIsNan`/`OpIsInf`
  and WebGPU's Tint reader aborts the process. Test the exponent bits —
  `(asuint(v) & 0x7F800000u) != 0x7F800000u` — which is false exactly for NaN and ±Inf.
- A `RWTexture2D` storage output needs **both** qualifiers, in this order, or
  `ComputeReflection` rejects it:

```hlsl
#ifdef T850_SPIRV
[[spv::nonreadable]]
[[spv::format_rgba16float]]   // must match the RT colour format
#endif
RWTexture2D<float4> OutputTexture : register(u0);
```

- `#include` is **not** used by any shipped kernel. Duplicate shared helpers instead of
  extracting a header; glslang include handling is unverified here.
- No grid-wide barriers exist. If a stage needs all particles written before it runs, split it
  into two kernels and dispatch them in order.

## 2. Register the Kernel in `compute_kernels.json`

The manifest is parsed strictly; **one invalid entry discards every kernel** and every compute
pass in every scene falls back to graphics.

Entry shape:

```json
{
  "id": "pbf_integrate",
  "source": "CS_PbfIntegrate.hlsl",
  "entry": "CS",
  "permutations": ["base"],
  "bindings": [
    { "type": "constants",         "shader_register": 0, "binding_index": 0, "constant_count": 32 },
    { "type": "read_write_buffer", "shader_register": 0, "binding_index": 1 },
    { "type": "read_only_buffer",  "shader_register": 1, "binding_index": 2 },
    { "type": "storage_texture",   "shader_register": 2, "binding_index": 3, "storage_format": "rgba16float" }
  ]
}
```

Rules that bite:

- `source` must be a **filename unique** across the manifest; duplicates abort loading.
- Also add the permutation to `Assets/Shaders/shader_permutations.json` under
  `compute_permutations`, keyed `<source>:<entry>:<permutation>` (for example
  `CS_FluidPressureSetup3D.hlsl:CS:base`). `ShaderPrecompiler` rejects a compute permutation
  whose source is not registered, and Android precompiles that list.
- `constant_count` must equal the HLSL `cbuffer` size in DWORDs and be a **multiple of 4**.
  `scripts/validation/check_fluid_constants.py` cross-checks both and fails on a mismatch; pad
  the cbuffer and the host struct together (a 29-field struct becomes 32).
- `shader_register` is the HLSL `tN`/`sN`/`uN` index, **not** the descriptor index. The registry
  rejects a duplicate `shader_register` for the same binding type (two buffers at `u0`).
- `binding_index` must be unique within the entry (also registry-enforced).
- Do not declare the same sampler register twice. It is legal HLSL but glslang auto-mapping
  gives the second a fresh binding, which WebGPU rejects at bind time;
  `check_fluid_constants.py` fails it for you.
- `storage_format` is required for `storage_texture` and drives RT format validation.
- Read-only cube textures are portable: declare `"dimension": "cube"` on a `sampled_texture`
  and every backend binds the texture's own cube view. T850's compute abstraction has no
  writable cube binding: reflection assigns `Cube` only to sampled textures and the
  backends reject it for `storage_texture`.
- Only `type` values `constants | read_only_buffer | read_write_buffer | sampled_texture |
  storage_texture | sampler` are valid.

### Constants with no scene dependency

Omit `constants_builder`. The graph executor still needs *something* for `@kernel_constants`;
a kernel with no builder fails with:

```
cannot build constants: kernel does not expose scene-driven constants
```

Either add a builder (below) or use a kernel that has one.

### Constants from camera / SceneProps

1. Add fields to `Framework/include/scene/SceneProp.h`.
2. Add a packed struct + builder in `Framework/src/utils/ComputeKernelRegistry.cpp`
   (`static_assert` the exact byte size).
3. Register the name in `ResolveConstantsBuilder`.
4. Set `"constants_builder": "<name>"` in the manifest entry.

## 3. Add the Pass to the Render Graph

`compute_extent_from` selects the dispatch grid:

```json
{
  "name": "Simulate", "target": "", "execution": "compute_if_supported",
  "compute_shader": "Shaders/CS_PbfIntegrate.hlsl", "compute_entry": "CS",
  "compute_extent_from": "ParticlePositions",
  "compute_resources": [
    { "resource": "@kernel_constants", "access": "constants",    "shader_register": 0 },
    { "resource": "ParticlePositions", "access": "buffer_write", "shader_register": 0 }
  ],
  "draws": []
}
```

- A render target gives a 2D grid; a `compute_buffers[]` name gives a 1D grid over
  `element_count`.
- `compute_resources` must declare the kernel's **complete** binding set — an extra or missing
  entry is `does not declare the kernel's complete binding layout`.
- Access values: `constants`, `sampled`, `sampler`, `storage_write`, `buffer_read`,
  `buffer_write`.
- A `storage_write` target must have `"storage": true` in `render_targets` and a colour format
  matching the kernel's `storage_format`.
- One pass may bind the same **buffer** to several registers (including two write registers);
  read/write feedback on the *same* buffer in one dispatch is rejected.
- Dispatches above 65535 groups per dimension are rejected as `[DispatchTooLarge]`.

Binding validation runs in `ComputePipeline::ValidateBindings` in the backend's
`DispatchCompute` (and in `--compute-selftest`'s CPU rule checks). Up to 32 bindings it uses a
consumed-bit mask and fixed stack arrays; above that it uses the generic set path with the same
rules. Do not add a second `ValidateBindings` call in a solver wrapper; `PbfFluid` relies on the
driver's check and only logs stage context when dispatch is rejected.

## 4. Keep the GL Twin and the Docs in Step

- Every kernel GL can load needs `<stem>.glsl` next to the `.hlsl`. GL is the only backend that
  reads the twin; Vulkan/D3D compile the HLSL. Native Metal reads `<stem>.metal` (one `.metal`
  per engine shader), declares `// T850-THREADGROUP: x y z` in the raw source, and names `T850Args`
  members by the manifest `binding_index` (not HLSL registers); `--shaderFlow spirv` exercises the
  HLSL -> SPIR-V -> MSL translator instead. See `t850-metal-backend` and
  `documentation/rendering/metal-shaders.md`.
- Generated twins carry `hlsl-sha256` in line 2. After editing the HLSL either regenerate with
  `scripts/shaders/generate_gl_compute_twins.ps1 -Force` (Windows) or, from `T850/` on Linux,
  `SPIRV_CROSS=<spirv-cross> python3 scripts/shaders/generate_gl_compute_twins.py CS_X.hlsl` (tools from
  `PATH` or `GLSLANG`/`SPIRV_CROSS`; `--check` verifies), or update the twin by hand **and** fix
  the hash, then check:

```bash
python3 T850/scripts/validation/check_gl_twins.py --shaders T850/Assets/Shaders
python3 T850/scripts/validation/check_fluid_constants.py
python3 T850/scripts/validation/check_compute_spirv.py
```

`check_compute_spirv.py` translates every `CS_*.hlsl` (manifest entry point and permutation
defines from `compute_kernels.json` / `shader_permutations.json`, plus `SEED_DIVERGENT` for
the divergent `CS_FluidSeed3D` variant and the unregistered volume kernels) with
`glslangValidator -D -V -S comp -e <entry> --auto-map-bindings --auto-map-locations -Od
--target-env vulkan1.0` and `T850_SPIRV=1 T850_VULKAN=1`, then runs
`spirv-val --target-env vulkan1.0`. `-Od` matters: without it glslangValidator post-processes
the SPIR-V and hides invalid output the engine emits. Exit codes: `0` PASS, `1` invalid shader
(the line names it), `77` SKIP when `glslangValidator` or `spirv-val` is missing (tools come
from `--glslang`/`--spirv-val`, `GLSLANG`/`SPIRV_VAL`, or `PATH`; SKIP is not PASS). The
steamdeck CI job installs `glslang-tools` and `spirv-tools` and runs it.

`check_fluid_constants.py` verifies cbuffer size against `constant_count`, the multiple-of-4
rule, and duplicate sampler registers. Note it only *scans* `CS_Fluid*.hlsl` by default — for a
new kernel family, confirm it is covered or check the counts by hand. It globs `CS_Pbf*.hlsl`
too, so the sorted PBF kernels are covered: the ten solver kernels use the 36-DWORD
`PbfConstants` (last field `Pad7`, except `CS_PbfSortedVelocity` which uses `WallFriction` — the
checker tolerates that one naming difference, as it does for `CS_PbfUpdateVelocity`);
`CS_PbfSortedAnisotropy` uses the 16-DWORD `PbfAnisotropyConstants`;
`CS_PbfSortedWhitewater`/`CS_PbfSortedDiffuse` share the 48-DWORD
`PbfWhitewaterConstants`, and `CS_PbfSortedSync` uses the 36-DWORD
`PbfConstants`.

### Sorted PBF kernels (`CS_PbfSort*`, `CS_PbfSorted*`, `CS_PbfUnsort`)

The sorted-by-cell path is the default wherever the device limits allow it; the
fixed-capacity grid path is the fallback. Host-driven, not render-graph passes:
`PbfFluid::CreatePipelines` creates all fourteen and `StepSorted` dispatches the ten
solver kernels after `CS_PbfIntegrate`. Manifest ids are
`pbf_sort_clear`, `pbf_sort_count`, `pbf_sort_sums`, `pbf_sort_blocks`,
`pbf_sort_cells`, `pbf_sort_scatter`, `pbf_sorted_density`,
`pbf_sorted_solve`, `pbf_unsort`, `pbf_sorted_velocity` (all `base` only, using the
36-DWORD `PbfConstants` cbuffer), plus the three sorted post passes
`pbf_sorted_anisotropy` (`CS_PbfSortedAnisotropy`, 16-DWORD
`PbfAnisotropyConstants`) and `pbf_sorted_whitewater` / `pbf_sorted_diffuse`
(`CS_PbfSortedWhitewater` / `CS_PbfSortedDiffuse`, shared 48-DWORD
`PbfWhitewaterConstants`), and the post-cull `pbf_sorted_sync`
(`CS_PbfSortedSync`, 36-DWORD `PbfConstants`), also `base` only. The four
post/sync kernels are listed under `shader_permutations.json` `compute_permutations`
(key `<source>:CS:base`) so Android precompiles them. Particle kernels are 64 threads; `SortSums` and
`SortCells` are **256** threads, one group per 256 bins (and declare
`threadgroup` storage **inside** the kernel body —
`threadgroup uint a[256];`, `threadgroup atomic_uint t;` — because the
Metal encoder binds only argument buffers and never calls
`setThreadgroupMemory`; a `[[threadgroup(0)]]` parameter passes without the
debug layer and fails `MTL_DEBUG_LAYER=1` with "missing Threadgroup Memory
binding"). HLSL twins use `groupshared`, GLSL twins `shared`.
`SortBlocks` is also dispatched as a single 256-thread group, but lane 0
scans **all** `blocks` block sums serially (up to 2048 at the grid limit):
a 256-entry shared scan left `BlockSums[256..]` as raw sums and corrupted
`CellStart` on grids over 65,536 bins (repro: `--pbf-radius 0.08`, 431
blocks). The serial scan is intentional: it is the whole per-frame
block-prefix pass (one short single-group dispatch over at most 2048 block
sums), and a parallel rewrite must still cover every block and preserve the
exclusive prefix before replacing it. Keep the interface/manifest unchanged if
you touch it.

Metal `T850Args` fields are named by kind + `binding_index`: `ubo0` for
constants, `ro<N>` read-only, `rw<N>` read/write (`ro1`/`rw3` etc. match
the manifest, not the HLSL `tN`/`uN` register). The sorted kernels keep
dense `t0..` / `u0..` registers in HLSL.

The three post-pass kernels reuse the sorted positions, ids and `CellStart`
left by the last substep and read the final velocities from `Velocities` by
original id; they bind no `GridBuffer` and write their original-indexed
outputs (`Anisotropy`, `Whitewater`, whitewater's secondary ring and wetness).
`Step` runs `CS_PbfSortedSync` after `CS_PbfCull` on the sorted path to mirror
`Positions[SortedIds[k]]` into `SortedPositions[k]` (so retired particles have
`w = 0` and their parked positions without an extra read-only binding).
`ComputeAnisotropy`/`ComputeWhitewater` therefore skip the fixed-capacity grid
clear/build while `HasSortedPostState()` holds (last substep sorted and sorted
capacity still matches the particle count); after a grid-fallback substep,
particle-buffer rebuild, shutdown, or a runtime rejection of a sorted post
dispatch (logged once; `m_sortedPostFallback` sends later frames to the grid
until `CreatePipelines` runs again) they use the unchanged grid kernels and
rebuild the grid. The old grid `CS_PbfAnisotropy`/`CS_PbfWhitewater`/
`CS_PbfDiffuse` kernels stay in the manifest and are created alongside the
sorted set.

Binding limits are a capability check, not a platform name: the widest
sorted kernels use 4 UAVs and 8 storage buffers (`CS_PbfSortedWhitewater`:
4 read-only + 4 read-write) and 5 read-only (dynamic) storage buffers
(`CS_PbfSortedSolve`/`CS_PbfSortedVelocity`; sorted whitewater and the other
two post passes bind 4 read-only buffers, so they fit WebGPU's default
dynamic-storage-buffer limit of 4). `PbfFluid` counts `ReadWriteBuffer` /
`ReadOnlyBuffer` (and `ReadWriteTexture`) bindings from the manifest before
creating any sorted pipeline, and enables the sorted path only when
`driver->MaxComputeUAVs()` (D3D11: 8, the feature-level 11.0 guarantee; the
sorted whitewater kernel's 4 UAVs fit), `MaxComputeStorageBuffersPerStage()`
(8 floor; sorted whitewater's 8 storage buffers fit D3D11/D3D12 and the
BaseDriver/Metal floor exactly), `MaxComputeDynamicStorageBuffersPerPipelineLayout()`,
`SupportsComputeStorageBindings()`, `MaxComputeStorageBufferBindings()`
(the highest SSBO binding index must be below the binding-point count) and
`SupportsComputeThreadGroup(64,1,1)` / `SupportsComputeThreadGroup(256,1,1)`
cover every sorted kernel, and the
reflected binding layout and threadgroup sizes match. Overrides: GL reports
`GL_MAX_COMPUTE_SHADER_STORAGE_BLOCKS` and `GL_MAX_SHADER_STORAGE_BUFFER_BINDINGS`
(sorted whitewater binds SSBO index 8, so a device with only 8 binding points
stays on the grid kernels),
Vulkan reports the physical device's
`maxPerStageDescriptorStorageBuffers`, WebGPU reports the device's
`maxStorageBuffersPerShaderStage` and
`maxDynamicStorageBuffersPerPipelineLayout` (both requested from the
adapter at device creation, falling back to 8 and 4 only if the device
does not answer; WebGPU binds read-only storage buffers with dynamic
offsets, so `maxStorageBuffersPerShaderStage` alone is not enough for
`CS_PbfSortedSolve`/`CS_PbfSortedVelocity`); D3D12/Metal keep the
self-imposed floor of 8 in `BaseDriver` and the default unlimited
dynamic-storage-buffer limit. On a device with only 4 dynamic storage
buffers the sorted path is off before a pipeline is created. On WebGPU,
compute shader-module, bind-group-layout, pipeline-layout and pipeline
creation run inside a validation error scope: a validation failure is
logged as `[WebGPU][Compute] Pipeline '<name>' failed: <Dawn text>` and
returns null without storing the message in `WebGPUContext::Health`, so the
next pipeline and the grid fallback still work; real device errors
(device loss, OOM/internal) still go through `Health::Fail` and stop the app.
If a sorted dispatch fails before `CS_PbfUnsort`, that substep falls back to the grid path
(`Predicted` untouched) and the sorted path is retried on the next
substep; only a scratch-allocation failure also disables it, until the
next `CreatePipelines` (a re-seed alone does not re-enable it). After the
unsort there is no fallback.

**HLSL rule: no buffer or texture as a function parameter.** Pass
indices/values, not `StructuredBuffer<...>`, `RWStructuredBuffer<...>`,
`Buffer<...>`, `Texture*` or `SamplerState` parameters: read the global
binding instead. glslang without optimisation produces invalid SPIR-V for a
buffer parameter (VUID-VkShaderModuleCreateInfo-pCode-08737);
`CS_PbfSortedSolve` `Collide` was the only kernel that did this.
`check_compute_spirv.py` runs every kernel through glslang `-Od` and
`spirv-val` to catch it.

The GLSL files of the sorted kernels are generated by
`scripts/shaders/generate_gl_compute_twins.py` (the ten solver/post sorted kernels and
`CS_ParticleShade.glsl` were regenerated after the last hand edits; the script writes
CRLF, a `#version 430` first line and the `GENERATED ... hlsl-sha256=...` banner).
`check_gl_twins.py` checks every GENERATED-banner twin: the `hlsl-sha256` must match the
current `.hlsl` and the twin's `layout(binding = N)` set must equal the manifest's
`binding_index` set.

- **Native Metal twin.** Add `Assets/Shaders/<Stem>.metal` next to the HLSL for every new
  compute kernel: `--shaderFlow metal` (and `auto` when present) compiles it on macOS/iOS.
  Start with `#include <metal_stdlib>` and `using namespace metal;`, put
  `// T850-THREADGROUP: X Y Z` in a comment matching the HLSL `[numthreads(X, Y, Z)]`, and
  declare `struct T850Args` with dense `[[id(n)]]` members named `<prefix><binding_index>`
  (`ubo0`, `ro4`, `rw5`, `tex2`, ...) matching `compute_kernels.json` binding indices, not HLSL
  registers. Buffer element types must match the HLSL declaration (`const device float2*` for
  `StructuredBuffer<float2>`, `device float2*` for `RWStructuredBuffer<float2>`); storage
  textures use `texture3d<float, access::write>`. Check with `compile_msl`/`native_check
  audit-all` (or `--target ios --api metal --shaderFlow metal` for a runtime check).
- **Multi-storage kernels need a capability gate.** One compute stage's buffer and storage
  texture limits are small on D3D11/SM5 (8 UAV slots; read-write buffers and storage textures
  share them) and WebGPU (defaults: 8 storage buffers and 4 storage textures per stage).
  `BaseDriver::SupportsComputeStorageBindings(readOnlyBuffers, readWriteBuffers,
  storageTextures)` reports the per-backend counts and
  `SupportsComputeThreadGroup(x, y, z)` checks per-group invocations/dimensions (Vulkan's
  minimum is 128 invocations; a 64x2x2 Sweep group needs 256). The packed water pressure
  kernels (`fluid_pressure_setup` = 1 RO + 2 RW buffers, `fluid_pressure_sweep` = 1 + 1,
  `fluid_pressure_store` = 1 RO buffer + 1 storage texture; 4x4x4 and 64x2x2) use both, fall
  back to the legacy `fluid_pressure` kernel when a check fails, and keep
  `T850_FLUID_PRESSURE_SOLVER=legacy` as a measuring switch.

- Update `documentation/rendering/render-graph.md` (schema, validation rules) and
  `documentation/rendering/compute-shader-implementation.md` (kernel behaviour) in the same
  change. Record the **verification status per backend** — do not imply D3D/GL validation that
  has not run.

## 5. Validate

```bash
# Build (Linux)
cd T850
cmake --build build/linux --target DayScene --parallel $(nproc)

# Every maintained graph still loads strictly, plus the synthetic compute fixtures
bin/SteamDeck/Release/DayScene --unattended --api vulkan --game-selftest
# Expected: 78 PASS lines, exit 0. Any FAIL blocks completion.

# CPU binding-rule checks plus arithmetic, image and volume GPU tests
bin/SteamDeck/Release/DayScene --unattended --api vulkan --compute-selftest
# Expected: "PASS: binding validation rules", compute PASS lines, exit 0.

# A scene that actually uses the pass, in compute mode
bin/SteamDeck/Release/DayScene --unattended --api vulkan --scene N \
  --postProcessMode compute --dump-frame 6 --logLevel info

# SPIR-V validity of every CS_*.hlsl with the engine's glslang -Od flags
python3 T850/scripts/validation/check_compute_spirv.py
# Exit 0 PASS, 1 names the invalid shader, 77 SKIP when the tools are missing

# Source-only guard for invalid conditional array loads (no tools needed)
python3 T850/scripts/validation/check_compute_spirv.py --conditional-only
# Exit 0 PASS, 1 names the file, line, array and condition
```

Then prove the pass really dispatched, do not assume it:

```bash
grep -E "dispatched compute|enabled compute kernel|using graphics implementation|ERROR" log
```

- `enabled compute kernel '<x>'` + `dispatched compute N x M x Z` = working.
- For the scene 7 water pressure kernels the startup line `[Fluid] Pressure solver on <api>:
  packed (CS_FluidPressureSetup3D/Sweep3D/Store3D)` proves the packed path; run again with
  `T850_FLUID_PRESSURE_SOLVER=legacy` to prove the legacy fallback still builds and runs.
- `using graphics implementation by post-process mode` = compute is off; add
  `--postProcessMode compute`.
- `compute dispatch failed; using graphics fallback` = it ran and failed; read the preceding
  ERROR. With no ERROR before it, the backend's dispatch validation returned false silently;
  `t850-error-triage` lists the causes seen so far and how to instrument it.

D3D11 compute pipelines cache their `cs.dxbc` bytecode in `ShaderDiskCache`
(`D3D11Compute.cpp`). The key contains the full source after `BuildSource`, the entry point, the
`cs_5_0` target, the Debug/Release compile flags and the driver signature with the
`d3dcompiler_47.dll` FXC version; a damaged or stale cache file falls back to a new compile, and
hits/misses use `shader.cache.hits` / `shader.cache.misses` like D3D12 compute. On Windows run
`pwsh .\scripts\validation\check_d3d11_compute_shader_cache.ps1` from `T850`: a warm scene 8 run
with `--backyard-restart-test` must report zero misses and zero `shader.compile` calls
(`[D3D11ComputeCache] PASS`, exit 0).

Windows backends cannot be built on Linux (`MSVC` + `.vcxproj` + `windows-msvc-x64` triplets).
Proton runs Windows binaries; it does not produce them. Until `scripts/build.ps1` plus a
`--game-selftest` run has happened on Windows, D3D11/D3D12 are **unvalidated** — say so.
From Linux, `t850-windows-remote-host` builds and runs D3D11, D3D12, GL and WebGPU on a Windows machine.
