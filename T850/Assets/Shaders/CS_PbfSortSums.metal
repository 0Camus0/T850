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
    device uint* rw2 [[id(2)]];
};
kernel void CS(uint g [[threadgroup_position_in_grid]], uint l [[thread_position_in_threadgroup]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    threadgroup atomic_uint t;
    const uint bins = cb->GridX * cb->GridY * cb->GridZ + 2u;
    if (l == 0) atomic_store_explicit(&t, 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const uint i = g * 256u + l;
    if (i < bins) atomic_fetch_add_explicit(&t, args.ro1[i], memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (l == 0) args.rw2[g] = atomic_load_explicit(&t, memory_order_relaxed);
}
