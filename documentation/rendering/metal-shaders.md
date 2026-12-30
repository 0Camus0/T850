# Native Metal Shaders (`Assets/Shaders/*.metal`)

Status: verified 2026-12-29 on macOS arm64 (Apple M5, macOS 27.3.1, MSL 3.0);
translator-free iOS/`T850_METAL_NATIVE_ONLY` wiring added 2026-12-30. Every
engine shader in `T850/Assets/Shaders/` has a hand-written native Metal
counterpart (`<Stem>.metal`). On macOS the Metal backend compiles those files
directly with the Metal compiler — no glslang, no SPIRV-Cross. The existing
HLSL → SPIR-V → MSL translator remains as the fallback and as the parity
reference in the default macOS build; the iOS target compiles it out and bundles
the `.metal` files in `DayScene.app`.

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
| `auto` (default) | Try the native `Shaders/<Stem>.metal` first. If it is missing, unreadable, fails preprocessing/parsing or fails the Metal compile, log `[Metal] Native shader '<path>' failed (<reason>); falling back to SPIR-V translation` and use the translator for that shader. |
| `metal` | Strict native. A missing or failing native shader is an error (`Native shader '<path>' failed (...)`), no fallback. Anonymous/inline shaders (no `.hlsl`/`.metal` file name) still use the translator. |
| `spirv` | Strict translator; never loads native shaders. |
| `wgsl` / `legacyHLSL` | WebGPU/D3D12 flows; leave `metalShaderFlow` at `auto`. |

`--shaderFlow auto` and `--shaderFlow spirv` set both `webgpuShaderFlow` and
`metalShaderFlow`; `--shaderFlow metal` sets `metalShaderFlow` only.

Resolution: `<Stem>` is the base name of the HLSL shader without its extension
(`VS_Mesh.hlsl` → `VS_Mesh`, `Shaders/CS_Blur.hlsl` → `CS_Blur`). Graphics stages
look up `Shaders/<vsStem>.metal` and `Shaders/<fsStem>.metal`, compute kernels
look up `Shaders/<stem>.metal` from `ComputePipelineDesc::debugName`, all through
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
Tier 2) with the `OpType*` `OpName` `_t` rename pass that fixes the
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

Every `.metal` file is one stage and is self-contained: it begins with
`#include <metal_stdlib>` and `using namespace metal;` (no other `#include`, no
`#pragma`, no string literals). Entry points keep the HLSL names: `vertex … VS`,
`fragment … FS`, `kernel void CS`.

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
| `sampler smp<N> [[id(i)]]` | sampler | paired with `tex<N>` (texture slot N) | `N` (`sampler`) |

- Graphics samplers are paired to the texture slot they sample (the engine
  binds one sampler per texture slot through `SetTextureParams`), not the HLSL
  `sN` register when they differ; `Load()`/`read()`-only textures need no
  `smpN`. A depth texture (`depth2d<float>`/`depthcube<float>`) paired with a
  sampler marks it as the comparison sampler (`sample_compare`), like
  `SampleCmpLevelZero`. `textureDimension` (2D/Cube/3D) is carried on
  `ArgMember` for the compute encoder.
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
member per `SV_TARGETn` (`FS_Mesh` `G_BUFFER_PASS` has `color(0..6)` plus
`[[depth(any)]]`; `SHADOW_MAP_PASS` outputs only depth), `discard` →
`discard_fragment()`.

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

Graphics (`MetalShader::CreateShaderAPI`): read `<stem>.metal`, preprocess with
`PreprocessNativeMetal` (strips the `<metal_stdlib>` include, applies the
define header via `ShaderPreprocessor`, re-emits the include), parse metadata
with `ParseNativeGraphicsStages` (entry points, `[[buffer(n)]]`, `T850Args`
members → `ArgMember` with binding/kind/flags, `VSIn` → `VertexInput` +
`vertexStride`), compile the preprocessed MSL with
`newLibraryWithSource` (MSL 3.0), look up the entry functions, build the
per-stage `MTLArgumentEncoder` from the parsed args (index = id), and record
the slot tables (`cbvBindings`/`srvBindings`/`samplerBindings`). The rest of
the driver (PSO cache, per-draw encoding, dummy textures/compare sampler) is
shared with the translated path.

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

## Coverage and validation

`Assets/Shaders/` holds 75 `.metal` files next to the 75 `.hlsl` sources:

- Graphics (16): `VS/FS`, `VS_W/FS_W`, `VS_Text/FS_Text`, `VS_tri/FS_tri`,
  `VS_EditorLine/FS_EditorLine`, `FS_LineFlat`, `VS_WireMesh` pairs:
  `VS_Mesh` + `FS_Mesh` + `FS_WireMesh`, `VS_Quad` + `FS_Quad`.
- Compute (59): the 54 `compute_kernels.json` kernels (PBF, fluid 3D/2D,
  particles, post-process, pattern/self-test kernels) plus the
  `CS_SeparableBlur`/`CS_Volume*` self-test kernels.

`build/metal-port/native-check/native_check` (`NATIVE-CHECK.md` there) parses and audits
every native shader against the translator and the manifest:

```bash
./build/metal-port/native-check/native_check audit-all
```

It checks, for all 286 recorded graphics permutations + base/extra mesh/quad
families (skinning, fluid surface, pass variants) and every compute
kernel/permutation: entry point, `[[buffer(n)]]`, argument kinds/bindings/flags
(graphics native is a superset of the translated bindings; compute is exact),
VS inputs/stride, compute threadgroup size, Metal compilation and pipeline
reflection argument-buffer layout — including UBO and structured-buffer pointee
struct member offsets/sizes. `build/metal-port/native-tools/check_compute_bindings.py`
cross-checks compute member names/types against `compute_kernels.json` and the
HLSL declarations (catches same-size binding swaps); it and the audit caught
e.g. a `CS_PbfSolve` `ro3`/`ro4` swap during authoring.

Verified on the final tree (Release, Apple M5, 2026-12-29):

- `native_check audit-all`: PASS (0 failed, 0 missing; see
  `build/metal-port/REVIEW-native-*.md` for the cross-review record).
- `--shaderFlow metal` (strict native, no translator): scenes 0–8, `--game-selftest`
  78 PASS, `--compute-selftest` PASS, `--fluid-selftest` PASS, scene 7
  `--backyard-selftest` 13 gates PASS, `backyard8_regression.py --shader-flow metal`
  9/9 captures + 2 levels PASS, T8ditor `--dump-frame 30` with editor UI, 0
  `[ERROR]` on scenes 1/7/8; logs show `source=native` for every named shader
  and kernel.
- Pixel parity: `metal_flow_check.sh --flow metal` matches the Vulkan
  baselines like the `spirv` flow (scene 1 ~0.0%, scene 7 ~0.5%) and the
  strict-metal dumps match strict-`spirv` dumps; scene 8's
  `backyard8_regression` passes with the native PBF kernels.
- `--shaderFlow auto` resolves every named shader/kernel to native; inline
  shaders and `--shaderFlow spirv` exercise the translator fallback.
- `MTL_DEBUG_LAYER=1` runs are clean.

## Adding or changing a shader

1. Change the HLSL source (source of truth) and the `.metal` twin with the same
   branch structure/defines.
2. Compile-check the twin for the affected permutations:
   `build/metal-port/compile_msl Assets/Shaders/<Stem>.metal [DEFINE ...]`
   (see `build/metal-port/reference-msl/perm_defines/` for the recorded define
   sets; `build/metal-port/reference-msl/` holds translated reference MSL and
   metadata generated with `refgen`).
3. Run `native_check check`, `audit-graphics`/`audit-compute` or `audit-all`,
   then the strict-metal and default gates on the scenes that use the shader
   (`--shaderFlow metal` vs `--shaderFlow spirv` dumps).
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
  `Assets/Shaders/` (the 75 `.metal` files plus the HLSL/GLSL/WGSL twins) and
  the other asset folders into the bundle; `T850_METAL_NATIVE_ONLY` is forced
  on for iOS. See [iOS build and run](../platform/ios.md).
