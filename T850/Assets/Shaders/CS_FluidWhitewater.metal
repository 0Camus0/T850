#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct WhitewaterSplatConstants {
    uint OutputWidth;
    uint OutputHeight;
    uint DiffuseCapacity;
    uint Enabled;
    float ProjScaleX;           // Projection.m[0][0]
    float ProjScaleY;           // Projection.m[1][1]
    float ProjA;                // Projection.m[2][2]
    float ProjB;                // Projection.m[3][2]
    float SprayRadius;          // metres
    float FoamRadius;
    float BubbleRadius;
    float WaterAbsorption;      // per metre, dims bubbles seen through the water
    float4 ViewProjection[4];   // row-vector view-projection
};

struct T850Args {
    texture2d<float> tex2 [[id(0)]];                  // SceneDepth
    constant WhitewaterSplatConstants* ubo0 [[id(1)]];
    texture2d<float> tex3 [[id(2)]];                  // FluidDepth
    const device float4* ro1 [[id(3)]];               // Diffuse
    device uint* rw4 [[id(4)]];                       // WhitewaterBits
};

static float SceneLinearDepth(int x, int y, constant WhitewaterSplatConstants* cb,
                              texture2d<float> SceneDepth) {
    const float raw = SceneDepth.read(uint2(uint(x), uint(y))).x;
    return raw > 0.0f && abs(raw - cb->ProjA) > 1e-9f ? cb->ProjB / (raw - cb->ProjA) : 1.0e30f;
}

static float WaterDepth(int x, int y, uint2 fluidSize, constant WhitewaterSplatConstants* cb,
                        texture2d<float> FluidDepth) {
    const int2 t = min(int2(float2(float(x), float(y)) * float2(fluidSize) /
                            float2(float(cb->OutputWidth), float(cb->OutputHeight))),
                       int2(fluidSize) - 1);
    return FluidDepth.read(uint2(uint(t.x), uint(t.y))).x;
}

static float3 ToViewPoint(float3 p, constant WhitewaterSplatConstants* cb) {
    const float4 clip = p.x * cb->ViewProjection[0] + p.y * cb->ViewProjection[1] +
                        p.z * cb->ViewProjection[2] + cb->ViewProjection[3];
    return float3(clip.x / max(cb->ProjScaleX, 1.0e-6f),
                  clip.y / max(cb->ProjScaleY, 1.0e-6f), clip.w);
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant WhitewaterSplatConstants* cb = args.ubo0;
    const uint k = id.x;
    if (cb->Enabled == 0u || k >= cb->DiffuseCapacity) return;
    const float4 state = args.ro1[k * 2u + 0u];
    if (state.w <= 0.0f) return;
    const float kind = args.ro1[k * 2u + 1u].w;

    const float3 c = ToViewPoint(state.xyz, cb);
    if (c.z < 0.1f) return;
    const float focalX = 0.5f * float(cb->OutputWidth) * max(cb->ProjScaleX, 1.0e-4f);
    const float focalY = 0.5f * float(cb->OutputHeight) * max(cb->ProjScaleY, 1.0e-4f);
    const float2 centre = float2(c.x * focalX / c.z, -c.y * focalY / c.z) +
                          0.5f * float2(float(cb->OutputWidth), float(cb->OutputHeight));
    const float radius = kind < 0.5f ? cb->SprayRadius : (kind < 1.5f ? cb->FoamRadius : cb->BubbleRadius);
    const float radiusPx = radius * focalY / c.z;
    const float drawPx = clamp((kind < 0.5f ? 2.5f : 3.0f) * radiusPx, 1.5f, 12.0f);
    // A footprint drawn larger than the particle carries its area, not more.
    const float coverage = saturate((radiusPx * radiusPx) / (drawPx * drawPx)) *
                           saturate(state.w / 0.4f);
    if (coverage <= 1.0e-3f) return;

    const uint2 fluidSize = uint2(args.tex3.get_width(), args.tex3.get_height());
    const int2 lo = max(int2(floor(centre - drawPx)), int2(0, 0));
    const int2 hi = min(int2(ceil(centre + drawPx)),
                        int2(int(cb->OutputWidth) - 1, int(cb->OutputHeight) - 1));
    const float r2 = drawPx * drawPx;
    for (int y = lo.y; y <= hi.y; ++y) {
        for (int x = lo.x; x <= hi.x; ++x) {
            const float2 delta = float2(float(x) + 0.5f, float(y) + 0.5f) - centre;
            const float d2 = dot(delta, delta);
            if (d2 > r2) continue;
            if (c.z >= SceneLinearDepth(x, y, cb, args.tex2) - 0.01f) continue;   // behind opaque geometry
            const float profile = (1.0f - d2 / r2) * (1.0f - d2 / r2);
            const float weight = profile * coverage;
            const float water = WaterDepth(x, y, fluidSize, cb, args.tex3);
            const uint base = (uint(x) + uint(y) * cb->OutputWidth) * 4u;
            if (kind < 0.5f) {
                if (water <= 0.0f || c.z < water + 0.02f)
                    atomic_fetch_add_explicit((device atomic_uint*)&args.rw4[base + 0u],
                                              uint(weight * 4096.0f), memory_order_relaxed);
            } else if (kind < 1.5f) {
                if (water <= 0.0f || abs(c.z - water) < 0.4f)
                    atomic_fetch_add_explicit((device atomic_uint*)&args.rw4[base + 1u],
                                              uint(weight * 4096.0f), memory_order_relaxed);
            } else if (water > 0.0f && c.z > water) {
                const float seen = weight * exp(-(c.z - water) * (cb->WaterAbsorption + 1.5f));
                atomic_fetch_add_explicit((device atomic_uint*)&args.rw4[base + 2u],
                                          uint(seen * 4096.0f), memory_order_relaxed);
                atomic_fetch_max_explicit((device atomic_uint*)&args.rw4[base + 3u],
                                          uint(saturate(seen) * 65535.0f), memory_order_relaxed);
            }
        }
    }
}
