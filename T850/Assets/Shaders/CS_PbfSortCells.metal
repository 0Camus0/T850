#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 256 1 1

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
    const device uint* ro1 [[id(1)]];
    const device uint* ro2 [[id(2)]];
    device uint* rw3 [[id(3)]];
};
static void Scan256(threadgroup uint* a, uint l) {
    for (uint s = 1u; s < 256u; s <<= 1u) {
        const uint srcIndex = ((l & ~(s - 1u)) - 1u) & 255u;
        const uint v = (l & s) ? a[srcIndex] : 0u;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        a[l] += v;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
}
kernel void CS(uint g [[threadgroup_position_in_grid]], uint l [[thread_position_in_threadgroup]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    threadgroup uint a[256];
    const uint bins = cb->GridX * cb->GridY * cb->GridZ + 2u;
    const uint i = g * 256u + l;
    const uint countIndex = min(i, bins - 1u);
    const uint v = i < bins ? args.ro1[countIndex] : 0u;
    a[l] = v;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    Scan256(a, l);
    if (i < bins) args.rw3[i] = args.ro2[g] + a[l] - v;
}
