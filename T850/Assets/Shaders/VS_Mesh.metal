#include <metal_stdlib>
using namespace metal;

// Native Metal vertex shader for the mesh family (port of VS_Mesh.hlsl).
// Permutations use the same engine defines as the HLSL path (USE_NORMALS, USE_TANGENTS,
// USE_BINORMALS, USE_TEXCOORD0..3, USE_SKINNING, USE_SKINNING_QT, USE_SKINNING_TEXTURE,
// SHADOW_MAP_PASS, FLUID_SURFACE, ...).

// HLSL ConstantBuffer : register(b0) (skinning paths).
struct SkinnedMeshCB {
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
#ifdef USE_SKINNING_QT
    float4 BoneQuats[256];
    float4 BoneTrans[256];
#else
    float4x4 BoneMatrices[256];
#endif
};

// HLSL MeshInstanceCB : register(b1) (all other paths, including USE_SKINNING_TEXTURE).
struct MeshInstanceCB {
    float4x4 WVP;
    float4x4 World;
    float4x4 WorldView;
    float4 TimeParams;
};

// Superset argument buffer (ids dense in every permutation): ubo0 = ConstantBuffer (b0,
// skinning), ubo1 = MeshInstanceCB (b1), tex23 = FluidSurfaceTexture (t23, Load-only),
// tex24 = BoneTexture (t24, Load-only). Each permutation references only what it needs.
struct T850Args {
    constant SkinnedMeshCB* ubo0 [[id(0)]];
    constant MeshInstanceCB* ubo1 [[id(1)]];
    texture2d<float> tex23 [[id(2)]];
    texture2d<float> tex24 [[id(3)]];
};

#if defined(USE_SKINNING) || defined(USE_SKINNING_QT)
#define T8_CB(field) (args.ubo0->field)
#else
#define T8_CB(field) (args.ubo1->field)
#endif

struct VSIn {
    float4 position [[attribute(0)]];
#ifdef USE_NORMALS
    float4 normal [[attribute(1)]];
#endif
#ifdef USE_TANGENTS
    float4 tangent [[attribute(2)]];
#endif
#ifdef USE_BINORMALS
    float4 binormal [[attribute(3)]];
#endif
#ifdef USE_TEXCOORD0
    float2 texture0 [[attribute(4)]];
#endif
#ifdef USE_TEXCOORD1
    float2 texture1 [[attribute(5)]];
#endif
#ifdef USE_TEXCOORD2
    float2 texture2 [[attribute(6)]];
#endif
#ifdef USE_TEXCOORD3
    float2 texture3 [[attribute(7)]];
#endif
#if defined(USE_SKINNING) || defined(USE_SKINNING_QT) || defined(USE_SKINNING_TEXTURE)
    float4 joints [[attribute(8)]];
    float4 weights [[attribute(9)]];
#endif
};

// Varying location numbers match the translated reference: sequential in VS_OUTPUT
// declaration order, skipping excluded fields.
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

struct VSOut {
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

#ifdef USE_SKINNING_TEXTURE
// Texture-based skinning: rows are stored consecutively (r0..r3) per bone; the MSL
// matrix is built with those rows as columns so `skinMatrix * position` matches HLSL
// mul(position, rowMajorMatrix) and `(float3x3)skinMatrix * n` matches mul(n, (float3x3)M).
static float4x4 getBoneMatrix(int index, texture2d<float> BoneTexture) {
    uint texW = BoneTexture.get_width();
    int pixelIndex = index * 4;
    int tw = int(texW);
    float4 r0 = BoneTexture.read(uint2(pixelIndex % tw, pixelIndex / tw));
    float4 r1 = BoneTexture.read(uint2((pixelIndex + 1) % tw, (pixelIndex + 1) / tw));
    float4 r2 = BoneTexture.read(uint2((pixelIndex + 2) % tw, (pixelIndex + 2) / tw));
    float4 r3 = BoneTexture.read(uint2((pixelIndex + 3) % tw, (pixelIndex + 3) / tw));
    return float4x4(r0, r1, r2, r3);
}
#endif

vertex VSOut VS(VSIn in [[stage_in]], constant T850Args& args [[buffer(0)]]) {
    float4 position = in.position;
#ifdef USE_NORMALS
    float4 normal = in.normal;
#endif
#ifdef USE_TANGENTS
    float4 tangent = in.tangent;
#endif
#ifdef USE_BINORMALS
    float4 binormal = in.binormal;
#endif

#ifdef USE_SKINNING_TEXTURE
    // Texture-based skinning: read bone matrices from the RGBA32F texture.
    {
        int4 idx = int4(in.joints);
        float4x4 skinMatrix = getBoneMatrix(idx.x, args.tex24) * in.weights.x
                            + getBoneMatrix(idx.y, args.tex24) * in.weights.y
                            + getBoneMatrix(idx.z, args.tex24) * in.weights.z
                            + getBoneMatrix(idx.w, args.tex24) * in.weights.w;
        position = skinMatrix * position;
#ifdef USE_NORMALS
        normal.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * normal.xyz;
#endif
#ifdef USE_TANGENTS
        tangent.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * tangent.xyz;
#endif
#ifdef USE_BINORMALS
        binormal.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * binormal.xyz;
#endif
    }
#elif defined(USE_SKINNING_QT)
    // Quaternion+Translation skinning: 2 vec4/bone instead of a 4x4 matrix.
    {
        int4 idx = int4(in.joints);
        constant float4* boneQuats = T8_CB(BoneQuats);
        constant float4* boneTrans = T8_CB(BoneTrans);
        float4 q = boneQuats[idx.x] * in.weights.x
                 + boneQuats[idx.y] * in.weights.y
                 + boneQuats[idx.z] * in.weights.z
                 + boneQuats[idx.w] * in.weights.w;
        q = normalize(q);
        float3 t = boneTrans[idx.x].xyz * in.weights.x
                 + boneTrans[idx.y].xyz * in.weights.y
                 + boneTrans[idx.z].xyz * in.weights.z
                 + boneTrans[idx.w].xyz * in.weights.w;
        // Apply quaternion rotation: v' = v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v)
        float3 p = position.xyz;
        float3 u = q.xyz;
        float s = q.w;
        p = p + 2.0f * cross(u, cross(u, p) + s * p);
        position = float4(p + t, 1.0f);
#ifdef USE_NORMALS
        float3 n = normal.xyz;
        normal.xyz = n + 2.0f * cross(u, cross(u, n) + s * n);
#endif
#ifdef USE_TANGENTS
        float3 tg = tangent.xyz;
        tangent.xyz = tg + 2.0f * cross(u, cross(u, tg) + s * tg);
#endif
#ifdef USE_BINORMALS
        float3 bn = binormal.xyz;
        binormal.xyz = bn + 2.0f * cross(u, cross(u, bn) + s * bn);
#endif
    }
#elif defined(USE_SKINNING)
    {
        int4 idx = int4(in.joints);
        constant float4x4* boneMatrices = T8_CB(BoneMatrices);
        float4x4 skinMatrix = boneMatrices[idx.x] * in.weights.x
                            + boneMatrices[idx.y] * in.weights.y
                            + boneMatrices[idx.z] * in.weights.z
                            + boneMatrices[idx.w] * in.weights.w;
        position = skinMatrix * position;
#ifdef USE_NORMALS
        normal.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * normal.xyz;
#endif
#ifdef USE_TANGENTS
        tangent.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * tangent.xyz;
#endif
#ifdef USE_BINORMALS
        binormal.xyz = float3x3(skinMatrix[0].xyz, skinMatrix[1].xyz, skinMatrix[2].xyz) * binormal.xyz;
#endif
    }
#endif

    VSOut out = {};
#ifdef USE_TEXCOORD0
    out.texture0 = in.texture0;
#endif
#ifdef USE_TEXCOORD1
    out.texture1 = in.texture1;
#endif
#ifdef USE_TEXCOORD2
    out.texture2 = in.texture2;
#endif
#ifdef USE_TEXCOORD3
    out.texture3 = in.texture3;
#endif

#ifdef SHADOW_MAP_PASS
    out.hposition = T8_CB(WVP) * position;
    out.Pos = out.hposition;
#else
#ifdef FLUID_SURFACE
    // Displace the water surface by the solver's height field (metres), bilinear by hand.
    {
        uint fluidWidth = args.tex23.get_width();
        uint fluidHeight = args.tex23.get_height();
        float2 fluidUV = saturate(in.texture0.xy);
        float2 gridPos = fluidUV * float2(float(fluidWidth), float(fluidHeight)) - 0.5f;
        int2 base = clamp(int2(floor(gridPos)), int2(0, 0),
                          int2(max(int(fluidWidth) - 2, 0), max(int(fluidHeight) - 2, 0)));
        float2 fr = saturate(gridPos - float2(base));
        float h00 = args.tex23.read(uint2(base + int2(0, 0))).x;
        float h10 = args.tex23.read(uint2(base + int2(1, 0))).x;
        float h01 = args.tex23.read(uint2(base + int2(0, 1))).x;
        float h11 = args.tex23.read(uint2(base + int2(1, 1))).x;
        float fluidHeightValue = mix(mix(h00, h10, fr.x), mix(h01, h11, fr.x), fr.y);
        position.y += fluidHeightValue * T8_CB(TimeParams).z;

        if (T8_CB(TimeParams).w > 0.5f) {
            float2 ripplePos = position.xz;
            float rippleTime = T8_CB(TimeParams).x;
            float rippleScale = T8_CB(TimeParams).y;
            float rippleHeight =
                0.0160f * sin(dot(ripplePos, float2( 0.86f, 0.51f)) * 10.134f + rippleTime * 5.573f) +
                0.0090f * sin(dot(ripplePos, float2(-0.60f, 0.80f)) * 15.322f + rippleTime * 11.492f) +
                0.0060f * sin(dot(ripplePos, float2( 0.31f, -0.95f)) * 23.271f + rippleTime * 24.434f);
            position.y += rippleHeight * rippleScale;
        }
    }
#endif
    float4x4 world = T8_CB(World);
    float4x4 wvp = T8_CB(WVP);
    out.hposition = wvp * position;
    float3x3 rotWorld = float3x3(world[0].xyz, world[1].xyz, world[2].xyz);
#ifdef USE_NORMALS
    out.hnormal = float4(normalize(rotWorld * normal.xyz), 1.0f);
#endif
#ifdef USE_TANGENTS
    out.htangent = float4(normalize(rotWorld * tangent.xyz), 1.0f);
#endif
#ifdef USE_BINORMALS
    out.hbinormal = float4(normalize(rotWorld * binormal.xyz), 1.0f);
#endif
    out.Pos = wvp * position;
    out.WorldPos = world * position;
#endif
    return out;
}
