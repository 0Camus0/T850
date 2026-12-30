#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct BlurConstants {
    uint width;
    uint height;
    int directionX;
    int directionY;
};

struct T850Args {
    constant BlurConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    texture2d<float, access::write> tex2 [[id(2)]];
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant BlurConstants* cb = args.ubo0;
    if (gid.x >= cb->width || gid.y >= cb->height) return;
    const int2 pixel = int2(gid.xy);
    const int2 direction = int2(cb->directionX, cb->directionY);
    const int2 maximum = int2(int(cb->width), int(cb->height)) - 1;
    const int2 lo = int2(0, 0);
    float4 result = args.tex1.read(uint2(clamp(pixel - 2 * direction, lo, maximum)));
    result += 4.0f * args.tex1.read(uint2(clamp(pixel - direction, lo, maximum)));
    result += 6.0f * args.tex1.read(uint2(pixel));
    result += 4.0f * args.tex1.read(uint2(clamp(pixel + direction, lo, maximum)));
    result += args.tex1.read(uint2(clamp(pixel + 2 * direction, lo, maximum)));
    args.tex2.write(result / 16.0f, gid.xy);
}
