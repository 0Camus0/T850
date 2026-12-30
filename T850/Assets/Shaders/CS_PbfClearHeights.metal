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
    device int* rw1 [[id(1)]];
};
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint texels = cb->SurfaceWidth * cb->SurfaceDepth * 2u;
    for (uint k = 0u; k < 4u; ++k) {
        const uint w = gid.x * 4u + k;
        if (w < texels) args.rw1[w] = 0;
    }
}
