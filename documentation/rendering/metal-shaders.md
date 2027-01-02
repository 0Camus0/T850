# Native Metal Shaders (`Assets/Shaders/*.metal`)

Status: verified 2026-12-29 on macOS arm64 (Apple M5, macOS 27.3.1, MSL 3.0);
translator-free iOS/`T850_METAL_NATIVE_ONLY` wiring added 2026-12-30; target
shaders and the 32-byte `ios` GBuffer packing added 2026-12-30. Every engine
shader in `T850/Assets/Shaders/` has a hand-written native Metal counterpart
(`<Stem>.metal`, with `FS_Mesh`/`FS_Quad` under `targets/<target>/`). On macOS
the Metal backend compiles those files directly with the Metal compiler — no
glslang, no SPIRV-Cross. The existing HLSL → SPIR-V → MSL translator remains as
the fallback and as the parity reference in the default macOS build; the iOS
target compiles it out and bundles the `.metal` files in `DayScene.app`.

Related documents: [shader management](shader-management.md),
[Metal backend plan](metal-backend-plan.md),
[macOS build and run](../platform/macos.md),
[iOS build and run](../platform/ios.md),
[runtime configuration](../development/runtime-configuration.md).

## Runtime flow

`Config::metalShaderFlow` (default `"auto"`; JSON config key `metalShaderFlow`)
selects the source flow. The existing `--shaderFlow` switch accepts the Metal
values next to the WebGPU/D3D12 ones:

```text
--shaderFlow auto|metal|spirv|wgsl|legacyHLSL
```

| flow | Metal backend behaviour |
|---|---|
| `auto` (default) | Try the native shader for the active target first (see [Shared includes and target shaders](#shared-includes-and-target-shaders)). If it is missing, unreadable, fails preprocessing/parsing or fails the Metal compile, log `[Metal] Native shader '<path>' failed (<reason>); falling back to SPIR-V translation` and use the translator for that shader. |
| `metal` | Strict native. A missing or failing native shader is an error (`Native shader '<path>' failed (...)`), no fallback. Anonymous/inline shaders (no `.hlsl`/`.metal` file name) still use the translator. |
| `spirv` | Strict translator; never loads native shaders. |
| `wgsl` / `legacyHLSL` | WebGPU/D3D12 flows; leave `metalShaderFlow` at `auto`. |

`--shaderFlow auto` and `--shaderFlow spirv` set both `webgpuShaderFlow` and
`metalShaderFlow`; `--shaderFlow metal` sets `metalShaderFlow` only.

Resolution: `<Stem>` is the base name of the HLSL shader without its extension
(`VS_Mesh.hlsl` → `VS_Mesh`, `Shaders/CS_Blur.hlsl` → `CS_Blur`). Graphics stages
look up `Shaders/targets/<target>/<Stem>.metal` when the stem is listed in the
active target's `targetShaders` (`FS_Mesh`, `FS_Quad` on `macos` and `ios`;
see [Shared includes and target shaders](#shared-includes-and-target-shaders)),
otherwise `Shaders/<Stem>.metal`; compute kernels look up `Shaders/<stem>.metal`
from `ComputePipelineDesc::debugName`, all through
`ResourceLocator::Instance().ReadText`.

The engine's permutation `#define` header (`ShaderBase::CreateShader`'s
`m_sourceDefines` for graphics; `ComputePipelineDesc::defines` for compute) is
passed to the native source too, plus `#define T850_METAL 1`. The source is
preprocessed with `ShaderPreprocessor` (simplecpp) so `#if/#ifdef/#elif/#define`
work as in the HLSL/GLSL/WGSL twins; non-conditional runtime build flags
(`USE_SKINNING`, pass defines, …) therefore behave identically to the HLSL
permutations.

Logs: graphics shaders log `[Metal] Shader '<vs>'/'<fs>': ... source=native`
(or `source=translated` / `source=translated (inline)`); compute pipelines log
`[Metal][Compute] Pipeline '<name>' created (... source=native|translated)`.

The translator fallback path is unchanged: `VulkanShader`-equivalent glslang
HLSL → SPIR-V → `spirv_cross::CompilerMSL` (MSL 3.0, Metal 3 argument buffers,
Tier 2) with the shared `OpType*` `OpName` `_t` rename pass
(`Framework/include/video/SpirvTypeRename.h`,
`Framework/src/video/SpirvTypeRename.cpp`, also called before Vulkan shader
module creation on `VK_KHR_portability_subset` devices) that fixes the
struct/member name collision the PBF kernels hit on MoltenVK.

Native-only builds (`T850_METAL_NATIVE_ONLY`, always on for iOS, optional
`-DT850_METAL_NATIVE_ONLY=ON` on macOS) compile out that translator. There,
`auto` and `metal` both resolve only native `.metal` files: a missing or
failing twin logs `[Metal] ... has no native .metal twin and this build has no
translator (T850_METAL_NATIVE_ONLY)` / `Native shader '<path>' failed
(<reason>)` and fails the shader, and `metalShaderFlow=spirv` is rejected at
validation time (`Metal shader flow 'spirv' requires the SPIR-V translator,
which is not compiled into this native-only (T850_METAL_NATIVE_ONLY) build;
use auto or metal`). Anonymous/inline shaders have no twin and cannot be
translated in this mode. The native path needs only `PreprocessNativeMetal`,
the `ParseNative*` parsers and Metal. See
[iOS build and run](../platform/ios.md).

## Native MSL conventions

Every `.metal` file is one stage. Every stage begins with `#include <metal_stdlib>`
and `using namespace metal;` and has no `#pragma` or string literals. Shared
stage files have no other `#include`; target stage files include shared bodies
from `include/` (see [Shared includes and target shaders](#shared-includes-and-target-shaders)).
Entry points keep the HLSL names: `vertex … VS`, `fragment … FS`, `kernel void CS`.

**Argument buffer.** One struct `T850Args`, declared unconditionally (a static
superset of the resources the stage may use; the only exception is a kernel
whose permutation changes the binding set — `CS_Arithmetic`'s
`COMPUTE_READ_INPUT` — which wraps only the extra member in `#ifdef`). Members
are declared in ascending `[[id(i)]]` order with dense ids `0..K-1`; ids are
packed by the argument encoder in declaration order (Metal requires ascending
ids, gaps are allowed but dense is simpler and keeps the layout small). The
entry takes `constant T850Args& args [[buffer(0)]]`. Stages without resources
omit `T850Args` and the argument. Declare UBO/buffer structs before
`T850Args`.

Member names encode the engine binding: `<prefix><N>`.

| declaration | kind | graphics binding | compute binding |
|---|---|---|---|
| `constant MeshFrameCB* ubo<N> [[id(i)]]` | uniform buffer | `32 + N` = HLSL `register(bN)` (slot N 0..7) | manifest `binding_index = N` (`constants`) |
| `const device T* ro<N> [[id(i)]]` | read-only buffer | `N` | `N` (`read_only_buffer`) |
| `device T* rw<N> [[id(i)]]` | read-write buffer | `N` | `N` (`read_write_buffer`) |
| `texture2d<float> tex<N>` | texture | `N` = HLSL `register(tN)` (slot N 0..31) | `N` (`sampled_texture`) |
| `texturecube<float>`, `depth2d<float>`, `depthcube<float>`, `texture3d<float>`, `texture2d<float, access::write|read_write>`, `texture3d<…>` | texture | same | same (`storage_texture` when access is write/read-write) |
| `sampler smp<N> [[id(i)]]` | sampler | HLSL sampler register `sN` | `N` (manifest binding index) |

- **Graphics sampler convention: `sampler smpN` is HLSL sampler
  register `sN`, not texture slot N.** A shared sampler is declared once and
  every texture sampled with that HLSL register uses the same `args.smpN`
  (e.g. `FS_Mesh` samples `tex16`–`tex23` with `args.smp0` for `MaterialSS`
  and `tex25` with `args.smp7` for `LightmapSS`). Compute `smpN` still
  means the `compute_kernels.json` manifest binding index. Native graphics
  sampler counts: `FS_Mesh` 14 (`smp0, smp2, smp3, smp5, smp6,
  smp7, smp8, smp9, smp10`–`smp15`), `FS_Quad` 16 (`smp0`–`smp15`),
  `FS_WireMesh`/`FS_EditorLine` 1 (`smp0` shared by both textures); max is
  16/stage, inside the Apple2/Apple5 per-stage argument-buffer limit.
  `Load()`/`read()`-only textures need no sampler. A depth texture
  (`depth2d<float>`/`depthcube<float>`) paired with a sampler marks it as
  the comparison sampler (`sample_compare`), like
  `SampleCmpLevelZero`. `textureDimension` (2D/Cube/3D) is carried on
  `ArgMember` for the compute encoder.
- **Engine sampler registers.** Native graphics samplers bind by HLSL
  register, not by the paired texture: `MetalTexture::Set(slot)` stores the
  texture's own sampler in register `slot` (for `slot < 16`) and
  `SetSampler(slot)` overwrites register `slot`, mirroring D3D11
  `PSSetSamplers(slot)` / D3D12 `samplerSlots[slot]`. Material binds call
  `Set` then `SetSampler` with the HLSL register, so register state matches
  Windows (material textures all land in `s0` in bind order; IBL in
  `s10`–`s15`, lightmap in `s7`). Text and line draws call only `Set(0)`
  and never `SetSampler`, so they keep their own texture's sampler — there
  is no previous-draw inheritance. Register state is cleared per frame;
  an unbound sampler falls back once to the paired texture's sampler, then
  to the nearest sampler, logging each fallback once per shader instance, stage
  and sampler register (the per-instance bitmask covers sampler registers 0–31).
  The translated path keeps its paired-texture binding, so `spirv` output is
  unchanged.
- Compute suffixes are the `binding_index` values from
  `Assets/Shaders/compute_kernels.json` (not the HLSL register, not the member
  position).
- All float textures use `float` (including `rgba16float`/`r32float` storage
  textures, matching the translated MSL).

**Uniform/structured buffer structs.** HLSL cbuffer packing is reproduced
exactly (field names identical to the HLSL; `packed_float3` or `float4` +
swizzle where a `float3` shares a 16-byte register with a following float).
HLSL structured-buffer element types are tight-packed (`float3` = 12 bytes in
HLSL structured buffers), so native element structs mirror the translated
reference layout (`packed_float3`, explicit pad fields) instead of relying on
MSL's 16-byte `float3`. `device T*` pointers index arrays directly; plain
scalar/vector pointers (`device uint*`, `const device float4*`) are used where
the reference wraps a runtime array (`struct X_t { T _data[1]; }`).

**Vertex inputs (VS).** `struct VSIn` members carry `[[attribute(N)]]` in
ascending order with the HLSL `VS_INPUT` types/order (`float4`
position/normal/tangent/binormal, `float2` texcoords, `float4` joints/weights,
guarded by the same `USE_*` defines); offsets are accumulated in declaration
order and must equal the HLSL vertex layout (the audit checks
components/offset against the translator). The entry is
`vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]])`.

**Varyings and outputs.** VS outputs use `[[position]]` for clip position and
`[[user(locnN)]]` for every varying; FS inputs use matching `[[user(locnN)]]`
members, fragment position via a `float4 [[position]]` parameter and front
face via `bool [[front_facing]]`. Location numbers follow the translated
reference (`VS_Mesh`/`FS_Mesh` compute them from the active `USE_*` defines so
both stages stay in sync). FS output is a struct with one `[[color(n)]]`
member per `SV_TARGETn` (`FS_Mesh` `G_BUFFER_PASS` has `color(0..6)`), `discard`
→ `discard_fragment()`. `FS_Mesh` writes no `[[depth(any)]]`: `G_BUFFER_PASS`
uses raster depth, and `SHADOW_MAP_PASS`/`DEPTH_PRE_PASS` are `fragment void FS`
functions that only run the alpha-mask discard. The translated flow matches
because `FS_Mesh.hlsl` has no `SV_Depth` either. `RADIAL_DEPTH_PASS` keeps its
own `gl_FragDepth` value in `FS_Mesh.glsl` (the only mesh pass with a custom
depth); GLES 3.0/3.1 also keeps `gl_FragDepth` in the G-buffer and shadow
passes because it has no clip control.

**Alpha-mask variant.** `FS_Mesh` gates `ApplyAlphaMask` on `#ifndef NO_ALPHA_TEST`
(set by `ShaderKey::NO_ALPHA_TEST` for OPAQUE/BLEND materials; MASK keeps the
test/discard) in `FS_Mesh.hlsl`, `FS_Mesh.glsl`, `FS_Mesh.wgsl` and the native
`FS_MeshCommon.inc` include. The preprocessor define alone decides; Metal loads the
plain fragment function (`newFunctionWithName:` only). For an opaque `SHADOW_MAP`
pipeline with no color attachments (`colorCount == 0`) the fragment function is nil
(depth-only).

**Compute.** Each kernel declares its HLSL `[numthreads(x,y,z)]` in a comment:

```metal
// T850-THREADGROUP: 8 8 1
```

The driver parses it from the raw source. Builtins use the MSL attributes
(`[[thread_position_in_grid]]`, `[[thread_position_in_threadgroup]]`,
`[[thread_index_in_threadgroup]]`, `[[threadgroup_position_in_grid]]`,
`[[threads_per_threadgroup]]`, …); `groupshared` becomes `threadgroup` with
`threadgroup_barrier(mem_flags::mem_threadgroup|mem_device)` matching the HLSL
barriers; `Interlocked*` becomes `atomic_fetch_*_explicit` on
`(device|threadgroup atomic_uint*)`.

**HLSL → MSL mapping notes.** `frac` → `fract`, `lerp` → `mix`, `rcp` →
`1.0f/x`, `mad` → `fma`, `asfloat/asuint/asint` → `as_type<…>`,
`SampleLevel(s, uv, l)` → `sample(s, uv, level(l))`, `SampleGrad` →
`sample(s, uv, gradient2d(dx, dy))`, `SampleCmpLevelZero` →
`depthTex.sample_compare(s, uv, ref)`, `Load` → `read(uint2/uint3)`,
`GetDimensions` → `get_width()/get_height()/get_depth()`, `RWTexture` writes →
`write(v, coord)`, `discard` → `discard_fragment()`. Cbuffer matrices keep the
HLSL default column-major layout, so `M * v` matches HLSL `mul(M, v)` and the
translated reference is the ground truth for any transpose/`mul` form.

## How the driver consumes a native shader

Graphics (`MetalShader::CreateShaderAPI`): resolve the target path
(`Shaders/targets/<target>/<stem>.metal` for a stem in the active target's
`targetShaders`, otherwise `Shaders/<stem>.metal`), read it, preprocess with
`PreprocessNativeMetal` (expands quoted `"include/..."` includes, strips the
`<metal_stdlib>` include, applies the define header via `ShaderPreprocessor`,
re-emits the include), parse metadata with `ParseNativeGraphicsStages` (entry
points, `[[buffer(n)]]`, `T850Args` members → `ArgMember` with
binding/kind/flags, `VSIn` → `VertexInput` + `vertexStride`), compile the
preprocessed MSL with `newLibraryWithSource` (MSL 3.0), look up the entry
functions, build the per-stage `MTLArgumentEncoder` from the parsed args
(index = id), and record the slot tables
(`cbvBindings`/`srvBindings`/`samplerBindings`). The rest of the driver (PSO
cache, per-draw encoding, dummy textures/compare sampler) is shared with the
translated path.

Compute (`MetalComputePipeline::Create`): read `<stem>.metal` (from
`debugName`), build `#define <d>\n` lines from `ComputePipelineDesc::defines`,
`PreprocessNativeMetal` → `ParseNativeThreadgroup` → `ParseNativeComputeStage`
(args, entry, `setBufferIndex`, local size) → the existing validation
(`SetValidatedLayout(desc, reflected, true)` against `compute_kernels.json`
bindings and their `storage_format`/`dimension`) → `MTLArgumentEncoder` →
PSO. The compute pipeline is created with `MTLPipelineOptionBindingInfo |
MTLPipelineOptionBufferTypeInfo`; the pointee `dataSize` of each uniform
buffer argument fills `ArgMember::uniformSize` so the declared constant count
is validated against the real struct size (the arithmetic self-test's
mismatched-count case fails as on the translator path).

## Shared includes and target shaders

`Assets/Shaders/include/` contains the shared bodies of the two
target-specific fragment shaders:

- `FS_MeshCommon.inc` — `T850Args`, `MeshMaterialCB`, `MeshFrameCB`, varyings,
  sampling/lighting/IBL helpers and the non-GBuffer FS bodies; the GBuffer
  output calls the target-supplied `T850EncodeGbufferEmissive`.
- `FS_QuadCommon.inc` — `T850Args`, helpers and all quad pass bodies; the
  deferred passes call the target-supplied `T850ReadGbufferEmissive`.
- `GBufferEmissive.inc` — the `ios` `RGBA8`/shared-exponent encode/decode
  helpers (`T850EncodeEmissive`, `T850DecodeEmissive`).

Each target directory has a thin stage file per target shader that defines the
target-specific helper and includes the shared body:

```text
Assets/Shaders/targets/macos/FS_Mesh.metal
Assets/Shaders/targets/macos/FS_Quad.metal
Assets/Shaders/targets/ios/FS_Mesh.metal
Assets/Shaders/targets/ios/FS_Quad.metal
```

`RuntimeProfile.cpp` lists these stems in the target's `targetShaders`
(`{"FS_Mesh", "FS_Quad"}` for both `macos` and `ios`). Stage files include
shared files with double-quoted paths relative to the `Shaders/` asset root:

```metal
#include "include/GBufferEmissive.inc"
#include "include/FS_MeshCommon.inc"
```

The only angle include remains `#include <metal_stdlib>` in the stage file;
`.inc` files have no `#include <metal_stdlib>` and rely on the stage's
`using namespace metal;`. `PreprocessNativeMetal` expands quoted includes through
`ResourceLocator` (`Shaders/<include path>`), de-duplicates them (include-once
by canonical include path), inserts each at the include site, and reports
missing files, invalid paths (must start with `include/`, no absolute or `..`
path, `.inc` extension), cycles and nesting deeper than 16 with `file:line`
diagnostics. Expansion runs before the simplecpp permutation preprocessing and
is compiled in `T850_METAL_NATIVE_ONLY` builds too. There is no platform
`#ifdef` in shared includes: the target file supplies the differing write/read
code, and target lookup in the driver is the platform switch.

## Pipeline targets and texture policy

`--target` (JSON `"target"`) selects the pipeline target; the default is
`macos` on macOS and `ios` on iOS (see
[runtime configuration](../development/runtime-configuration.md#pipeline-target-target--target)).
Target table:

| target | backend / flows | GBuffer `gbuffer` | required limits (Metal) |
|---|---|---|---|
| `macos` | any backend, `auto`/`metal`/`spirv` | 7 attachments, 36 B/px | tier 1, 7 attachments, 16 samplers, 31 textures, 31 buffers/stage, 16384 threadgroup, 64 MiB buffers |
| `ios` | Metal only, `auto`/`metal` (no `spirv`) | 7 attachments, 32 B/px (COLOR4 `RGBA8`) | same as `macos` except 32 B/px |

Apple targets are refused on non-Apple platforms. The startup log reports
`shaders=target` for a target with target-specific files (`macos`, `ios`) and
`shaders=shared` otherwise. A missing target file is a hard error with the exact
path and no fallback:

```text
[Metal] Native target shader missing: target='ios' shader='FS_Mesh' path='Shaders/targets/ios/FS_Mesh.metal'
```

The other 90 `.metal` files stay shared at `Assets/Shaders/`. On `macos`,
`T850EncodeGbufferEmissive` returns `float4(rgb, 0.0)` and `FS_Quad` samples
emissive as usual, so the `macos` target output is identical to the
shared-shader Metal path. On `ios`, COLOR4 is `RGBA8` with packed HDR emissive:
`FS_Mesh` writes `T850EncodeEmissive(...)`; `FS_Quad`'s `DEFERRED_PASS` and
`DEFERRED_LDR_PASS` call `T850ReadGbufferEmissive`, which computes the pixel
coordinate from `uv`, reads the texel with an unfiltered `texture.read()` and
calls `T850DecodeEmissive` — the exponent is never filtered. Emissive values
above 1.0 are preserved: the decoded range is `{0} ∪ [2^-63/255, 65536]`
(about `4.2e-22` to `6.55e4`). A cleared `RGBA8` target is `(0,0,0,0)` and
decodes to exactly `(0,0,0)`.

### Emissive packing (`RGBA8` + shared exponent)

`include/GBufferEmissive.inc` defines the encode/decode helpers:

- Clamp each input channel to `[0, 65504]`, with NaN mapped to 0 (`+inf`
  clamps to 65504, negative values and `-inf` to 0).
- If `max(rgb) <= 0`, write `(0,0,0,0)`; alpha byte `E = 0` means zero.
- Otherwise `e = clamp(ceil(log2(max(rgb))), -63, 16)`, `E = e + 64` (alpha
  byte 1..80), and each channel `rgb8 = round(rgb / 2^e * 255)` is stored as
  `rgb8/255` in R,G,B with `E/255` in alpha.
- Decode: `E = min(floor(a * 255 + 0.5), 80)`; if `E <= 0` return `(0,0,0)`;
  otherwise `rgb = floor(rgb * 255 + 0.5) / 255 * 2^(E - 64)`.

The format is an 8-bit mantissa per channel with a shared exponent: brightest
channel relative error is at most `1/255` (~0.392%), channels share the
absolute error bound `0.5 * 2^e / 255`, a channel below `2^e / 510` quantizes
to zero, and no sign bit is stored. Metal compiles with fast math, where
`isnan()` may be optimized away, so NaN detection tests the bits:
`(as_type<uint>(v) & 0x7fffffffu) > 0x7f800000u`. The packing test
`scripts/validation/emissive_pack_test.mm` compiles the real
`GBufferEmissive.inc` with the engine's Metal options (MSL 3.0, fast math
enabled) and exercises 0/negative/±inf/NaN, the 65504 clamp, every writable
exponent `E = 1..80`, a cleared RGBA8 target decoding to exactly zero, and a
CPU reference cross-check.

The texture-format policy is resolved once at Metal startup from the target
plus device capabilities and logged once with the limits:
`texture policy bcDirect=... floatCube=... border=white|edge`. BC1/2/3
upload directly when the device supports BC compression (else CPU
decompress to RGBA8); float cube maps are `RGBA32F` when 32-bit float
filtering is supported, else `RGBA16F`. Test overrides:
`T850_METAL_DISABLE_BC=1`, `T850_METAL_FORCE_HALF_CUBE=1`, and
`T850_METAL_FORCE_BORDER_EDGE=1` (forces `border=edge` on the Mac).

**Border colour.** `MTLSamplerBorderColorOpaqueWhite` exists from Apple7
on; Apple5/6 devices and the Simulator do not have it, and the Simulator
with `MTL_DEBUG_LAYER=1` aborts on it. Only depth render targets ask for a
border. So `CLAMP_TO_BORDER` depth samplers use opaque-white only when
Apple7+ is supported, otherwise clamp-to-edge (as WebGPU) with filtering
unchanged — no border-colour descriptor is created in edge mode, so the
debug layer stays clean. Set `T850_METAL_FORCE_BORDER_EDGE=1` on the Mac
to measure the white-border vs edge shadow delta; the startup log then
reports `border=edge` instead of `border=white`.

## Coverage and validation

`Assets/Shaders/` holds 90 shared top-level `.metal` files plus four
target-specific files under `targets/{macos,ios}/` (`FS_Mesh`, `FS_Quad`),
three shared `.inc` files and the 92 `.hlsl` sources:

- Graphics (14 shared top-level `.metal` files): `VS/FS`, `VS_W/FS_W`,
  `VS_Text/FS_Text`, `VS_tri/FS_tri`, `VS_EditorLine/FS_EditorLine`,
  `FS_LineFlat`, `FS_WireMesh`, `VS_Mesh`, `VS_Quad`, plus the per-target
  `FS_Mesh`/`FS_Quad` files (16 graphics shader families).
- Compute (76): the 71 `compute_kernels.json` kernels (PBF, fluid 3D/2D,
  particles, post-process, pattern/self-test kernels) plus the
  `CS_SeparableBlur`/`CS_Volume*` self-test kernels.

The native shaders were audited against the translated references and the
compute manifest across all 286 recorded graphics permutations + base/extra
mesh/quad families (skinning, fluid surface, pass variants) and every compute
kernel/permutation: entry point, `[[buffer(n)]]`, argument kinds/bindings/flags
(graphics native is a superset of the translated bindings; compute is exact),
VS inputs/stride, compute threadgroup size, Metal compilation and pipeline
reflection argument-buffer layout — including UBO and structured-buffer pointee
struct member offsets/sizes. The compute-binding check cross-checks compute
member names/types against `compute_kernels.json` and the HLSL declarations
(catches same-size binding swaps); it caught e.g. a `CS_PbfSolve` `ro3`/`ro4`
swap during authoring.

Validation scripts:

- `python3 scripts/validation/check_shader_limits.py` reads the target limits,
  GBuffer layouts and `targetShaders` from
  `Framework/src/utils/RuntimeProfile.cpp` at run time, expands
  `#include "include/..."` includes, resolves target files, and checks
  samplers/textures/buffers per stage for graphics and compute plus GBuffer
  bytes/attachments. Without `--batch` it uses the tracked
  `Assets/Shaders/shader_permutations.json` so a clean checkout works. Options:
  `--root DIR` (T850 source root; default derived from the script path),
  `--runtime-profile PATH` (alternative `RuntimeProfile.cpp` to read limits,
  layouts and target shader stems from), `--batch PATH` (reference-msl
  `batch.tsv` instead of the tracked manifest), `--target macos|ios|all`
  (default `all`), `--verbose` (print an `OK` line for every checked `.metal`
  file). Run from `T850/` or pass `--root T850` from the repository root.
- `python3 scripts/validation/check_sampler_registers.py` audits native `smpN`
  against the HLSL `register(sN)` assignment over shared and target files,
  include-expanded. Options: `--root DIR` (T850 source root) and `--stem NAME`
  (check only one shader stem, for example `--stem FS_Mesh`).
- `scripts/validation/emissive_pack_test.mm` tests the `RGBA8`/shared-exponent
  encode/decode helpers with the engine's MSL options, as described under
  [Emissive packing](#emissive-packing-rgba8--shared-exponent). Build and run
  from the `T850/` source root:
  `xcrun clang++ -std=c++17 -fobjc-arc -framework Metal -framework Foundation scripts/validation/emissive_pack_test.mm -o build/emissive_pack_test`
  then `./build/emissive_pack_test`.
- `scripts/compare_dumps.py --decode-ios-emissive` decodes the raw
  `RT_Dump_GBuffer_Emissive.rgba` sidecar written on the `ios` target before
  comparing it with a `macos` dump; final frame and deferred result compare
  directly.

Verified on the final tree (Release, Apple M5, 2026-12-29):

- Native-shader audit: PASS (0 failed, 0 missing across the native
  `.metal` files).
- `--shaderFlow metal` (strict native, no translator): scenes 0–8, `--game-selftest`
  78 PASS, `--compute-selftest` PASS, `--fluid-selftest` PASS, scene 7
  `--backyard-selftest` 13 gates PASS, `backyard8_regression.py --shader-flow metal`
  9/9 captures + 2 levels PASS, T8ditor `--dump-frame 30` with editor UI, 0
  `[ERROR]` on scenes 1/7/8; logs show `source=native` for every named shader
  and kernel.
- Pixel parity: running scenes 1/7/8 with `--api metal --shaderFlow metal` and
  comparing scene 1/7 dumps (with `scripts/compare_dumps.py`) matches the Vulkan
  baselines like the `spirv` flow (scene 1 ~0.0%, scene 7 ~0.5%), and the
  strict-metal scene 1 dumps match strict-`spirv` dumps. Scene 8's reference is
  `scripts/validation/backyard8_regression.py` (passes with the native PBF
  kernels); native and translated Metal differ by 0.3%, the same as two runs of
  one build. MoltenVK also renders scene 8 and passes the same regression since
  2026-12-31 (shared SPIR-V type-name rename; frame 90 logs 0 `[ERROR]`).
- `--shaderFlow auto` resolves every named shader/kernel to native; inline
  shaders and `--shaderFlow spirv` exercise the translator fallback.
- `MTL_DEBUG_LAYER=1` runs are clean.
- Target shaders: `macos` target output matches the shared-shader Metal path;
  `--target ios` on the Mac selects the 32 B/px layout with packed emissive
  COLOR4 (`targets/ios` shaders, `shaders=target`). On the iPhone 17e Simulator
  scenes 0, 1 and 4 draw undistorted (scenes 1 and 4 under
  `MTL_DEBUG_LAYER=1`); on the iPhone 17 Simulator, all nine scenes 0–8 ran
  without errors on 31 December 2026 (Metal, self-tests included; scene 0 also
  landscape and rotated while running); no physical device has been tested.

## Adding or changing a shader

1. Change the HLSL source (source of truth) and the `.metal` twin with the same
   branch structure/defines. A `targetShaders` stem (`FS_Mesh`, `FS_Quad`)
   lives under `targets/<target>/` and includes the shared body from
   `include/`.
2. Compile-check the twin by running a scene that uses the affected shader
   with `--api metal --shaderFlow metal` (see the commands in
   [macOS build and run](../platform/macos.md)); a missing or invalid `.metal`
   fails with `[Metal] Native shader ... failed`.
3. Run the strict-metal and default gates on the scenes that use the shader
   (`--shaderFlow metal` vs `--shaderFlow spirv` dumps compared with
   `scripts/compare_dumps.py`).
4. When adding a new compute kernel, register it in `compute_kernels.json` and
   name the `T850Args` members with the manifest `binding_index` values.

## Limitations

- The default macOS build keeps the fallback translator (it serves
  `--shaderFlow spirv`, inline/test shaders, and the MoltenVK Vulkan backend).
  `-DT850_METAL_NATIVE_ONLY=ON` (always on for iOS) compiles it out: glslang,
  SPIRV-Cross and the Vulkan sources are dropped and only the native path is
  built.
- MSL is compiled at runtime with `newLibraryWithSource`; there is no
  precompiled `.metallib`/`MTLBinaryArchive` cache yet (same as the translated
  path, which also compiles at pipeline creation).
- `--shaderFlow auto` falls back per shader on any native failure; the warning
  line identifies the path and reason.
- Shaders created from inline source strings (unnamed shaders, e.g. some test
  fixtures) keep using the translator; they have no `.metal` file.
- The iOS app bundle (`T850/bin/iOS/<Config>/DayScene.app`) copies
  `Assets/Shaders/` (the 90 shared `.metal` files, the four target files under
  `targets/`, `include/`, and the HLSL/GLSL/WGSL twins) and the other asset
  folders into the bundle; `T850_METAL_NATIVE_ONLY` is forced on for iOS. See
  [iOS build and run](../platform/ios.md).
