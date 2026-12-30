#include <metal_stdlib>
using namespace metal;

struct TextConstants {
    float4 color;
};

struct T850Args {
    constant TextConstants* ubo0 [[id(0)]];
    texture2d<float> tex0 [[id(1)]];
    sampler smp0 [[id(2)]];
};

struct FSIn {
    float2 texture0 [[user(locn0)]];
};

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    FSOut out;
    const float alpha = args.tex0.sample(args.smp0, in.texture0).r;
    out.out = float4(args.ubo0->color.xyz, alpha);
    return out;
}
