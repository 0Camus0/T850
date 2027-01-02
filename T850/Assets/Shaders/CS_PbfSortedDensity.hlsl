// T850 PBF sorted path: density constraint and lambda, sorted-neighbour form of
// CS_PbfDensity. Neighbours are the sorted ranges of the 27 surrounding cells (fixed
// cell order; per-particle accumulation only, so thread finish order cannot change it).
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
StructuredBuffer<float4> SortedPositions : register(t1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
StructuredBuffer<uint> SortedIds : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
RWStructuredBuffer<float4> SortedLambda : register(u0);
struct SolidBox { float4 lo; float4 hi; };
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
StructuredBuffer<SolidBox> SolidBoxes : register(t3);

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
float BoundaryDensity(float u)
{
    const float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    const float p = (1.0f - u) - (4.0f / 3.0f) * (1.0f - u3) + (6.0f / 5.0f) * (1.0f - u5)
                  - (4.0f / 7.0f) * (1.0f - u7) + (1.0f / 9.0f) * (1.0f - u9);
    return 0.5f * p * (315.0f / 128.0f);
}
float BoundarySlope(float u)
{
    const float w = 1.0f - u * u, w2 = w * w;
    return -(315.0f / (256.0f * SmoothingRadius)) * w2 * w2;
}
void BoundaryAccumulate(float d, float3 n, inout float density, inout float3 gradSum, inout float gradSqSum)
{
    if (d <= 0.0f || d >= SmoothingRadius) return;
    const float u = d / SmoothingRadius, slope = BoundarySlope(u);
    density += BoundaryDensity(u); gradSum += slope * n; gradSqSum += slope * slope;
}
void BoundaryAccumulateBasin(float3 p, inout float density, inout float3 gradSum, inout float gradSqSum)
{
    if (p.x > BasinMinX && p.x < BasinMaxX && p.z > BasinMinZ && p.z < BasinMaxZ)
        BoundaryAccumulate(p.y - BasinMinY, float3(0.0f, 1.0f, 0.0f), density, gradSum, gradSqSum);
    if (p.y < WallTopY && p.z > BasinMinZ && p.z < BasinMaxZ) {
        BoundaryAccumulate(p.x - BasinMinX, float3(1.0f, 0.0f, 0.0f), density, gradSum, gradSqSum);
        BoundaryAccumulate(BasinMaxX - p.x, float3(-1.0f, 0.0f, 0.0f), density, gradSum, gradSqSum);
    }
    if (p.y < WallTopY && p.x > BasinMinX && p.x < BasinMaxX) {
        BoundaryAccumulate(p.z - BasinMinZ, float3(0.0f, 0.0f, 1.0f), density, gradSum, gradSqSum);
        BoundaryAccumulate(BasinMaxZ - p.z, float3(0.0f, 0.0f, -1.0f), density, gradSum, gradSqSum);
    }
}
void BoundaryAccumulateBox(float3 p, float3 lo, float3 hi, inout float density, inout float3 gradSum, inout float gradSqSum)
{
    const float3 dv = p - clamp(p, lo, hi); const float d = length(dv);
    if (d <= 1e-5f || d >= SmoothingRadius) return;
    BoundaryAccumulate(d, dv / d, density, gradSum, gradSqSum);
}
[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    if (i >= ParticleCount) return;
    if (SortedPositions[i].w < 0.5f) { SortedLambda[i] = float4(0.0f, 0.0f, 0.0f, 0.0f); return; }
    const float3 pi = SortedPositions[i].xyz;
    const int3 c = PbfCellOf(pi);
    const float h = SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    float density = 0.0f; float3 gradSum = float3(0.0f, 0.0f, 0.0f); float gradSqSum = 0.0f; uint neighbours = 0u;
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)GridX - 1);
    [loop] for (int dz = -1; dz <= 1; ++dz)
    [loop] for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)GridY || gz >= (int)GridZ) continue;
        const uint row = GridX * ((uint)gy + GridY * (uint)gz);
        [loop] for (uint k = CellStart[row + x0]; k < CellStart[row + x1 + 1u]; ++k) {
            const float3 d = PairOffset(pi - SortedPositions[k].xyz, SortedIds[i], SortedIds[k]);
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            density += Poly6Scaled(r2, h2, h9);
            const float3 g = SpikyGrad(d, h, h6);
            gradSum += g; gradSqSum += dot(g, g); ++neighbours;
        }
    }
    BoundaryAccumulateBasin(pi, density, gradSum, gradSqSum);
    [loop] for (uint b = 0u; b < BoxCount; ++b)
        BoundaryAccumulateBox(pi, SolidBoxes[b].lo.xyz, SolidBoxes[b].hi.xyz, density, gradSum, gradSqSum);
    const float denom = dot(gradSum, gradSum) + gradSqSum + StiffnessEps * RestDenomReference;
    const float constraint = max(density / RestDensity - 1.0f, 0.0f);
    SortedLambda[i] = float4(denom > 0.0f ? -constraint / denom : 0.0f, density,
                             dot(gradSum, gradSum), (float)neighbours);
}
