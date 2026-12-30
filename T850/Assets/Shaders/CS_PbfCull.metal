#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct PbfConstants {
    uint ParticleCount;
    uint GridX;
    uint GridY;
    uint GridZ;
    float DeltaTime;
    float SmoothingRadius;
    float ParticleRadius;
    float RestDensity;
    float StiffnessEps;
    float ArtPressureK;
    float ArtPressureN;
    float ViscosityC;
    float Gravity;
    float MaxVelocity;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float BasinMaxX;
    float BasinMaxY;
    float BasinMaxZ;
    uint BoxCount;
    uint Iteration;
    uint SurfaceWidth;
    uint SurfaceDepth;
    float WaterPlaneY;
    float RestScale;
    float RestDenomReference;
    float MinNeighbours;
    float WallTopY;
    float WindX;
    float WindZ;
    float WindStrength;
    float Pad7;
};

struct T850Args {
    constant PbfConstants* ubo0 [[id(0)]];
    device float4* rw1 [[id(1)]];
    device float4* rw2 [[id(2)]];
};
static constant float PARKED_Y = -1000.0f;

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const float3 p = args.rw1[i].xyz;
    if (p.y <= PARKED_Y + 1.0f) { args.rw1[i].w = 0.0f; return; }
    const float margin = cb->ParticleRadius;
    const uint3 pBits = as_type<uint3>(p);
    const bool3 pFinite = (pBits & 0x7F800000u) != 0x7F800000u;
    if (!pFinite.x || !pFinite.y || !pFinite.z) {
        args.rw1[i] = float4(0.0f, PARKED_Y, 0.0f, 0.0f);
        args.rw2[i] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        return;
    }
    const bool belowFloor = p.y < cb->BasinMinY - 2.0f * margin;
    const float slack = 0.6f;
    const bool outsideXZ = p.x < cb->BasinMinX - slack || p.x > cb->BasinMaxX + slack ||
                           p.z < cb->BasinMinZ - slack || p.z > cb->BasinMaxZ + slack;
    const bool outsideFootprint = p.x < cb->BasinMinX || p.x > cb->BasinMaxX ||
                                  p.z < cb->BasinMinZ || p.z > cb->BasinMaxZ;
    const float deckY = cb->WaterPlaneY + 0.16f;
    const bool strandedOnSolid = outsideFootprint && p.y < max(cb->WallTopY, deckY + 2.0f * margin);
    if (!belowFloor && !outsideXZ && !strandedOnSolid) return;
    args.rw1[i] = float4(0.0f, PARKED_Y, 0.0f, 0.0f);
    args.rw2[i] = float4(0.0f, 0.0f, 0.0f, 0.0f);
}
