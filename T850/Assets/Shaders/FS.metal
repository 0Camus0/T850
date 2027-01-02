#include <metal_stdlib>
using namespace metal;

struct T850Args {
    texture2d<float> tex0 [[id(0)]];
    sampler smp0 [[id(1)]];
};

struct FSIn {
    float4 hnormal [[user(locn0)]];
    float2 texture0 [[user(locn1)]];
};

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    FSOut out;
    out.out = args.tex0.sample(args.smp0, in.texture0);
    return out;
}
