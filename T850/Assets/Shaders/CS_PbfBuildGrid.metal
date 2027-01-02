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
    const device float4* ro1 [[id(1)]];
    device uint* rw2 [[id(2)]];
};
static constant uint PBFCellCapacity = 64u;

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const uint cells = cb->GridX * cb->GridY * cb->GridZ;
    const float inv = 1.0f / cb->SmoothingRadius;
    if (args.ro1[i].w < 0.5f) return;
    const float3 p = args.ro1[i].xyz;
    const int cx = clamp((int)floor((p.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1);
    const int cy = clamp((int)floor((p.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1);
    const int cz = clamp((int)floor((p.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1);
    const uint cell = (uint)cx + cb->GridX * ((uint)cy + cb->GridY * (uint)cz);
    const uint slot = atomic_fetch_add_explicit((device atomic_uint*)&args.rw2[cell], 1u, memory_order_relaxed);
    if (slot < PBFCellCapacity)
        args.rw2[cells * PBFCellCapacity + cell * PBFCellCapacity + slot] = i;
}
