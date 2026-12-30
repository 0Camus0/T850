#include <metal_stdlib>
using namespace metal;

struct VSIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
};

struct VSOut {
    float4 hposition [[position]];
    float4 hnormal [[user(locn0)]];
};

vertex VSOut VS(VSIn in [[stage_in]]) {
    VSOut out;
    out.hposition = float4(in.position, 1.0f);
    out.hnormal = float4(in.normal, 1.0f);
    return out;
}
