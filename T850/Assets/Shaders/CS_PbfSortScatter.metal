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
    const device float4* ro2 [[id(2)]];
    const device uint2* ro3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
    device float4* rw5 [[id(5)]];
    device float4* rw6 [[id(6)]];
    device uint* rw7 [[id(7)]];
};
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const uint k = args.ro4[args.ro3[i].x] + args.ro3[i].y;
    args.rw5[k] = args.ro1[i];
    args.rw6[k] = args.ro2[i];
    args.rw7[k] = i;
}
