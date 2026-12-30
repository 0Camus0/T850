#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct PostProcessConstants {
    float4 OutputSizeAndParams0;
    float4 Params1;
};

struct T850Args {
    constant PostProcessConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    texture2d<float> tex2 [[id(2)]];
    sampler smp3 [[id(3)]];
    sampler smp4 [[id(4)]];
    texture2d<float, access::write> tex5 [[id(5)]];
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant PostProcessConstants* cb = args.ubo0;
    const uint2 outputSize = uint2(cb->OutputSizeAndParams0.xy);
    if (gid.x >= outputSize.x || gid.y >= outputSize.y)
        return;
    const float2 uv = (float2(gid.xy) + 0.5f) / float2(outputSize);
    float3 color = args.tex1.sample(args.smp3, uv, level(0.0f)).rgb;
    float avgLuminance = exp(args.tex2.sample(args.smp4, float2(0.5f, 0.5f), level(0.0f)).x);
    avgLuminance = max(avgLuminance, 0.001f);
    const float keyValue = 1.03f - (2.0f / (2.0f + log10(avgLuminance + 1.0f)));
    const float linearExposure = keyValue / avgLuminance;
    const float threshold = cb->OutputSizeAndParams0.z;
    const float exposureComp = cb->OutputSizeAndParams0.w;
    color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp - threshold) * color;
    const float pixelLuminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
    const float whiteLevel = max(cb->Params1.x, 0.001f);
    const float toneMappedLuminance = pixelLuminance *
        (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
    const float3 toneMapped = toneMappedLuminance * (color / pixelLuminance);
    args.tex5.write(float4(toneMapped, 1.0f), gid.xy);
}
