#include <metal_stdlib>
using namespace metal;

// Native Metal fragment shader for the wireframe overlay mesh (port of FS_WireMesh.hlsl).
// Manual depth test against the composed scene depth; discards fragments hidden behind
// opaque geometry and outputs the constant DiffuseColor otherwise.

// HLSL cbuffer ConstantBuffer (no register -> b0 -> ubo0).
struct WireMeshCB {
    float4x4 WVP;
    float4x4 World;
    float4x4 WorldView;
    float4 LightPos;
    float4 LightColor;
    float4 CameraPosition;
    float4 CameraInfo;
    float4 Ambient;
    float4 DiffuseColor;
    float4 SpecularColor;
    float4 PBRParams;
    float4 Intensities;
    float4 ParallaxSettings;
    float4 ParallaxShadowSettings;
    float4 Light0Direction;
};

// tex0/tex1 = depthTex/depthTex2 (t0/t1); smp0 is HLSL sampler register s0
// (depthSampler), shared by both textures.
struct T850Args {
    constant WireMeshCB* ubo0 [[id(0)]];
    texture2d<float> tex0 [[id(1)]];
    sampler smp0 [[id(2)]];
    texture2d<float> tex1 [[id(3)]];
};

// Varying location numbers match the translated reference (sequential in VS_OUTPUT
// declaration order, skipping excluded fields) so they line up with VS_Mesh.metal.
#if defined(USE_NORMALS)
#define T8_N 1
#else
#define T8_N 0
#endif
#if defined(USE_TANGENTS)
#define T8_T 1
#else
#define T8_T 0
#endif
#if defined(USE_BINORMALS)
#define T8_B 1
#else
#define T8_B 0
#endif
#if defined(USE_TEXCOORD0)
#define T8_TC0 1
#else
#define T8_TC0 0
#endif
#if defined(USE_TEXCOORD1)
#define T8_TC1 1
#else
#define T8_TC1 0
#endif
#if defined(USE_TEXCOORD2)
#define T8_TC2 1
#else
#define T8_TC2 0
#endif
#if defined(USE_TEXCOORD3)
#define T8_TC3 1
#else
#define T8_TC3 0
#endif

#define T8_L_NORMAL 0
#if (T8_N) == 0
#define T8_L_TANGENT 0
#else
#define T8_L_TANGENT 1
#endif
#if (T8_N + T8_T) == 0
#define T8_L_BINORMAL 0
#elif (T8_N + T8_T) == 1
#define T8_L_BINORMAL 1
#else
#define T8_L_BINORMAL 2
#endif
#if (T8_N + T8_T + T8_B) == 0
#define T8_L_TEX0 0
#elif (T8_N + T8_T + T8_B) == 1
#define T8_L_TEX0 1
#elif (T8_N + T8_T + T8_B) == 2
#define T8_L_TEX0 2
#else
#define T8_L_TEX0 3
#endif
#if (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 0
#define T8_L_POS 0
#define T8_L_WORLDPOS 1
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 1
#define T8_L_POS 1
#define T8_L_WORLDPOS 2
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 2
#define T8_L_POS 2
#define T8_L_WORLDPOS 3
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 3
#define T8_L_POS 3
#define T8_L_WORLDPOS 4
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 4
#define T8_L_POS 4
#define T8_L_WORLDPOS 5
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 5
#define T8_L_POS 5
#define T8_L_WORLDPOS 6
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2 + T8_TC3) == 6
#define T8_L_POS 6
#define T8_L_WORLDPOS 7
#else
#define T8_L_POS 7
#define T8_L_WORLDPOS 8
#endif

#define T8_CAT2(a, b) a##b
#define T8_CAT(a, b) T8_CAT2(a, b)
#define T8_LOC(n) user(T8_CAT(locn, n))

struct FSIn {
    float4 hposition [[position]];
#ifdef USE_NORMALS
    float4 hnormal [[T8_LOC(T8_L_NORMAL)]];
#endif
#ifdef USE_TANGENTS
    float4 htangent [[T8_LOC(T8_L_TANGENT)]];
#endif
#ifdef USE_BINORMALS
    float4 hbinormal [[T8_LOC(T8_L_BINORMAL)]];
#endif
#ifdef USE_TEXCOORD0
    float2 texture0 [[T8_LOC(T8_L_TEX0)]];
#endif
    float4 Pos [[T8_LOC(T8_L_POS)]];
    float4 WorldPos [[T8_LOC(T8_L_WORLDPOS)]];
};

struct FSOut {
    float4 o0 [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    // Manual depth test against the composed scene depth.
    float2 screenUV = in.hposition.xy * float2(1.0f / args.ubo0->CameraInfo.z, 1.0f / args.ubo0->CameraInfo.w);
    float sceneDepth = max(args.tex0.sample(args.smp0, screenUV).x,
                           args.tex1.sample(args.smp0, screenUV).x);
    float wireDepth = in.hposition.z;
    if (sceneDepth > 0.0001f && wireDepth < sceneDepth * 0.995f)
        discard_fragment();
    FSOut out;
    out.o0 = args.ubo0->DiffuseColor;
    return out;
}
