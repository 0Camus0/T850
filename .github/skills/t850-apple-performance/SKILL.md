---
name: t850-apple-performance
description: "Use when measuring frame time or GPU time on Mac (or the iOS Simulator) without fooling yourself: two frames in flight, Metal against translated shaders, Instruments, --profileGpu, and what the Simulator cannot tell you. No number without a stated build, scene and size."
argument-hint: "State scene, API and shader flow, configuration, frames in flight, window size, and whether this is a timing run or a picture comparison."
---

# T850 Apple Performance

Measure one thing at a time, on one binary, and say the build, scene,
size and frames-in-flight count with every number. A number without
those four is not a measurement.

## 1. Compare variants honestly

A Mac GPU changes its clock by a factor of up to 2.7 between frames,
not only between runs, so two single runs say nothing. If the setting can be switched while
running, compare the two variants inside one run, switching about
every 20 frames (the shader/draw rule in `t850-profiling`; the
`--benchmarkMatrix` form switches API, resolution and onscreen /
offscreen runs in one process). Otherwise use at least 5 alternating
pairs of separate runs, same binary and workload, and report the
median. Queue depth and frame pacing must not switch inside one run:
the longer queue refills after each switch and flatters itself.

## 2. Frames in flight

Metal defaults to **2** frames in flight (`T850_METAL_FRAMES=1|2|3`,
out-of-range values ignored); Vulkan (MoltenVK) defaults to 2 queued
frames with three swapchain images (`T850_VULKAN_FRAMES=1|2|3`). The
driver invariants behind this (ring sizes, readback delivery, caches)
live in `t850-metal-backend`; the startup log prints
`Frames in flight=N, per-slot rings const=... arg=...`.

Do not switch frame counts inside one run for pacing or queue depth
(see section 1). The
Vulkan default of 2 puts scene 7's ball water level one frame earlier
than `=3`, so use `T850_VULKAN_FRAMES=3` for byte-identical scene 7
pictures (see `t850-metal-backend` for the pixel-difference figures).

## 3. GPU time: --profileGpu

`--profileGpu` needs a build with `-DT850_ENABLE_GPU_PROFILING=ON`
(default OFF). On a normal build it fails before assets load:

```text
GPU timestamp profiling is not compiled into this build; rebuild with T850_ENABLE_GPU_PROFILING=1
```

Build a profiling binary from the repository root:

```bash
cmake -S T850 -B T850/build/macos-profile -G Ninja -DCMAKE_BUILD_TYPE=Release -DT850_ENABLE_GPU_PROFILING=ON -DT850_BUILD_EDITOR=OFF -DT850_PLATFORM_MACOS=ON
cmake --build T850/build/macos-profile --target DayScene -j 4
```

That build still writes `T850/bin/macOS/Release/DayScene`, overwriting
the normal Release binary. Rebuild the normal configuration afterwards
if you need it again. Run from the output directory:

```bash
cd T850/bin/macOS/Release
../../../scripts/macos/run-safe.sh 120 ./DayScene --api metal --scene 1 --profileGpu --profileGpuFrames 30 --profileGpuPasses whole-frame --unattended --logLevel error
```

The run writes `logs/gpu_profile.json` beside the binary. Check
`framesValid` equals `framesRequested` and read `timestampSource`
(`counter-sample-buffer` when the Metal common-counter set is used,
`command-buffer` on the whole-frame fallback). Whole-frame time is
first-encoder start to last-encoder end, not wall time. `--profileGpu`
and `--profileCpuOnly` are mutually exclusive. Use `--logLevel error`
for timing runs; the default logging adds cost.

A profiling build changes compute timing: compute encoders split per
kernel so counters can sample between dispatches. Do not compare a
profiling build against a normal build as if they were the same code.

## 4. Metal against translated shaders

For speed, compare `--shaderFlow metal` against `--shaderFlow spirv`
on the same scene and size, with the same alternating-pair / median
rules as section 1. Never use `MTL_DEBUG_LAYER=1` for speed: it adds
cost. Use the debug layer only for correctness; picture comparison,
`source=native` / `source=translated` gates, seeds and dump
comparison belong to `t850-metal-shaders`.

`--regressionFixedDt` is limited to 60 FPS (it sleeps to the fixed
step), so it cannot measure faster throughput. Use it for picture
comparison, not for peak frame rate.

## 5. Instruments and other tools

Record one Metal System Trace with `xctrace` (from the output
directory):

```bash
xcrun xctrace record --template "Metal System Trace" --output /tmp/t850-metal.trace --time-limit 30s --no-prompt --launch -- /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$HOME" ./DayScene --api metal --scene 1 --dump-frame 5 --unattended --logLevel error
```

Start the program with `env -i` and only the variables it needs: a
trace stores the whole environment, including secrets. `env` must be
the absolute `/usr/bin/env` because `xctrace --launch` does not resolve
bare names. The `run-safe.sh` form also works (absolute wrapper path,
same `--launch --` shape). The trace can be large (tens of MB for a
few frames); delete the temp trace after reading it. This command
exits 0 and the trace shows Metal, GPU and Display tracks.
`MTL_DEBUG_LAYER=1` is validation, not a timing tool: it adds cost.
For engine-side timing, `t850-macos-build-run` has a verified
`--benchmark --benchmarkFrames` command and `t850-profiling` has the
`--profileGpu` / `--benchmarkNoPresent` / `--benchmarkHoldFrame` /
`--benchmarkFrames` forms; keep `--logLevel error` for timing runs.

## 6. What the Simulator cannot tell you

The iOS Simulator reports `device='Apple iOS simulator GPU'` and runs
on the Mac GPU. It proves build, launch, Metal paths, dumps and
self-tests; it does not prove physical-device GPU time, thermal
behaviour, or device power. Report Simulator numbers as Simulator
numbers, never as iPhone numbers. Physical-device GPU timing has not
been tested.

## 7. Do not fool yourself

- Check the logged size first: `[LinuxFramework] Metal runtime ready (WxH)`.
  A normal window clamps to the visible screen. Use `--offscreen` for
  exact-size timings and verify `hidden=1` and the logged size.
- Do not run GPU work while someone else measures performance. Use the
  build and Simulator locks from `t850-macos-build-run` and
  `t850-ios-build-run`.
- `--profileGpu` samples are completion-qualified: a frame's GPU time
  is recorded when its slot is reused, `framesInFlight` frames later.
  Do not wait in the consume path to make a test pass.

## Tested / not tested

Tested: `--profileGpu` whole-frame runs (30/30 valid, counter-sample
source) and a Metal System Trace via `xctrace` (Metal/GPU/Display
tracks). Not tested: physical-device GPU timing and thermal behaviour,
and frame times under Instruments compared against `--profileGpu`.

Source: [GPU timestamp profiling](../../../documentation/rendering/gpu-timestamp-profiling.md),
[profiling skill](../t850-profiling/SKILL.md),
[Metal backend plan](../../../documentation/rendering/metal-backend-plan.md).
