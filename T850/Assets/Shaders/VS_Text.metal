#include <metal_stdlib>
using namespace metal;

struct VSIn {
    float4 position [[attribute(0)]];
    float2 texture0 [[attribute(1)]];
};

struct VSOut {
    float4 hposition [[position]];
    float2 texture0 [[user(locn0)]];
};

vertex VSOut VS(VSIn in [[stage_in]]) {
    VSOut out;
    out.hposition = in.position;
    out.texture0 = in.texture0;
    return out;
}
