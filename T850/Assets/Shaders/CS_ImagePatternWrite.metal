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
    texture2d<float, access::write> tex1 [[id(1)]];
};

static uint4 PatternBytes(constant ImagePatternConstants* cb, uint2 pixel) {
    const uint linearIndex = pixel.y * cb->Width + pixel.x;
    return uint4(
        (linearIndex * 17u + cb->Seed) & 255u,
        (pixel.x * 29u + pixel.y * 11u + cb->Seed * 3u) & 255u,
        (pixel.x * 7u + pixel.y * 31u + cb->Seed * 5u) & 255u,
        255u);
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant ImagePatternConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height)
        return;
    args.tex1.write(float4(PatternBytes(cb, gid.xy)) / 255.0f, gid.xy);
}
