#include <metal_stdlib>
using namespace metal;

struct WVPConstants {
    float4x4 WVP;
};

// Skinning bone data is accessed through a flat float4* view:
//  USE_SKINNING_QT:  [256] BoneQuats then [256] BoneTrans (float4 each)
//  USE_SKINNING:     [256] BoneMatrices (float4x4 each, 16 float4s)
struct T850Args {
    constant WVPConstants* ubo0 [[id(0)]];
#if defined(USE_SKINNING) || defined(USE_SKINNING_QT)
    constant float4* ubo1 [[id(1)]];
#endif
};

struct VSIn {
    float4 position [[attribute(0)]];
#if defined(USE_SKINNING) || defined(USE_SKINNING_QT)
    float4 joints [[attribute(1)]];
    float4 weights [[attribute(2)]];
#endif
};

struct VSOut {
    float4 hposition [[position]];
};

vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    float4 position = in.position;
#ifdef USE_SKINNING_QT
    {
        constant float4* bones = args.ubo1;
        const int4 idx = int4(in.joints);
        constant float4* quats = bones;
        constant float4* trans = bones + 256;
        float4 q = quats[idx.x] * in.weights.x
                 + quats[idx.y] * in.weights.y
                 + quats[idx.z] * in.weights.z
                 + quats[idx.w] * in.weights.w;
        q = normalize(q);
        const float3 t = trans[idx.x].xyz * in.weights.x
                       + trans[idx.y].xyz * in.weights.y
                       + trans[idx.z].xyz * in.weights.z
                       + trans[idx.w].xyz * in.weights.w;
        const float3 p = position.xyz;
        const float3 u = q.xyz;
        const float s = q.w;
        const float3 skinned = p + 2.0f * cross(u, cross(u, p) + s * p);
        position = float4(skinned + t, 1.0f);
    }
#elif defined(USE_SKINNING)
    {
        constant float4x4* bones = reinterpret_cast<constant float4x4*>(args.ubo1);
        const int4 idx = int4(in.joints);
        const float4x4 skinMatrix = bones[idx.x] * in.weights.x
                                  + bones[idx.y] * in.weights.y
                                  + bones[idx.z] * in.weights.z
                                  + bones[idx.w] * in.weights.w;
        position = skinMatrix * position;
    }
#endif
    VSOut out;
    out.hposition = args.ubo0->WVP * position;
    return out;
}
