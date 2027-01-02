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
    const device float4* ro4 [[id(4)]];
    const device SolidBox* ro5 [[id(5)]];
    device float4* rw6 [[id(6)]];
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
static float BoundarySlope(constant PbfConstants* cb, float u) {
    const float w = 1.0f - u * u, w2 = w * w;
    return -(315.0f / (256.0f * cb->SmoothingRadius)) * w2 * w2;
}
static float3 BoundaryGradient(constant PbfConstants* cb, float d, float3 n) {
    if (d <= 0.0f || d >= cb->SmoothingRadius) return float3(0.0f);
    return BoundarySlope(cb, d / cb->SmoothingRadius) * n;
}
static float3 BoundaryGradientBasin(constant PbfConstants* cb, float3 p) {
    float3 g = float3(0.0f);
    if (p.x > cb->BasinMinX && p.x < cb->BasinMaxX && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ)
        g += BoundaryGradient(cb, p.y - cb->BasinMinY, float3(0.0f, 1.0f, 0.0f));
    if (p.y < cb->WallTopY && p.z > cb->BasinMinZ && p.z < cb->BasinMaxZ) {
        g += BoundaryGradient(cb, p.x - cb->BasinMinX, float3(1.0f, 0.0f, 0.0f));
        g += BoundaryGradient(cb, cb->BasinMaxX - p.x, float3(-1.0f, 0.0f, 0.0f));
    }
    if (p.y < cb->WallTopY && p.x > cb->BasinMinX && p.x < cb->BasinMaxX) {
        g += BoundaryGradient(cb, p.z - cb->BasinMinZ, float3(0.0f, 0.0f, 1.0f));
        g += BoundaryGradient(cb, cb->BasinMaxZ - p.z, float3(0.0f, 0.0f, -1.0f));
    }
    return g;
}
static float3 BoundaryGradientBox(constant PbfConstants* cb, float3 p, float3 lo, float3 hi) {
    const float3 dv = p - clamp(p, lo, hi); const float d = length(dv);
    if (d <= 1e-5f || d >= cb->SmoothingRadius) return float3(0.0f);
    return BoundaryGradient(cb, d, dv / d);
}
static float3 Collide(constant PbfConstants* cb, const device SolidBox* boxes, float3 p, float3 prev) {
    const float m = cb->ParticleRadius * 0.5f;
    const bool insideFootprint = p.x > cb->BasinMinX - m && p.x < cb->BasinMaxX + m &&
                                 p.z > cb->BasinMinZ - m && p.z < cb->BasinMaxZ + m;
    if (insideFootprint) {
        p.y = max(p.y, cb->BasinMinY + m);
        if (p.y < cb->WallTopY) {
            p.x = clamp(p.x, cb->BasinMinX + m, cb->BasinMaxX - m);
            p.z = clamp(p.z, cb->BasinMinZ + m, cb->BasinMaxZ - m);
        }
    } else {
        p.y = max(p.y, cb->WaterPlaneY + 0.16f + m);
    }
    for (uint b = 0u; b < cb->BoxCount; ++b) {
        const float3 lo = boxes[b].lo.xyz, hi = boxes[b].hi.xyz;
        if (p.x <= lo.x || p.x >= hi.x || p.y <= lo.y || p.y >= hi.y || p.z <= lo.z || p.z >= hi.z) continue;
        int axis = -1; float push = 0.0f, sign = 0.0f;
        if (prev.x <= lo.x)      { axis = 0; sign = -1.0f; push = p.x - lo.x; }
        else if (prev.x >= hi.x) { axis = 0; sign =  1.0f; push = hi.x - p.x; }
        else if (prev.y <= lo.y) { axis = 1; sign = -1.0f; push = p.y - lo.y; }
        else if (prev.y >= hi.y) { axis = 1; sign =  1.0f; push = hi.y - p.y; }
        else if (prev.z <= lo.z) { axis = 2; sign = -1.0f; push = p.z - lo.z; }
        else if (prev.z >= hi.z) { axis = 2; sign =  1.0f; push = hi.z - p.z; }
        if (axis < 0) {
            const float dxLo = p.x - lo.x, dxHi = hi.x - p.x;
            const float dyLo = p.y - lo.y, dyHi = hi.y - p.y;
            const float dzLo = p.z - lo.z, dzHi = hi.z - p.z;
            float best = dxLo; axis = 0; sign = -1.0f;
            if (dxHi < best) { best = dxHi; axis = 0; sign = 1.0f; }
            if (dyLo < best) { best = dyLo; axis = 1; sign = -1.0f; }
            if (dyHi < best) { best = dyHi; axis = 1; sign = 1.0f; }
            if (dzLo < best) { best = dzLo; axis = 2; sign = -1.0f; }
            if (dzHi < best) { best = dzHi; axis = 2; sign = 1.0f; }
            push = best;
        }
        push = min(push + m, cb->ParticleRadius * 0.05f);
        if (axis == 0) p.x += sign * push;
        else if (axis == 1) p.y += sign * push;
        else p.z += sign * push;
    }
    return p;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    if (args.ro2[i].w < 0.5f) { args.rw6[i] = float4(args.ro2[i].xyz, 0.0f); return; }
    const float3 pi = args.ro2[i].xyz;
    const float lambdaI = args.ro4[i].x;
    const float h = cb->SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    const float dq = 0.3f * h;
    const float wDq = Poly6Scaled(cb, dq * dq, h2, h9);
    const float invWDq = wDq > 1e-12f ? 1.0f / wDq : 0.0f;
    const int3 c = PbfCellOf(cb, pi);
    float3 dp = float3(0.0f);
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)cb->GridX - 1);
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint row = cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        for (uint k = args.ro1[row + x0]; k < args.ro1[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            const float3 d = PairOffset(pi - args.ro2[k].xyz, args.ro3[i], args.ro3[k]);
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            const float3 g = SpikyGrad(cb, d, h, h6);
            const float scorr = r2 < 0.81f * cb->ParticleRadius * cb->ParticleRadius
                ? -cb->ArtPressureK * pow(Poly6Scaled(cb, r2, h2, h9) * invWDq, cb->ArtPressureN) : 0.0f;
            dp += (lambdaI + args.ro4[k].x + scorr) * g;
        }
    }
    dp += (2.0f * lambdaI) * BoundaryGradientBasin(cb, pi);
    for (uint b = 0u; b < cb->BoxCount; ++b)
        dp += (2.0f * lambdaI) * BoundaryGradientBox(cb, pi, args.ro5[b].lo.xyz, args.ro5[b].hi.xyz);
    dp *= (1.0f / cb->RestDensity);
    const float maxStep = cb->ParticleRadius * 0.1f, l = length(dp);
    if (l > maxStep) dp *= maxStep / l;
    args.rw6[i] = float4(Collide(cb, args.ro5, pi + dp, pi), 1.0f);
}
