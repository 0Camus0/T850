#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct PbfWhitewaterConstants {
    uint ParticleCount;
    uint DiffuseCapacity;
    uint GridX;
    uint GridY;
    uint GridZ;
    uint FrameSeed;
    uint SurfaceWidth;
    uint SurfaceDepth;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float CellSize;
    float DeltaTime;
    float Spacing;
    float Gravity;
    float SurfaceNeighbours;
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float BasinMaxX;
    float BasinMaxY;
    float BasinMaxZ;
    float WaterPlaneY;
    float DeckY;
    float TrappedAirMin;
    float TrappedAirMax;
    float CrestMin;
    float CrestMax;
    float EnergyMin;
    float EnergyMax;
    float FoamGain;
    float FoamDecay;
    float AerationGain;
    float AerationDecay;
    float SprayRate;
    float CrestRate;
    float DiffuseLifetime;
    float BubbleBuoyancy;
    float BubbleDrag;
    float SprayDrag;
    float WetOriginX;
    float WetOriginZ;
    float WetTexelSize;
    float WetDecay;
    uint WetWidth;
    uint WetHeight;
    uint Mode;
    float CausticGain;
};

struct T850Args {
    constant PbfWhitewaterConstants* ubo0 [[id(0)]];
    const device int* ro1 [[id(1)]];
    device uint* rw2 [[id(2)]];
    device float* rw3 [[id(3)]];
};

static float SmoothedDepth(constant PbfWhitewaterConstants* cb, const device int* heights, int tx, int tz) {
    float sum = 0.0f;
    float weight = 0.0f;
    for (int oz = -2; oz <= 2; ++oz)
    for (int ox = -2; ox <= 2; ++ox) {
        const int sx = tx + ox;
        const int sz = tz + oz;
        if (sx < 0 || sz < 0 || sx >= (int)cb->SurfaceWidth || sz >= (int)cb->SurfaceDepth) continue;
        const uint slot = (uint)sx + cb->SurfaceWidth * (uint)sz;
        if (heights[slot * 2u + 1u] <= 0) continue;
        const float w = exp(-0.35f * float(ox * ox + oz * oz));
        sum += as_type<float>(heights[slot * 2u + 0u]) * w;
        weight += w;
    }
    return weight > 0.0f ? sum / weight : -1.0f;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfWhitewaterConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (cb->Mode == 0u) {
        if (i >= cb->WetWidth * cb->WetHeight) return;
        const uint value = args.rw2[i];
        if (value != 0u) args.rw2[i] = uint(float(value) * cb->WetDecay);
        return;
    }
    if (i >= cb->SurfaceWidth * cb->SurfaceDepth) return;
    const int tx = int(i % cb->SurfaceWidth);
    const int tz = int(i / cb->SurfaceWidth);
    const float cellX = (cb->BasinMaxX - cb->BasinMinX) / max((float)cb->SurfaceWidth - 1.0f, 1.0f);
    const float cellZ = (cb->BasinMaxZ - cb->BasinMinZ) / max((float)cb->SurfaceDepth - 1.0f, 1.0f);
    const float centre = SmoothedDepth(cb, args.ro1, tx, tz);
    if (centre <= 0.0f) { args.rw3[i] = 1.0f; return; }
    const float xm = SmoothedDepth(cb, args.ro1, tx - 2, tz);
    const float xp = SmoothedDepth(cb, args.ro1, tx + 2, tz);
    const float zm = SmoothedDepth(cb, args.ro1, tx, tz - 2);
    const float zp = SmoothedDepth(cb, args.ro1, tx, tz + 2);
    const float hxm = xm > 0.0f ? xm : centre;
    const float hxp = xp > 0.0f ? xp : centre;
    const float hzm = zm > 0.0f ? zm : centre;
    const float hzp = zp > 0.0f ? zp : centre;
    const float laplacian = (hxp + hxm - 2.0f * centre) / (4.0f * cellX * cellX) +
                            (hzp + hzm - 2.0f * centre) / (4.0f * cellZ * cellZ);
    const float focus = 1.0f / max(1.0f + cb->CausticGain * centre * laplacian, 0.35f);
    args.rw3[i] = clamp(focus, 0.35f, 2.5f);
}
