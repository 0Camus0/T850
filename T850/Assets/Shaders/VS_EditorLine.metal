#include <metal_stdlib>
using namespace metal;

struct EditorLineConstants {
    float4x4 WVP;
    float4 LineColor;
    float4 DepthParams;
};

struct T850Args {
    constant EditorLineConstants* ubo0 [[id(0)]];
};

struct VSIn {
    float4 position [[attribute(0)]];
};

struct VSOut {
    float4 hposition [[position]];
};

vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    VSOut out;
    out.hposition = args.ubo0->WVP * in.position;
    return out;
}
