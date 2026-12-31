#include <metal_stdlib>
using namespace metal;

// macOS GBuffer emissive is RGBA16F: sample the float texture as usual.
static float3 T850ReadGbufferEmissive(texture2d<float> tex, sampler smp, float2 uv, float4 hposition) {
    return tex.sample(smp, uv, level(0.0f)).rgb;
}

#include "include/FS_QuadCommon.inc"
