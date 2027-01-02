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
    device uint* rw1 [[id(1)]];
};
// Exclusive prefix over ALL block sums (up to 2048 blocks at the grid
// limit); a 256-entry shared scan left BlockSums[256..] as raw sums.
// Thread 0 scans serially; the rest return at once. Single-group dispatch.
kernel void CS(uint l [[thread_position_in_threadgroup]], constant T850Args& args [[buffer(0)]]) {
    if (l != 0) return;
    constant PbfConstants* cb = args.ubo0;
    const uint bins = cb->GridX * cb->GridY * cb->GridZ + 2u;
    const uint blocks = (bins + 255u) / 256u;
    uint running = 0u;
    for (uint i = 0u; i < blocks; ++i) {
        const uint v = args.rw1[i];
        args.rw1[i] = running;
        running += v;
    }
}
