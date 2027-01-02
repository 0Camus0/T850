#include <metal_stdlib>
using namespace metal;

struct QuadFrameCB {
    float4x4 WVP;
    float4x4 World;
    float4x4 WorldView;
    float4x4 WVPInverse;
    float4x4 WVPLight;
    float4x4 Projection;
    float4 CameraPosition;
    float4 CameraInfo;
    float4 LightCameraPosition;
    float4 LightCameraInfo;
};

struct T850Args {
    constant QuadFrameCB* ubo0 [[id(0)]];
};

struct VSIn {
    float4 position [[attribute(0)]];
    float2 texture0 [[attribute(1)]];
};

struct VSOut {
    float4 hposition [[position]];
    float2 texture0 [[user(locn0)]];
    float4 Pos [[user(locn1)]];
    float4 PosCorner [[user(locn2)]];
    float2 ClipPos [[user(locn3)]];
};

vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    constant QuadFrameCB& frame = *args.ubo0;

    VSOut out;
    out.hposition = frame.WVP * in.position;
    out.texture0 = in.texture0;
    out.Pos = out.hposition;
    out.ClipPos = in.position.xy;
    out.PosCorner = frame.WVPInverse * float4(in.position.xy, 0.0f, 1.0f);
    out.PosCorner.xyz /= out.PosCorner.w;
    out.PosCorner = out.PosCorner - frame.CameraPosition;
    return out;
}
