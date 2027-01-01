---
name: t850-metal-shaders
description: "Use when adding or changing a T850 shader for Metal: HLSL source to GLSL and Metal twins for macos and ios targets, which checks to run, picture comparison, or buffer/sampler limits. Covers native .metal twins, target shaders, compute threadgroups, and shader flow gates."
argument-hint: "State the shader stem (graphics or CS_ kernel), HLSL change, target(s) affected (macos/ios), and which scenes use it."
---

# T850 Metal Shaders

HLSL is the source of truth. Every engine shader has a hand-written `.metal`
twin. Compute kernels have a GLSL twin too, but not every one is generated:
most `CS_*.glsl` files are generated from their HLSL source (checked by
`check_gl_twins.py`), eight are hand-written, and `CS_SeparableBlur.hlsl`
has no `.glsl` twin (it is not in `compute_kernels.json`). The Metal backend
compiles `.metal` directly (MSL 3.0); the HLSL -> SPIR-V -> MSL translator
is the fallback on macOS and is compiled out for iOS and native-only macOS.

Counts from the current tree: 90 shared top-level `.metal` files plus 4
target-specific files (`targets/macos` and `targets/ios`, each with
`FS_Mesh.metal` and `FS_Quad.metal`). Verify with the checks below rather
than quoting counts from memory.

## 1. Where the twin goes

| Change | Files |
|---|---|
| Shared graphics shader | `T850/Assets/Shaders/<Stem>.hlsl` and `T850/Assets/Shaders/<Stem>.metal` |
| `FS_Mesh` or `FS_Quad` | `T850/Assets/Shaders/targets/macos/<Stem>.metal` and `T850/Assets/Shaders/targets/ios/<Stem>.metal`; shared body in `T850/Assets/Shaders/include/*.inc` |
| Compute kernel `CS_X` | `CS_X.hlsl`, `CS_X.metal`, generated `CS_X.glsl`, and an entry in `T850/Assets/Shaders/compute_kernels.json` |

Target files include the shared body from `include/` and define only the
target-specific GBuffer emissive encode/decode. `macos` uses 7 GBuffer
attachments at 36 B/px; `ios` uses 7 attachments at 32 B/px (COLOR4
`RGBA8`). A missing target file is a hard error naming target, shader and
exact path. The startup log reports `shaders=target` for `macos` and `ios`.

Argument binding: one Metal 3 argument buffer per stage, `[[id(i)]]` order
from the emitted `T850Args`. UBO `bN` maps to buffer `32 + N`; buffers and
textures use slot `N`; graphics samplers use HLSL register `sN`, not the
paired texture slot. Compute kernels declare `// T850-THREADGROUP: x y z`
in the raw `.metal` source and use `compute_kernels.json` `binding_index`,
not HLSL registers. See `t850-compute-kernel` for kernel registration and
the constants builder.

## 2. Static checks (run from `T850/`)

```bash
cd T850
python3 scripts/validation/check_shader_limits.py
python3 scripts/validation/check_sampler_registers.py
python3 scripts/validation/check_gl_twins.py
python3 scripts/validation/check_fluid_constants.py
python3 scripts/validation/check_compute_spirv.py --conditional-only
python3 scripts/validation/check_compute_spirv.py
```

`check_shader_limits.py` reads target
limits and GBuffer layouts from the runtime profile and checks samplers,
textures and buffers per stage for both `macos` and `ios` (92 files each
at the time of writing). `check_sampler_registers.py` audits native `smpN`
against HLSL `register(sN)`. `check_gl_twins.py` checks every generated GLSL
twin against its HLSL source and registered bindings. The per-target limits
it enforces include 16 samplers, 31 textures and 31 buffers per stage,
16384 threadgroup-memory bytes and 64 MiB buffer length.

After editing HLSL, regenerate the GLSL twin (see `t850-compute-kernel`
for the generator command and `--check` mode). New cbuffer members go at
the end, padded to a 16-byte row, mirrored in the C++ struct.

### `check_compute_spirv.py`

It translates every `CS_*.hlsl` with
`glslangValidator -D -V -S comp -e <entry> --auto-map-bindings
--auto-map-locations -Od --target-env vulkan1.0` and validates the
result with `spirv-val --target-env vulkan1.0`. Tools come from
`--glslang`/`--spirv-val`, then the `GLSLANG`/`SPIRV_VAL` environment
variables, then `PATH`. When either tool is missing it prints a `SKIP`
line and exits `77` (never `PASS`). `--conditional-only` stops after
the source rule and needs no tools, no manifest.

The rule behind it: HLSL evaluates both sides of `?:`, `&&` and `||`,
so an index must be valid even when its result is not used. A load
that was only in range on the selected side read past the end of a
buffer and made Arm Mali GPUs lose the device. `--conditional-only`
flags array loads in a branch/condition operand when the index
shares identifiers with its guarding condition and no simple bound
(`min`/`max`/`clamp`, trailing numeric mask) is visible on the index
or a simple local definition it refers to; it never reports an
array load whose index is independent of the condition.

## 3. Run gates

Build first with `t850-macos-build-run`. From the output directory:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow metal --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow spirv --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --shaderFlow metal --target ios --scene 1 --width 1280 --height 720 --dump-frame 1 --regressionFixedDt 0.0166666667 --unattended --logLevel info
../../../scripts/macos/run-safe.sh 120 ./DayScene --game-selftest --shaderFlow metal --unattended
../../../scripts/macos/run-safe.sh 120 ./DayScene --compute-selftest --api metal --unattended
../../../scripts/macos/run-safe.sh 120 ./DayScene --fluid-selftest --api metal --unattended
```

Gate rules:

- `metal` (strict native): exit 0, 0 `[ERROR]`, only `source=native`.
- `spirv` (strict translation): exit 0, 0 `[ERROR]`, only
  `source=translated`.
- `--target ios` on macOS: check `target='ios' ... shaders=target` and
  32 B/px in the startup log.
- A missing or failing `.metal` twin fails with
  `[Metal] Native shader ... failed` under `metal`; under `auto` the
  translator covers that one shader and logs the fallback.
- For iOS, also run the Simulator self-test and scene 4 from
  `t850-ios-build-run`. iOS accepts only `auto` or `metal`.

## 4. Compare pictures

Dump the same scene under both flows, then compare:

```bash
python3 T850/scripts/compare_dumps.py --help
python3 T850/scripts/compare_dumps.py REFERENCE_DIR CANDIDATE_DIR
```

Replace the two directories with real `dumps_metal_f<N>_*` paths. Use the
same scene, frame and fixed step (`--regressionFixedDt 0.0166666667`), and
add `--backyard-spawn-seed 1` for repeatable scene 7 dumps. Match the
`NOISE_RAW(4x4)` log line between baseline and candidate before attributing
a difference to a shader change. For an `ios` target dump against a
`macos` dump, pass `--decode-ios-emissive` (see `python3
T850/scripts/compare_dumps.py --help`).

## 5. Buffer and sampler limits

Check the startup limit log before blaming a shader: it lists
`maxColorAttachments`, `maxColorBytesPerPixel`, `maxSamplersPerStage`,
`maxTexturesPerStage`, `maxBuffersPerStage`, `maxThreadgroupMemoryBytes`,
`maxBufferLengthBytes` and `argumentBufferTier`. On the iPhone 17 Simulator
the logged device caps were 16 samplers, 31 textures, 31 buffers, 16384
threadgroup bytes and 268435456 buffer bytes against the 32 B/px `ios`
need. If a stage exceeds a limit, reduce bindings in the twin, do not
raise a flag. `T850_METAL_FORCE_BORDER_EDGE=1` forces edge clamp on Apple7+
Macs when a border-colour path shows up under `MTL_DEBUG_LAYER=1`.

## 6. Tested / not tested

Tested: the static checks above, both shader flows, the `ios` target
on macOS and in the Simulator, and the compute/fluid self-tests.
Not tested: a new compute kernel end to end (use `t850-compute-kernel`),
physical-device shader limits (Simulator caps only), and a precompiled
`.metallib` cache (there is none yet; MSL compiles at pipeline
creation). The full `check_compute_spirv.py` run needs `glslangValidator`
and `spirv-val` on `PATH` or via `GLSLANG`/`SPIRV_VAL`; without them
it reports SKIP, exit 77, and `--conditional-only` is the tool-free
gate.

Source: [native Metal shaders](../../../documentation/rendering/metal-shaders.md)
and [compute kernel skill](../t850-compute-kernel/SKILL.md).
