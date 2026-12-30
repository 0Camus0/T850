#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct VolumeConstants {
    uint Width;
    uint Height;
    uint Depth;
    uint Seed;
};

struct T850Args {
    constant VolumeConstants* ubo0 [[id(0)]];
    texture3d<float> tex1 [[id(1)]];
    device uint* rw2 [[id(2)]];
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant VolumeConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth)
        return;
    const float value = args.tex1.read(gid).x;
    const uint expected = (gid.x * 3u + gid.y * 11u + gid.z * 131u + cb->Seed) % 64u;
    const float expectedValue = float(expected) + 0.3333333432674408f;
    const uint mismatched = abs(value - expectedValue) > 1e-4f ? 1u : 0u;
    atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint*>(&args.rw2[0]), mismatched, memory_order_relaxed);
    atomic_fetch_add_explicit(reinterpret_cast<device atomic_uint*>(&args.rw2[1]), 1u, memory_order_relaxed);
}
