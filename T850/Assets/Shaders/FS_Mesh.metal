#include <metal_stdlib>
using namespace metal;

// Native Metal fragment shader for the mesh family (port of FS_Mesh.hlsl).
// Passes: default (forward/deferred output), G_BUFFER_PASS (7 MRT colors + depth),
// SHADOW_MAP_PASS / DEPTH_PRE_PASS (depth only), SIMPLE_COLOR (constant grey).

// ── Constant buffer layouts (must match HLSL packing exactly) ──

// HLSL MeshMaterialCB : register(b2) (non-skinned).
struct MeshMaterialCB {
    float4 Ambient;
    float4 DiffuseColor;
    float4 SpecularColor;
    float4 PBRParams;
    float4 Intensities;
    float4 EmissiveColor;
    float4 AlphaParams;
    float4 ForwardParams;
    float4 TexCoordSets;
    float4 MaterialParams;
    float4 MaterialParams2;
    float4 MaterialParams3;
    float4 MaterialParams4;
    float4 MaterialParams5;
    float4 MaterialParams6;
    float4 MaterialParams7;
    float4 MaterialParams8;
    float4 MaterialParams9;
    float4 BaseColorUVTransform0;
    float4 BaseColorUVTransform1;
    float4 NormalUVTransform0;
    float4 NormalUVTransform1;
    float4 MetallicUVTransform0;
    float4 MetallicUVTransform1;
    float4 EmissiveUVTransform0;
    float4 EmissiveUVTransform1;
    float4 SheenColorUVTransform0;
    float4 SheenColorUVTransform1;
    float4 SheenRoughnessUVTransform0;
    float4 SheenRoughnessUVTransform1;
    float4 ClearcoatUVTransform0;
    float4 ClearcoatUVTransform1;
    float4 ClearcoatRoughnessUVTransform0;
    float4 ClearcoatRoughnessUVTransform1;
    float4 OcclusionUVTransform0;
    float4 OcclusionUVTransform1;
    float4 SpecularFactorUVTransform0;
    float4 SpecularFactorUVTransform1;
    float4 SpecularColorUVTransform0;
    float4 SpecularColorUVTransform1;
    float4 TransmissionUVTransform0;
    float4 TransmissionUVTransform1;
    float4 LightmapUVTransform0;
    float4 LightmapUVTransform1;
    float4 WaterOptics0;
    float4 WaterOptics1;
    float4 WaterOptics2;
    float4 WaterOptics3;
    float4 WaterOptics4;
    float4 WaterOptics5;
    float4 WaterWaves0;
    float4 WaterWaves1;
    float4 WaterWaves2;
    float4 WaterReflect0;
    float4 WaterReflect1;
    float4 WaterReflect2;
    float4 WaterFoam0;
    float4 WaterFoam1;
    float4 WaterFoam2;
    float4 WaterFoam3;
    float4 WaterRipple0;
    float4 WaterRipple1;
    float4 WaterRipple2;
    float4 WaterRipple3;
    float4 WaterRipple4;
    float4 WaterRipple5;
    float4 WaterMisc0;
    float4 WaterMisc1;
};

// HLSL MeshFrameCB : register(b0) (non-skinned) OR ConstantBuffer : register(b0)
// (USE_SKINNING / USE_SKINNING_QT: frame + material fields in one buffer, no CameraVP).
#if defined(USE_SKINNING) || defined(USE_SKINNING_QT)
struct MeshFrameCB {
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
    float4 EmissiveColor;
    float4 AlphaParams;
    float4 ForwardParams;
    float4 TexCoordSets;
    float4 MaterialParams;
    float4 MaterialParams2;
    float4 MaterialParams3;
    float4 MaterialParams4;
    float4 MaterialParams5;
    float4 MaterialParams6;
    float4 MaterialParams7;
    float4 MaterialParams8;
    float4 MaterialParams9;
    float4 BaseColorUVTransform0;
    float4 BaseColorUVTransform1;
    float4 NormalUVTransform0;
    float4 NormalUVTransform1;
    float4 MetallicUVTransform0;
    float4 MetallicUVTransform1;
    float4 EmissiveUVTransform0;
    float4 EmissiveUVTransform1;
    float4 SheenColorUVTransform0;
    float4 SheenColorUVTransform1;
    float4 SheenRoughnessUVTransform0;
    float4 SheenRoughnessUVTransform1;
    float4 ClearcoatUVTransform0;
    float4 ClearcoatUVTransform1;
    float4 ClearcoatRoughnessUVTransform0;
    float4 ClearcoatRoughnessUVTransform1;
    float4 OcclusionUVTransform0;
    float4 OcclusionUVTransform1;
    float4 SpecularFactorUVTransform0;
    float4 SpecularFactorUVTransform1;
    float4 SpecularColorUVTransform0;
    float4 SpecularColorUVTransform1;
    float4 TransmissionUVTransform0;
    float4 TransmissionUVTransform1;
    float4 LightmapUVTransform0;
    float4 LightmapUVTransform1;
    float4 LightPositions[128];
    float4 LightColors[128];
    float4 LightRadius[32];
};
#else
struct MeshFrameCB {
    float4 LightPos;
    float4 LightColor;
    float4 CameraPosition;
    float4 CameraInfo;
    float4 ParallaxSettings;
    float4 ParallaxShadowSettings;
    float4 Light0Direction;
    float4 LightPositions[128];
    float4 LightColors[128];
    float4 LightRadius[32];
    float4x4 CameraVP;
};
#endif

// ── Superset argument buffer ──
// ubo0 = MeshFrameCB/ConstantBuffer (b0), ubo2 = MeshMaterialCB (b2).
// tex<N> = HLSL register(tN) (engine slot N); smp<N> is the sampler paired with tex<N>.
// Unbound slots are filled with the driver's dummy texture/sampler; unused members are
// never referenced. ids are dense ascending 0..51 in every permutation.
struct T850Args {
    constant MeshFrameCB* ubo0 [[id(0)]];
    constant MeshMaterialCB* ubo2 [[id(1)]];
    texture2d<float> tex0 [[id(2)]];
    sampler smp0 [[id(3)]];
    texture2d<float> tex1 [[id(4)]];
    sampler smp1 [[id(5)]];
    texture2d<float> tex2 [[id(6)]];
    sampler smp2 [[id(7)]];
    texture2d<float> tex3 [[id(8)]];
    sampler smp3 [[id(9)]];
    texturecube<float> tex4 [[id(10)]];
    sampler smp4 [[id(11)]];
    texture2d<float> tex5 [[id(12)]];
    sampler smp5 [[id(13)]];
    texture2d<float> tex6 [[id(14)]];
    sampler smp6 [[id(15)]];
    texture2d<float> tex7 [[id(16)]];
    texture2d<float> tex8 [[id(17)]];
    sampler smp8 [[id(18)]];
    texture2d<float> tex9 [[id(19)]];
    sampler smp9 [[id(20)]];
    texturecube<float> tex10 [[id(21)]];
    sampler smp10 [[id(22)]];
    texturecube<float> tex11 [[id(23)]];
    sampler smp11 [[id(24)]];
    texture2d<float> tex12 [[id(25)]];
    sampler smp12 [[id(26)]];
    texturecube<float> tex13 [[id(27)]];
    sampler smp13 [[id(28)]];
    texture2d<float> tex14 [[id(29)]];
    sampler smp14 [[id(30)]];
    texture2d<float> tex15 [[id(31)]];
    sampler smp15 [[id(32)]];
    texture2d<float> tex16 [[id(33)]];
    sampler smp16 [[id(34)]];
    texture2d<float> tex17 [[id(35)]];
    sampler smp17 [[id(36)]];
    texture2d<float> tex18 [[id(37)]];
    sampler smp18 [[id(38)]];
    texture2d<float> tex19 [[id(39)]];
    sampler smp19 [[id(40)]];
    texture2d<float> tex20 [[id(41)]];
    sampler smp20 [[id(42)]];
    texture2d<float> tex21 [[id(43)]];
    sampler smp21 [[id(44)]];
    texture2d<float> tex22 [[id(45)]];
    sampler smp22 [[id(46)]];
    texture2d<float> tex23 [[id(47)]];
    sampler smp23 [[id(48)]];
    texture2d<float> tex24 [[id(49)]];
    texture2d<float> tex25 [[id(50)]];
    sampler smp25 [[id(51)]];
};

// Uniform access: skinned permutations keep frame + material fields in ubo0.
#if defined(USE_SKINNING) || defined(USE_SKINNING_QT)
#define T8_FRAME(field) (args.ubo0->field)
#define T8_MAT(field)   (args.ubo0->field)
#else
#define T8_FRAME(field) (args.ubo0->field)
#define T8_MAT(field)   (args.ubo2->field)
#endif

// ── Varyings ──
// Location numbers match the translated reference: sequential in VS_OUTPUT declaration
// order, skipping excluded fields (identical to VS_Mesh.metal).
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
#if (T8_N + T8_T + T8_B + T8_TC0) == 0
#define T8_L_TEX1 0
#elif (T8_N + T8_T + T8_B + T8_TC0) == 1
#define T8_L_TEX1 1
#elif (T8_N + T8_T + T8_B + T8_TC0) == 2
#define T8_L_TEX1 2
#elif (T8_N + T8_T + T8_B + T8_TC0) == 3
#define T8_L_TEX1 3
#else
#define T8_L_TEX1 4
#endif
#if (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1) == 0
#define T8_L_TEX2 0
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1) == 1
#define T8_L_TEX2 1
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1) == 2
#define T8_L_TEX2 2
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1) == 3
#define T8_L_TEX2 3
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1) == 4
#define T8_L_TEX2 4
#else
#define T8_L_TEX2 5
#endif
#if (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 0
#define T8_L_TEX3 0
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 1
#define T8_L_TEX3 1
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 2
#define T8_L_TEX3 2
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 3
#define T8_L_TEX3 3
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 4
#define T8_L_TEX3 4
#elif (T8_N + T8_T + T8_B + T8_TC0 + T8_TC1 + T8_TC2) == 5
#define T8_L_TEX3 5
#else
#define T8_L_TEX3 6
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
#ifdef USE_TEXCOORD1
    float2 texture1 [[T8_LOC(T8_L_TEX1)]];
#endif
#ifdef USE_TEXCOORD2
    float2 texture2 [[T8_LOC(T8_L_TEX2)]];
#endif
#ifdef USE_TEXCOORD3
    float2 texture3 [[T8_LOC(T8_L_TEX3)]];
#endif
    float4 Pos [[T8_LOC(T8_L_POS)]];
    float4 WorldPos [[T8_LOC(T8_L_WORLDPOS)]];
};

// Plain struct used inside helpers.
struct VSOutput {
    float4 hposition;
#ifdef USE_NORMALS
    float4 hnormal;
#endif
#ifdef USE_TANGENTS
    float4 htangent;
#endif
#ifdef USE_BINORMALS
    float4 hbinormal;
#endif
#ifdef USE_TEXCOORD0
    float2 texture0;
#endif
#ifdef USE_TEXCOORD1
    float2 texture1;
#endif
#ifdef USE_TEXCOORD2
    float2 texture2;
#endif
#ifdef USE_TEXCOORD3
    float2 texture3;
#endif
    float4 Pos;
    float4 WorldPos;
};

#define T8_COPY_NORMAL(dst, src)
#undef T8_COPY_NORMAL
#ifdef USE_NORMALS
#define T8_COPY_NORMAL(dst, src) dst.hnormal = src.hnormal;
#else
#define T8_COPY_NORMAL(dst, src)
#endif
#ifdef USE_TANGENTS
#define T8_COPY_TANGENT(dst, src) dst.htangent = src.htangent;
#else
#define T8_COPY_TANGENT(dst, src)
#endif
#ifdef USE_BINORMALS
#define T8_COPY_BINORMAL(dst, src) dst.hbinormal = src.hbinormal;
#else
#define T8_COPY_BINORMAL(dst, src)
#endif
#ifdef USE_TEXCOORD0
#define T8_COPY_TEX0(dst, src) dst.texture0 = src.texture0;
#else
#define T8_COPY_TEX0(dst, src)
#endif
#ifdef USE_TEXCOORD1
#define T8_COPY_TEX1(dst, src) dst.texture1 = src.texture1;
#else
#define T8_COPY_TEX1(dst, src)
#endif
#ifdef USE_TEXCOORD2
#define T8_COPY_TEX2(dst, src) dst.texture2 = src.texture2;
#else
#define T8_COPY_TEX2(dst, src)
#endif
#ifdef USE_TEXCOORD3
#define T8_COPY_TEX3(dst, src) dst.texture3 = src.texture3;
#else
#define T8_COPY_TEX3(dst, src)
#endif
#define T8_MAKE_VS_OUTPUT(name, src, fragCoord) \
    VSOutput name = {}; \
    name.hposition = fragCoord; \
    T8_COPY_NORMAL(name, src) \
    T8_COPY_TANGENT(name, src) \
    T8_COPY_BINORMAL(name, src) \
    T8_COPY_TEX0(name, src) \
    T8_COPY_TEX1(name, src) \
    T8_COPY_TEX2(name, src) \
    T8_COPY_TEX3(name, src) \
    name.Pos = src.Pos; \
    name.WorldPos = src.WorldPos;


float2 GetForwardScreenUV(thread const VSOutput& input, constant T850Args& args) {
    float2 screenUV = input.hposition.xy / T8_MAT(ForwardParams).xy;
    return screenUV;
}

float LoadForwardSceneDepth(thread const VSOutput& input, constant T850Args& args) {
    int2 pixel = int2(input.hposition.xy);
    int2 maxPixel = int2((int)T8_MAT(ForwardParams).x - 1, (int)T8_MAT(ForwardParams).y - 1);
    pixel = min(max(pixel, int2(0, 0)), maxPixel);
    return args.tex7.read(uint2(pixel)).x;
}

// True when opaque geometry at `sampleUV` sits NEARER to the camera than this water fragment.
bool SceneIsNearerAt(thread const VSOutput& input, float2 sampleUV, constant T850Args& args) {
    const float epsilon = 1e-4f;
    int2 maxPixel = int2((int)T8_MAT(ForwardParams).x - 1, (int)T8_MAT(ForwardParams).y - 1);
    int2 px = clamp(int2(sampleUV * T8_MAT(ForwardParams).xy), int2(0, 0), maxPixel);
    int2 selfPx = clamp(int2(input.hposition.xy), int2(0, 0), maxPixel);
    const float sampled = args.tex7.read(uint2(px)).x;
    const float opaqueHere = args.tex7.read(uint2(selfPx)).x;
    if (sampled <= 0.0f || opaqueHere <= 0.0f)
        return false;
    const float selfZ = input.hposition.z;
    const float depthSign = (selfZ < opaqueHere) ? -1.0f : 1.0f;
    return (sampled - selfZ) * depthSign > epsilon;
}

#ifdef FLUID_SURFACE
// One directional sine octave.
float2 WaterRippleOctave(float2 p, float timeSeconds, float2 dir, float waveLength,
                         float amplitude, float speed, float fadeDistance, float viewDistance,
                         constant T850Args& args) {
    float k = 6.28318530718f / waveLength;
    float phase = dot(dir, p) * k + timeSeconds * T8_MAT(WaterWaves0).y * speed * k;
    float octaveFade = saturate(1.0f - viewDistance / fadeDistance);
    return dir * (amplitude * T8_MAT(WaterWaves0).x * k * cos(phase)) * octaveFade;
}

float WaterRippleHeightOctave(float2 p, float timeSeconds, float2 dir, float waveLength,
                              float amplitude, float speed, float fadeDistance, float viewDistance,
                              constant T850Args& args) {
    float k = 6.28318530718f / waveLength;
    float phase = dot(dir, p) * k + timeSeconds * T8_MAT(WaterWaves0).y * speed * k;
    float octaveFade = saturate(1.0f - viewDistance / fadeDistance);
    return amplitude * T8_MAT(WaterWaves0).x * sin(phase) * octaveFade;
}

// Horizontal gradient of the six-octave directional ripple field, in m/m.
#define T8_RIPPLE_OCTAVES(FN, ACCUM, P, T, D) \
    ACCUM = FN(P, T, float2( 0.86f,  0.51f), T8_MAT(WaterRipple0).y, T8_MAT(WaterRipple0).x, T8_MAT(WaterRipple0).z, T8_MAT(WaterRipple0).w, D, args); \
    ACCUM += FN(P, T, float2(-0.60f,  0.80f), T8_MAT(WaterRipple1).y, T8_MAT(WaterRipple1).x, T8_MAT(WaterRipple1).z, T8_MAT(WaterRipple1).w, D, args); \
    ACCUM += FN(P, T, float2( 0.31f, -0.95f), T8_MAT(WaterRipple2).y, T8_MAT(WaterRipple2).x, T8_MAT(WaterRipple2).z, T8_MAT(WaterRipple2).w, D, args); \
    ACCUM += FN(P, T, float2( 0.98f, -0.20f), T8_MAT(WaterRipple3).y, T8_MAT(WaterRipple3).x, T8_MAT(WaterRipple3).z, T8_MAT(WaterRipple3).w, D, args); \
    ACCUM += FN(P, T, float2(-0.87f, -0.49f), T8_MAT(WaterRipple4).y, T8_MAT(WaterRipple4).x, T8_MAT(WaterRipple4).z, T8_MAT(WaterRipple4).w, D, args); \
    ACCUM += FN(P, T, float2( 0.42f,  0.91f), T8_MAT(WaterRipple5).y, T8_MAT(WaterRipple5).x, T8_MAT(WaterRipple5).z, T8_MAT(WaterRipple5).w, D, args);

float2 WaterRippleGradient(float2 p, float timeSeconds, float viewDistance, constant T850Args& args) {
    float2 gradient = float2(0.0f, 0.0f);
    T8_RIPPLE_OCTAVES(WaterRippleOctave, gradient, p, timeSeconds, viewDistance)
    return gradient;
}

float WaterRippleHeight(float2 p, float timeSeconds, float viewDistance, constant T850Args& args) {
    float height = 0.0f;
    T8_RIPPLE_OCTAVES(WaterRippleHeightOctave, height, p, timeSeconds, viewDistance)
    return height;
}

float WaterRippleSlopeLow(float2 p, float timeSeconds, float viewDistance, constant T850Args& args) {
    float2 slope = WaterRippleOctave(p, timeSeconds, float2( 0.86f,  0.51f), T8_MAT(WaterRipple0).y, T8_MAT(WaterRipple0).x, T8_MAT(WaterRipple0).z, T8_MAT(WaterRipple0).w, viewDistance, args);
    slope += WaterRippleOctave(p, timeSeconds, float2(-0.60f,  0.80f), T8_MAT(WaterRipple1).y, T8_MAT(WaterRipple1).x, T8_MAT(WaterRipple1).z, T8_MAT(WaterRipple1).w, viewDistance, args);
    slope += WaterRippleOctave(p, timeSeconds, float2( 0.31f, -0.95f), T8_MAT(WaterRipple2).y, T8_MAT(WaterRipple2).x, T8_MAT(WaterRipple2).z, T8_MAT(WaterRipple2).w, viewDistance, args);
    slope += WaterRippleOctave(p, timeSeconds, float2( 0.98f, -0.20f), T8_MAT(WaterRipple3).y, T8_MAT(WaterRipple3).x, T8_MAT(WaterRipple3).z, T8_MAT(WaterRipple3).w, viewDistance, args);
    return length(slope);
}

float2 WaterRippleGradientCoarse(float2 p, float timeSeconds, float viewDistance, constant T850Args& args) {
    float2 gradient = WaterRippleOctave(p, timeSeconds, float2( 0.86f,  0.51f), T8_MAT(WaterRipple0).y, T8_MAT(WaterRipple0).x, T8_MAT(WaterRipple0).z, T8_MAT(WaterRipple0).w, viewDistance, args);
    gradient += WaterRippleOctave(p, timeSeconds, float2(-0.60f,  0.80f), T8_MAT(WaterRipple1).y, T8_MAT(WaterRipple1).x, T8_MAT(WaterRipple1).z, T8_MAT(WaterRipple1).w, viewDistance, args);
    gradient += WaterRippleOctave(p, timeSeconds, float2( 0.31f, -0.95f), T8_MAT(WaterRipple2).y, T8_MAT(WaterRipple2).x, T8_MAT(WaterRipple2).z, T8_MAT(WaterRipple2).w, viewDistance, args);
    return gradient;
}

// Procedural breakup so foam reads as froth rather than a smooth gradient.
float WaterFoamNoise(float2 p, float timeSeconds, float viewDistance, constant T850Args& args) {
    float fade = saturate(1.0f - viewDistance / max(T8_MAT(WaterFoam3).z, 0.001f));
    float n = sin(p.x * T8_MAT(WaterFoam2).x + timeSeconds * 2.6f) * sin(p.y * T8_MAT(WaterFoam2).y - timeSeconds * 2.1f);
    n += 0.55f * sin(p.x * T8_MAT(WaterFoam2).z - timeSeconds * 3.4f) * sin(p.y * T8_MAT(WaterFoam2).w + timeSeconds * 3.0f) * fade;
    n += 0.30f * sin(p.x * T8_MAT(WaterFoam3).x + timeSeconds * 4.1f) * sin(p.y * T8_MAT(WaterFoam3).y - timeSeconds * 3.7f) * fade * fade;
    return saturate(0.5f + 0.42f * n);
}

// Slope of the fabricated tiling normal map at slot 22 (FluidNormalTex), in m/m.
float2 WaterNormalMapGradient(float2 uv, float timeSeconds, constant T850Args& args) {
    float2 uvA = uv * T8_MAT(WaterWaves1).xy + T8_MAT(WaterWaves1).zw * timeSeconds;
    float2 uvB = uv * T8_MAT(WaterWaves2).xy + T8_MAT(WaterWaves2).zw * timeSeconds;
    float3 a = args.tex22.sample(args.smp22, uvA, gradient2d(dfdx(uvA), dfdy(uvA))).xyz;
    float3 b = args.tex22.sample(args.smp22, uvB, gradient2d(dfdx(uvB), dfdy(uvB))).xyz;
    a = (dot(a, a) < 0.01f) ? float3(0.0f, 0.0f, 1.0f) : a * 2.0f - 1.0f;
    b = (dot(b, b) < 0.01f) ? float3(0.0f, 0.0f, 1.0f) : b * 2.0f - 1.0f;
    a.y = -a.y;
    b.y = -b.y;
    float2 slopeA = a.xy / max(a.z, 0.2f);
    float2 slopeB = b.xy / max(b.z, 0.2f);
    return (slopeA + slopeB) * 0.5f * T8_MAT(WaterWaves0).z;
}

// Screen-space reflection trace: marches the reflected ray in world space and compares
// NDC depths directly. Returns rgb and a confidence in .a.
float4 WaterTraceScreenSpace(float3 origin, float3 dir, float3 fallback, float2 distortion,
                             float ndcYSign, float depthSign, constant T850Args& args) {
    float travelled = 0.0f;
    float stepLen = T8_MAT(WaterReflect2).y;
    float3 prevPos = origin;
    float2 prevUV = float2(0.0f, 0.0f);
    float prevDiff = 0.0f;
    bool havePrev = false;
    const int stepCount = (int)T8_MAT(WaterMisc0).x;

    for (int i = 0; i < stepCount; ++i) {
        travelled += stepLen;
        stepLen = min(stepLen * T8_MAT(WaterReflect2).z, T8_MAT(WaterReflect2).w);
        float3 pos = origin + dir * travelled;
        float4 clip = T8_FRAME(CameraVP) * float4(pos, 1.0f);
        if (clip.w <= 0.001f)
            return float4(fallback, 0.0f);
        float2 uv = (clip.xy / clip.w) * float2(0.5f, ndcYSign * 0.5f) + 0.5f;
        if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f)
            return float4(fallback, 0.0f);
        int2 px = clamp(int2(uv * T8_MAT(ForwardParams).xy), int2(0, 0),
                        int2((int)T8_MAT(ForwardParams).x - 1, (int)T8_MAT(ForwardParams).y - 1));
        float sceneZ = args.tex7.read(uint2(px)).x;
        float rayZ = clip.z / clip.w;
        if (sceneZ <= 0.0001f) {
            prevPos = pos;
            prevUV = uv;
            havePrev = false;
            continue;
        }
        float diff = (rayZ - sceneZ) * depthSign;
        if (havePrev && prevDiff > 0.0f && diff <= 0.0f) {
            float3 lo = prevPos;
            float3 hi = pos;
            float2 hitUV = uv;
            float loDiff = prevDiff;
            for (int k = 0; k < 5; ++k) {
                float3 mid = (lo + hi) * 0.5f;
                float4 c2 = T8_FRAME(CameraVP) * float4(mid, 1.0f);
                float2 muv = (c2.xy / c2.w) * float2(0.5f, ndcYSign * 0.5f) + 0.5f;
                int2 mpx = clamp(int2(muv * T8_MAT(ForwardParams).xy), int2(0, 0),
                                 int2((int)T8_MAT(ForwardParams).x - 1, (int)T8_MAT(ForwardParams).y - 1));
                float mScene = args.tex7.read(uint2(mpx)).x;
                hitUV = muv;
                float mDiff = (c2.z / c2.w - mScene) * depthSign;
                if (mDiff > 0.0f)
                    lo = mid;
                else
                    hi = mid;
            }
            float2 travel = abs(hitUV - prevUV);
            float stepGap = max(travel.x, travel.y);
            float stepConfidence = saturate(1.0f - stepGap * 8.0f);
            float2 edge = min(hitUV, 1.0f - hitUV);
            float edgeConfidence = saturate(min(edge.x, edge.y) * 24.0f);
            float distanceConfidence = saturate(1.0f - travelled / max(T8_MAT(WaterReflect2).x, 0.001f));
            float confidence = stepConfidence * edgeConfidence * distanceConfidence;
            float2 sampleUV = saturate(hitUV + distortion);
            float2 texelStep = 1.0f / max(T8_MAT(ForwardParams).xy, float2(1.0f, 1.0f));
            float blurRadius = T8_MAT(WaterReflect1).z + T8_MAT(WaterReflect1).w * (1.0f - distanceConfidence);
            float3 reflectedColor = args.tex9.sample(args.smp9, sampleUV, level(0.0f)).xyz * 0.36f;
            reflectedColor += args.tex9.sample(args.smp9, saturate(sampleUV + float2(texelStep.x, 0.0f) * blurRadius), level(0.0f)).xyz * 0.16f;
            reflectedColor += args.tex9.sample(args.smp9, saturate(sampleUV - float2(texelStep.x, 0.0f) * blurRadius), level(0.0f)).xyz * 0.16f;
            reflectedColor += args.tex9.sample(args.smp9, saturate(sampleUV + float2(0.0f, texelStep.y) * blurRadius), level(0.0f)).xyz * 0.16f;
            reflectedColor += args.tex9.sample(args.smp9, saturate(sampleUV - float2(0.0f, texelStep.y) * blurRadius), level(0.0f)).xyz * 0.16f;
            return float4(reflectedColor, confidence);
        }
        prevPos = pos;
        prevUV = uv;
        prevDiff = diff;
        havePrev = true;
    }
    return float4(fallback, 0.0f);
}
#endif // FLUID_SURFACE

float2 SignNotZero(float2 value) {
    return float2(value.x >= 0.0f ? 1.0f : -1.0f,
                  value.y >= 0.0f ? 1.0f : -1.0f);
}

float2 EncodeOctahedralNormal(float3 normal) {
    normal = normalize(normal);
    normal /= max(abs(normal.x) + abs(normal.y) + abs(normal.z), 0.000001f);
    if (normal.z < 0.0f) {
        normal.xy = (1.0f - abs(normal.yx)) * SignNotZero(normal.xy);
    }
    return normal.xy * 0.5f + 0.5f;
}

constant float PBR_PI = 3.14159265359f;

float NormalDistribution(float NdotH, float roughness) {
    float alpha = max(roughness * roughness, 0.001f);
    float alphaSq = alpha * alpha;
    float f = (NdotH * NdotH) * (alphaSq - 1.0f) + 1.0f;
    return alphaSq / max(PBR_PI * f * f, 0.000001f);
}

float3 FresnelCalc(float VdotH, float3 specColor) {
    return specColor + (1.0f - specColor) * pow(1.0f - VdotH, 5.0f);
}

float3 fresnelSchlickRoughness(float cosTheta, float3 F0, float roughness) {
    return F0 + (max(float3(1.0f - roughness, 1.0f - roughness, 1.0f - roughness), F0) - F0) * pow(1.0f - cosTheta, 5.0f);
}

float3 IBLGGXFresnel(float NdotV, float roughness, float3 F0, float2 brdfSample) {
    float3 kSpecular = fresnelSchlickRoughness(NdotV, F0, roughness);
    float3 singleScatter = kSpecular * brdfSample.x + brdfSample.y;
    float energyMiss = saturate(1.0f - brdfSample.x - brdfSample.y);
    float3 averageFresnel = F0 + (1.0f - F0) / 21.0f;
    float3 multiScatter = energyMiss * singleScatter * averageFresnel / max(float3(1.0f, 1.0f, 1.0f) - averageFresnel * energyMiss, float3(0.001f, 0.001f, 0.001f));
    return max(singleScatter + multiScatter, float3(0.0f, 0.0f, 0.0f));
}

float VisibilityGGX(float NdotL, float NdotV, float roughness) {
    float alpha = max(roughness * roughness, 0.001f);
    float alphaSq = alpha * alpha;
    float ggxV = NdotL * sqrt(NdotV * NdotV * (1.0f - alphaSq) + alphaSq);
    float ggxL = NdotV * sqrt(NdotL * NdotL * (1.0f - alphaSq) + alphaSq);
    float ggx = ggxV + ggxL;
    return ggx > 0.0f ? 0.5f / ggx : 0.0f;
}

float RangeAttenuation(float range, float distanceToLight) {
    float distanceSq = max(distanceToLight * distanceToLight, 0.0001f);
    if (range <= 0.0f)
        return 1.0f / distanceSq;
    float normalizedDistance = distanceToLight / max(range, 0.0001f);
    float falloff = saturate(1.0f - normalizedDistance * normalizedDistance * normalizedDistance * normalizedDistance);
    return falloff / distanceSq;
}

float3 CalculateSpecular(float3 specularColor, float3 normal, float3 view, float3 halfvector, float3 light, float roughness) {
    float NdotH = max(dot(normal, halfvector), 0.0f);
    float VdotH = clamp(dot(view, halfvector), 0.0f, 1.0f);
    float NdotL = clamp(dot(normal, light), 0.0f, 1.0f);
    float NdotV = clamp(dot(normal, view), 0.0f, 1.0f);
    return FresnelCalc(VdotH, specularColor) * NormalDistribution(NdotH, roughness) * VisibilityGGX(NdotL, NdotV, roughness) * NdotL;
}

float3 CalculateDiffuse(float3 albedoColor, float3 normal, float3 light) {
    return albedoColor * clamp(dot(normal, light), 0.0f, 1.0f) / PBR_PI;
}

float3 CalculateClearcoat(float3 normal, float3 view, float3 halfvector, float3 light, float clearcoatRoughness) {
    float NdotH = max(dot(normal, halfvector), 0.0f);
    float NdotL = clamp(dot(normal, light), 0.0f, 1.0f);
    float NdotV = clamp(dot(normal, view), 0.0f, 1.0f);
    float brdf = NormalDistribution(NdotH, clearcoatRoughness) * VisibilityGGX(NdotL, NdotV, clearcoatRoughness) * NdotL;
    return float3(brdf, brdf, brdf);
}

float Max3(float3 value) {
    return max(value.x, max(value.y, value.z));
}

float LambdaSheenNumericHelper(float x, float alphaG) {
    float oneMinusAlphaSq = (1.0f - alphaG) * (1.0f - alphaG);
    float a = mix(21.5473f, 25.3245f, oneMinusAlphaSq);
    float b = mix(3.82987f, 3.32435f, oneMinusAlphaSq);
    float c = mix(0.19823f, 0.16801f, oneMinusAlphaSq);
    float d = mix(-1.97760f, -1.27393f, oneMinusAlphaSq);
    float e = mix(-4.32054f, -4.85967f, oneMinusAlphaSq);
    return a / (1.0f + b * pow(x, c)) + d * x + e;
}

float LambdaSheen(float cosTheta, float alphaG) {
    if (abs(cosTheta) < 0.5f)
        return exp(LambdaSheenNumericHelper(cosTheta, alphaG));
    return exp(2.0f * LambdaSheenNumericHelper(0.5f, alphaG) - LambdaSheenNumericHelper(1.0f - cosTheta, alphaG));
}

float VisibilitySheen(float NdotL, float NdotV, float sheenRoughness) {
    sheenRoughness = max(sheenRoughness, 0.000001f);
    float alphaG = sheenRoughness * sheenRoughness;
    float denom = max((1.0f + LambdaSheen(NdotV, alphaG) + LambdaSheen(NdotL, alphaG)) * (4.0f * NdotV * NdotL), 0.000001f);
    return clamp(1.0f / denom, 0.0f, 1.0f);
}

float DistributionCharlie(float sheenRoughness, float NdotH) {
    sheenRoughness = max(sheenRoughness, 0.000001f);
    float alphaG = sheenRoughness * sheenRoughness;
    float invR = 1.0f / alphaG;
    float cos2h = NdotH * NdotH;
    float sin2h = max(1.0f - cos2h, 0.0f);
    return (2.0f + invR) * pow(sin2h, invR * 0.5f) / (2.0f * 3.1415926f);
}

float3 BRDFSpecularSheen(float3 sheenColor, float sheenRoughness, float NdotL, float NdotV, float NdotH) {
    return sheenColor * DistributionCharlie(sheenRoughness, NdotH) * VisibilitySheen(NdotL, NdotV, sheenRoughness);
}

float AlbedoSheenScalingLUT(float NdotV, float sheenRoughness, constant T850Args& args) {
    return args.tex15.sample(args.smp15, float2(saturate(NdotV), saturate(sheenRoughness)), level(0.0f)).x;
}

float3 CalculateSheenRadiance(float3 sheenColor, float sheenRoughness, float3 lightColor, float intensity, float NdotL, float NdotV, float NdotH) {
    return lightColor * intensity * NdotL * BRDFSpecularSheen(sheenColor, sheenRoughness, NdotL, NdotV, NdotH);
}

float3 GetIBLRadianceCharlie(float3 normal, float3 viewDir, float sheenRoughness, float3 sheenColor, float iblMaxMip, constant T850Args& args) {
    float NdotV = max(dot(normal, viewDir), 0.0f);
    float lod = sheenRoughness * iblMaxMip;
    float3 reflectedVec = reflect(-viewDir, normal);
    reflectedVec.x = -reflectedVec.x;
    reflectedVec.z = -reflectedVec.z;
    float brdf = args.tex14.sample(args.smp14, float2(saturate(NdotV), saturate(sheenRoughness)), level(0.0f)).z;
    float3 sheenLight = args.tex13.sample(args.smp13, reflectedVec, level(lod)).xyz;
    return sheenLight * sheenColor * brdf;
}

float2 GetUV0(thread const VSOutput& input) {
#ifdef USE_TEXCOORD0
    return input.texture0;
#elif defined(USE_TEXCOORD1)
    return input.texture1;
#elif defined(USE_TEXCOORD2)
    return input.texture2;
#elif defined(USE_TEXCOORD3)
    return input.texture3;
#else
    return float2(0.0f, 0.0f);
#endif
}

float2 GetUV1(thread const VSOutput& input) {
#ifdef USE_TEXCOORD1
    return input.texture1;
#elif defined(USE_TEXCOORD0)
    return input.texture0;
#else
    return float2(0.0f, 0.0f);
#endif
}

float2 GetUV2(thread const VSOutput& input) {
#ifdef USE_TEXCOORD2
    return input.texture2;
#elif defined(USE_TEXCOORD0)
    return input.texture0;
#else
    return float2(0.0f, 0.0f);
#endif
}

float2 GetUV3(thread const VSOutput& input) {
#ifdef USE_TEXCOORD3
    return input.texture3;
#elif defined(USE_TEXCOORD0)
    return input.texture0;
#else
    return float2(0.0f, 0.0f);
#endif
}

float2 GetTexCoord(thread const VSOutput& input, float texCoordSet) {
    int s = int(texCoordSet + 0.5f);
    if (s == 1) return GetUV1(input);
    if (s == 2) return GetUV2(input);
    if (s == 3) return GetUV3(input);
    return GetUV0(input);
}

// True if the per-map UV set matches the base-color UV set (reuse parallax-perturbed uv).
bool MapShareBaseSet(float mapSet, constant T850Args& args) {
    return abs(mapSet - T8_MAT(TexCoordSets).x) < 0.5f;
}

float2 ApplyUVTransform(float2 uv, float4 row0, float4 row1) {
    return float2(dot(row0.xy, uv) + row0.z, dot(row1.xy, uv) + row1.z);
}

float3 LinearToStoredAlbedo(float3 linearColor) {
    return pow(saturate(linearColor), float3(1.0f / 2.2f, 1.0f / 2.2f, 1.0f / 2.2f));
}

float3 StoredSRGBToLinear(float3 storedColor) {
    return pow(max(storedColor, float3(0.0f, 0.0f, 0.0f)), float3(2.2f, 2.2f, 2.2f));
}

float4 SampleBaseColor(float2 uv, constant T850Args& args) {
#if defined(DIFFUSE_MAP) && (defined(USE_TEXCOORD0) || defined(USE_TEXCOORD1) || defined(USE_TEXCOORD2) || defined(USE_TEXCOORD3))
    float4 color = args.tex0.sample(args.smp0, ApplyUVTransform(uv, T8_MAT(BaseColorUVTransform0), T8_MAT(BaseColorUVTransform1)));
    #ifdef GLTF_TANGENT_SPACE
    color.xyz *= LinearToStoredAlbedo(T8_MAT(DiffuseColor).xyz);
    color.w *= T8_MAT(DiffuseColor).w;
    #endif
    return color;
#else
    #ifdef GLTF_TANGENT_SPACE
    return float4(LinearToStoredAlbedo(T8_MAT(DiffuseColor).xyz), T8_MAT(DiffuseColor).w);
    #else
    return T8_MAT(DiffuseColor);
    #endif
#endif
}

float3 SampleEmissive(thread const VSOutput& input, float2 uv, constant T850Args& args) {
    float3 emissive = T8_MAT(EmissiveColor).xyz;
#ifdef EMISSIVE_MAP
    float2 emissiveUV = MapShareBaseSet(T8_MAT(TexCoordSets).w, args) ? uv : GetTexCoord(input, T8_MAT(TexCoordSets).w);
    emissiveUV = ApplyUVTransform(emissiveUV, T8_MAT(EmissiveUVTransform0), T8_MAT(EmissiveUVTransform1));
    float3 emissiveSample = args.tex8.sample(args.smp8, emissiveUV).xyz;
    #ifdef GLTF_TANGENT_SPACE
    emissiveSample = StoredSRGBToLinear(emissiveSample);
    #endif
    emissive *= emissiveSample;
#endif
    return emissive * T8_MAT(MaterialParams).w;
}

float SampleLightmap(thread const VSOutput& input, constant T850Args& args) {
#ifdef LIGHTMAP_MAP
    float2 lightmapUV = GetTexCoord(input, T8_MAT(MaterialParams9).z);
    lightmapUV = ApplyUVTransform(lightmapUV, T8_MAT(LightmapUVTransform0), T8_MAT(LightmapUVTransform1));
    float3 lightmap = args.tex25.sample(args.smp25, lightmapUV).xyz;
    float luminance = dot(lightmap, float3(0.2126f, 0.7152f, 0.0722f));
    return max(luminance * T8_MAT(MaterialParams9).w, 0.0f);
#else
    return 0.0f;
#endif
}

void ApplyAlphaMask(thread float4& color, constant T850Args& args) {
    if (T8_MAT(AlphaParams).x > 0.5f && T8_MAT(AlphaParams).x < 1.5f) {
        if (color.w < T8_MAT(AlphaParams).y)
            discard_fragment();
        color.w = 1.0f;
    }
}

float GetPackedLightRadius(int i, constant T850Args& args) {
    float4 pack = T8_FRAME(LightRadius)[i >> 2];
    int c = i & 3;
    return c == 0 ? pack.x : (c == 1 ? pack.y : (c == 2 ? pack.z : pack.w));
}

struct Surface {
    float4 color;
    float3 normal;
    float3 geoNormal;
    float metallic;
    float roughness;
    float selfShadow;
    float2 uv;
    float3 sheenColor;
    float sheenRoughness;
    float clearcoatFactor;
    float clearcoatRoughness;
    float occlusion;
    float3 dielectricF0;
    float specularWeight;
    float transmissionFactor;
};

Surface BuildSurface(thread const VSOutput& input, bool isFrontFace, constant T850Args& args) {
    float4 color = float4(0.5f, 0.5f, 0.5f, 1.0f);
    float metallic = T8_MAT(PBRParams).x;
    float roughness = T8_MAT(PBRParams).y;
    float selfShadow = 1.0f;
    float occlusion = 1.0f;
    float3 dielectricF0 = max(T8_MAT(SpecularColor).xyz, float3(0.0f, 0.0f, 0.0f));
    float specularWeight = max(T8_MAT(SpecularColor).w, 0.0f);
    float transmissionFactor = saturate(T8_MAT(AlphaParams).w);
    float3 sheenColor = saturate(T8_MAT(MaterialParams4).xyz);
    float sheenRoughness = clamp(T8_MAT(MaterialParams4).w, 0.0f, 1.0f);
    float clearcoatFactor = saturate(T8_MAT(MaterialParams).x);
    float clearcoatRoughness = saturate(T8_MAT(MaterialParams).y);
    float2 uv = GetTexCoord(input, T8_MAT(TexCoordSets).x);

    float3 normal;
#ifdef USE_NORMALS
    normal = normalize(input.hnormal.xyz);
#else
    normal = float3(0.0f, 0.0f, 1.0f);
#endif
    float3 geoNormal = normal;
    bool flipBackFace = T8_MAT(AlphaParams).z > 0.5f && !isFrontFace;
    if (flipBackFace) {
        normal = -normal;
        geoNormal = -geoNormal;
    }

#if defined(HEIGHT_MAP) || defined(NORMAL_MAP)
    float3x3 TBN;
#if defined(USE_TANGENTS) && defined(USE_BINORMALS)
    float3 tangent = normalize(input.htangent.xyz);
    float3 binormal = normalize(input.hbinormal.xyz);
    if (flipBackFace) {
        tangent = -tangent;
        binormal = -binormal;
    }
    // Columns are (tangent, binormal, normal): `TBN * v` is tangent->world (HLSL
    // mul(v, TBN)); `v * TBN` is world->tangent (HLSL mul(TBN, v)).
    TBN = float3x3(tangent, binormal, normal);
#else
    // Degenerate permutation (normal map without tangent varyings): identity basis.
    TBN = float3x3(float3(1.0f, 0.0f, 0.0f), float3(0.0f, 1.0f, 0.0f), float3(0.0f, 0.0f, 1.0f));
#endif
#endif

#if defined(HEIGHT_MAP) && defined(ENABLE_PARALLAX) && defined(USE_TEXCOORD0)
    float2 baseUVDx = dfdx(input.texture0);
    float2 baseUVDy = dfdy(input.texture0);
    float heightScale = T8_FRAME(ParallaxSettings).z;
    float3 viewDir = normalize(T8_FRAME(CameraPosition).xyz - input.WorldPos.xyz) * TBN;
    viewDir = normalize(viewDir);
    float minLayers = T8_FRAME(ParallaxSettings).x;
    float maxLayers = T8_FRAME(ParallaxSettings).y;
    float numLayers = mix(maxLayers, minLayers, abs(dot(float3(0.0f, 0.0f, 1.0f), viewDir)));
    float layerDepth = 1.0f / numLayers;
    float prevDepthMapValue = 0.0f;
    float2 P = -viewDir.xy * heightScale / viewDir.z;
    float2 deltaTexCoords = P * layerDepth;
    deltaTexCoords.y = -deltaTexCoords.y;

    float currentDepthMapValue = args.tex5.sample(args.smp5, uv, gradient2d(dfdx(uv), dfdy(uv))).x;
    float currentRayZ = 1.0f - layerDepth;
    float prevRayZ = 1.0f - layerDepth;
    while (currentRayZ > currentDepthMapValue) {
        currentDepthMapValue = args.tex5.sample(args.smp5, uv, gradient2d(baseUVDx, baseUVDy)).x;
        prevDepthMapValue = currentDepthMapValue;
        uv += deltaTexCoords;
        prevRayZ = currentRayZ;
        currentRayZ -= layerDepth;
    }
    float2 prevTexCoords = uv - deltaTexCoords;
    float weight = (prevDepthMapValue - prevRayZ) / (prevDepthMapValue - currentDepthMapValue + currentRayZ - prevRayZ);
    uv = prevTexCoords * weight + uv * (1.0f - weight);
#endif

    color = SampleBaseColor(uv, args);
    ApplyAlphaMask(color, args);

#ifdef NORMAL_MAP
    float2 normalUV = MapShareBaseSet(T8_MAT(TexCoordSets).y, args) ? uv : GetTexCoord(input, T8_MAT(TexCoordSets).y);
    normalUV = ApplyUVTransform(normalUV, T8_MAT(NormalUVTransform0), T8_MAT(NormalUVTransform1));
    float3 normalTex = args.tex3.sample(args.smp3, normalUV).xyz;
    normalTex = normalTex * float3(2.0f, 2.0f, 2.0f) - float3(1.0f, 1.0f, 1.0f);
    float normalScale = T8_MAT(MaterialParams9).y;
    normalTex.xy *= normalScale;
    normalTex = normalize(normalTex);
    #ifndef GLTF_TANGENT_SPACE
    normalTex.y = -normalTex.y;
    #endif
    normal = TBN * normalTex;
    normal = normalize(normal);
#endif

#ifdef METALLIC_MAP
    float2 metallicUV = MapShareBaseSet(T8_MAT(TexCoordSets).z, args) ? uv : GetTexCoord(input, T8_MAT(TexCoordSets).z);
    metallicUV = ApplyUVTransform(metallicUV, T8_MAT(MetallicUVTransform0), T8_MAT(MetallicUVTransform1));
    float4 mrSample = args.tex6.sample(args.smp6, metallicUV);
    metallic = T8_MAT(PBRParams).x * mrSample.z;
    roughness = T8_MAT(PBRParams).y * mrSample.y;
#elif defined(GLOSS_MAP)
    roughness = args.tex2.sample(args.smp2, uv).x;
#endif
    roughness = clamp(roughness, 0.04f, 1.0f);
    metallic = clamp(metallic, 0.0f, 1.0f);

#ifdef SPECULAR_FACTOR_MAP
    if (T8_MAT(MaterialParams8).y > 0.5f) {
        float2 specularFactorUV = MapShareBaseSet(T8_MAT(MaterialParams8).z, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams8).z);
        specularFactorUV = ApplyUVTransform(specularFactorUV, T8_MAT(SpecularFactorUVTransform0), T8_MAT(SpecularFactorUVTransform1));
        specularWeight *= args.tex21.sample(args.smp21, specularFactorUV).w;
    }
#endif
#ifdef SPECULAR_COLOR_MAP
    if (T8_MAT(MaterialParams8).w > 0.5f) {
        float2 specularColorUV = MapShareBaseSet(T8_MAT(MaterialParams9).x, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams9).x);
        specularColorUV = ApplyUVTransform(specularColorUV, T8_MAT(SpecularColorUVTransform0), T8_MAT(SpecularColorUVTransform1));
        dielectricF0 = min(dielectricF0 * StoredSRGBToLinear(args.tex22.sample(args.smp22, specularColorUV).xyz), float3(1.0f, 1.0f, 1.0f));
    }
#endif
    specularWeight = saturate(specularWeight);

#ifdef OCCLUSION_MAP
    if (T8_MAT(MaterialParams7).x > 0.5f) {
        float2 occlusionUV = MapShareBaseSet(T8_MAT(MaterialParams7).z, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams7).z);
        occlusionUV = ApplyUVTransform(occlusionUV, T8_MAT(OcclusionUVTransform0), T8_MAT(OcclusionUVTransform1));
        float ao = args.tex20.sample(args.smp20, occlusionUV).x;
        occlusion = saturate(1.0f + T8_MAT(MaterialParams7).y * (ao - 1.0f));
    }
#endif

#ifdef TRANSMISSION_MAP
    if (T8_MAT(MaterialParams7).w > 0.5f) {
        float2 transmissionUV = MapShareBaseSet(T8_MAT(MaterialParams8).x, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams8).x);
        transmissionUV = ApplyUVTransform(transmissionUV, T8_MAT(TransmissionUVTransform0), T8_MAT(TransmissionUVTransform1));
        transmissionFactor *= args.tex23.sample(args.smp23, transmissionUV).x;
    }
#endif
    transmissionFactor = saturate(transmissionFactor);

#ifdef SHEEN_COLOR_MAP
    if (T8_MAT(MaterialParams5).x > 0.5f) {
        float2 sheenColorUV = MapShareBaseSet(T8_MAT(MaterialParams5).z, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams5).z);
        sheenColorUV = ApplyUVTransform(sheenColorUV, T8_MAT(SheenColorUVTransform0), T8_MAT(SheenColorUVTransform1));
        sheenColor *= pow(max(args.tex16.sample(args.smp16, sheenColorUV).xyz, float3(0.0f, 0.0f, 0.0f)), float3(2.2f, 2.2f, 2.2f));
    }
#endif
#ifdef SHEEN_ROUGHNESS_MAP
    if (T8_MAT(MaterialParams5).y > 0.5f) {
        float2 sheenRoughnessUV = MapShareBaseSet(T8_MAT(MaterialParams5).w, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams5).w);
        sheenRoughnessUV = ApplyUVTransform(sheenRoughnessUV, T8_MAT(SheenRoughnessUVTransform0), T8_MAT(SheenRoughnessUVTransform1));
        sheenRoughness *= args.tex17.sample(args.smp17, sheenRoughnessUV).w;
    }
#endif
    sheenColor = saturate(sheenColor);
    sheenRoughness = clamp(sheenRoughness, 0.0f, 1.0f);

#ifdef CLEARCOAT_MAP
    if (T8_MAT(MaterialParams6).x > 0.5f) {
        float2 clearcoatUV = MapShareBaseSet(T8_MAT(MaterialParams6).z, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams6).z);
        clearcoatUV = ApplyUVTransform(clearcoatUV, T8_MAT(ClearcoatUVTransform0), T8_MAT(ClearcoatUVTransform1));
        clearcoatFactor *= args.tex18.sample(args.smp18, clearcoatUV).x;
    }
#endif
#ifdef CLEARCOAT_ROUGHNESS_MAP
    if (T8_MAT(MaterialParams6).y > 0.5f) {
        float2 clearcoatRoughnessUV = MapShareBaseSet(T8_MAT(MaterialParams6).w, args) ? uv : GetTexCoord(input, T8_MAT(MaterialParams6).w);
        clearcoatRoughnessUV = ApplyUVTransform(clearcoatRoughnessUV, T8_MAT(ClearcoatRoughnessUVTransform0), T8_MAT(ClearcoatRoughnessUVTransform1));
        clearcoatRoughness *= args.tex19.sample(args.smp19, clearcoatRoughnessUV).y;
    }
#endif
    clearcoatFactor = saturate(clearcoatFactor);
    clearcoatRoughness = saturate(clearcoatRoughness);

#if defined(HEIGHT_MAP) && defined(ENABLE_PARALLAX) && defined(USE_TEXCOORD0)
    float2 ssDxx = baseUVDx;
    float2 ssDyy = baseUVDy;
    float ssStartZ = args.tex5.sample(args.smp5, uv, gradient2d(ssDxx, ssDyy)).x;
    float shadowStrength = T8_FRAME(ParallaxShadowSettings).w;
    if (shadowStrength > 0.001f) {
        float lightDirLen = length(T8_FRAME(Light0Direction).xyz);
        if (lightDirLen > 0.001f) {
            float3 lightDirTS = normalize(-T8_FRAME(Light0Direction).xyz) * TBN;
            lightDirTS = normalize(lightDirTS);
            if (lightDirTS.z > 0.01f) {
                float numLayers = mix(T8_FRAME(ParallaxShadowSettings).y, T8_FRAME(ParallaxShadowSettings).x, abs(lightDirTS.z));
                float layerStep = 1.0f / numLayers;
                float2 P_light = lightDirTS.xy * T8_FRAME(ParallaxSettings).z / lightDirTS.z;
                float2 deltaUV = P_light * layerStep;
                deltaUV.y = -deltaUV.y;
                float2 currentUV = uv;
                float currentRayZ = ssStartZ;
                for (int si = 0; si < int(numLayers); si++) {
                    currentRayZ += layerStep;
                    currentUV += deltaUV;
                    if (currentRayZ >= 1.0f) break;
                    float h = args.tex5.sample(args.smp5, currentUV, gradient2d(ssDxx, ssDyy)).x;
                    if (h > currentRayZ) {
                        float penumbra = float(si + 1) / numLayers;
                        selfShadow = min(selfShadow, mix(0.0f, penumbra, T8_FRAME(ParallaxShadowSettings).z));
                    }
                }
                selfShadow = mix(1.0f, selfShadow, shadowStrength);
            }
        }
    }
#endif

    Surface s;
    s.color = color;
    s.normal = normal;
    s.geoNormal = geoNormal;
    s.metallic = metallic;
    s.roughness = roughness;
    s.selfShadow = selfShadow;
    s.uv = uv;
    s.sheenColor = sheenColor;
    s.sheenRoughness = sheenRoughness;
    s.clearcoatFactor = clearcoatFactor;
    s.clearcoatRoughness = clearcoatRoughness;
    s.occlusion = occlusion;
    s.dielectricF0 = dielectricF0;
    s.specularWeight = specularWeight;
    s.transmissionFactor = transmissionFactor;
    return s;
}

#ifdef SIMPLE_COLOR
struct FSOut {
    float4 o0 [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 gl_FragCoord [[position]]) {
    (void)in; (void)args; (void)gl_FragCoord;
    FSOut out;
    out.o0 = float4(0.5f, 0.5f, 0.5f, 1.0f);
    return out;
}
#elif defined(G_BUFFER_PASS)
struct FSOut {
    float4 color0 [[color(0)]];
    float4 color1 [[color(1)]];
    float4 color2 [[color(2)]];
    float4 color3 [[color(3)]];
    float4 color4 [[color(4)]];
    float4 color5 [[color(5)]];
    float4 color6 [[color(6)]];
    float depth [[depth(any)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 gl_FragCoord [[position]], bool isFrontFace [[front_facing]]) {
    T8_MAKE_VS_OUTPUT(input, in, gl_FragCoord)
    Surface s = BuildSurface(input, isFrontFace, args);

    FSOut fout;
    fout.color0.xyz = s.color.xyz;
    fout.color0.w = s.specularWeight;
    fout.color1.xyz = s.normal * 0.5f + 0.5f;
    fout.color1.w = s.roughness;
    fout.color2.x = s.metallic;
    fout.color2.y = s.selfShadow;
    fout.color2.z = s.clearcoatFactor;
    fout.color2.w = T8_MAT(Intensities).w / 255.0f;
    float packedMaterial = s.clearcoatRoughness * 0.5f + (T8_MAT(MaterialParams).z > 0.5f ? 0.5f : 0.0f);
    float lightmap = SampleLightmap(input, args);
    fout.color3 = float4(EncodeOctahedralNormal(s.geoNormal), saturate(lightmap), packedMaterial);
    fout.depth = input.Pos.z / input.Pos.w;
    fout.color4 = float4(SampleEmissive(input, s.uv, args), 0.0f);
    fout.color5 = float4(s.sheenColor, s.sheenRoughness);
    fout.color6 = float4(s.dielectricF0, s.occlusion);
    return fout;
}
#elif defined(SHADOW_MAP_PASS) || defined(DEPTH_PRE_PASS)
struct FSOut {
    float depth [[depth(any)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 gl_FragCoord [[position]]) {
    T8_MAKE_VS_OUTPUT(input, in, gl_FragCoord)
    float4 color = SampleBaseColor(GetTexCoord(input, T8_MAT(TexCoordSets).x), args);
    ApplyAlphaMask(color, args);
    FSOut out;
    out.depth = input.Pos.z / input.Pos.w;
    return out;
}
#else
struct FSOut {
    float4 o0 [[color(0)]];
};

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 gl_FragCoord [[position]], bool isFrontFace [[front_facing]]) {
    T8_MAKE_VS_OUTPUT(input, in, gl_FragCoord)
    Surface s = BuildSurface(input, isFrontFace, args);
    float4 color = s.color;
    float3 normal = s.normal;
    float metallic = s.metallic;
    float roughness = s.roughness;
    float selfShadow = s.selfShadow;
    float3 sheenColor = s.sheenColor;
    float sheenRoughness = s.sheenRoughness;
    float clearcoatFactor = s.clearcoatFactor;
    float clearcoatRoughness = s.clearcoatRoughness;
    float occlusion = s.occlusion;
    float3 dielectricF0 = s.dielectricF0;
    float specularWeight = s.specularWeight;
    float transmissionFactor = s.transmissionFactor;
    float2 uv = s.uv;

    float3 emissive = SampleEmissive(input, uv, args);
    float lightmap = SampleLightmap(input, args);

#ifdef FLUID_SURFACE
    bool fluidOpaque = false;
    float4 fluidSurface = float4(0.0f, 0.0f, 0.0f, 0.0f);
    {
        uint fluidWidth = args.tex23.get_width();
        uint fluidHeight = args.tex23.get_height();
        float2 gridPos = saturate(uv) * float2(float(fluidWidth), float(fluidHeight)) - 0.5f;
        int2 baseCell = clamp(int2(floor(gridPos)), int2(0, 0),
                              int2(max(int(fluidWidth) - 2, 0), max(int(fluidHeight) - 2, 0)));
        float2 fr = saturate(gridPos - float2(baseCell));
        float4 c00 = args.tex23.read(uint2(baseCell + int2(0, 0)));
        float4 c10 = args.tex23.read(uint2(baseCell + int2(1, 0)));
        float4 c01 = args.tex23.read(uint2(baseCell + int2(0, 1)));
        float4 c11 = args.tex23.read(uint2(baseCell + int2(1, 1)));
        fluidSurface = mix(mix(c00, c10, fr.x), mix(c01, c11, fr.x), fr.y);
    }
    {
        float fluidViewDistance = length(T8_FRAME(CameraPosition).xyz - input.WorldPos.xyz);
        float fluidCellSize = max(T8_MAT(WaterMisc1).z, 0.001f);
        float2 heightGradient = fluidSurface.zw * (2.0f / fluidCellSize);
        if (T8_MAT(WaterMisc0).w > 0.5f) {
            heightGradient += WaterRippleGradientCoarse(input.WorldPos.xz,
                                                        T8_MAT(MaterialParams3).w, fluidViewDistance, args);
            if (T8_MAT(WaterMisc0).y > 0.5f)
                heightGradient += WaterNormalMapGradient(uv, T8_MAT(MaterialParams3).w, args);
        }
        heightGradient *= max(T8_MAT(WaterMisc1).y, 0.0f);
        heightGradient = clamp(heightGradient, -4.0f, 4.0f);
        normal = normalize(float3(-heightGradient.x, 1.0f, -heightGradient.y));
    }
#endif

#ifdef FORWARD_PASS
    if (T8_MAT(ForwardParams).z > 0.5f && T8_MAT(ForwardParams).x > 0.0f && T8_MAT(ForwardParams).y > 0.0f) {
        float sceneDepth = LoadForwardSceneDepth(input, args);
        float meshDepth = input.Pos.z / input.Pos.w;
        const float depthEpsilon = 0.000001f;
        if (sceneDepth > 0.0001f && meshDepth < sceneDepth - depthEpsilon)
            discard_fragment();
    }
#endif

    float3 albedo = pow(max(color.xyz, float3(0.0f, 0.0f, 0.0f)), float3(2.2f, 2.2f, 2.2f));
    float3 eyeDir = normalize(T8_FRAME(CameraPosition).xyz - input.WorldPos.xyz);
    float3 F0 = mix(dielectricF0 * specularWeight, albedo, metallic);
    float3 directLight = float3(0.0f, 0.0f, 0.0f);
    float sheenStrength = Max3(sheenColor);
    bool hasSheenLUT = T8_MAT(MaterialParams3).y > 0.5f;
    int numLights = (int)T8_FRAME(CameraInfo).w;

    for (int i = 0; i < numLights; i++) {
        float4 lightPos = T8_FRAME(LightPositions)[i];
        float4 lightColor = T8_FRAME(LightColors)[i];
        float lightType = lightPos.w;
        float intensity = lightColor.w;
        if (lightType < 0.5f) {
            float3 lightDir = normalize(-lightPos.xyz);
            float3 halfVec = normalize(eyeDir + lightDir);
            float3 lightRadiance = lightColor.xyz * intensity;
            float3 diffuse = CalculateDiffuse(albedo, normal, lightDir) * lightRadiance;
            float3 specular = CalculateSpecular(F0, normal, eyeDir, halfVec, lightDir, roughness) * lightRadiance;
            float3 F = FresnelCalc(clamp(dot(eyeDir, halfVec), 0.0f, 1.0f), F0);
            float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);
            float NdotL = max(dot(normal, lightDir), 0.0f);
            float NdotVLight = max(dot(normal, eyeDir), 0.0f);
            float NdotH = max(dot(normal, halfVec), 0.0f);
            float albedoSheenScaling = 1.0f;
            float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
            if (hasSheenLUT && sheenStrength > 0.0f) {
                albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, args),
                                         1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, args));
                sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, lightColor.xyz, intensity, NdotL, NdotVLight, NdotH);
            }
            float3 layerLight = sheenLight + (specular + Kd * diffuse) * albedoSheenScaling;
            if (clearcoatFactor > 0.001f) {
                float clearcoatF = FresnelCalc(saturate(dot(normal, eyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                float3 clearcoatLight = CalculateClearcoat(normal, eyeDir, halfVec, lightDir, clamp(clearcoatRoughness, 0.04f, 1.0f)) * lightRadiance;
                layerLight = mix(layerLight, clearcoatLight, clearcoatWeight);
            }
            directLight += layerLight;
        } else {
            float rad = GetPackedLightRadius(i, args);
            float dist = distance(lightPos.xyz, input.WorldPos.xyz);
            float attenuation = RangeAttenuation(rad * 2.0f, dist);
            if (attenuation > 0.0f) {
                float3 lightDir = normalize(lightPos.xyz - input.WorldPos.xyz);
                float3 halfVec = normalize(eyeDir + lightDir);
                float3 lightRadiance = lightColor.xyz * intensity * attenuation;
                float3 diffuse = CalculateDiffuse(albedo, normal, lightDir) * lightRadiance;
                float3 specular = CalculateSpecular(F0, normal, eyeDir, halfVec, lightDir, roughness) * lightRadiance;
                float3 F = FresnelCalc(clamp(dot(eyeDir, halfVec), 0.0f, 1.0f), F0);
                float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);
                float NdotL = max(dot(normal, lightDir), 0.0f);
                float NdotVLight = max(dot(normal, eyeDir), 0.0f);
                float NdotH = max(dot(normal, halfVec), 0.0f);
                float albedoSheenScaling = 1.0f;
                float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
                if (hasSheenLUT && sheenStrength > 0.0f) {
                    albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, args),
                                             1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, args));
                    sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, lightColor.xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
                }
                float3 layerLight = sheenLight + (specular + Kd * diffuse) * albedoSheenScaling;
                if (clearcoatFactor > 0.001f) {
                    float clearcoatF = FresnelCalc(saturate(dot(normal, eyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                    float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                    float3 clearcoatLight = CalculateClearcoat(normal, eyeDir, halfVec, lightDir, clamp(clearcoatRoughness, 0.04f, 1.0f)) * lightRadiance;
                    layerLight = mix(layerLight, clearcoatLight, clearcoatWeight);
                }
                directLight += layerLight;
            }
        }
    }

    float3 finalColor = directLight * selfShadow;
    float iblFactor = max(T8_MAT(MaterialParams2).w, 0.0f);
    float iblMaxMip = max(T8_MAT(MaterialParams3).x, 0.0f);
    bool hasBrdfLUT = T8_MAT(MaterialParams3).y > 0.5f;
    float3 reflectedVec = reflect(-eyeDir, normal);
    reflectedVec.x = -reflectedVec.x;
    reflectedVec.z = -reflectedVec.z;
    float NdotV = max(dot(normal, eyeDir), 0.0f);
    float3 kSpecular = clamp(fresnelSchlickRoughness(NdotV, F0, roughness), 0.0f, 1.0f);
    float3 kDiffuseEnv = (float3(1.0f, 1.0f, 1.0f) - kSpecular) * (1.0f - metallic);
    float3 envSpec = args.tex11.sample(args.smp11, reflectedVec, level(roughness * iblMaxMip)).xyz;
    float envAtten = (1.0f - roughness) * (1.0f - roughness);
    float2 brdfSample = hasBrdfLUT ? args.tex12.sample(args.smp12, float2(NdotV, roughness), level(0.0f)).xy : float2(0.0f, 0.0f);
    float3 specularIBL = hasBrdfLUT ? IBLGGXFresnel(NdotV, roughness, F0, brdfSample) : kSpecular * envAtten;
    float3 indirectLight = envSpec * specularIBL * iblFactor;
    float3 irradianceDir = float3(-normal.x, normal.y, -normal.z);
    float diffuseMip = clamp(T8_MAT(MaterialParams3).z, 0.0f, iblMaxMip);
    float3 irradiance = args.tex10.sample(args.smp10, irradianceDir, level(diffuseMip)).xyz;
    indirectLight += irradiance * albedo * kDiffuseEnv * iblFactor;
    indirectLight += albedo * kDiffuseEnv * lightmap;
    if (hasSheenLUT && sheenStrength > 0.0f) {
        float albedoSheenScaling = 1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotV, sheenRoughness, args);
        float3 sheenIBL = GetIBLRadianceCharlie(normal, eyeDir, sheenRoughness, sheenColor, iblMaxMip, args) * iblFactor;
        indirectLight = sheenIBL + indirectLight * albedoSheenScaling;
    }
    finalColor += indirectLight * occlusion;

    if (clearcoatFactor > 0.001f) {
        clearcoatRoughness = clamp(clearcoatRoughness, 0.04f, 1.0f);
        float3 clearcoatSpec = args.tex11.sample(args.smp11, reflectedVec, level(clearcoatRoughness * iblMaxMip)).xyz;
        float clearcoatAtten = hasBrdfLUT ? 1.0f : (1.0f - clearcoatRoughness) * (1.0f - clearcoatRoughness);
        float3 clearcoatF = FresnelCalc(saturate(dot(normal, eyeDir)), float3(0.04f, 0.04f, 0.04f));
        float clearcoatWeight = saturate(clearcoatFactor * max(clearcoatF.x, max(clearcoatF.y, clearcoatF.z)));
        finalColor = mix(finalColor, clearcoatSpec * clearcoatAtten * iblFactor, clearcoatWeight);
    }

    if (T8_MAT(MaterialParams).z > 0.5f) {
        finalColor = albedo;
    }

    float transmission = saturate(transmissionFactor * T8_MAT(MaterialParams2).x);
#ifdef FORWARD_PASS
    if (T8_MAT(MaterialParams2).z > 0.5f && transmission > 0.001f && T8_MAT(MaterialParams2).y > 0.0f && T8_MAT(ForwardParams).x > 0.0f && T8_MAT(ForwardParams).y > 0.0f) {
        float2 screenUV = GetForwardScreenUV(input, args);
        float iorOffset = saturate(abs(T8_MAT(ForwardParams).w - 1.0f));
        float2 refractUV = saturate(screenUV + normal.xy * T8_MAT(MaterialParams2).y * transmission * (0.5f + iorOffset));
        float3 sceneColor = args.tex9.sample(args.smp9, refractUV, level(0.0f)).xyz;
        finalColor = mix(finalColor, sceneColor, transmission);
    }
#endif
#ifdef FLUID_SURFACE
    // Crysis-style forward water: dielectric sheet over a shallow body.
    {
        float fluidCellSize = max(T8_MAT(WaterMisc1).z, 0.001f);
        float2 solverGradient = fluidSurface.zw * (2.0f / fluidCellSize) * max(T8_MAT(WaterMisc1).y, 0.0f);
        solverGradient = clamp(solverGradient, -4.0f, 4.0f);
        float3 fresnelNormalSolver = normalize(float3(-solverGradient.x, 1.0f, -solverGradient.y));
        float3 fresnelNormal = normalize(mix(float3(0.0f, 1.0f, 0.0f), fresnelNormalSolver, 0.5f));
        float nDotEye = saturate(dot(fresnelNormal, eyeDir));
        float fluidFresnel = saturate((0.02f + 0.98f * pow(1.0f - nDotEye, 5.0f)) *
                                      T8_MAT(WaterOptics4).x + T8_MAT(WaterOptics4).y);

        float fluidViewDistance = length(T8_FRAME(CameraPosition).xyz - input.WorldPos.xyz);
        float rawHeight = fluidSurface.x;
        float columnDepth;
        if (T8_MAT(WaterOptics5).w > 0.5f) {
            uint floorWidth = args.tex24.get_width();
            uint floorHeight = args.tex24.get_height();
            float2 floorGrid = saturate(uv) * float2(float(floorWidth), float(floorHeight));
            int2 floorCell = clamp(int2(floorGrid), int2(0, 0),
                                   int2(max(int(floorWidth) - 1, 0), max(int(floorHeight) - 1, 0)));
            float floorY = args.tex24.read(uint2(floorCell)).x;
            columnDepth = max(T8_MAT(WaterOptics5).z + rawHeight - floorY, 0.02f);
        } else {
            columnDepth = max(T8_MAT(WaterOptics5).y + rawHeight, 0.02f);
        }
        float cosTheta = max(abs(eyeDir.y), 0.25f);
        float thickness = clamp(columnDepth / cosTheta, 0.0f, 8.0f);

        float fluidTime = T8_MAT(MaterialParams3).w;
        float2 borderDistance = min(uv, 1.0f - uv);
        float borderFade = saturate(min(borderDistance.x, borderDistance.y) /
                                    max(T8_MAT(WaterOptics2).w, 0.0001f));
        float2 screenUV = GetForwardScreenUV(input, args);
        float2 refractOffset = float2(normal.x, -normal.z) * T8_MAT(WaterOptics1).w * borderFade *
                               (0.6f + 0.4f * saturate(thickness / 3.0f));
        float2 refractUV = saturate(screenUV + refractOffset);
        if (SceneIsNearerAt(input, refractUV, args))
            refractUV = screenUV;
        float3 floorColor = args.tex9.sample(args.smp9, refractUV, level(0.0f)).xyz;

        float2 fluidSlope = fluidSurface.zw * (2.0f / max(T8_MAT(WaterMisc1).z, 0.001f));
        float rippleSlope = length(fluidSlope);
        float causticWeb = pow(saturate(1.0f - rippleSlope * T8_MAT(WaterOptics3).z), T8_MAT(WaterOptics3).y);
        float3 floorLit = floorColor * (T8_MAT(WaterOptics3).w + T8_MAT(WaterOptics3).x * causticWeb);

        float3 transmittance = exp(-T8_MAT(WaterOptics0).xyz * thickness);
        float3 shallowBody = T8_MAT(WaterOptics1).xyz;
        float3 deepBody = T8_MAT(WaterOptics2).xyz;
        float3 bodyColor = mix(shallowBody, deepBody, saturate(thickness / max(T8_MAT(WaterOptics0).w, 0.01f)));
        float3 waterColor = floorLit * transmittance + bodyColor * (1.0f - transmittance);

        float3 fluidSunDir = normalize(T8_FRAME(Light0Direction).xyz);
        float sunWrap = saturate(dot(eyeDir, -fluidSunDir) * 0.5f + 0.5f);
        float4 sunColor0 = T8_FRAME(LightColors)[0];
        float3 sunTint = sunColor0.xyz * sunColor0.w;
        float3 scatterVolume = sunTint * (T8_MAT(WaterOptics4).z * sunWrap +
                                          T8_MAT(WaterOptics4).w * pow(saturate(dot(normal, -fluidSunDir)), 2.0f));
        waterColor += scatterVolume * (1.0f - exp(-thickness * T8_MAT(WaterOptics5).x));

        float3 reflected = reflect(-eyeDir, normal);
        float3 reflectRay = normalize(float3(reflected.x, max(reflected.y, 0.01f), reflected.z));
        reflected.x = -reflected.x;
        reflected.z = -reflected.z;
        float roughMip = clamp(0.04f * iblMaxMip, 0.0f, iblMaxMip);
        (void)roughMip;
        float3 reflection = args.tex11.sample(args.smp11, reflected, level(0.0f)).xyz *
                            iblFactor * T8_MAT(WaterReflect0).x;
        reflection += directLight * T8_MAT(WaterReflect0).y;
        if (T8_MAT(WaterMisc0).z > 0.5f) {
            float2 distortion = float2(normal.x, -normal.z) * T8_MAT(WaterReflect1).y;
            float4 clipSelf = T8_FRAME(CameraVP) * float4(input.WorldPos.xyz, 1.0f);
            float2 clipNdc = clipSelf.xy / clipSelf.w;
            float2 screenUVOwn = GetForwardScreenUV(input, args);
            float2 uvMinus = clipNdc * float2(0.5f, -0.5f) + 0.5f;
            float2 uvPlus = clipNdc * float2(0.5f, 0.5f) + 0.5f;
            float ndcYSign = (length(uvMinus - screenUVOwn) <= length(uvPlus - screenUVOwn))
                             ? -1.0f : 1.0f;
            int2 selfPx = clamp(int2(input.hposition.xy), int2(0, 0),
                                int2((int)T8_MAT(ForwardParams).x - 1, (int)T8_MAT(ForwardParams).y - 1));
            float selfSceneZ = args.tex7.read(uint2(selfPx)).x;
            float depthSign = (clipSelf.z / clipSelf.w > selfSceneZ) ? 1.0f : -1.0f;
            float4 ssr = WaterTraceScreenSpace(input.WorldPos.xyz + normal * 0.002f, reflectRay,
                                               reflection, distortion, ndcYSign, depthSign, args);
            reflection = mix(reflection, ssr.xyz, ssr.w * T8_MAT(WaterReflect1).x);
        }
        if (numLights > 0 && T8_FRAME(LightPositions)[0].w < 0.5f) {
            float3 sunDir = normalize(-T8_FRAME(LightPositions)[0].xyz);
            float3 halfVec = normalize(eyeDir + sunDir);
            float sunGlint = pow(saturate(dot(normal, halfVec)), T8_MAT(WaterReflect0).z) * T8_FRAME(LightColors)[0].w;
            reflection += T8_FRAME(LightColors)[0].xyz * sunGlint * T8_MAT(WaterReflect0).w;
        }

        finalColor = mix(waterColor, reflection, fluidFresnel);

        float shoreFoam = saturate(1.0f - borderFade * T8_MAT(WaterFoam0).y);
        float foam = saturate((saturate(fluidSurface.y) * T8_MAT(WaterFoam0).x + shoreFoam) *
                              WaterFoamNoise(input.WorldPos.xz, fluidTime, fluidViewDistance, args) *
                              T8_MAT(WaterFoam0).z);
        finalColor = mix(finalColor, T8_MAT(WaterFoam1).xyz, foam * T8_MAT(WaterFoam0).w);
        fluidOpaque = true;
    }
#endif
    finalColor += emissive;

    float alpha = color.w;
    if (transmission > 0.0f && alpha >= 0.999f)
        alpha = saturate(1.0f - transmission);
    if (T8_MAT(AlphaParams).x < 1.5f && transmission <= 0.0f)
        alpha = 1.0f;
#ifdef FLUID_SURFACE
    if (fluidOpaque) alpha = 1.0f;
#endif
    FSOut out;
    out.o0 = float4(finalColor, alpha);
    return out;
}
#endif
