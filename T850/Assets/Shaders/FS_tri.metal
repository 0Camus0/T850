#include <metal_stdlib>
using namespace metal;

struct FSIn {
    float4 hnormal [[user(locn0)]];
};

struct FSOut {
    float4 out [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]]) {
    FSOut out;
    out.out = float4(in.hnormal.rgb, 1.0f);
    return out;
}
