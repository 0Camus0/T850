#include <metal_stdlib>
using namespace metal;

struct ConstantBuffer {
    float4x4 WVP;
    float4 LineColor;
};

struct T850Args {
    constant ConstantBuffer* ubo0 [[id(0)]];
};

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(constant T850Args& args [[buffer(0)]]) {
    FSOut out;
    out.out = args.ubo0->LineColor;
    return out;
}
