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
    texture2d<float> tex3 [[id(3)]];
    sampler smp4 [[id(4)]];
    sampler smp5 [[id(5)]];
    sampler smp6 [[id(6)]];
    texture2d<float, access::write> tex7 [[id(7)]];
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant PostProcessConstants* cb = args.ubo0;
    const uint2 outputSize = uint2(cb->OutputSizeAndParams0.xy);
    if (gid.x >= outputSize.x || gid.y >= outputSize.y)
        return;
    const float2 uv = (float2(gid.xy) + 0.5f) / float2(outputSize);
    const float3 hdrColor = args.tex1.sample(args.smp4, uv, level(0.0f)).rgb;
    float avgLuminance = exp(args.tex3.sample(args.smp6, float2(0.5f, 0.5f), level(0.0f)).x);
    avgLuminance = max(avgLuminance, 0.001f);
    const float keyValue = 1.03f - (2.0f / (2.0f + log10(avgLuminance + 1.0f)));
    const float linearExposure = keyValue / avgLuminance;
    const float bloomFactor = cb->OutputSizeAndParams0.z;
    const float exposureComp = cb->OutputSizeAndParams0.w;
    const float3 color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp) * hdrColor;
    const float pixelLuminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
    const float whiteLevel = max(cb->Params1.x, 0.001f);
    const float toneMappedLuminance = pixelLuminance *
        (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
    const float3 toneMapped = toneMappedLuminance * (color / pixelLuminance);
    args.tex7.write(float4(toneMapped +
        bloomFactor * args.tex2.sample(args.smp5, uv, level(0.0f)).rgb, 1.0f), gid.xy);
}
