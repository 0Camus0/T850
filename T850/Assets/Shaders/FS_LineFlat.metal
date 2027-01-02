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

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(constant T850Args& args [[buffer(0)]]) {
    FSOut out;
    out.out = args.ubo0->LineColor;
    return out;
}
