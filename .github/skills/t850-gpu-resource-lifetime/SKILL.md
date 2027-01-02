---
name: t850-gpu-resource-lifetime
description: "Use when changing or debugging T850 D3D12/Vulkan/D3D11/OpenGL resource creation, uploads, staging buffers, descriptors, samplers, command submission, fences, frame completion, swapchains, buffer retirement, GPU memory growth, validation errors, device removal, or API-specific rendering lifetime bugs."
argument-hint: "State API, resource type, create/update/destroy path, frame lifecycle, validation message, and whether the issue is correctness, synchronization, or memory."
---

# T850 GPU Resource Lifetime

Use this workflow for renderer ownership and synchronization changes. Keep scene/framework code API-neutral; typed backend operations belong in the owning backend or strategy.

## 1. Establish the Lifecycle

Before editing, write the concrete lifetime:

```text
CPU owner
creation thread
GPU-visible allocation
upload/staging allocation
command list/buffer that references it
submission fence/frame index
last legal use
retirement owner
actual destruction point
```

If any item is unknown, read one owning backend and one caller before changing code.

Primary owners:

```text
Framework/include/video/BaseDriver.h
Framework/src/video/BaseDriver.cpp
Framework/include/video/<api>/
Framework/src/video/<api>/
Framework/include/scene/MutableMesh.h
Framework/src/scene/MutableMesh.cpp
Framework/src/debug/ProfilerGpuBackend.cpp
FrameworkImGui/src/ImGui*Backend.cpp
DayScene/Application.cpp
```

## 2. Frame Lifecycle Contract

Every rendered frame follows:

```text
WaitForFrameSlot        (before ProcessInput; D3D12, Vulkan, Metal; BeginFrame reuses it)
BeginFrame
record rendering and overlays
EndFrame / profiler resolution
CompleteFrame(Present or SubmitNoPresent)
```

`BaseDriver::WaitForFrameSlot()` is empty by default and implemented by D3D12,
Vulkan and Metal. The Win32Framework and LinuxFramework loops call it once per
frame before `ProcessInput()` (Android Vulkan and WebGPU have no early call;
Android waits in `BeginFrame()`); `BeginFrame()` calls the
same function and the frame waits at most once. Its duration is telemetry scope
`gpu.frame_slot_wait` (buffered and published at the next `BeginFrame` with an
active telemetry frame, because the early call runs outside the telemetry
frame; a sample with no active frame stays pending).

On Vulkan the opt-in GPU timestamp profiler calls `EndFrame()` immediately before `vkEndCommandBuffer` inside `CompleteFrame`, in both the present and `SubmitNoPresent` branches and after the pre-present overlay callback. `ClearWithColor` must not end that frame.

A rendered frame must be submitted exactly once. Skipping first-frame submission or presenting a command buffer twice desynchronizes:

- frame allocators;
- command lists/buffers;
- swapchain image indices;
- ImGui per-image resources;
- descriptor pools;
- timestamp queries;
- retired resources.

Do not fix a frame-index mismatch by adding an unexplained extra buffer slot. Prove the missing/duplicate lifecycle transition first.

## 3. Ownership Rules

- `BaseDriver`, backend API objects, resource registries and `ShaderProgramCache` are render-thread-affine. Debug builds assert shader-cache access from the creating thread; a mutex does not make backend API calls safe from workers.
- Resource registry owns managed textures; scenes do not destroy registry-owned textures.
- Cache entries are immutable after acquisition; create variants instead of mutating shared materials.
- Backend upload staging must remain alive until its submission fence signals.
- Shared frame constants (`RenderMesh::SharedFrameConstants`) are render-thread-affine and reused by mesh kind and exact camera/light/parallax key. `Commit()` updates the system copy and forgets tracker slot 0 so the next bind re-emits `Set()`; D3D12 root bindings rebind through `MeshDrawStateTracker::BindConstantBuffer()` after `OnShaderChanged()` clears tracked slots.
- Shared frame constants are process-global GPU objects: `SharedFrameConstants::ReleaseAll()` releases both cached buffers and clears the entries, is safe when empty and idempotent, and runs from `BaseDriver::DestroyShaders()` (the common path of all six backends' `DestroyDriver()`, after the last GPU work and before device/Vulkan-allocator/WebGPU context-state destruction; covers `ChangeAPI`, Android runtime recreation and WebGPU device recovery). Device/API-object address equality in `Acquire()` is only a second guard because addresses are reused after driver recreation.
- Rule: never add a process-global GPU object without a release in the driver shutdown path; do not rely on process exit or pointer-address changes to retire it.
- Pending asynchronous compute readback staging buffers are GPU-owned and released in `DestroyDriver()` after the GPU is idle: Vulkan destroys every `m_pendingReadbacks` VMA staging buffer before `vmaDestroyAllocator()` (persistently mapped allocations are destroyed with `vmaDestroyBuffer()`, not `vmaUnmapMemory()`), D3D12 resets every `m_pendingReadbacks` resource, and Metal erases the compute state (`ReleaseMetalComputeState`) so its `__strong` `MTLBuffer`s release before the device and queue. A cancelled load can leave compute staging live, so this must not depend on normal frame counts.
- Shutdown order: `FlushGPUResources()`, then `DestroyAssets()` (which shuts down ImGui while the driver is alive), then `DestroyDriver()`. A quit during `App::CreateAssets()` (window close, Escape, SIGINT/SIGTERM) must still reach `DestroyAssets()`; `LinuxFramework` tracks `m_assetsCreated` because `m_inited` is already false when the quit arrived during loading. Otherwise `ImGuiSystem::Shutdown()` runs after the driver or framework is gone and aborts (Vulkan) or crashes (Metal).
- **Loading-cancellation ownership:** `LoadingProgress::RequestFrame()` can throw `LoadingCancelled` from inside `BaseDriver::CreateShader()`, `CreateTexture()`, `CreateRT()`, a `ScopedStep` destructor, or any scene load helper while a frame is pumped. Hold every object that allocates GPU resources in a guard that calls `Destroy()` and then `delete` (for example `PrimitiveManager`'s `PrimitivePtr`, Minecraft's `OwnedRenderMeshDeleter`, and local `unique_ptr<MutableMesh>` lists) from `new` until its primitive list or member takes ownership; release the guard only after insertion succeeds. `MutableMesh::ReplaceSnapshot()` and `GLTFImage`'s upload batch keep RAII guards for the upload batch and for new VB/IB created before `CreateTexture()` pumps.
- **Half-built objects and ready flags:** `Destroy()` must be idempotent and safe on partially created objects (some constant buffers, no shaders, a texture created before a throw), including `MutableMesh::Destroy()`, `RenderMesh`/`RenderSkinnedMesh::Destroy()`, line/text renderers, fluid/PBF shutdown and `PrimitiveManager::DestroyPrimitives()`. `*_Ready`, `m_assetsCreated` and `m_created` flags must not decide whether GPU memory is freed. Every scene's `DestroyAssets()` must clean from pointers that are null/negative-safe (unconditional `PrimitiveMgr`/skybox `DestroyPrimitives()`, fluid/PBF `Shutdown()`, RT/texture index `>= 0` checks, mesh loops bounded by recorded counts) so an exception at any point of `CreateAssets()` releases everything before `DestroyDriver()`. The driver still owns resources its `CreateShader`/`CreateTexture`/`CreateRT` methods registered in `m_shaders`/`Textures`/`RTs`; leaked VMA allocations are those held by scene/framework objects or wrapper buffers outside those lists.
- Replaced VB/IB resources retire after all referencing in-flight frames complete.
- Descriptor handles/ImGui texture IDs are backend-owned and released through that backend.
- CPU snapshots are optional only when no caller needs their geometry after upload; retain counts, bounds, sections, materials, and version explicitly. The shared mesh pools keep a CPU staging vector only while unsealed; `MeshAssetCache::SealPools()` (called once by `App::FinishSceneLoad` and by T8ditor hosted Play's `EnsurePlaySceneRuntimeLoaded`) uploads dirty pools, frees `m_cpuStaging`, and drops the pool's driver `sysMemCpy`; a later asset that must append starts a new pool generation. `DestroyAsset()` releases each `Submesh` VB/IB range back to its pool, and an empty pool is retired through `BaseDriver::RetireBuffer`.
- Never destroy a Vulkan/D3D12 resource merely because recording finished; GPU execution is asynchronous.
- Render-graph resources read before a graph writer must declare `initialized: true`; the graph performs one deterministic zero clear after allocation/recreation before the first pass.
- Render-graph shadow caching relies on persistent render-target contents: a skipped shadow pass issues no target push/load, clear, pop or resource recreation, so the backend must not clear or recycle an offscreen depth target outside its passes while frames are in flight. `DestroyRenderTargets()`/resize/load/`Configure()` and pass toggles invalidate both parts of the small/large shadow key (and stored bone poses) so the first frame redraws and the first still frame rebuilds the large part before keeping; any new clear, target replacement or two-frame-in-flight alias that discards contents must trigger the same invalidation.

## 4. Upload Path

For a resource created with initial data:

1. allocate destination;
2. allocate/upload staging if backend requires it;
3. record copy and state transition;
4. submit on the owning queue;
5. associate staging with a fence;
6. allow destination use only after queue ordering guarantees it;
7. reclaim staging when the fence completes.

Constant buffers on the split-buffer path upload through `ConstantBuffer::sysMemCpy`;
`ConstantBuffer::Set()` copies that copy into the per-frame uniform ring on D3D12/Vulkan/Metal
and that ring is what the shader reads. `UpdateFromBuffer()` therefore does not need to write
the standalone buffer allocation (Metal, Vulkan and D3D12 skip it); D3D11 binds its default
`ID3D11Buffer` directly and still calls `UpdateSubresource`, and WebGPU uploads its wgpu buffer.
GL copies into `sysMemCpy` for immediate `glUniform*` calls.

Batching rules:

- nested `BeginResourceUploadBatch()` / `EndResourceUploadBatch()` must flush only at depth zero;
- keep command allocator/list/buffer and staging allocations together;
- reclaim completed pending batches during long startup upload loops, not only on first `BeginFrame()`;
- do not call queue-idle per small upload unless correctness/debug explicitly requires it;
- do not run two vcpkg/build installs concurrently as a workaround for upload bugs.

## 5. Replacement and Retirement

For mutable geometry:

```text
validate new snapshot
create new VB and IB
if either fails, retire partial new resources and keep old pair
retire old pair through BaseDriver
publish new pair and metadata atomically
```

D3D11/GL may release immediately when commands are immediate and complete by contract. D3D12/Vulkan must delay destruction across in-flight frames/fences.

When optimizing memory, inventory all copies:

```text
source database arrays
MutableMeshSnapshot vertices/indices
Buffer::sysMemCpy
upload/staging resource
GPU destination
retired old destination
navigation/physics copy
```

Measure peak memory before and after. Do not infer savings from one container being cleared.

## 6. D3D12 Checks

Validate:

- command allocator reset only after its fence completes;
- one allocator/list per in-flight backbuffer or equivalent ownership;
- signal after command execution;
- `WaitForFrameSlot` runs before input and `BeginFrame` calls the same wait; it waits `max(m_frameFenceValues[m_currentBackBuffer], m_submittedFences[m_submittedFrames % m_framesInFlight])` for the back buffer being reused and the oldest queued present frame (`m_framesInFlight = T850_D3D12_FRAMES`, default 2, range 1..3; `kBackBufferCount` stays 3 swapchain images);
- only the present path appends to `m_submittedFences`/`m_submittedFrames`; submit-without-present protects only `m_frameFenceValues`; `CreateCommandInfrastructure`, `WaitForGPU` (and therefore resize/flush) and device recreation reset both, and `FramesInFlight()` returns the setting;
- `RequestComputeReadback` records the frame serial; `ConsumeComputeReadback` delivers when `m_frameSerial - slot.serial >= m_framesInFlight` (`T850_D3D12_FRAMES`) and `m_frameSlotWaited` is set (the current frame's `WaitForFrameSlot` ran), or `>= m_framesInFlight + 1` when `Consume` runs before the new frame's `WaitForFrameSlot`; SubmitNoPresent and offscreen frames pin the back buffer and wait the previous frame, and resize/`FlushGPUResources` drain with `WaitForGPU`. Never on an earlier fence poll and never by waiting (`FramesInFlight() + 2` frames fit); `DestroyDriver()` resets every pending readback resource before the device is destroyed;
- DEFAULT-heap initial data uses staging and proper final state;
- descriptor heap offsets do not overlap persistent ranges;
- samplers and SRVs are bound at the root parameters expected by the shader;
- Present uses intended sync interval/tearing flags;
- waitable swapchain latency is not confused with same-frame serialization;
- completed upload batches and retired buffers are reclaimed regularly.

A large `D3D12_FenceWait` while GPU busy equals frame time usually means GPU backpressure, not an intrinsically expensive CPU function.

## 7. Vulkan Checks

Validate:

- command buffer reset occurs only after its fence signals;
- query pool reset is recorded before timestamp use;
- image acquisition index matches framebuffer/per-image resources;
- semaphores/fences are not reused while pending;
- descriptor sets/pools remain valid through submission;
- staging buffers are destroyed only after upload fence completion;
- `vkDestroyBuffer`/VMA destruction never occurs while a command buffer can reference it;
- swapchain recreation drains or retires old image-dependent resources safely;
- delayed descriptor binding is accounted for in trace/debug comparisons;
- all rendered frames call `CompleteFrame`;
- `WaitForFrameSlot` / `BeginFrame` increment `m_frameSlotWaits[slot]` after waiting that slot's fence (including the swapchain-recreation wait after `ResizeSwapchain`); `T850_VULKAN_FRAMES=1|2|3` (default 2; three swapchain images stay) sets the queued-frame count, the `m_currentFrame` cycle, the `m_pendingReadbacks` range and `FramesInFlight()`; `ConsumeComputeReadback` delivers a copy only when that count advanced since the request — the same strict slot-waited rule as Metal (D3D12 follows `m_framesInFlight` with its single oldest-frame fence wait), never on an earlier fence-status poll and never by waiting in `Consume` — even while it is the current frame's slot; a pending readback slot's staging buffer is never reused or freed until consumed; frame-bound callers allow `FramesInFlight() + 2` frames before falling back to the blocking read;
- `DestroyDriver()` releases every pending `m_pendingReadbacks` VMA staging buffer after `FlushGPUResources()` and before `vmaDestroyAllocator()` (with VMA debug assertions a leaked buffer fails `vmaDestroyAllocator`), and `WaitForGPU()` re-signals fences left reset by an early wait whose frame was abandoned (for example a resize handled inside `ProcessInput`), so the next `WaitForFrameSlot` cannot wait forever. When that empty-submit path actually submitted, `WaitForGPU()` clears `m_frameSlotWaited`; the next `WaitForFrameSlot()` must wait/reset the slot again or `CompleteFrame()` would submit with an already-signaled fence (`VUID-vkQueueSubmit-fence-00063`). Mid-frame `WaitForGPU()` keeps the flag and the slot's fence for the frame's own submission. The extra `m_frameSlotWaits` increment from the second wait is harmless for readback delivery because a request records the count after the frame opens.
- `CompleteFrame()` checks `vkGetFenceStatus` on the frame fence before both the `offscreen`/`SubmitNoPresent` and `present` `vkQueueSubmit` calls. An already-signaled fence logs `[ERROR] [Vulkan] Frame fence already signaled before <path> submit: slot=... status=... frameSlotWaited=...; resetting fence`, asserts in Debug, and is reset in every build so the submit remains valid; no false positive occurs on a normal frame.
- **VMA leak log in every build:** `VulkanDriver.cpp` defines `VMA_LEAK_LOG_FORMAT` before including `vk_mem_alloc.h`, so VMA reports each allocation still live at block/allocator destruction through `T8_LOG_ERROR` as `[Vulkan][VMA] ...` (Debug also keeps VMA's assert). Every `vmaCreateBuffer`/`vmaCreateImage` allocation in the Vulkan driver, compute, constant/vertex/index buffer, render-target and texture files calls `vmaSetAllocationName()` with a readable name, so Release builds log the leftover allocation name and size instead of only asserting in Debug. D3D12 uses direct committed resources (no D3D12MA in tree) and Metal is ARC-owned, so neither has an equivalent VMA leak report; use their Debug/validation layers. A clean quit/loading-quit log has no `[Vulkan][VMA]`, `UNFREED ALLOCATION`, or `Some allocations were not freed` line.
- **Vulkan picture comparison with the 2-frame default:** `T850_VULKAN_FRAMES=2` (the default; three swapchain images stay) makes scene 7 differ slightly from `T850_VULKAN_FRAMES=3` and from pre-two-frame builds: the ball gets its water level one frame earlier, exactly as Metal does (about 6 % of pixels, 0.09 % >8/255). A scene 7 Vulkan picture from before cannot be compared byte-for-byte with the default; use `T850_VULKAN_FRAMES=3` for byte-identical scene 7 pictures. Vulkan scenes 0, 1, 2, 5 and 6 are identical with 2 or 3 frames in flight, and all six scenes including 7 are identical with 3.
- `g_gpuTimestampProfiler->EndFrame()` is recorded immediately before `vkEndCommandBuffer` in both `CompleteFrame` branches, after the pre-present overlay callback; `ClearWithColor` does not end the profiling frame.

VulkanTexture owns every cached sampler variant, including samplers of render-target
texture wrappers. Use `DestroySamplers` from both texture and render-target cleanup;
freeing only `m_sampler` leaks inactive variants. The render target still owns its
images/views. Verify teardown with validation enabled after changing texture params.

Treat validation-layer messages as primary evidence. Record object type/handle, command buffer, queue, and VUID before editing.

## 7b. Metal Checks

Validate:

- `MTL_DEBUG_LAYER=1` is clean on the affected scene (API validation is the Metal equivalent of the Vulkan validation layer).
- `WaitForFrameSlot` (called before input, and by `BeginFrame`) waits only the `FrameSlot` it reuses; each slot owns its 16 MiB constant ring, 4 MiB argument ring and transient/retired lists. `WaitSlotCompletion` is the only place a slot is retired and its wait/reuse generation advances. `DestroyDriver()` calls `ReleaseMetalComputeState()` after `FlushGPUResources()`, releasing pending readback `MTLBuffer`s before the device/queue are cleared.
- Asynchronous compute readback tickets are delivered only when their frame slot is reused (`FrameSlotWaitSerial(slot) > recorded serial`), never by a mid-frame `CommitCurrentCommandBufferAndWait`, a between-frame status poll or a wait inside `ConsumeComputeReadback`.
- Release paths invalidate address-comparing caches before freeing: textures/samplers/RTs/compute 3D textures call `InvalidateCachedBindings`; vertex/index buffer release clears `pendingVB`/`pendingIB` and invalidates; `OnShaderDestroying` clears `encoderState.pipeline` like `ClearPipelineCache`.
- `--shaderFlow metal` and `--shaderFlow spirv` are separate gates; run both for shader or compute changes. `T850_METAL_FRAMES=1|2|3` must repeat for fixed schedules.
- Use `t850-metal-backend` for the full native Metal build/run procedure and gates.

## 8. API-Neutral Design

Shared code should ask capabilities or call virtual/strategy hooks:

```text
UsesGLSL
NeedsVFlip
SupportsDeferredRendering
SetPrePresentOverlayCallback
SetLatePresentSource
ProfilerGpuBackend
ImGuiRendererBackend
```

Do not add shared-code `if (api == ...)` or backend downcasts when the behavior belongs to a driver capability or strategy. API switches are acceptable at factories/composition roots.

## 9. Discriminating Tests

Choose the smallest check that distinguishes ownership hypotheses:

| Hypothesis | Check |
|---|---|
| resource destroyed while in use | validation layer/debug layer + fence/object handle log |
| first frame not submitted | frame-index/submission trace for frames 0–3 |
| wrong sampler/descriptor | texture-ID/root binding trace and single-texture probe |
| allocator reused early | fence value per allocator/backbuffer |
| upload staging retained too long | pending-batch count and process memory through startup |
| CPU geometry retained redundantly | inventory snapshot + `sysMemCpy` + staging sizes |
| scene reload leaks pools/bodies/ImGui descriptors | `--scene-reload-test <frames> <count>` on the scene, compare pool/asset/body counters and live malloc across reloads |
| present path limits FPS | PresentMon mode/sync/tearing plus engine present scope |
| backend visual mismatch | deterministic render-target dump, first divergent pass |
| loading cancel leaks or half-built destroy | `--loadingQuitAt N` count + sample across scenes; check `[Vulkan][VMA]`/`UNFREED` and `Driver destroyed` |
| fence bookkeeping missed a slot wait/reset | `[Vulkan] Frame fence already signaled before ... submit` `[ERROR]`/Debug assert |

A reversible probe may log IDs, fence values, frame indices, queue depth, bytes, and ownership. Remove it after the check.

## 10. Validation Gates

### Focused build

```powershell
.\T850\scripts\build.ps1 -Config Release -Platform x64 -Action Build
```

### D3D12 debug/validation

Use Debug plus `--d3d12debug` when validation is relevant. Scan for device removal, live objects, resource-state, allocator, descriptor, and execute-command-list errors.

### Vulkan validation

Run the Vulkan validation-enabled configuration available in the repo. Require zero validation errors through startup, several frames, resize/recreation if touched, and teardown.

### Loading cancel / exception-safe ownership

The hidden DayScene option `--loadingQuitAt N` (not in `--help`) counts loading progress events and raises the normal `SDL_EVENT_QUIT` at event N (`LoadingProgress.cpp`; Android has no SDL video queue and uses `RequestCancel()`). N=0, or an N larger than the scene's progress-event total, logs `[LoadingProgress] progress events=... (quitAt=N)` in `Clear()` and quits cleanly after loading (Clear raises the normal quit once if event N was not reached). `T850/scripts/validation/test_loading_quit.py` first counts a scene (or every scene), samples those progress indices (optionally adding exact steps with `--extra-quits` and scene-specific arguments with `--scene-arg SCENE=ARGS`), runs each through `scripts/macos/run-safe.sh` from the executable output directory with `T850_LOCKED` unset, and checks exit 0, `[App] Loading cancelled by quit request`, `ImGuiSystem] Shutdown complete`, `[Vulkan] Driver destroyed`, no `[Vulkan][VMA]`/`UNFREED ALLOCATION`/`Some allocations were not freed`, no assertion and no `VUID-`:

```bash
python3 T850/scripts/validation/test_loading_quit.py \
  --scenes "0 1 2 3 4 5 6 7 8" --samples 5 --seconds 180
```

Use Debug Vulkan (`bin/macOS/Debug` is the script default) so half-built `Destroy()` paths and VMA assertions are active. `T8ditor`'s loading callback renders/logs a loading frame but does not pump `ProcessInput`, so it currently cannot throw `LoadingCancelled`; its partial `DestroyAssets()` relies on the same unconditional pointer-based cleanup (skybox, mesh-editor render graph/SSAO/scene, ImGui).

### Cross-API smoke

For shared buffer/texture/scene code, run sequential finite captures on:

```text
d3d11
d3d12
vulkan
gl
```

Require exit 0, expected dumps, and zero engine errors. Use `t850-api-frame-comparison` for pixel evidence.

### Stress relevant transitions

Depending on change:

- repeated create/replace/destroy;
- many startup uploads before first frame;
- live chunk expansion/shrink;
- resize/fullscreen/swapchain recreation;
- ImGui texture creation/pruning;
- first rendered frame and scene switch;
- offscreen submit without present;
- profiler on/off.

### Platform gate

D3D12/Vulkan Framework changes require Windows Release and SteamRT/Deck build when available. New Framework sources require Visual Studio, desktop CMake, and Android CMake registration.

## 11. Memory Acceptance

For scale changes, report:

- baseline and candidate peak working set/cgroup `MemoryPeak`;
- CPU snapshot bytes;
- buffer system-copy bytes;
- staging/pending bytes;
- GPU allocation estimate;
- retired-resource high-water mark;
- startup and steady-state values.

A lower steady state does not excuse an OOM startup peak. A finite frame-3 test is useful for startup pressure; a long live-transition test is required for retirement/reuse stability.

## 12. Common Wrong Fixes

- adding extra swapchain/ImGui images without proving index ownership;
- calling `WaitForGPU()` after every upload;
- clearing a CPU snapshot while `Ready()` still depends on `snapshot.Empty()`;
- freeing staging immediately after queue submit;
- mutating shared cached materials to attach textures;
- fixing a backend descriptor mismatch in scene code;
- disabling validation or swallowing device-loss errors;
- comparing APIs with different draw counts/cameras;
- treating exit 0 with a blank/uniform dump as success.

## 13. Completion Report

State:

- owner and lifetime before/after;
- exact fence/frame/queue invariant;
- resource copies retained and reclaimed;
- peak memory before/after;
- validation/debug-layer result;
- first-frame, replacement, resize, and teardown checks as applicable, including unchanged shadow-map skip followed by caster/light/quality/resize invalidation;
- D3D11/D3D12/Vulkan/GL smoke results;
- deterministic image result;
- unavailable platform gates and remaining risk.

Related skills:

- `t850-api-frame-comparison`
- `t850-deck-performance`
- `t850-crash-debugging`
- `t850-scene-runtime-controls`
- `t850-local-build-validation`

Related documentation:

- `documentation/architecture/platform-event-loop.md`
- `documentation/rendering/geometry-rendering-flow.md`
- `documentation/rendering/textures-and-ibl.md`
- `documentation/debug/diagnostics.md`
- `documentation/testing/verification.md`
