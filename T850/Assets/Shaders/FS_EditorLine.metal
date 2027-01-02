#include <metal_stdlib>
using namespace metal;

struct EditorLineConstants {
    float4x4 WVP;
    float4 LineColor;
    float4 DepthParams;
};

// tex0/tex1 = HLSL registers t0/t1; smp0 is HLSL sampler register s0, shared by both.
struct T850Args {
    constant EditorLineConstants* ubo0 [[id(0)]];
    texture2d<float> tex0 [[id(1)]];
    sampler smp0 [[id(2)]];
    texture2d<float> tex1 [[id(3)]];
};

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(constant T850Args& args [[buffer(0)]],
                  float4 position [[position]]) {
    constant EditorLineConstants* cb = args.ubo0;
    const float2 screenUV = saturate(position.xy * cb->DepthParams.xy);
    const float sceneDepth = max(
        args.tex0.sample(args.smp0, screenUV).r,
        args.tex1.sample(args.smp0, screenUV).r);
    const float wireDepth = position.z;
    if (wireDepth < sceneDepth * (1.0f - cb->DepthParams.w) && sceneDepth > 0.0f)
        discard_fragment();
    FSOut out;
    out.out = cb->LineColor;
    return out;
}
