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
    float WallFriction;
};

struct SolidBox { float4 lo; float4 hi; };
struct T850Args {
    constant PbfConstants* ubo0 [[id(0)]];
    const device uint* ro1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    const device float4* ro3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
    const device SolidBox* ro5 [[id(5)]];
    device float4* rw6 [[id(6)]];
    device float4* rw7 [[id(7)]];
};

static int3 PbfCellOf(constant PbfConstants* cb, float3 p) {
    const float inv = 1.0f / cb->SmoothingRadius;
    return int3(clamp((int)floor((p.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1),
                clamp((int)floor((p.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1),
                clamp((int)floor((p.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1));
}
static float Poly6Raw(constant PbfConstants* cb, float r2, float h2, float h9) {
    if (r2 >= h2) return 0.0f;
    const float d = h2 - r2;
    return (315.0f / (64.0f * 3.14159265f * h9)) * d * d * d;
}
static float BoundaryDensity(constant PbfConstants* cb, float u) {
    const float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    const float p = (1.0f - u) - (4.0f / 3.0f) * (1.0f - u3) + (6.0f / 5.0f) * (1.0f - u5)
                  - (4.0f / 7.0f) * (1.0f - u7) + (1.0f / 9.0f) * (1.0f - u9);
    return 0.5f * p * (315.0f / 128.0f);
}
static float BoundaryDensityAt(constant PbfConstants* cb, float d) {
    return BoundaryDensity(cb, clamp(d / cb->SmoothingRadius, 0.0f, 1.0f));
}
static float BoundaryBasinFraction(constant PbfConstants* cb, float3 p) {
    float f = 0.0f;
    if (p.x > cb->BasinMinX && p.x < cb->BasinMaxX && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ)
        f += BoundaryDensityAt(cb, p.y - cb->BasinMinY);
    if (p.y < cb->WallTopY && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ) {
        f += BoundaryDensityAt(cb, p.x - cb->BasinMinX); f += BoundaryDensityAt(cb, cb->BasinMaxX - p.x);
    }
    if (p.y < cb->WallTopY && p.x > cb->BasinMinX && p.x < cb->BasinMaxX) {
        f += BoundaryDensityAt(cb, p.z - cb->BasinMinZ); f += BoundaryDensityAt(cb, cb->BasinMaxZ - p.z);
    }
    return f;
}
static float BoundaryBoxFraction(constant PbfConstants* cb, float3 p, float3 lo, float3 hi) {
    return BoundaryDensityAt(cb, length(p - clamp(p, lo, hi)));
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const uint original = args.ro4[i];
    const float invDt = 1.0f / max(cb->DeltaTime, 1e-6f);
    if (args.ro2[i].w < 0.5f) {
        args.rw7[original] = float4(0.0f);
        args.rw6[original] = float4(args.ro2[i].xyz, 0.0f);
        return;
    }
    const float3 xi = args.rw6[original].xyz;
    const float3 xp = args.ro2[i].xyz;
    const float3 vRaw = (xp - xi) * invDt;
    const float speed = length(vRaw);
    float3 vi = speed > cb->MaxVelocity ? vRaw * (cb->MaxVelocity / speed) : vRaw;
    const int3 c = PbfCellOf(cb, xp);
    const float h = cb->SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    float3 accum = float3(0.0f); float weightSum = 0.0f;
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)cb->GridX - 1);
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint row = cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        for (uint k = args.ro1[row + x0]; k < args.ro1[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            const float3 d = xp - args.ro2[k].xyz;
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            const float w = Poly6Raw(cb, r2, h2, h9);
            accum += (args.ro3[k].xyz - vi) * w; weightSum += w;
        }
    }
    if (weightSum > 1e-12f) vi += cb->ViscosityC * (accum / weightSum);
    float boundary = BoundaryBasinFraction(cb, xp);
    for (uint b = 0u; b < cb->BoxCount; ++b)
        boundary += BoundaryBoxFraction(cb, xp, args.ro5[b].lo.xyz, args.ro5[b].hi.xyz);
    if (boundary > 0.0f) vi *= max(0.0f, 1.0f - cb->WallFriction * cb->ViscosityC * boundary);
    const float cm = cb->ParticleRadius * 0.5f;
    if (xp.y <= cb->BasinMinY + cm + 1e-4f) vi.y = 0.0f;
    if (xp.y < cb->WallTopY) {
        if (xp.x <= cb->BasinMinX + cm + 1e-4f) vi.x = 0.0f;
        else if (xp.x >= cb->BasinMaxX - cm - 1e-4f) vi.x = 0.0f;
        if (xp.z <= cb->BasinMinZ + cm + 1e-4f) vi.z = 0.0f;
        else if (xp.z >= cb->BasinMaxZ - cm - 1e-4f) vi.z = 0.0f;
    }
    const float vs = length(vi);
    if (vs > cb->MaxVelocity) vi *= cb->MaxVelocity / vs;
    args.rw7[original] = float4(vi, 0.0f);
    args.rw6[original] = float4(xp, 1.0f);
}
