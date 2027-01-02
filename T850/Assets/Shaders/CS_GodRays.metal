#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct GodRaysConstants {
    float4x4 WVPInverse;
    float4x4 WVPLight;
    float4 CameraPosition;
    float4 SunDirectionAndBias;
    float4 VolumeCenterAndEnabled;
    float4 VolumeHalfExtentsAndFactor;
    float4 OutputSizeStepsAndEnabled;
};

struct T850Args {
    constant GodRaysConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    texture2d<float> tex2 [[id(2)]];
    sampler smp3 [[id(3)]];
    sampler smp4 [[id(4)]];
    texture2d<float, access::write> tex5 [[id(5)]];
};

static constant float DepthClearEpsilon = 0.0001f;
static constant float GScattering = -0.2f;
static constant float Pi = 3.14159265359f;

static float ComputeScattering(float lightDotView) {
    float result = 1.0f - GScattering * GScattering;
    result /= 4.0f * Pi * pow(1.0f + GScattering * GScattering -
        (2.0f * GScattering) * lightDotView, 1.5f);
    return result;
}

static bool IntersectGodRaysBox(float3 origin, float3 direction,
                                float3 boxMin, float3 boxMax,
                                thread float& tNear, thread float& tFar) {
    float3 safeDirection = direction;
    safeDirection.x = abs(safeDirection.x) < 1e-6f ? (safeDirection.x < 0.0f ? -1e-6f : 1e-6f) : safeDirection.x;
    safeDirection.y = abs(safeDirection.y) < 1e-6f ? (safeDirection.y < 0.0f ? -1e-6f : 1e-6f) : safeDirection.y;
    safeDirection.z = abs(safeDirection.z) < 1e-6f ? (safeDirection.z < 0.0f ? -1e-6f : 1e-6f) : safeDirection.z;
    const float3 t0 = (boxMin - origin) / safeDirection;
    const float3 t1 = (boxMax - origin) / safeDirection;
    const float3 tMin = min(t0, t1);
    const float3 tMax = max(t0, t1);
    tNear = max(max(tMin.x, tMin.y), tMin.z);
    tFar = min(min(tMax.x, tMax.y), tMax.z);
    return tFar >= max(tNear, 0.0f);
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant GodRaysConstants* cb = args.ubo0;
    const uint width = uint(cb->OutputSizeStepsAndEnabled.x);
    const uint height = uint(cb->OutputSizeStepsAndEnabled.y);
    if (gid.x >= width || gid.y >= height)
        return;
    if (cb->OutputSizeStepsAndEnabled.w < 0.5f) {
        args.tex5.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid.xy);
        return;
    }
    const float2 uv = (float2(gid.xy) + 0.5f) / float2(width, height);
    const float depth = args.tex1.sample(args.smp3, uv, level(0.0f)).x;
    if (depth <= DepthClearEpsilon) {
        args.tex5.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid.xy);
        return;
    }
    const float2 clipPos = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
    float4 position = cb->WVPInverse * float4(clipPos, depth, 1.0f);
    position.xyz /= position.w;
    position.w = 1.0f;
    const int steps = max((int)cb->OutputSizeStepsAndEnabled.z, 2);
    const float4 ray = position - cb->CameraPosition;
    const float4 rayDir = normalize(ray);
    const float rayLength = length(ray.xyz);
    float4 intersectionNear = cb->CameraPosition;
    float4 intersectionFar = position;
    if (cb->VolumeCenterAndEnabled.w > 0.5f) {
        const float3 volumeHalfExtents = max(abs(cb->VolumeHalfExtentsAndFactor.xyz),
            float3(0.001f, 0.001f, 0.001f));
        float tNear, tFar;
        if (!IntersectGodRaysBox(cb->CameraPosition.xyz, rayDir.xyz,
                cb->VolumeCenterAndEnabled.xyz - volumeHalfExtents,
                cb->VolumeCenterAndEnabled.xyz + volumeHalfExtents, tNear, tFar)) {
            args.tex5.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid.xy);
            return;
        }
        tNear = clamp(tNear, 0.0f, rayLength);
        tFar = clamp(tFar, 0.0f, rayLength);
        if (tFar <= tNear) {
            args.tex5.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid.xy);
            return;
        }
        intersectionNear = cb->CameraPosition + rayDir * tNear;
        intersectionFar = cb->CameraPosition + rayDir * tFar;
    }
    float3 accumulatedFog = float3(0.0f);
    const float3 lightColor = float3(0.9803f, 0.8392f, 0.6470f);
    const float3 sunDirection = normalize(cb->SunDirectionAndBias.xyz);
    const float shadowBias = max(cb->SunDirectionAndBias.w, 0.0f);
    for (int i = 0; i < steps; ++i) {
        const float rayT = float(i) / float(steps - 1);
        const float4 worldPosition = mix(intersectionFar, intersectionNear, rayT);
        float4 lightPosition = cb->WVPLight * worldPosition;
        lightPosition.xyz /= lightPosition.w;
        float2 shadowUV = lightPosition.xy * 0.5f + 0.5f;
        shadowUV.y = 1.0f - shadowUV.y;
        if (shadowUV.x < 1.0f && shadowUV.y < 1.0f && shadowUV.x > 0.0f && shadowUV.y > 0.0f &&
            lightPosition.z > 0.0f && lightPosition.z < 1.0f) {
            float shadowDepth = args.tex2.sample(args.smp4, shadowUV, level(0.0f)).x;
            shadowDepth -= shadowBias;
            if (lightPosition.z >= shadowDepth) {
                accumulatedFog += lightColor * ComputeScattering(dot(rayDir.rgb, sunDirection));
            }
        }
    }
    accumulatedFog /= float(steps);
    accumulatedFog = pow(accumulatedFog, float3(0.4545f, 0.4545f, 0.4545f));
    accumulatedFog *= cb->VolumeHalfExtentsAndFactor.w;
    args.tex5.write(float4(accumulatedFog, 1.0f), gid.xy);
}
