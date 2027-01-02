// T850 PBF sorted path: one Jacobi position projection, sorted-neighbour form of
// CS_PbfSolve. Reads the input sorted array, writes the ping-pong partner; lambda is
// read from the sorted lambda buffer, so no unsort happens between iterations.
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(0, 0)]]
#endif
cbuffer PbfConstants : register(b0)
{
    uint  ParticleCount;
    uint  GridX;
    uint  GridY;
    uint  GridZ;
    float  DeltaTime;
    float  SmoothingRadius;
    float  ParticleRadius;
    float  RestDensity;
    float  StiffnessEps;
    float  ArtPressureK;
    float  ArtPressureN;
    float  ViscosityC;
    float  Gravity;
    float  MaxVelocity;
    float  GridOriginX;
    float  GridOriginY;
    float  GridOriginZ;
    float  BasinMinX;
    float  BasinMinY;
    float  BasinMinZ;
    float  BasinMaxX;
    float  BasinMaxY;
    float  BasinMaxZ;
    uint  BoxCount;
    uint  Iteration;
    uint  SurfaceWidth;
    uint  SurfaceDepth;
    float  WaterPlaneY;
    float  RestScale;
    float  RestDenomReference;
    float  MinNeighbours;
    float  WallTopY;
    float  WindX;
    float  WindZ;
    float  WindStrength;
    float Pad7;
};

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(1, 0)]]
#endif
StructuredBuffer<uint> CellStart : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<float4> SortedPositionsIn : register(t1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
StructuredBuffer<uint> SortedIds : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
StructuredBuffer<float4> SortedLambda : register(t3);
struct SolidBox { float4 lo; float4 hi; };
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
StructuredBuffer<SolidBox> SolidBoxes : register(t4);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
RWStructuredBuffer<float4> SortedPositionsOut : register(u0);

int3 PbfCellOf(float3 p)
{
    const float inv = 1.0f / SmoothingRadius;
    return int3(clamp((int)floor((p.x - GridOriginX) * inv), 0, (int)GridX - 1),
                clamp((int)floor((p.y - GridOriginY) * inv), 0, (int)GridY - 1),
                clamp((int)floor((p.z - GridOriginZ) * inv), 0, (int)GridZ - 1));
}
float KernelScaleValue() { return max(RestScale, 1e-6f); }
// h2/h9 (and h6 in SpikyGrad) are computed once per thread in CS and passed in, so no
// neighbour evaluation calls pow(h, 9) or pow(h, 6).
float Poly6Scaled(float r2, float h2, float h9)
{
    if (r2 >= h2) return 0.0f;
    const float d = h2 - r2;
    return (315.0f / (64.0f * 3.14159265f * h9)) * d * d * d / KernelScaleValue();
}
float3 PairOffset(float3 d, uint i, uint j)
{
    if (dot(d, d) > 1e-8f) return d;
    uint h = (i * 73856093u) ^ (j * 19349663u);
    h ^= h >> 13; h *= 16777619u; h ^= h >> 15;
    const float3 raw = float3((float)(h & 255u) - 127.5f,
                              (float)((h >> 8) & 255u) - 127.5f,
                              (float)((h >> 16) & 255u) - 127.5f);
    return raw * (1.0e-4f / max(length(raw), 1e-3f));
}
float3 SpikyGrad(float3 d, float h, float h6)
{
    const float r = length(d);
    if (r <= 1e-6f || r >= h) return float3(0.0f, 0.0f, 0.0f);
    const float s = -45.0f / (3.14159265f * h6) * (h - r) * (h - r) / r;
    return d * (s / KernelScaleValue());
}
float BoundarySlope(float u)
{
    const float w = 1.0f - u * u, w2 = w * w;
    return -(315.0f / (256.0f * SmoothingRadius)) * w2 * w2;
}
float3 BoundaryGradient(float d, float3 n)
{
    if (d <= 0.0f || d >= SmoothingRadius) return float3(0.0f, 0.0f, 0.0f);
    return BoundarySlope(d / SmoothingRadius) * n;
}
float3 BoundaryGradientBasin(float3 p)
{
    float3 g = float3(0.0f, 0.0f, 0.0f);
    if (p.x > BasinMinX && p.x < BasinMaxX && p.z > BasinMinZ && p.z < BasinMaxZ)
        g += BoundaryGradient(p.y - BasinMinY, float3(0.0f, 1.0f, 0.0f));
    if (p.y < WallTopY && p.z > BasinMinZ && p.z < BasinMaxZ) {
        g += BoundaryGradient(p.x - BasinMinX, float3(1.0f, 0.0f, 0.0f));
        g += BoundaryGradient(BasinMaxX - p.x, float3(-1.0f, 0.0f, 0.0f));
    }
    if (p.y < WallTopY && p.x > BasinMinX && p.x < BasinMaxX) {
        g += BoundaryGradient(p.z - BasinMinZ, float3(0.0f, 0.0f, 1.0f));
        g += BoundaryGradient(BasinMaxZ - p.z, float3(0.0f, 0.0f, -1.0f));
    }
    return g;
}
float3 BoundaryGradientBox(float3 p, float3 lo, float3 hi)
{
    const float3 dv = p - clamp(p, lo, hi); const float d = length(dv);
    if (d <= 1e-5f || d >= SmoothingRadius) return float3(0.0f, 0.0f, 0.0f);
    return BoundaryGradient(d, dv / d);
}
float3 Collide(float3 p, float3 prev)
{
    const float m = ParticleRadius * 0.5f;
    const bool insideFootprint = p.x > BasinMinX - m && p.x < BasinMaxX + m &&
                                 p.z > BasinMinZ - m && p.z < BasinMaxZ + m;
    if (insideFootprint) {
        p.y = max(p.y, BasinMinY + m);
        if (p.y < WallTopY) {
            p.x = clamp(p.x, BasinMinX + m, BasinMaxX - m);
            p.z = clamp(p.z, BasinMinZ + m, BasinMaxZ - m);
        }
    } else {
        p.y = max(p.y, WaterPlaneY + 0.16f + m);
    }
    [loop]
    for (uint b = 0u; b < BoxCount; ++b) {
        const float3 lo = SolidBoxes[b].lo.xyz, hi = SolidBoxes[b].hi.xyz;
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
        push = min(push + m, ParticleRadius * 0.05f);
        if (axis == 0) p.x += sign * push;
        else if (axis == 1) p.y += sign * push;
        else p.z += sign * push;
    }
    return p;
}

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    if (i >= ParticleCount) return;
    if (SortedPositionsIn[i].w < 0.5f) { SortedPositionsOut[i] = float4(SortedPositionsIn[i].xyz, 0.0f); return; }
    const float3 pi = SortedPositionsIn[i].xyz;
    const float lambdaI = SortedLambda[i].x;
    const float h = SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    const float dq = 0.3f * h;
    const float wDq = Poly6Scaled(dq * dq, h2, h9);
    const float invWDq = wDq > 1e-12f ? 1.0f / wDq : 0.0f;
    const int3 c = PbfCellOf(pi);
    float3 dp = float3(0.0f, 0.0f, 0.0f);
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)GridX - 1);
    [loop] for (int dz = -1; dz <= 1; ++dz)
    [loop] for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)GridY || gz >= (int)GridZ) continue;
        const uint row = GridX * ((uint)gy + GridY * (uint)gz);
        [loop] for (uint k = CellStart[row + x0]; k < CellStart[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            const float3 d = PairOffset(pi - SortedPositionsIn[k].xyz, SortedIds[i], SortedIds[k]);
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            const float3 g = SpikyGrad(d, h, h6);
            const float scorr = r2 < 0.81f * ParticleRadius * ParticleRadius
                ? -ArtPressureK * pow(Poly6Scaled(r2, h2, h9) * invWDq, ArtPressureN) : 0.0f;
            dp += (lambdaI + SortedLambda[k].x + scorr) * g;
        }
    }
    dp += (2.0f * lambdaI) * BoundaryGradientBasin(pi);
    [loop] for (uint b = 0u; b < BoxCount; ++b)
        dp += (2.0f * lambdaI) * BoundaryGradientBox(pi, SolidBoxes[b].lo.xyz, SolidBoxes[b].hi.xyz);
    dp *= (1.0f / RestDensity);
    const float maxStep = ParticleRadius * 0.1f, l = length(dp);
    if (l > maxStep) dp *= maxStep / l;
    SortedPositionsOut[i] = float4(Collide(pi + dp, pi), 1.0f);
}
