#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct BlurConstants {
    uint2 OutputSize;
    uint KernelSize;
    uint Direction;
    float4 RadiusAndPadding;
    float4 Weights[6];
};

struct T850Args {
    constant BlurConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    sampler smp2 [[id(2)]];
    texture2d<float, access::write> tex3 [[id(3)]];
};

static float GetWeight(constant BlurConstants* cb, uint index) {
    return cb->Weights[index >> 2u][index & 3u];
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant BlurConstants* cb = args.ubo0;
    if (gid.x >= cb->OutputSize.x || gid.y >= cb->OutputSize.y)
        return;
    const uint inputWidth = args.tex1.get_width();
    const uint inputHeight = args.tex1.get_height();
    const float2 uv = (float2(gid.xy) + 0.5f) / float2(cb->OutputSize);
    const float2 texelStep = float2(cb->RadiusAndPadding.x) /
        float2(max(inputWidth, 1u), max(inputHeight, 1u));
    const float2 direction = cb->Direction == 0u ? float2(1.0f, 0.0f) : float2(0.0f, 1.0f);
    const float origin = -((float(cb->KernelSize) - 1.0f) * 0.5f);
    float3 sum = float3(0.0f);
    for (uint index = 0; index < cb->KernelSize; ++index) {
        const float offset = origin + float(index);
        sum += GetWeight(cb, index) *
            args.tex1.sample(args.smp2, uv + direction * offset * texelStep, level(0.0f)).rgb;
    }
    args.tex3.write(float4(sum, 1.0f), gid.xy);
}
