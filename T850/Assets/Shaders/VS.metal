#include <metal_stdlib>
using namespace metal;

struct ConstantBuffer {
    float4x4 WVP;
    float4x4 World;
};

struct T850Args {
    constant ConstantBuffer* ubo0 [[id(0)]];
};

struct VSIn {
    float4 position [[attribute(0)]];
    float4 normal [[attribute(1)]];
    float2 texture0 [[attribute(2)]];
};

struct VSOut {
    float4 hposition [[position]];
    float4 hnormal [[user(locn0)]];
    float2 texture0 [[user(locn1)]];
};

vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    constant ConstantBuffer* cb = args.ubo0;
    VSOut out;
    out.hposition = cb->WVP * in.position;
    out.hnormal = normalize(cb->World * in.normal);
    out.texture0 = in.texture0;
    return out;
}
