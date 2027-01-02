#include <metal_stdlib>
using namespace metal;

#include "include/GBufferEmissive.inc"

// iOS GBuffer emissive is packed RGBA8: fetch the texel unfiltered and decode it.
static float3 T850ReadGbufferEmissive(texture2d<float> tex, sampler smp, float2 uv, float4 hposition) {
    (void)smp; (void)hposition;
    uint2 dims = uint2(tex.get_width(), tex.get_height());
    uint2 px = min(uint2(floor(uv * float2(dims))), dims - 1u);
    return T850DecodeEmissive(tex.read(px));
}

#include "include/FS_QuadCommon.inc"
