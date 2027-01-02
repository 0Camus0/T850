#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct ImagePatternConstants {
    uint Width;
    uint Height;
    uint Seed;
    uint Padding;
};

struct T850Args {
    constant ImagePatternConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    device uint* rw2 [[id(2)]];
};

static uint PackBytes(uint4 value) {
    return value.x | (value.y << 8u) | (value.z << 16u) | (value.w << 24u);
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant ImagePatternConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height)
        return;
    const uint index = gid.y * cb->Width + gid.x;
    const uint4 bytes = uint4(round(saturate(args.tex1.read(gid.xy)) * 255.0f));
    args.rw2[index] = PackBytes(bytes);
}
