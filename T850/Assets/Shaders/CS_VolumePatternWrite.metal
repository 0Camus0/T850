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
    texture3d<float, access::write> tex1 [[id(1)]];
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant VolumeConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth)
        return;
    const uint pattern = (gid.x * 3u + gid.y * 11u + gid.z * 131u + cb->Seed) % 64u;
    args.tex1.write(float4(float(pattern), float(gid.z), float(gid.y), float(gid.x)), gid);
}
