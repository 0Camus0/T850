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

struct SolidBox { float4 lo; float4 hi; };
struct T850Args {
    constant PbfConstants* ubo0 [[id(0)]];
    const device uint* ro1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    const device uint* ro3 [[id(3)]];
    device float4* rw4 [[id(4)]];
    const device SolidBox* ro5 [[id(5)]];
};

static int3 PbfCellOf(constant PbfConstants* cb, float3 p) {
    const float inv = 1.0f / cb->SmoothingRadius;
    return int3(clamp((int)floor((p.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1),
                clamp((int)floor((p.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1),
                clamp((int)floor((p.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1));
}
static float KernelScaleValue(constant PbfConstants* cb) { return max(cb->RestScale, 1e-6f); }
static float Poly6Scaled(constant PbfConstants* cb, float r2, float h2, float h9) {
    if (r2 >= h2) return 0.0f;
    const float d = h2 - r2;
    return (315.0f / (64.0f * 3.14159265f * h9)) * d * d * d / KernelScaleValue(cb);
}
static float3 PairOffset(float3 d, uint i, uint j) {
    if (dot(d, d) > 1e-8f) return d;
    uint h = (i * 73856093u) ^ (j * 19349663u);
    h ^= h >> 13; h *= 16777619u; h ^= h >> 15;
    const float3 raw = float3((float)(h & 255u) - 127.5f,
                              (float)((h >> 8) & 255u) - 127.5f,
                              (float)((h >> 16) & 255u) - 127.5f);
    return raw * (1.0e-4f / max(length(raw), 1e-3f));
}
static float3 SpikyGrad(constant PbfConstants* cb, float3 d, float h, float h6) {
    const float r = length(d);
    if (r <= 1e-6f || r >= h) return float3(0.0f);
    const float s = -45.0f / (3.14159265f * h6) * (h - r) * (h - r) / r;
    return d * (s / KernelScaleValue(cb));
}
static float BoundaryDensity(constant PbfConstants* cb, float u) {
    const float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    const float p = (1.0f - u) - (4.0f / 3.0f) * (1.0f - u3) + (6.0f / 5.0f) * (1.0f - u5)
                  - (4.0f / 7.0f) * (1.0f - u7) + (1.0f / 9.0f) * (1.0f - u9);
    return 0.5f * p * (315.0f / 128.0f);
}
static float BoundarySlope(constant PbfConstants* cb, float u) {
    const float w = 1.0f - u * u, w2 = w * w;
    return -(315.0f / (256.0f * cb->SmoothingRadius)) * w2 * w2;
}
static void BoundaryAccumulate(constant PbfConstants* cb, float d, float3 n,
                               thread float& density, thread float3& gradSum, thread float& gradSqSum) {
    if (d <= 0.0f || d >= cb->SmoothingRadius) return;
    const float u = d / cb->SmoothingRadius, slope = BoundarySlope(cb, u);
    density += BoundaryDensity(cb, u); gradSum += slope * n; gradSqSum += slope * slope;
}
static void BoundaryAccumulateBasin(constant PbfConstants* cb, float3 p,
                                    thread float& density, thread float3& gradSum, thread float& gradSqSum) {
    if (p.x > cb->BasinMinX && p.x < cb->BasinMaxX && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ)
        BoundaryAccumulate(cb, p.y - cb->BasinMinY, float3(0.0f, 1.0f, 0.0f), density, gradSum, gradSqSum);
    if (p.y < cb->WallTopY && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ) {
        BoundaryAccumulate(cb, p.x - cb->BasinMinX, float3(1.0f, 0.0f, 0.0f), density, gradSum, gradSqSum);
        BoundaryAccumulate(cb, cb->BasinMaxX - p.x, float3(-1.0f, 0.0f, 0.0f), density, gradSum, gradSqSum);
    }
    if (p.y < cb->WallTopY && p.x > cb->BasinMinX && p.x < cb->BasinMaxX) {
        BoundaryAccumulate(cb, p.z - cb->BasinMinZ, float3(0.0f, 0.0f, 1.0f), density, gradSum, gradSqSum);
        BoundaryAccumulate(cb, cb->BasinMaxZ - p.z, float3(0.0f, 0.0f, -1.0f), density, gradSum, gradSqSum);
    }
}
static void BoundaryAccumulateBox(constant PbfConstants* cb, float3 p, float3 lo, float3 hi,
                                  thread float& density, thread float3& gradSum, thread float& gradSqSum) {
    const float3 dv = p - clamp(p, lo, hi); const float d = length(dv);
    if (d <= 1e-5f || d >= cb->SmoothingRadius) return;
    BoundaryAccumulate(cb, d, dv / d, density, gradSum, gradSqSum);
}
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    if (args.ro2[i].w < 0.5f) { args.rw4[i] = float4(0.0f); return; }
    const float3 pi = args.ro2[i].xyz;
    const int3 c = PbfCellOf(cb, pi);
    const float h = cb->SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    float density = 0.0f; float3 gradSum = float3(0.0f); float gradSqSum = 0.0f; uint neighbours = 0u;
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)cb->GridX - 1);
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint row = cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        for (uint k = args.ro1[row + x0]; k < args.ro1[row + x1 + 1u]; ++k) {
            const float3 d = PairOffset(pi - args.ro2[k].xyz, args.ro3[i], args.ro3[k]);
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            density += Poly6Scaled(cb, r2, h2, h9);
            const float3 g = SpikyGrad(cb, d, h, h6);
            gradSum += g; gradSqSum += dot(g, g); ++neighbours;
        }
    }
    BoundaryAccumulateBasin(cb, pi, density, gradSum, gradSqSum);
    for (uint b = 0u; b < cb->BoxCount; ++b)
        BoundaryAccumulateBox(cb, pi, args.ro5[b].lo.xyz, args.ro5[b].hi.xyz, density, gradSum, gradSqSum);
    const float denom = dot(gradSum, gradSum) + gradSqSum + cb->StiffnessEps * cb->RestDenomReference;
    const float constraint = max(density / cb->RestDensity - 1.0f, 0.0f);
    args.rw4[i] = float4(denom > 0.0f ? -constraint / denom : 0.0f, density, dot(gradSum, gradSum), (float)neighbours);
}
