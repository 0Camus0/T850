#include <metal_stdlib>
using namespace metal;

#ifdef NO_ENVIRONMENT
#define T850_SAMPLE_ENVIRONMENT(t, s, c, l) float4(0.0f, 0.0f, 0.0f, 0.0f)
#else
#define T850_SAMPLE_ENVIRONMENT(t, s, c, l) (t).sample((s), (c), level(l))
#endif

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

struct QuadPassCB {
    float4 LightPositions[128];
    float4 LightColors[128];
    float4 LightRadius[32];
    float4 brightness;
    float4 toogles;
};

struct ShadowSamplingCB {
    float4x4 ShadowViewProjection[6];
    float4 ShadowSplitDepths[2];
    float4 ShadowAtlasScaleBias[6];
    float4 ShadowParams0;
    float4 ShadowParams1;
};

// tex<N> = HLSL register(tN) (engine slot N); smp<N> is HLSL sampler register sN.
// tex16/tex17 are Load()-only, so they have no sampler. ids are dense 0..36.
struct T850Args {
    constant QuadFrameCB* ubo0 [[id(0)]];
    constant QuadPassCB* ubo1 [[id(1)]];
    constant ShadowSamplingCB* ubo2 [[id(2)]];
    texture2d<float> tex0 [[id(3)]];
    sampler smp0 [[id(4)]];
    texture2d<float> tex1 [[id(5)]];
    sampler smp1 [[id(6)]];
    texture2d<float> tex2 [[id(7)]];
    sampler smp2 [[id(8)]];
    texture2d<float> tex3 [[id(9)]];
    sampler smp3 [[id(10)]];
    texture2d<float> tex4 [[id(11)]];
    sampler smp4 [[id(12)]];
    texture2d<float> tex5 [[id(13)]];
    sampler smp5 [[id(14)]];
    texturecube<float> tex6 [[id(15)]];
    sampler smp6 [[id(16)]];
    texture2d<float> tex7 [[id(17)]];
    sampler smp7 [[id(18)]];
    texture2d<float> tex8 [[id(19)]];
    sampler smp8 [[id(20)]];
    texture2d<float> tex9 [[id(21)]];
    sampler smp9 [[id(22)]];
    texturecube<float> tex10 [[id(23)]];
    sampler smp10 [[id(24)]];
    texturecube<float> tex11 [[id(25)]];
    sampler smp11 [[id(26)]];
    texture2d<float> tex12 [[id(27)]];
    sampler smp12 [[id(28)]];
    texturecube<float> tex13 [[id(29)]];
    sampler smp13 [[id(30)]];
    texture2d<float> tex14 [[id(31)]];
    sampler smp14 [[id(32)]];
    texture2d<float> tex15 [[id(33)]];
    sampler smp15 [[id(34)]];
    texture2d<float> tex16 [[id(35)]];
    texture2d<float> tex17 [[id(36)]];
};

struct FSOut {
    float4 o0 [[color(0)]];
};

struct FSOutScalar {
    float o0 [[color(0)]];
};

struct CoCOutput {
    float color0 [[color(0)]];
    float color1 [[color(1)]];
};

struct FSIn {
    float2 texture0 [[user(locn0)]];
    float4 Pos [[user(locn1)]];
    float4 PosCorner [[user(locn2)]];
    float2 ClipPos [[user(locn3)]];
};

static FSOut MakeFSOut(float4 color) {
    FSOut out;
    out.o0 = color;
    return out;
}

static FSOutScalar MakeFSOutScalar(float color) {
    FSOutScalar out;
    out.o0 = color;
    return out;
}

constant float DEPTH_CLEAR_EPSILON = 0.0001f;

static bool IsSceneDepthValid(float depth) {
    return depth > DEPTH_CLEAR_EPSILON;
}

static float roundTo(float num, float decimals) {
    float shift = pow(10.0f, decimals);
    return round(num * shift) / shift;
}

static float LinearToSRGBChannel(float value) {
    value = saturate(value);
    return value <= 0.0031308f ? value * 12.92f : 1.055f * pow(value, 1.0f / 2.4f) - 0.055f;
}

static float3 LinearToSRGB(float3 color) {
    return float3(LinearToSRGBChannel(color.r), LinearToSRGBChannel(color.g), LinearToSRGBChannel(color.b));
}

static float4 ReconstructPosition(float2 clipPos, float depth, constant QuadFrameCB& frame) {
    float4 position = frame.WVPInverse * float4(clipPos, depth, 1.0f);
    position.xyz /= position.w;
    position.w = 1.0f;
    return position;
}

static float LinearizeDepth(float depth, constant QuadFrameCB& frame) {
    float znear = frame.CameraInfo.x;
    float zfar = frame.CameraInfo.y;
    return (znear * zfar) / (znear + depth * (zfar - znear));
}

static float3 DecodeOctahedralNormal(float2 encoded) {
    float2 f = encoded * 2.0f - 1.0f;
    float3 normal = float3(f.x, f.y, 1.0f - abs(f.x) - abs(f.y));
    float t = max(-normal.z, 0.0f);
    normal.x += normal.x >= 0.0f ? -t : t;
    normal.y += normal.y >= 0.0f ? -t : t;
    return normalize(normal);
}

// PBR helper functions shared by deferred fullscreen and bounded light passes.
#if defined(DEFERRED_PASS) || defined(DEFERRED_LDR_PASS) || defined(DEFERRED_LIGHT_VOLUME_PASS)
constant float PBR_PI = 3.14159265359f;

static float NormalDistribution(float NdotH, float roughness) {
    float alpha = max(roughness * roughness, 0.001f);
    float alphaSq = alpha * alpha;
    float f = (NdotH * NdotH) * (alphaSq - 1.0f) + 1.0f;
    return alphaSq / max(PBR_PI * f * f, 0.000001f);
}

static float3 FresnelCalc(float VdotH, float3 specColor) {
    return (specColor + (float3(1.0f) - specColor) * pow(1.0f - VdotH, 5.0f));
}

static float3 fresnelSchlickRoughness(float cosTheta, float3 F0, float roughness) {
    return F0 + (max(float3(1.0f - roughness, 1.0f - roughness, 1.0f - roughness), F0) - F0) * pow(1.0f - cosTheta, 5.0f);
}

static float3 IBLGGXFresnel(float NdotV, float roughness, float3 F0, float2 brdfSample) {
    float3 kSpecular = fresnelSchlickRoughness(NdotV, F0, roughness);
    float3 singleScatter = kSpecular * brdfSample.x + float3(brdfSample.y);
    float energyMiss = saturate(1.0f - brdfSample.x - brdfSample.y);
    float3 averageFresnel = F0 + (float3(1.0f) - F0) / 21.0f;
    float3 multiScatter = energyMiss * singleScatter * averageFresnel / max(float3(1.0f) - averageFresnel * energyMiss, float3(0.001f));
    return max(singleScatter + multiScatter, float3(0.0f));
}

static float VisibilityGGX(float NdotL, float NdotV, float roughness) {
    float alpha = max(roughness * roughness, 0.001f);
    float alphaSq = alpha * alpha;
    float ggxV = NdotL * sqrt(NdotV * NdotV * (1.0f - alphaSq) + alphaSq);
    float ggxL = NdotV * sqrt(NdotL * NdotL * (1.0f - alphaSq) + alphaSq);
    float ggx = ggxV + ggxL;
    return ggx > 0.0f ? 0.5f / ggx : 0.0f;
}

static float RangeAttenuation(float range, float distanceToLight) {
    float distanceSq = max(distanceToLight * distanceToLight, 0.0001f);
    if (range <= 0.0f)
        return 1.0f / distanceSq;
    float normalizedDistance = distanceToLight / max(range, 0.0001f);
    float falloff = saturate(1.0f - normalizedDistance * normalizedDistance * normalizedDistance * normalizedDistance);
    return falloff / distanceSq;
}

static float3 CalculateSpecular(float3 specularColor, float3 normal, float3 view, float3 halfvector, float3 light, float roughness) {
    float NdotH = max(dot(normal, halfvector), 0.0f);
    float VdotH = clamp(dot(view, halfvector), 0.0f, 1.0f);
    float NdotL = clamp(dot(normal, light), 0.0f, 1.0f);
    float NdotV = clamp(dot(normal, view), 0.0f, 1.0f);
    return FresnelCalc(VdotH, specularColor) * NormalDistribution(NdotH, roughness) * VisibilityGGX(NdotL, NdotV, roughness) * NdotL;
}

static float3 CalculateDiffuse(float3 albedoColor, float3 normal, float3 light) {
    return albedoColor * clamp(dot(normal, light), 0.0f, 1.0f) / float3(PBR_PI);
}

static float3 CalculateClearcoat(float3 normal, float3 view, float3 halfvector, float3 light, float clearcoatRoughness) {
    float NdotH = max(dot(normal, halfvector), 0.0f);
    float NdotL = clamp(dot(normal, light), 0.0f, 1.0f);
    float NdotV = clamp(dot(normal, view), 0.0f, 1.0f);
    float brdf = NormalDistribution(NdotH, clearcoatRoughness) * VisibilityGGX(NdotL, NdotV, clearcoatRoughness) * NdotL;
    return float3(brdf, brdf, brdf);
}

static float Max3(float3 value) {
    return max(value.x, max(value.y, value.z));
}

static float LambdaSheenNumericHelper(float x, float alphaG) {
    float oneMinusAlphaSq = (1.0f - alphaG) * (1.0f - alphaG);
    float a = mix(21.5473f, 25.3245f, oneMinusAlphaSq);
    float b = mix(3.82987f, 3.32435f, oneMinusAlphaSq);
    float c = mix(0.19823f, 0.16801f, oneMinusAlphaSq);
    float d = mix(-1.97760f, -1.27393f, oneMinusAlphaSq);
    float e = mix(-4.32054f, -4.85967f, oneMinusAlphaSq);
    return a / (1.0f + b * pow(x, c)) + d * x + e;
}

static float LambdaSheen(float cosTheta, float alphaG) {
    if (abs(cosTheta) < 0.5f)
        return exp(LambdaSheenNumericHelper(cosTheta, alphaG));
    return exp(2.0f * LambdaSheenNumericHelper(0.5f, alphaG) - LambdaSheenNumericHelper(1.0f - cosTheta, alphaG));
}

static float VisibilitySheen(float NdotL, float NdotV, float sheenRoughness) {
    sheenRoughness = max(sheenRoughness, 0.000001f);
    float alphaG = sheenRoughness * sheenRoughness;
    float denom = max((1.0f + LambdaSheen(NdotV, alphaG) + LambdaSheen(NdotL, alphaG)) * (4.0f * NdotV * NdotL), 0.000001f);
    return clamp(1.0f / denom, 0.0f, 1.0f);
}

static float DistributionCharlie(float sheenRoughness, float NdotH) {
    sheenRoughness = max(sheenRoughness, 0.000001f);
    float alphaG = sheenRoughness * sheenRoughness;
    float invR = 1.0f / alphaG;
    float cos2h = NdotH * NdotH;
    float sin2h = max(1.0f - cos2h, 0.0f);
    return (2.0f + invR) * pow(sin2h, invR * 0.5f) / (2.0f * 3.1415926f);
}

static float3 BRDFSpecularSheen(float3 sheenColor, float sheenRoughness, float NdotL, float NdotV, float NdotH) {
    return sheenColor * DistributionCharlie(sheenRoughness, NdotH) * VisibilitySheen(NdotL, NdotV, sheenRoughness);
}

static float3 CalculateSheenRadiance(float3 sheenColor, float sheenRoughness, float3 lightColor, float intensity, float NdotL, float NdotV, float NdotH) {
    return lightColor * intensity * NdotL * BRDFSpecularSheen(sheenColor, sheenRoughness, NdotL, NdotV, NdotH);
}

static float AlbedoSheenScalingLUT(float NdotV, float sheenRoughness, texture2d<float> texIBLSheenELUT, sampler sheenELUTSampler) {
    return T850_SAMPLE_ENVIRONMENT(texIBLSheenELUT, sheenELUTSampler, float2(saturate(NdotV), saturate(sheenRoughness)), 0.0f).r;
}

#if defined(DEFERRED_PASS) || defined(DEFERRED_LDR_PASS)
static float3 GetIBLRadianceCharlie(float3 normal, float3 viewDir, float sheenRoughness, float3 sheenColor, float iblMaxMip,
                                    texturecube<float> texIBLCharlie, sampler charlieSampler,
                                    texture2d<float> texIBLCharlieLUT, sampler charlieLUTSampler) {
    float NdotV = max(dot(normal, viewDir), 0.0f);
    float lod = sheenRoughness * iblMaxMip;
    float3 reflectedVec = reflect(-viewDir, normal);
    reflectedVec.x = -reflectedVec.x;
    reflectedVec.z = -reflectedVec.z;
    float brdf = T850_SAMPLE_ENVIRONMENT(texIBLCharlieLUT, charlieLUTSampler, float2(saturate(NdotV), saturate(sheenRoughness)), 0.0f).b;
    float3 sheenLight = T850_SAMPLE_ENVIRONMENT(texIBLCharlie, charlieSampler, reflectedVec, lod).rgb;
    return sheenLight * sheenColor * brdf;
}
#endif
#endif

#ifdef DEFERRED_PASS
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    texture2d<float> tex2 = args.tex2;
    sampler SS2 = args.smp2;
    texture2d<float> tex3 = args.tex3;
    sampler SS3 = args.smp3;
    texture2d<float> tex4 = args.tex4;
    sampler SS4 = args.smp4;
#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
    texture2d<float> tex5 = args.tex5;
    sampler SS5 = args.smp5;
#endif
    texturecube<float> texEnv = args.tex6;
    sampler SS6 = args.smp6;
    texture2d<float> tex6 = args.tex7;
    sampler SS7 = args.smp7;
    texture2d<float> tex7 = args.tex8;
    sampler SS8 = args.smp8;
    texture2d<float> tex8 = args.tex9;
    sampler SS9 = args.smp9;
    texturecube<float> texIBLDiffuse = args.tex10;
    sampler SS10 = args.smp10;
    texturecube<float> texIBLSpecular = args.tex11;
    sampler SS11 = args.smp11;
    texture2d<float> texIBLBRDF = args.tex12;
    sampler SS12 = args.smp12;
    texturecube<float> texIBLCharlie = args.tex13;
    sampler SS13 = args.smp13;
    texture2d<float> texIBLCharlieLUT = args.tex14;
    sampler SS14 = args.smp14;
    texture2d<float> texIBLSheenELUT = args.tex15;
    sampler SS15 = args.smp15;

    float4 Final = float4(0.0f, 0.0f, 0.0f, 1.0f);
    float Shadow = 1.0f;

    float4 Albedo = tex0.sample(SS, in.texture0, level(0.0f));
    float4 PBRData = tex2.sample(SS2, in.texture0, level(0.0f));
    float4 SpecularOcclusionData = tex7.sample(SS8, in.texture0, level(0.0f));
    float specularFactor = max(Albedo.a, 0.0f);

    Albedo.xyz = pow(Albedo.xyz, float3(2.2f, 2.2f, 2.2f));

    float metallic = PBRData.r;
    float3 dielectricF0 = max(SpecularOcclusionData.rgb, float3(0.0f, 0.0f, 0.0f));
    float occlusion = saturate(SpecularOcclusionData.a);
    float3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, float3(metallic));

    float depth = tex4.sample(SS4, in.texture0, level(0.0f)).r;
    float3 emissive = tex8.sample(SS9, in.texture0, level(0.0f)).rgb;

    float4 position = ReconstructPosition(in.ClipPos, depth, frame);

    float3 EyeDir = normalize(frame.CameraPosition.xyz - position.xyz);

    int MatId = (int)(PBRData.a * 255.0f + 0.5f);

    if (MatId == 0) {
        // Sky: use the interpolated view ray (PosCorner from VS_Quad).
        float3 skyDir = normalize(in.PosCorner.xyz);
        skyDir.x = -skyDir.x;
        skyDir.z = -skyDir.z;
        float3 RefCol = T850_SAMPLE_ENVIRONMENT(texEnv, SS6, skyDir, 0.0f).xyz;
        Final.xyz = RefCol.xyz * pass.toogles.x;
    } else if (MatId > 0) {
        float ambientOcclusion = 1.0f;
#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
        float2 shadowAndAO = tex5.sample(SS5, in.texture0, level(0.0f)).rg;
        Shadow = shadowAndAO.r;
        ambientOcclusion = shadowAndAO.g;
#endif
        // The shadow map is the sun's: it gates directional lights only.
        float sunVisibility = Shadow * PBRData.g;

        float4 normalmap = tex1.sample(SS1, in.texture0, level(0.0f));
        float3 normal = normalmap.xyz * 2.0f - 1.0f;
        normal = normalize(normal);
        float rough = normalmap.a;
        float4 SheenData = tex6.sample(SS7, in.texture0, level(0.0f));
        float3 sheenColor = saturate(SheenData.rgb);
        float sheenRoughness = saturate(SheenData.a);
        float sheenStrength = Max3(sheenColor);
        bool hasSheenLUT = pass.brightness.w > 0.5f;
        float3 directLight = float3(0.0f, 0.0f, 0.0f);

        float4 geoData = tex3.sample(SS3, in.texture0, level(0.0f));
        float3 geoNormal = DecodeOctahedralNormal(geoData.xy);
        float lightmap = saturate(geoData.b);
        float packedMaterial = geoData.a;
        bool unlitMaterial = packedMaterial >= 0.5f;
        float clearcoatRoughness = unlitMaterial ? (packedMaterial - 0.5f) * 2.0f : packedMaterial * 2.0f;
        clearcoatRoughness = clamp(clearcoatRoughness, 0.04f, 1.0f);
        float clearcoatFactor = saturate(PBRData.b);

        float3 ReflectedVec = reflect(-EyeDir, normal.xyz);
        ReflectedVec.x = -ReflectedVec.x;
        ReflectedVec.z = -ReflectedVec.z;
        int NumLights = (int)frame.CameraInfo.w;
        for (int i = 0; i < NumLights; i++) {
            float lightType = pass.LightPositions[i].w;
            float intensity = pass.LightColors[i].w;

            if (lightType < 0.5f) {
                // Directional light
                float3 LightDir = normalize(-pass.LightPositions[i].xyz);
                float3 Half = normalize(EyeDir + LightDir);
                float3 lightRadiance = pass.LightColors[i].xyz * intensity;
                float3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
                float3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

                float VdotH = clamp(dot(EyeDir, Half), 0.0f, 1.0f);
                float3 F = FresnelCalc(VdotH, F0);
                float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);

                float NdotL = max(dot(normal, LightDir), 0.0f);
                float NdotVLight = max(dot(normal, EyeDir), 0.0f);
                float NdotH = max(dot(normal, Half), 0.0f);
                float albedoSheenScaling = 1.0f;
                float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
                if (hasSheenLUT && sheenStrength > 0.0f) {
                    albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, texIBLSheenELUT, SS15),
                                             1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, texIBLSheenELUT, SS15));
                    sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, pass.LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH);
                }
                float3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
                if (clearcoatFactor > 0.001f) {
                    float clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                    float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                    float3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
                    layerLight = mix(layerLight, clearcoatLight, float3(clearcoatWeight));
                }
                directLight += layerLight * sunVisibility;
            } else {
                // Point light
                float Rad = pass.LightRadius[i >> 2][i & 3];
                float dist = distance(pass.LightPositions[i].xyz, position.xyz);
                float attenuation = RangeAttenuation(Rad * 2.0f, dist);

                if (attenuation > 0.0f) {
                    float3 LightDir = normalize(pass.LightPositions[i].xyz - position.xyz);
                    float3 Half = normalize(EyeDir + LightDir);
                    float3 lightRadiance = pass.LightColors[i].xyz * intensity * attenuation;
                    float3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
                    float3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

                    float VdotH = clamp(dot(EyeDir, Half), 0.0f, 1.0f);
                    float3 F = FresnelCalc(VdotH, F0);
                    float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);

                    float NdotL = max(dot(normal, LightDir), 0.0f);
                    float NdotVLight = max(dot(normal, EyeDir), 0.0f);
                    float NdotH = max(dot(normal, Half), 0.0f);
                    float albedoSheenScaling = 1.0f;
                    float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
                    if (hasSheenLUT && sheenStrength > 0.0f) {
                        albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, texIBLSheenELUT, SS15),
                                                 1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, texIBLSheenELUT, SS15));
                        sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, pass.LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
                    }
                    float3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
                    if (clearcoatFactor > 0.001f) {
                        float clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                        float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                        float3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
                        layerLight = mix(layerLight, clearcoatLight, float3(clearcoatWeight));
                    }
                    directLight += layerLight;
                }
            }
        }

        // Apply shadow only to direct lighting
        Final.xyz += directLight;

        // Indirect lighting (IBL + ambient) - NOT affected by shadow
        float iblMaxMip = max(pass.toogles.w, 0.0f);
        bool hasBrdfLUT = pass.brightness.w > 0.5f;
        float NdotV = max(dot(normal, EyeDir), 0.0f);
        float3 kSpecular = clamp(fresnelSchlickRoughness(NdotV, F0, rough), float3(0.0f), float3(1.0f));
        float3 kDiffuseEnv = (float3(1.0f, 1.0f, 1.0f) - kSpecular) * (1.0f - metallic);

        // Specular IBL: env reflection (toogles.z = IBL factor)
        float3 RefleCol = T850_SAMPLE_ENVIRONMENT(texIBLSpecular, SS11, ReflectedVec, rough * iblMaxMip).xyz;
        float envAtten = (1.0f - rough) * (1.0f - rough);
        float2 brdfSample = hasBrdfLUT ? T850_SAMPLE_ENVIRONMENT(texIBLBRDF, SS12, float2(NdotV, rough), 0.0f).rg : float2(0.0f, 0.0f);
        float3 specularIBL = hasBrdfLUT ? IBLGGXFresnel(NdotV, rough, F0, brdfSample) : kSpecular * envAtten;
        float3 indirectLight = RefleCol * specularIBL * pass.toogles.z;

        // Diffuse IBL: approximate irradiance from env cubemap at high mip
        float3 irradianceDir = normal;
        irradianceDir.x = -irradianceDir.x;
        irradianceDir.z = -irradianceDir.z;
        float diffuseMip = clamp(pass.brightness.z, 0.0f, iblMaxMip);
        float3 irradiance = T850_SAMPLE_ENVIRONMENT(texIBLDiffuse, SS10, irradianceDir, diffuseMip).xyz;
        indirectLight += irradiance * Albedo.xyz * kDiffuseEnv * pass.toogles.z;
        indirectLight += Albedo.xyz * kDiffuseEnv * lightmap;

        // PBR: avoid a constant ambient floor; rely on IBL + AO.
        if (hasSheenLUT && sheenStrength > 0.0f) {
            float albedoSheenScaling = 1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotV, sheenRoughness, texIBLSheenELUT, SS15);
            float3 sheenIBL = GetIBLRadianceCharlie(normal, EyeDir, sheenRoughness, sheenColor, iblMaxMip, texIBLCharlie, SS13, texIBLCharlieLUT, SS14) * pass.toogles.z;
            indirectLight = sheenIBL + indirectLight * albedoSheenScaling;
        }
        Final.xyz += indirectLight * occlusion * ambientOcclusion;
        if (clearcoatFactor > 0.001f) {
            float3 clearcoatSpec = T850_SAMPLE_ENVIRONMENT(texIBLSpecular, SS11, ReflectedVec, clearcoatRoughness * iblMaxMip).xyz;
            float clearcoatAtten = hasBrdfLUT ? 1.0f : (1.0f - clearcoatRoughness) * (1.0f - clearcoatRoughness);
            float3 clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f));
            float clearcoatWeight = saturate(clearcoatFactor * max(clearcoatF.x, max(clearcoatF.y, clearcoatF.z)));
            Final.xyz = mix(Final.xyz, clearcoatSpec * clearcoatAtten * pass.toogles.z, float3(clearcoatWeight));
        }
        Final.xyz += emissive;
        if (unlitMaterial) {
            Final.xyz = Albedo.xyz + emissive;
        }
    }

    return MakeFSOut(Final);
}
#elif defined(DEFERRED_LDR_PASS)
// LDR deferred - same as DEFERRED_PASS but clamps output to 0-1 (no HDR)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0; // Albedo
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1; // Normal map
    sampler SS1 = args.smp1;
    texture2d<float> tex2 = args.tex2; // PBR data (specular, metallic, matID)
    sampler SS2 = args.smp2;
    texture2d<float> tex3 = args.tex3; // Packed geometric normal/material
    sampler SS3 = args.smp3;
    texture2d<float> tex4 = args.tex4; // Depth
    sampler SS4 = args.smp4;
#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
    texture2d<float> tex5 = args.tex5; // Shadow accumulation
    sampler SS5 = args.smp5;
#endif
    texturecube<float> texEnv = args.tex6;
    sampler SS6 = args.smp6;
    texture2d<float> tex6 = args.tex7;
    sampler SS7 = args.smp7;
    texture2d<float> tex7 = args.tex8;
    sampler SS8 = args.smp8;
    texture2d<float> tex8 = args.tex9;
    sampler SS9 = args.smp9;
    texturecube<float> texIBLDiffuse = args.tex10;
    sampler SS10 = args.smp10;
    texturecube<float> texIBLSpecular = args.tex11;
    sampler SS11 = args.smp11;
    texture2d<float> texIBLBRDF = args.tex12;
    sampler SS12 = args.smp12;
    texturecube<float> texIBLCharlie = args.tex13;
    sampler SS13 = args.smp13;
    texture2d<float> texIBLCharlieLUT = args.tex14;
    sampler SS14 = args.smp14;
    texture2d<float> texIBLSheenELUT = args.tex15;
    sampler SS15 = args.smp15;

    float4 Final = float4(0.0f, 0.0f, 0.0f, 1.0f);
    float Shadow = 1.0f;

    float4 Albedo = tex0.sample(SS, in.texture0, level(0.0f));
    float4 PBRData = tex2.sample(SS2, in.texture0, level(0.0f));
    float4 SpecularOcclusionData = tex7.sample(SS8, in.texture0, level(0.0f));
    float specularFactor = max(Albedo.a, 0.0f);
    Albedo.xyz = pow(Albedo.xyz, float3(2.2f, 2.2f, 2.2f));
    float metallic = PBRData.r;
    float3 dielectricF0 = max(SpecularOcclusionData.rgb, float3(0.0f, 0.0f, 0.0f));
    float occlusion = saturate(SpecularOcclusionData.a);
    float3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, float3(metallic));
    float depth = tex4.sample(SS4, in.texture0, level(0.0f)).r;
    float3 emissive = tex8.sample(SS9, in.texture0, level(0.0f)).rgb;

    // No geometry drawn at this pixel - let clear color show through
    if (depth <= 0.0001f)
        discard_fragment();

    float4 position = ReconstructPosition(in.ClipPos, depth, frame);

    float3 EyeDir = normalize(frame.CameraPosition.xyz - position.xyz);
    int MatId = (int)(PBRData.a * 255.0f);

    if (MatId == 0) {
        float3 EyeDir_mod = -EyeDir;
        EyeDir_mod.x = -EyeDir_mod.x;
        EyeDir_mod.z = -EyeDir_mod.z;
        float3 RefCol = T850_SAMPLE_ENVIRONMENT(texEnv, SS6, EyeDir_mod, 0.0f).xyz;
        Final.xyz = RefCol.xyz * 2.0f;
    } else if (MatId > 0) {
        float ambientOcclusion = 1.0f;
#if defined(ENABLE_SHADOWS) || defined(ENABLE_SSAO)
        float2 shadowAndAO = tex5.sample(SS5, in.texture0, level(0.0f)).rg;
        Shadow = shadowAndAO.r;
        ambientOcclusion = shadowAndAO.g;
#endif
        // The shadow map is the sun's: it gates directional lights only.
        float sunVisibility = Shadow * PBRData.g;
        float4 normalmap = tex1.sample(SS1, in.texture0, level(0.0f));
        float3 normal = normalize(normalmap.xyz * 2.0f - 1.0f);
        float4 geoData = tex3.sample(SS3, in.texture0, level(0.0f));
        float3 geoNormal = DecodeOctahedralNormal(geoData.xy);
        float lightmap = saturate(geoData.b);
        float packedMaterial = geoData.a;
        bool unlitMaterial = packedMaterial >= 0.5f;
        float clearcoatRoughness = unlitMaterial ? (packedMaterial - 0.5f) * 2.0f : packedMaterial * 2.0f;
        clearcoatRoughness = clamp(clearcoatRoughness, 0.04f, 1.0f);
        float clearcoatFactor = saturate(PBRData.b);
        float rough = normalmap.a;
        float4 SheenData = tex6.sample(SS7, in.texture0, level(0.0f));
        float3 sheenColor = saturate(SheenData.rgb);
        float sheenRoughness = saturate(SheenData.a);
        float sheenStrength = Max3(sheenColor);
        bool hasSheenLUT = pass.brightness.w > 0.5f;

        int NumLights = (int)frame.CameraInfo.w;
        for (int i = 0; i < NumLights; i++) {
            float lightType = pass.LightPositions[i].w;
            float intensity = pass.LightColors[i].w;
            if (lightType < 0.5f) {
                float3 LightDir = normalize(-pass.LightPositions[i].xyz);
                float3 Half = normalize(EyeDir + LightDir);
                float3 lightRadiance = pass.LightColors[i].xyz * intensity;
                float3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
                float3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;
                float VdotH = clamp(dot(EyeDir, Half), 0.0f, 1.0f);
                float3 F = FresnelCalc(VdotH, F0);
                float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);
                float NdotL = max(dot(normal, LightDir), 0.0f);
                float NdotVLight = max(dot(normal, EyeDir), 0.0f);
                float NdotH = max(dot(normal, Half), 0.0f);
                float albedoSheenScaling = 1.0f;
                float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
                if (hasSheenLUT && sheenStrength > 0.0f) {
                    albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, texIBLSheenELUT, SS15),
                                             1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, texIBLSheenELUT, SS15));
                    sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, pass.LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH);
                }
                float3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
                if (clearcoatFactor > 0.001f) {
                    float clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                    float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                    float3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
                    layerLight = mix(layerLight, clearcoatLight, float3(clearcoatWeight));
                }
                Final.xyz += layerLight * sunVisibility;
            } else {
                float Rad = pass.LightRadius[i >> 2][i & 3];
                float dist = distance(pass.LightPositions[i].xyz, position.xyz);
                float attenuation = RangeAttenuation(Rad * 2.0f, dist);
                if (attenuation > 0.0f) {
                    float3 LightDir = normalize(pass.LightPositions[i].xyz - position.xyz);
                    float3 Half = normalize(EyeDir + LightDir);
                    float3 lightRadiance = pass.LightColors[i].xyz * intensity * attenuation;
                    float3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
                    float3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;
                    float VdotH = clamp(dot(EyeDir, Half), 0.0f, 1.0f);
                    float3 F = FresnelCalc(VdotH, F0);
                    float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);
                    float NdotL = max(dot(normal, LightDir), 0.0f);
                    float NdotVLight = max(dot(normal, EyeDir), 0.0f);
                    float NdotH = max(dot(normal, Half), 0.0f);
                    float albedoSheenScaling = 1.0f;
                    float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
                    if (hasSheenLUT && sheenStrength > 0.0f) {
                        albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, texIBLSheenELUT, SS15),
                                                 1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, texIBLSheenELUT, SS15));
                        sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, pass.LightColors[i].xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
                    }
                    float3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
                    if (clearcoatFactor > 0.001f) {
                        float clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
                        float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
                        float3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
                        layerLight = mix(layerLight, clearcoatLight, float3(clearcoatWeight));
                    }
                    Final.xyz += layerLight;
                }
            }
        }

        // Reduced env reflections for LDR
        float3 ReflectedVec = reflect(-EyeDir, normal.xyz);
        ReflectedVec.x = -ReflectedVec.x;
        ReflectedVec.z = -ReflectedVec.z;
        float iblMaxMip = max(pass.toogles.w, 0.0f);
        bool hasBrdfLUT = pass.brightness.w > 0.5f;
        float NdotV = max(dot(normal, EyeDir), 0.0f);
        float3 kSpecular = clamp(fresnelSchlickRoughness(NdotV, F0, rough), float3(0.0f), float3(1.0f));
        float3 kDiffuseEnv = (float3(1.0f, 1.0f, 1.0f) - kSpecular) * (1.0f - metallic);
        float3 RefleCol = T850_SAMPLE_ENVIRONMENT(texIBLSpecular, SS11, ReflectedVec, rough * iblMaxMip).xyz;
        float envAtten = (1.0f - rough) * (1.0f - rough);
        float2 brdfSample = hasBrdfLUT ? T850_SAMPLE_ENVIRONMENT(texIBLBRDF, SS12, float2(NdotV, rough), 0.0f).rg : float2(0.0f, 0.0f);
        float3 specularIBL = hasBrdfLUT ? IBLGGXFresnel(NdotV, rough, F0, brdfSample) : kSpecular * envAtten;
        float3 ldrIBL = RefleCol * specularIBL * pass.toogles.z;
        ldrIBL += Albedo.xyz * kDiffuseEnv * lightmap;
        if (hasSheenLUT && sheenStrength > 0.0f) {
            float albedoSheenScaling = 1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotV, sheenRoughness, texIBLSheenELUT, SS15);
            float3 sheenIBL = GetIBLRadianceCharlie(normal, EyeDir, sheenRoughness, sheenColor, iblMaxMip, texIBLCharlie, SS13, texIBLCharlieLUT, SS14) * pass.toogles.z;
            ldrIBL = sheenIBL + ldrIBL * albedoSheenScaling;
        }
        Final.xyz += ldrIBL * occlusion * ambientOcclusion;
        if (clearcoatFactor > 0.001f) {
            float3 clearcoatSpec = T850_SAMPLE_ENVIRONMENT(texIBLSpecular, SS11, ReflectedVec, clearcoatRoughness * iblMaxMip).xyz;
            float clearcoatAtten = hasBrdfLUT ? 1.0f : (1.0f - clearcoatRoughness) * (1.0f - clearcoatRoughness);
            float3 clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f));
            float clearcoatWeight = saturate(clearcoatFactor * max(clearcoatF.x, max(clearcoatF.y, clearcoatF.z)));
            Final.xyz = mix(Final.xyz, clearcoatSpec * clearcoatAtten * pass.toogles.z, float3(clearcoatWeight));
        }

        Final.xyz += emissive;
        if (unlitMaterial) {
            Final.xyz = Albedo.xyz + emissive;
        }
    }

    // Clamp to LDR - no tone mapping, just saturate
    Final.xyz = saturate(Final.xyz);
    return MakeFSOut(Final);
}
#elif defined(DEFERRED_LIGHT_VOLUME_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    texture2d<float> tex2 = args.tex2;
    sampler SS2 = args.smp2;
    texture2d<float> tex3 = args.tex3;
    sampler SS3 = args.smp3;
    texture2d<float> tex4 = args.tex4;
    sampler SS4 = args.smp4;
    texture2d<float> tex6 = args.tex7;
    sampler SS7 = args.smp7;
    texture2d<float> tex7 = args.tex8;
    sampler SS8 = args.smp8;
    texture2d<float> texIBLSheenELUT = args.tex15;
    sampler SS15 = args.smp15;
    texture2d<float> texTileHeaders = args.tex16;
    texture2d<float> texTileLightIndices = args.tex17;

    float4 Final = float4(0.0f, 0.0f, 0.0f, 1.0f);

    uint bufferWidth = tex0.get_width();
    uint bufferHeight = tex0.get_height();
    float2 coords = hposition.xy / float2(max(bufferWidth, 1u), max(bufferHeight, 1u));
    float2 clipPos = float2(coords.x * 2.0f - 1.0f, 1.0f - coords.y * 2.0f);

    float4 Albedo = tex0.sample(SS, coords, level(0.0f));
    float4 PBRData = tex2.sample(SS2, coords, level(0.0f));
    float depth = tex4.sample(SS4, coords, level(0.0f)).r;
    if (!IsSceneDepthValid(depth)) {
        discard_fragment();
        return MakeFSOut(Final);
    }

    int MatId = (int)(PBRData.a * 255.0f + 0.5f);
    if (MatId <= 0) {
        discard_fragment();
        return MakeFSOut(Final);
    }

    float4 geoData = tex3.sample(SS3, coords, level(0.0f));
    float packedMaterial = geoData.a;
    bool unlitMaterial = packedMaterial >= 0.5f;
    if (unlitMaterial) {
        discard_fragment();
        return MakeFSOut(Final);
    }

    float4 SpecularOcclusionData = tex7.sample(SS8, coords, level(0.0f));
    float specularFactor = max(Albedo.a, 0.0f);
    Albedo.xyz = pow(Albedo.xyz, float3(2.2f, 2.2f, 2.2f));

    float metallic = PBRData.r;
    float3 dielectricF0 = max(SpecularOcclusionData.rgb, float3(0.0f, 0.0f, 0.0f));
    float3 F0 = mix(dielectricF0 * specularFactor, Albedo.xyz, float3(metallic));

    float4 position = ReconstructPosition(clipPos, depth, frame);
    float3 EyeDir = normalize(frame.CameraPosition.xyz - position.xyz);

    float4 normalmap = tex1.sample(SS1, coords, level(0.0f));
    float3 normal = normalize(normalmap.xyz * 2.0f - 1.0f);
    float rough = normalmap.a;
    float4 SheenData = tex6.sample(SS7, coords, level(0.0f));
    float3 sheenColor = saturate(SheenData.rgb);
    float sheenRoughness = saturate(SheenData.a);
    float sheenStrength = Max3(sheenColor);
    bool hasSheenLUT = pass.brightness.w > 0.5f;

    float clearcoatRoughness = clamp(packedMaterial * 2.0f, 0.04f, 1.0f);
    float clearcoatFactor = saturate(PBRData.b);

    int tileSize = max((int)(frame.LightCameraInfo.x + 0.5f), 1);
    int tileCountX = max((int)(frame.LightCameraInfo.y + 0.5f), 1);
    int tileCountY = max((int)(frame.LightCameraInfo.z + 0.5f), 1);
    int maxTileLights = max((int)(frame.LightCameraInfo.w + 0.5f), 1);
    int tileX = clamp((int)(hposition.x) / tileSize, 0, tileCountX - 1);
    int tileY = clamp((int)(hposition.y) / tileSize, 0, tileCountY - 1);
    int tileIndex = tileY * tileCountX + tileX;
    float4 tileHeader = texTileHeaders.read(uint2(uint(tileX), uint(tileY)));
    int tileLightCount = min((int)(tileHeader.y + 0.5f), maxTileLights);
    float3 directLight = float3(0.0f, 0.0f, 0.0f);

    for (int tileLight = 0; tileLight < tileLightCount; ++tileLight) {
        int lightIndex = (int)(texTileLightIndices.read(uint2(uint(tileLight), uint(tileIndex))).x + 0.5f);
        float Rad = pass.LightRadius[lightIndex >> 2][lightIndex & 3];
        float dist = distance(pass.LightPositions[lightIndex].xyz, position.xyz);
        float attenuation = RangeAttenuation(Rad * 2.0f, dist);
        if (attenuation <= 0.0f)
            continue;

        float3 LightDir = normalize(pass.LightPositions[lightIndex].xyz - position.xyz);
        float3 Half = normalize(EyeDir + LightDir);
        float intensity = pass.LightColors[lightIndex].w;
        float3 lightRadiance = pass.LightColors[lightIndex].xyz * intensity * attenuation;
        float3 Diffuse = CalculateDiffuse(Albedo.xyz, normal, LightDir) * lightRadiance;
        float3 SpecularRes = CalculateSpecular(F0, normal, EyeDir, Half, LightDir, rough) * lightRadiance;

        float VdotH = clamp(dot(EyeDir, Half), 0.0f, 1.0f);
        float3 F = FresnelCalc(VdotH, F0);
        float3 Kd = (float3(1.0f, 1.0f, 1.0f) - F) * (1.0f - metallic);

        float NdotL = max(dot(normal, LightDir), 0.0f);
        float NdotVLight = max(dot(normal, EyeDir), 0.0f);
        float NdotH = max(dot(normal, Half), 0.0f);
        float albedoSheenScaling = 1.0f;
        float3 sheenLight = float3(0.0f, 0.0f, 0.0f);
        if (hasSheenLUT && sheenStrength > 0.0f) {
            albedoSheenScaling = min(1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotVLight, sheenRoughness, texIBLSheenELUT, SS15),
                                     1.0f - sheenStrength * AlbedoSheenScalingLUT(NdotL, sheenRoughness, texIBLSheenELUT, SS15));
            sheenLight = CalculateSheenRadiance(sheenColor, sheenRoughness, pass.LightColors[lightIndex].xyz, intensity, NdotL, NdotVLight, NdotH) * attenuation;
        }

        float3 layerLight = sheenLight + (SpecularRes.xyz + Kd * Diffuse) * albedoSheenScaling;
        if (clearcoatFactor > 0.001f) {
            float clearcoatF = FresnelCalc(saturate(dot(normal, EyeDir)), float3(0.04f, 0.04f, 0.04f)).x;
            float clearcoatWeight = saturate(clearcoatFactor * clearcoatF);
            float3 clearcoatLight = CalculateClearcoat(normal, EyeDir, Half, LightDir, clearcoatRoughness) * lightRadiance;
            layerLight = mix(layerLight, clearcoatLight, float3(clearcoatWeight));
        }
        directLight += layerLight;
    }

    // Point lights only; the shadow map belongs to the sun.
    Final.xyz = directLight;
    return MakeFSOut(Final);
}
#elif defined(CASCADE_DEBUG_PASS)
#define MAX_CASCADE_DEBUG_VIEWS 6

static float GetCascadeDebugSplit(int boundary, constant ShadowSamplingCB& shadow) {
    if (boundary < 4) return shadow.ShadowSplitDepths[0][boundary];
    return shadow.ShadowSplitDepths[1][boundary - 4];
}

static int GetCascadeDebugIndex(float viewDepth, constant ShadowSamplingCB& shadow) {
    int viewCount = clamp((int)shadow.ShadowParams0.x, 1, MAX_CASCADE_DEBUG_VIEWS);
    int result = 0;
    for (int boundary = 0; boundary < MAX_CASCADE_DEBUG_VIEWS - 1; ++boundary) {
        if (boundary < viewCount - 1 && viewDepth > GetCascadeDebugSplit(boundary, shadow))
            ++result;
    }
    return min(result, viewCount - 1);
}

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    constant ShadowSamplingCB& shadow = *args.ubo2;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;

    if (pass.toogles.x < 0.5f)
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 0.0f));

    float depth = tex0.sample(SS, in.texture0).r;
    if (!IsSceneDepthValid(depth))
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 0.0f));

    float4 position = ReconstructPosition(in.ClipPos, depth, frame);
    float4 playerClip = frame.WVPLight * position;
    if (playerClip.w <= 0.0f)
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 0.0f));
    playerClip.xyz /= playerClip.w;
    if (abs(playerClip.x) > 1.0f || abs(playerClip.y) > 1.0f ||
        playerClip.z < 0.0f || playerClip.z > 1.0f)
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 0.0f));

    float viewDepth = (frame.World * position).z;
    int cascade = GetCascadeDebugIndex(viewDepth, shadow);
    return MakeFSOut(float4(pass.LightColors[cascade].xyz, saturate(pass.toogles.y)));
}
#elif defined(SHADOW_COMP_PASS)
#ifdef ENABLE_SHADOWS
#define MAX_SHADOW_VIEWS 6

static float GetShadowSplit(int boundary, constant ShadowSamplingCB& shadow) {
    // Only components 0..4 are valid boundaries.
    if (boundary < 4) return shadow.ShadowSplitDepths[0][boundary];
    return shadow.ShadowSplitDepths[1][boundary - 4];
}

static int GetCascadeIndex(float viewDepth, constant ShadowSamplingCB& shadow) {
    int viewCount = clamp((int)shadow.ShadowParams0.x, 1, MAX_SHADOW_VIEWS);
    int result = 0;
    for (int boundary = 0; boundary < MAX_SHADOW_VIEWS - 1; ++boundary) {
        if (boundary < viewCount - 1 && viewDepth > GetShadowSplit(boundary, shadow))
            ++result;
    }
    return min(result, viewCount - 1);
}

static float4 CalculateShadow(float4 position, float viewDepth, constant QuadFrameCB& frame,
                              constant ShadowSamplingCB& shadow, constant QuadPassCB& pass,
                              texture2d<float> tex1, sampler SS1) {
    float4 FShadow = float4(1.0f, 1.0f, 1.0f, 1.0f);

    float4 playerClip = frame.WVPLight * position;
    if (playerClip.w <= 0.0f)
        return FShadow;
    playerClip.xyz /= playerClip.w;
    if (abs(playerClip.x) > 1.0f || abs(playerClip.y) > 1.0f ||
        playerClip.z < 0.0f || playerClip.z > 1.0f)
        return FShadow;

    int cascade = GetCascadeIndex(viewDepth, shadow);
    float4 LightPos = shadow.ShadowViewProjection[cascade] * position;
    LightPos.xyz /= LightPos.w;
    float2 SHTC = LightPos.xy * 0.5f + 0.5f;
    SHTC.y = 1.0f - SHTC.y;

    if (SHTC.x < 1.0f && SHTC.y < 1.0f && SHTC.x > 0.0f && SHTC.y > 0.0f && LightPos.w > 0.0f && LightPos.z > 0.0f && LightPos.z < 1.0f) {
        // Apply per-view atlas scale/bias.
        float2 atlasScale = shadow.ShadowAtlasScaleBias[cascade].xy;
        float2 atlasBias = shadow.ShadowAtlasScaleBias[cascade].zw;
        float2 atlasUV = SHTC * atlasScale + atlasBias;

        // Texel size from full atlas dimensions.
        float2 atlasTexel = float2(1.0f / shadow.ShadowParams0.y, 1.0f / shadow.ShadowParams0.z);
        // Clamp PCF taps to the selected tile interior (half-texel margin).
        float2 tileMin = atlasBias + 0.5f * atlasTexel;
        float2 tileMax = atlasBias + atlasScale - 0.5f * atlasTexel;
        float sum = 0.0f;
        float Total = 0.0f;
        float Origin = pass.brightness.x;
        for (float y = -Origin; y <= Origin; y += 1.0f) {
            for (float x = -Origin; x <= Origin; x += 1.0f) {
                float2 offset = pass.brightness.z * atlasTexel * float2(x, y);
                float2 sampleUV = atlasUV + offset;
                float Val_1;
                if (sampleUV.x < tileMin.x || sampleUV.x > tileMax.x ||
                    sampleUV.y < tileMin.y || sampleUV.y > tileMax.y) {
                    Val_1 = 0.0f;
                } else {
                    float depthSM = tex1.sample(SS1, sampleUV, level(0.0f)).r;
                    depthSM -= shadow.ShadowParams1.z; // shadowBias
                    Val_1 = (LightPos.z < depthSM) ? 0.0f : 1.0f;
                }
                Val_1 = Val_1 * (1.0f - shadow.ShadowParams1.w) + shadow.ShadowParams1.w; // shadowMin
                sum += Val_1;
                Total += 1.0f;
            }
        }
        float shadowCoeff = sum / Total;
        FShadow = shadowCoeff * float4(1.0f, 1.0f, 1.0f, 1.0f);
    } else {
        FShadow = shadow.ShadowParams1.w * float4(1.0f, 1.0f, 1.0f, 1.0f);
    }

    return FShadow;
}
#endif

#ifdef ENABLE_SSAO
static float3 GetNormal(float2 coords, texture2d<float> tex2, sampler SS2) {
    float4 normalmap = tex2.sample(SS2, coords, level(0.0f));
    return DecodeOctahedralNormal(normalmap.xy);
}

static float GetOcclusion(float depth, float2 uv, float4 position, float3 normal, float2 uvDx, float2 uvDy,
                          constant QuadFrameCB& frame, constant QuadPassCB& pass,
                          texture2d<float> tex3, sampler SS3, texture2d<float> tex0, sampler SS) {
    float Radius = pass.LightPositions[0].y;
    float2 Scale = float2(pass.LightPositions[0].z / pass.brightness.w, pass.LightPositions[0].w / pass.brightness.w);
    float3 pVec = tex3.sample(SS3, Scale * uv, gradient2d(Scale * uvDx, Scale * uvDy)).xyz * 2.0f - 1.0f;

    float3 tangent = normalize(pVec - normal * dot(pVec, normal));
    float3 bitangent = cross(normal, tangent);
    float3x3 tbn = float3x3(tangent, bitangent, normal);

    float occlusion = 0.0f;
    int KernelSize = (int)pass.LightPositions[0].x;
    float viewDepth = LinearizeDepth(depth, frame);
    float2 centerClip = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
    float4 centerProjected = float4(centerClip, depth, 1.0f) * viewDepth;
    for (int i = 0; i < KernelSize; ++i) {
        float3 sampleDelta = tbn * pass.LightPositions[i + 1].xyz * Radius;
        float sampleViewDepth = viewDepth + (frame.WorldView * float4(sampleDelta, 0.0f)).z;

        float4 offset = centerProjected + frame.Projection * float4(sampleDelta, 0.0f);
        offset.xy /= offset.w;
        float2 sampleClip = offset.xy;
        float2 sampleUV = sampleClip * 0.5f + 0.5f;
        sampleUV.y = 1.0f - sampleUV.y;
        if (sampleUV.x < 0.0f || sampleUV.x > 1.0f || sampleUV.y < 0.0f || sampleUV.y > 1.0f)
            continue;

        float sampleDepth = tex0.sample(SS, sampleUV, level(0.0f)).r;
        if (!IsSceneDepthValid(sampleDepth))
            continue;

        float surfaceViewDepth = LinearizeDepth(sampleDepth, frame);
        float rangeCheck = abs(sampleViewDepth - surfaceViewDepth) < Radius ? 1.0f : 0.0f;
        occlusion += ((surfaceViewDepth < sampleViewDepth) ? 1.0f : 0.0f) * rangeCheck;
    }

    occlusion = 1.0f - (occlusion / pass.LightPositions[0].x);
    return occlusion;
}
#endif

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
#ifdef ENABLE_SHADOWS
    constant ShadowSamplingCB& shadow = *args.ubo2;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
#endif
#ifdef ENABLE_SSAO
    texture2d<float> tex2 = args.tex2;
    sampler SS2 = args.smp2;
    texture2d<float> tex3 = args.tex3;
    sampler SS3 = args.smp3;
#endif

    // R = sun shadow (direct light only), G = SSAO (indirect light only).
    float4 Fcolor = float4(1.0f, 1.0f, 1.0f, 1.0f);
#ifdef ENABLE_SSAO
    float2 uvDx = dfdx(in.texture0);
    float2 uvDy = dfdy(in.texture0);
#endif
    float depth = tex0.sample(SS, in.texture0, level(0.0f)).r;
    if (!IsSceneDepthValid(depth))
        return MakeFSOut(Fcolor);

    float4 position = ReconstructPosition(in.ClipPos, depth, frame);

#ifdef ENABLE_SHADOWS
    float viewDepth = (frame.World * position).z;
    Fcolor.r = CalculateShadow(position, viewDepth, frame, shadow, pass, tex1, SS1).r;
#endif

#ifdef ENABLE_SSAO
    float3 normal = GetNormal(in.texture0, tex2, SS2);
    Fcolor.g = GetOcclusion(depth, in.texture0.xy, position, normal, uvDx, uvDy, frame, pass, tex3, SS3, tex0, SS);
#endif

    return MakeFSOut(Fcolor);
}
#elif defined(VERTICAL_BLUR_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float4 Sum = float4(0.0f, 0.0f, 0.0f, 1.0f);
    uint texWidth = tex0.get_width();
    uint texHeight = tex0.get_height();
    float2 U = pass.LightPositions[0].y / float2(max(1u, texWidth), max(1u, texHeight));
    int KernelSize = (int)pass.LightPositions[0].x;
    float Origin = -(((float)(KernelSize - 1)) * 0.5f);
    float2 Texcoords;
    for (int i = 0; i < KernelSize; i++) {
        float V = Origin + (float)i;
        Texcoords.xy = float2(in.texture0.x, in.texture0.y + V * U.y);
        Sum.xyz += pass.LightPositions[i + 1].x * tex0.sample(SS, Texcoords.xy, level(0.0f)).xyz;
    }
    return MakeFSOut(Sum);
}
#elif defined(HORIZONTAL_BLUR_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float4 Sum = float4(0.0f, 0.0f, 0.0f, 1.0f);
    uint texWidth = tex0.get_width();
    uint texHeight = tex0.get_height();
    float2 U = pass.LightPositions[0].y / float2(max(1u, texWidth), max(1u, texHeight));
    int KernelSize = (int)pass.LightPositions[0].x;
    float Origin = -(((float)(KernelSize - 1)) * 0.5f);
    float2 Texcoords;
    for (int i = 0; i < KernelSize; i++) {
        float H = Origin + (float)i;
        Texcoords.xy = float2(in.texture0.x + H * U.x, in.texture0.y);
        Sum.xyz += pass.LightPositions[i + 1].x * tex0.sample(SS, Texcoords.xy, level(0.0f)).xyz;
    }
    return MakeFSOut(Sum);
}
#elif defined(ONE_PASS_BLUR)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float4 Sum = float4(0.0f, 0.0f, 0.0f, 1.0f);
    uint texWidth = tex0.get_width();
    uint texHeight = tex0.get_height();
    float2 U = pass.LightPositions[0].y / float2(max(1u, texWidth), max(1u, texHeight));
    int KernelSize = (int)pass.LightPositions[0].x;
    float Origin = -(((float)(KernelSize - 1)) * 0.5f);
    float2 Texcoords;
    for (int i = 0; i < KernelSize; i++) {
        float H = Origin + (float)i;
        Texcoords.x = in.texture0.x + H * U.x;
        for (int j = 0; j < KernelSize; j++) {
            float V = Origin + (float)j;
            Texcoords.y = in.texture0.y + V * U.y;
            float weight = roundTo(pass.LightPositions[i + 1].x * pass.LightPositions[j + 1].x, 6.0f);
            Sum.xyz += weight * tex0.sample(SS, Texcoords.xy, level(0.0f)).xyz;
        }
    }
    return MakeFSOut(Sum);
}
#elif defined(BRIGHT_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float3 color = tex0.sample(SS, in.texture0).rgb;
    float avgLuminance = exp(tex1.sample(SS1, float2(0.5f, 0.5f)).r);

    avgLuminance = max(avgLuminance, 0.001f);
    float keyValue = 1.03f - (2.0f / (2.0f + log10(avgLuminance + 1.0f)));
    float linearExposure = keyValue / avgLuminance;
    float exposureComp = pass.LightPositions[0].y;
    float threshold = pass.LightPositions[0].x;
    color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp - threshold) * color;

    float pixelLuminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
    float whiteLevel = max(pass.LightPositions[0].z, 0.001f);
    float toneMappedLuminance = pixelLuminance * (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
    float3 toneMapped = toneMappedLuminance * (color / pixelLuminance);

    return MakeFSOut(float4(toneMapped, 1.0f));
}
#elif defined(ADAPT_LUMINANCE_PASS)
static float FullAverageLogLuminance(texture2d<float> tex1, sampler SS1) {
    float sumLogLum = 0.0f;
    for (int y = 0; y < 8; ++y) {
        for (int x = 0; x < 8; ++x) {
            float2 uv = (float2((float)x, (float)y) + 0.5f) * 0.125f;
            float3 color = tex1.sample(SS1, uv, level(0.0f)).rgb;
            float luminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
            sumLogLum += log(luminance);
        }
    }
    return sumLogLum / 64.0f;
}

static float RobustAverageLogLuminance(texture2d<float> tex1, sampler SS1) {
    const float minLogLum = -4.60517019f; // log(0.01)
    const float maxLogLum = 2.77258872f; // log(16.0)
    float sumLogLum = 0.0f;
    float minSample = 1.0e20f;
    float maxSample = -1.0e20f;

    for (int y = 0; y < 8; ++y) {
        for (int x = 0; x < 8; ++x) {
            float2 uv = (float2((float)x, (float)y) + 0.5f) * 0.125f;
            float3 color = tex1.sample(SS1, uv, level(0.0f)).rgb;
            float luminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
            float logLum = clamp(log(luminance), minLogLum, maxLogLum);
            sumLogLum += logLum;
            minSample = min(minSample, logLum);
            maxSample = max(maxSample, logLum);
        }
    }

    return (sumLogLum - minSample - maxSample) / 62.0f;
}

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    int mode = (int)(pass.LightPositions[1].z + 0.5f);
    float currentLogLum = 0.0f;
    if (mode == 0) {
        currentLogLum = FullAverageLogLuminance(tex1, SS1);
    } else {
        currentLogLum = RobustAverageLogLuminance(tex1, SS1);
    }

    float currentLum = max(exp(currentLogLum), 0.0001f);
    if (mode != 0) {
        currentLum = clamp(currentLum, 0.05f, 16.0f);
    }

    float previousLum = max(exp(tex0.sample(SS, float2(0.5f, 0.5f), level(0.0f)).r), 0.0001f);
    float tau = max(pass.LightPositions[1].x, 0.0f);
    float dt = max(pass.LightPositions[1].y, 0.0f);
    float blend = 1.0f - exp(-dt * tau);
    float adaptedLum = mix(previousLum, currentLum, saturate(blend));
    return MakeFSOut(float4(log(max(adaptedLum, 0.0001f)), 1.0f, 1.0f, 1.0f));
}
#elif defined(HDR_COMP_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    texture2d<float> tex2 = args.tex2;
    sampler SS2 = args.smp2;
    float3 hdrColor = tex0.sample(SS, in.texture0).rgb;
    float avgLuminance = exp(tex2.sample(SS2, float2(0.5f, 0.5f)).r);

    avgLuminance = max(avgLuminance, 0.001f);
    float keyValue = 1.03f - (2.0f / (2.0f + log10(avgLuminance + 1.0f)));
    float linearExposure = keyValue / avgLuminance;
    float exposureComp = pass.LightPositions[0].y;
    float3 color = exp2(log2(max(linearExposure, 0.0001f)) + exposureComp) * hdrColor;

    float pixelLuminance = max(dot(color, float3(0.299f, 0.587f, 0.114f)), 0.0001f);
    float whiteLevel = max(pass.LightPositions[0].z, 0.001f);
    float toneMappedLuminance = pixelLuminance * (1.0f + pixelLuminance / (whiteLevel * whiteLevel)) / (1.0f + pixelLuminance);
    float3 toneMapped = toneMappedLuminance * (color / pixelLuminance);

    return MakeFSOut(float4(toneMapped + pass.LightPositions[0].x * tex1.sample(SS1, in.texture0).rgb, 1.0f));
}
#elif defined(COC_PASS)
static float SampleCoCDepth(float2 uv, texture2d<float> tex0, sampler SS, texture2d<float> tex1, sampler SS1) {
    return max(tex0.sample(SS, uv, level(0.0f)).r, tex1.sample(SS1, uv, level(0.0f)).r);
}

fragment CoCOutput FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;

    float aperture = pass.LightPositions[0].x;
    float focalLength = pass.LightPositions[0].y;
    CoCOutput out;
    out.color0 = 0.0f;
    out.color1 = 0.0f;

    float z = SampleCoCDepth(in.texture0.xy, tex0, SS, tex1, SS1);
    if (!IsSceneDepthValid(z))
        return out;

    float depthFocus;
#ifdef AUTO_FOCUS
    depthFocus = SampleCoCDepth(float2(0.5f, 0.5f), tex0, SS, tex1, SS1); // Auto Focus center
    if (pass.LightPositions[1].z > 0.5f && !IsSceneDepthValid(depthFocus) && pass.LightPositions[1].w > 0.0f) {
        float bestDepth = 0.0f;
        for (int focusY = -2; focusY <= 2; ++focusY) {
            for (int focusX = -2; focusX <= 2; ++focusX) {
                float2 focusUV = saturate(float2(0.5f, 0.5f) +
                    float2((float)focusX, (float)focusY) * (pass.LightPositions[1].w * 0.5f));
                float candidate = SampleCoCDepth(focusUV, tex0, SS, tex1, SS1);
                if (IsSceneDepthValid(candidate))
                    bestDepth = max(bestDepth, candidate);
            }
        }
        depthFocus = bestDepth;
    }
#else
    depthFocus = pass.LightPositions[0].z;
#endif
    if (!IsSceneDepthValid(depthFocus))
        depthFocus = pass.LightPositions[1].z > 0.5f ? 0.0f : z;
    if (!IsSceneDepthValid(depthFocus))
        return out;

    bool near = (z > depthFocus);
    float objectdistance = LinearizeDepth(z, frame);
    float FocusPlane = LinearizeDepth(depthFocus, frame);
    float CoC;
    if (pass.LightPositions[1].z > 0.5f) {
        float focusRange = max(pass.LightPositions[1].x, 0.0f);
        float focusFalloff = max(pass.LightPositions[1].y, 0.0001f);
        CoC = saturate((abs(objectdistance - FocusPlane) - focusRange) / focusFalloff) * pass.LightPositions[0].w;
    } else {
        float denominator = objectdistance * (FocusPlane - focalLength);
        if (abs(denominator) <= 0.00001f)
            return out;
        CoC = abs(aperture * (focalLength * (objectdistance - FocusPlane)) / denominator);
    }
    if (near) {
        out.color0 = clamp(CoC, 0.0f, pass.LightPositions[0].w);
        out.color1 = 0.0f;
    } else {
        out.color0 = 0.0f;
        out.color1 = clamp(CoC, 0.0f, pass.LightPositions[0].w);
    }
    return out;
}
#elif defined(COMBINE_COC_PASS)
fragment FSOutScalar FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float CoC0 = tex0.sample(SS, in.texture0).r;
    float CoC1 = tex1.sample(SS1, in.texture0).r;
    float CoC = pass.LightPositions[1].z > 0.5f
        ? max(CoC0, CoC1)
        : 2.0f * max(CoC0, CoC1) - CoC0;
    return MakeFSOutScalar(CoC);
}
#elif defined(DOF_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float dofblur = tex1.sample(SS1, in.texture0, level(0.0f)).r;
    float4 color = tex0.sample(SS, in.texture0, level(0.0f));
    if (dofblur <= DEPTH_CLEAR_EPSILON)
        return MakeFSOut(color);
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float2 offset = float2(1.0f / pass.LightPositions[0].z, 1.0f / pass.LightPositions[0].w);
    int samplesSquared = max((int)pass.LightPositions[0].y, 0);
    float total = 0.0f;

    for (int i = -samplesSquared; i <= samplesSquared; i++) {
        for (int j = -samplesSquared; j <= samplesSquared; j++) {
            float2 tcoord = in.texture0 + float2(i, j) * offset * dofblur;
            sum += tex0.sample(SS, tcoord, level(0.0f));
            total += 1.0f;
        }
    }
    color = pass.LightPositions[1].z > 0.5f
        ? sum / max(total, 1.0f)
        : (color + sum) / max(total, 1.0f);
    color.a = 1.0f;

    return MakeFSOut(color);
}
#elif defined(DOF_PASS_2)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float dofblur = tex1.sample(SS1, in.texture0, level(0.0f)).r;
    float4 color = tex0.sample(SS, in.texture0, level(0.0f));
    if (dofblur <= DEPTH_CLEAR_EPSILON)
        return MakeFSOut(color);
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float2 offset = float2(1.0f / pass.LightPositions[0].z, 1.0f / pass.LightPositions[0].w);
    int samplesSquared = max((int)pass.LightPositions[0].x, 0);
    float total = 0.0f;

    for (int i = -samplesSquared; i <= samplesSquared; i++) {
        for (int j = -samplesSquared; j <= samplesSquared; j++) {
            float2 tcoord = in.texture0 + float2(i, j) * offset * dofblur;
            sum += tex0.sample(SS, tcoord, level(0.0f));
            total += 1.0f;
        }
    }
    color = pass.LightPositions[1].z > 0.5f
        ? sum / max(total, 1.0f)
        : (color + sum) / max(total, 1.0f);
    color.a = 1.0f;

    return MakeFSOut(color);
}
#elif defined(BACKBUFFER_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float4 color = tex0.sample(SS, in.texture0.xy);
    return MakeFSOut(float4(LinearToSRGB(color.rgb), color.a));
}
#elif defined(GOD_RAY_CALCULATION_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    const int raysSamples = 64;
    float2 uv = in.texture0.xy;
    const float2 defaultPos = float2(0.8f, 0.4f);
    const float2 raysCenter = float2(0.435f, 1.0f - 0.59f);
    const float raySize = 0.2f;
    float scale = (1.0f - defaultPos.y) * raySize;
    const float accum = 1.0f / (float)raysSamples;
    scale = mix(1.0f, 1.0f - accum, scale);
    float3 col = tex0.sample(SS, uv).rgb;
    for (int i = 0; i < raysSamples; ++i) {
        uv = (uv - raysCenter) * scale + raysCenter;
        col += tex0.sample(SS, uv).rgb;
    }
    float3 rays = col * accum;
    rays = pow(rays, float3(0.4545f, 0.4545f, 0.4545f));
    rays = smoothstep(float3(defaultPos.x), float3(1.0f), rays);
    rays *= pass.toogles.x;
    return MakeFSOut(float4(rays, 1.0f));
}
#elif defined(GOD_RAY_BLEND_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    const float raysIntensity = 0.25f;
    const float raysSaturation = 0.5f;
    float2 uv = in.texture0.xy;
    float3 col = tex0.sample(SS, uv).rgb;
    float3 rays = tex1.sample(SS1, uv).rgb;
    if (rays.x < 0.1f && rays.y < 0.1f && rays.z < 0.1f)
        return MakeFSOut(float4(col, 1.0f));
    float3 colorWeights = float3(0.299f, 0.587f, 0.114f);
    float tt = dot(rays, colorWeights);
    rays = mix(float3(tt, tt, tt), rays, float3(raysSaturation));
    rays = pow(rays, float3(2.2f, 2.2f, 2.2f));

    col += rays * float3(raysIntensity, raysIntensity, raysIntensity);

    return MakeFSOut(float4(col, 1.0f));
}
#elif defined(SSAO_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float2 uv = in.texture0.xy;
    float3 col = tex0.sample(SS, uv).rgb;
    float depth = tex1.sample(SS1, uv).r;

    float ao = 0.0f;
    float2 texSize = float2(1.0f, 1.0f) / float2(1280.0f, 720.0f);
    const float2 randVec[8] = {
        float2(0.1f, 0.3f),
        float2(0.35f, 0.8249f),
        float2(0.3489f, 0.15680f),
        float2(0.230489f, 0.3458f),
        float2(0.158f, 0.158f),
        float2(0.237689f, 0.920469f),
        float2(0.680462f, 0.8457f),
        float2(0.89f, 0.0247895f)
    };
    const float raius = 3.0f;
    const float dVal = 0.01f;
    for (int i = 0; i < 4; i++) {
        float val = (randVec[i] * raius * -1.0f * texSize.x).x;
        float z = tex1.sample(SS1, float2(uv.x + val, uv.y)).x;
        if (z - depth < dVal)
            ao += clamp((z - depth), 0.0f, 1.0f);
    }
    for (int i = 0; i < 4; i++) {
        float val = (randVec[i + 4] * raius * texSize.x).x;
        float z = tex1.sample(SS1, float2(uv.x + val, uv.y)).x;
        if (z - depth < dVal)
            ao += clamp((z - depth), 0.0f, 1.0f);
    }
    for (int i = 0; i < 4; i++) {
        float val = (randVec[i] * raius * -1.0f * texSize.y).x;
        float z = tex1.sample(SS1, float2(uv.x, uv.y + val)).y;
        if (z - depth < dVal)
            ao += clamp((z - depth), 0.0f, 1.0f);
    }
    for (int i = 0; i < 4; i++) {
        float val = (randVec[i + 4] * raius * texSize.y).x;
        float z = tex1.sample(SS1, float2(uv.x, uv.y + val)).y;
        if (z - depth < dVal)
            ao += clamp((z - depth), 0.0f, 1.0f);
    }
    ao = 1.0f - ao / 8.0f;
    ao = pow(ao, 32.0f);
    ao = clamp(ao, 0.0f, 1.0f);
    return MakeFSOut(float4(ao, ao, ao, 1.0f));
}
#elif defined(RAY_MARCH)
static float rand(float x, texture2d<float> tex2, sampler SS2) {
    return tex2.sample(SS2, float2(x, x)).r;
}
static float rand2D(float2 x, constant QuadPassCB& pass) {
    return fract(sin(dot(x.xy, float2(12.9898f, 78.233f))) * 43758.5453123f * (pass.LightPositions[0].x * 0.1f));
}
static float noise(float x, texture2d<float> tex2, sampler SS2) {
    float i = floor(x);
    float f = fract(x);
    float y = mix(rand(i, tex2, SS2), rand(i + 1.0f, tex2, SS2), smoothstep(0.0f, 1.0f, f));
    return y;
}
static float noise2D(float2 st, constant QuadPassCB& pass) {
    float2 i = floor(st);
    float2 f = fract(st);

    // Four corners in 2D of a tile
    float a = rand2D(i, pass);
    float b = rand2D(i + float2(1.0f, 0.0f), pass);
    float c = rand2D(i + float2(0.0f, 1.0f), pass);
    float d = rand2D(i + float2(1.0f, 1.0f), pass);

    // Smooth Interpolation
    float2 u = smoothstep(float2(0.0f), float2(1.0f), f);

    // Mix 4 corners percentages
    return mix(a, b, u.x) +
        (c - a) * u.y * (1.0f - u.x) +
        (d - b) * u.x * u.y;
}
static bool IntersectBox(float3 rayO, float3 rayDir, float3 boxmin, float3 boxmax, thread float& tnear, thread float& tfar) {
    // compute intersection of ray with all six bbox planes
    float3 invR = float3(1.0f) / rayDir;
    float3 tbot = invR * (boxmin.xyz - rayO);
    float3 ttop = invR * (boxmax.xyz - rayO);
    // re-order intersections to find smallest and largest on each axis
    float3 tmin = min(ttop, tbot);
    float3 tmax = max(ttop, tbot);
    // find the largest tmin and the smallest tmax
    float2 t0 = max(tmin.xx, tmin.yz);
    tnear = max(t0.x, t0.y);
    t0 = min(tmax.xx, tmax.yz);
    tfar = min(t0.x, t0.y);
    // check for hit
    bool hit;
    if (tnear > tfar)
        hit = false;
    else
        hit = true;
    return hit;
}
static float4 Fire(float3 x, texture2d<float> tex1, sampler SS1) {
    const float flameScale = 1.0f;
    const float flameTrans = 1.0f;
    // calculate radial distance in XZ plane
    float2 uv;
    uv.x = length(x.xz) / 1.42f;
    uv.y = x.y;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return float4(0.0f, 1.0f, 0.0f, 1.0f);
    float3 ret = tex1.sample(SS1, uv.xy).rgb;
    return float4(ret, 0.1f);
}
static float4 Fire2(float3 x) {
    const float flameScale = 1.0f;
    const float flameTrans = 1.0f;
    // calculate radial distance in XZ plane
    float2 uv;
    uv.x = length(x.xz) / 1.42f;
    uv.y = x.y;
    if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return float4(0.0f, 0.0f, 0.0f, 0.0f);
    return float4(uv.y, 0.0f, 0.0f, uv.y);
}
// returns signed distance to surface
static float distanceFunc(float3 p) {
    float3 sc = float3(0.5f, 0.5f, 0.5f);
    // distance to sphere
    float d = length(p - sc);
    return d;
}
// shade a point based on distance
static float4 shade(float d) {
    if (d >= 0.0f && d < 0.1f) return mix(float4(3.0f, 3.0f, 3.0f, 1.0f), float4(1.0f, 1.0f, 0.0f, 1.0f), float4(d / 0.1f));
    if (d >= 0.1f && d < 0.2f) return mix(float4(1.0f, 1.0f, 0.0f, 1.0f), float4(1.0f, 0.0f, 0.0f, 1.0f), float4((d - 0.1f) / 0.1f));
    if (d >= 0.2f && d < 0.3f) return mix(float4(1.0f, 0.0f, 0.0f, 1.0f), float4(0.0f, 0.0f, 0.0f, 0.0f), float4((d - 0.2f) / 0.1f));
    if (d >= 0.4f && d < 0.5f) return mix(float4(0.0f, 0.0f, 0.0f, 0.0f), float4(0.0f, 0.5f, 1.0f, 0.2f), float4((d - 0.3f) / 0.1f));
    return float4(0.0f, 0.0f, 0.0f, 0.0f);
}
static float4 Ball(float3 x, constant QuadPassCB& pass) {
    float time = pass.LightPositions[0].x;
    float2 uv;
    uv.x = length(x.xz) / 1.42f;
    uv.y = x.y;
    float d = distanceFunc(x);
    float noiseVal = noise2D(uv * 40.0f, pass);
    d = d + cos(time * noiseVal) * 0.1f;
    d = d + sin(time * 2.0f) * 0.2f * noiseVal;
    float4 rret = shade(d);
    return rret;
}
#define VOLUMEFUNC(x) Ball(x, pass)

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float depth = tex0.sample(SS, in.texture0).r;
    if (!IsSceneDepthValid(depth))
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 0.0f));
    float4 position = ReconstructPosition(in.ClipPos, depth, frame);
    const int steps = 64;
    float4 ray = (position - frame.CameraPosition);
    float4 rayDir = normalize(ray);
    float rayLength = length(ray);

    float tnear;
    float tfar;
    float boxMin = -20.0f;
    float boxMax = 20.0f;
    float boxSize = boxMax - boxMin;
    bool hit = IntersectBox(frame.CameraPosition.xyz, rayDir.xyz, float3(boxMin), float3(boxMax), tnear, tfar);
    if (!hit) discard_fragment();
    if (tfar < 0.0f) discard_fragment();
    if (tnear < 0.0f) tnear = 0.0f;

    float4 intersectionNear = frame.CameraPosition + rayDir * tnear;
    float4 intersectionFar = frame.CameraPosition + rayDir * tfar;

    // March
    float4 c = float4(0.0f);
    float4 stepSize = (intersectionNear - intersectionFar) / float(steps - 1);
    float4 P = intersectionFar;
    for (int i = 0; i < steps; i++) {
        float3 ppp = ((P - float4(boxMin)) / float4(boxSize)).xyz; // 0 - 1 normalized coords

        float4 s = VOLUMEFUNC(ppp);
        c = s.a * s.rgba + (1.0f - s.a) * c;
        P += stepSize;
    }
    return MakeFSOut(float4(c));
}
#elif defined(LIGHT_RAY_MARCHING)
constant float G_SCATTERING = -0.2f;
constant float PI = 3.14159265359f;

static float ComputeScattering(float lightDotView) {
    float result = 1.0f - G_SCATTERING * G_SCATTERING;
    result /= (4.0f * PI * pow(1.0f + G_SCATTERING * G_SCATTERING - (2.0f * G_SCATTERING) * lightDotView, 1.5f));
    return result;
}

static bool IntersectGodRaysBox(float3 origin, float3 direction, float3 boxMin, float3 boxMax, thread float& tNear, thread float& tFar) {
    float3 safeDirection = direction;
    safeDirection.x = abs(safeDirection.x) < 1e-6f ? (safeDirection.x < 0.0f ? -1e-6f : 1e-6f) : safeDirection.x;
    safeDirection.y = abs(safeDirection.y) < 1e-6f ? (safeDirection.y < 0.0f ? -1e-6f : 1e-6f) : safeDirection.y;
    safeDirection.z = abs(safeDirection.z) < 1e-6f ? (safeDirection.z < 0.0f ? -1e-6f : 1e-6f) : safeDirection.z;
    float3 t0 = (boxMin - origin) / safeDirection;
    float3 t1 = (boxMax - origin) / safeDirection;
    float3 tMin = min(t0, t1);
    float3 tMax = max(t0, t1);
    tNear = max(max(tMin.x, tMin.y), tMin.z);
    tFar = min(min(tMax.x, tMax.y), tMax.z);
    return tFar >= max(tNear, 0.0f);
}

fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
#ifndef ENABLE_GOD_RAYS
    return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 1.0f));
#else
    float2 uv = in.texture0;
    float depth = tex0.sample(SS, uv, level(0.0f)).r;
    if (!IsSceneDepthValid(depth))
        return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 1.0f));
    float2 clipPos = in.ClipPos;
    float4 position = ReconstructPosition(clipPos, depth, frame);
    int steps = max((int)pass.LightPositions[0].y, 2);
    float4 ray = (position - frame.CameraPosition);
    float4 rayDir = normalize(ray);
    float rayLength = length(ray.xyz);

    float4 intersectionNear = frame.CameraPosition;
    float4 intersectionFar = position;
    if (pass.LightPositions[1].w > 0.5f) {
        float3 volumeCenter = pass.LightPositions[1].xyz;
        float3 volumeHalfExtents = max(abs(pass.LightPositions[2].xyz), float3(0.001f, 0.001f, 0.001f));
        float tNear;
        float tFar;
        if (!IntersectGodRaysBox(frame.CameraPosition.xyz, rayDir.xyz, volumeCenter - volumeHalfExtents, volumeCenter + volumeHalfExtents, tNear, tFar))
            return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 1.0f));
        tNear = clamp(tNear, 0.0f, rayLength);
        tFar = clamp(tFar, 0.0f, rayLength);
        if (tFar <= tNear)
            return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 1.0f));
        intersectionNear = frame.CameraPosition + rayDir * tNear;
        intersectionFar = frame.CameraPosition + rayDir * tFar;
    }

    float3 accumFog = float3(0.0f, 0.0f, 0.0f);

    const float3 lightColor = float3(0.9803f, 0.8392f, 0.6470f);
    const float3 sunLightDir = normalize(pass.LightColors[0].xyz);
    float shadowBias = max(pass.toogles.w, 0.0f);
    // Avoid backend-dependent drift from accumulating P += step over many samples.
    for (int i = 0; i < steps; i++) {
        float rayT = (float)i / (float)(steps - 1);
        float4 P = mix(intersectionFar, intersectionNear, float4(rayT));
        float4 LightPos = frame.WVPLight * P;
        LightPos.xyz /= LightPos.w;
        float2 SHTC = LightPos.xy * 0.5f + 0.5f;
        SHTC.y = 1.0f - SHTC.y;

        if (SHTC.x < 1.0f && SHTC.y < 1.0f && SHTC.x > 0.0f && SHTC.y > 0.0f && LightPos.z > 0.0f && LightPos.z < 1.0f) {
            float Val_1 = tex1.sample(SS1, SHTC, level(0.0f)).r;
            Val_1 -= shadowBias;
            bool accum = (LightPos.z >= Val_1);
            if (accum) {
                float3 scattering = lightColor * ComputeScattering(dot(rayDir.rgb, sunLightDir));
                accumFog += scattering;
            }
        }
    }
    accumFog /= (float)steps;
    accumFog = pow(accumFog, float3(0.4545f, 0.4545f, 0.4545f));
    accumFog *= pass.toogles.x;
    return MakeFSOut(float4(accumFog, 1.0f));
#endif
}
#elif defined(LIGHT_ADD)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float raysIntensity = 1.6f;
    float4 col = tex1.sample(SS1, in.texture0.xy);
    float4 vol = tex0.sample(SS, in.texture0.xy);
    vol.rgb = pow(vol.rgb, float3(2.2f, 2.2f, 2.2f));
    col += vol * float4(raysIntensity, raysIntensity, raysIntensity, raysIntensity);
    return MakeFSOut(float4(col.rgb, 1.0f));
}
#elif defined(PARTICLE_COMPOSITE)
// Translucent particle composites.
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    float4 scene = tex1.sample(SS1, in.texture0.xy);
    float4 particles = tex0.sample(SS, in.texture0.xy);
    float a = saturate(particles.a);
    float3 rgb = particles.rgb * a + scene.rgb * (1.0f - a);
    return MakeFSOut(float4(rgb, max(scene.a, a)));
}
#elif defined(FSQUAD_1_TEX)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    return MakeFSOut(tex0.sample(SS, in.texture0.xy));
}
#elif defined(DEPTH_PRE_PASS)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    return MakeFSOut(float4(0.0f, 0.0f, 0.0f, 1.0f));
}
#elif defined(FSQUAD_2_TEX)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    texture2d<float> tex1 = args.tex1;
    sampler SS1 = args.smp1;
    return MakeFSOut(tex0.sample(SS, in.texture0) + tex1.sample(SS1, in.texture0));
}
#elif defined(FSQUAD_3_TEX)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadFrameCB& frame = *args.ubo0;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    int mip = ((int)frame.CameraPosition.w);
    float avgLuminance = dot(tex0.sample(SS, in.texture0, level(float(mip))).rgb, float3(0.299f, 0.587f, 0.114f));
    return MakeFSOut(float4(avgLuminance, avgLuminance, avgLuminance, 1.0f));
}
#elif defined(FADE)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    return MakeFSOut(float4(0.0f, 0.0f, 0.0f, pass.brightness.x));
}
#elif defined(LENS_FLARE_SUN)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    float2 centered = in.texture0.xy * 2.0f - 1.0f;
    float dist = length(centered);
    float core = 1.0f - smoothstep(0.0f, 0.28f, dist);
    float halo = 1.0f - smoothstep(0.0f, 1.0f, dist);
    float mask = saturate(core + halo * 0.35f);
    float3 color = float3(1.0f, 0.78f, 0.42f) * halo + float3(1.0f, 0.98f, 0.86f) * core;
    return MakeFSOut(float4(color * mask, saturate(pass.brightness.x)));
}
#elif defined(LENS_FLARE_GHOST)
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    constant QuadPassCB& pass = *args.ubo1;
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    float4 tex = tex0.sample(SS, in.texture0.xy);
    float alpha = saturate(tex.a);
    if (alpha - 0.003f < 0.0f) discard_fragment();
    return MakeFSOut(float4(saturate(tex.rgb) * alpha, saturate(pass.brightness.x)));
}
#else
fragment FSOut FS(FSIn in [[stage_in]], constant T850Args& args [[buffer(0)]], float4 hposition [[position]]) {
    texture2d<float> tex0 = args.tex0;
    sampler SS = args.smp0;
    return MakeFSOut(tex0.sample(SS, in.texture0));
}
#endif
