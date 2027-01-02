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
    device uint* rw1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    device uint2* rw3 [[id(3)]];
};

static int3 PbfCellOf(constant PbfConstants* cb, float3 p) {
    const float inv = 1.0f / cb->SmoothingRadius;
    return int3(clamp((int)floor((p.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1),
                clamp((int)floor((p.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1),
                clamp((int)floor((p.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1));
}
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const uint cells = cb->GridX * cb->GridY * cb->GridZ;
    uint cell = cells;
    if (args.ro2[i].w >= 0.5f) {
        const int3 c = PbfCellOf(cb, args.ro2[i].xyz);
        cell = (uint)c.x + cb->GridX * ((uint)c.y + cb->GridY * (uint)c.z);
    }
    const uint slot = atomic_fetch_add_explicit((device atomic_uint*)&args.rw1[cell], 1u, memory_order_relaxed);
    args.rw3[i] = uint2(cell, slot);
}
