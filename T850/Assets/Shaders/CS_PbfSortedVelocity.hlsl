// T850 PBF sorted path: velocity update and XSPH viscosity, sorted-neighbour form of
// CS_PbfUpdateVelocity. Runs once on the final sorted positions and writes the live
// Positions/Velocities by original id, so no copy-back dispatch is needed.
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
    float WallFriction;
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
StructuredBuffer<float4> SortedVelocities : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
StructuredBuffer<uint> SortedIds : register(t3);
struct SolidBox { float4 lo; float4 hi; };
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
StructuredBuffer<SolidBox> SolidBoxes : register(t4);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
RWStructuredBuffer<float4> Positions : register(u0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(7, 0)]]
#endif
RWStructuredBuffer<float4> Velocities : register(u1);

int3 PbfCellOf(float3 p)
{
    const float inv = 1.0f / SmoothingRadius;
    return int3(clamp((int)floor((p.x - GridOriginX) * inv), 0, (int)GridX - 1),
                clamp((int)floor((p.y - GridOriginY) * inv), 0, (int)GridY - 1),
                clamp((int)floor((p.z - GridOriginZ) * inv), 0, (int)GridZ - 1));
}
// h2/h9 are computed once per thread in CS and passed in, so no neighbour evaluation
// calls pow(h, 9).
float Poly6Raw(float r2, float h2, float h9)
{
    if (r2 >= h2) return 0.0f;
    const float d = h2 - r2;
    return (315.0f / (64.0f * 3.14159265f * h9)) * d * d * d;
}
float BoundaryDensity(float u)
{
    const float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    const float p = (1.0f - u) - (4.0f / 3.0f) * (1.0f - u3) + (6.0f / 5.0f) * (1.0f - u5)
                  - (4.0f / 7.0f) * (1.0f - u7) + (1.0f / 9.0f) * (1.0f - u9);
    return 0.5f * p * (315.0f / 128.0f);
}
float BoundaryDensityAt(float d) { return BoundaryDensity(clamp(d / SmoothingRadius, 0.0f, 1.0f)); }
float BoundaryBasinFraction(float3 p)
{
    float f = 0.0f;
    if (p.x > BasinMinX && p.x < BasinMaxX && p.z > BasinMinZ && p.z < BasinMaxZ)
        f += BoundaryDensityAt(p.y - BasinMinY);
    if (p.y < WallTopY && p.z > BasinMinZ && p.z < BasinMaxZ) {
        f += BoundaryDensityAt(p.x - BasinMinX); f += BoundaryDensityAt(BasinMaxX - p.x);
    }
    if (p.y < WallTopY && p.x > BasinMinX && p.x < BasinMaxX) {
        f += BoundaryDensityAt(p.z - BasinMinZ); f += BoundaryDensityAt(BasinMaxZ - p.z);
    }
    return f;
}
float BoundaryBoxFraction(float3 p, float3 lo, float3 hi) { return BoundaryDensityAt(length(p - clamp(p, lo, hi))); }

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    if (i >= ParticleCount) return;
    const uint original = SortedIds[i];
    const float invDt = 1.0f / max(DeltaTime, 1e-6f);
    if (SortedPositions[i].w < 0.5f) {
        Velocities[original] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        Positions[original] = float4(SortedPositions[i].xyz, 0.0f);
        return;
    }
    const float3 xi = Positions[original].xyz;
    const float3 xp = SortedPositions[i].xyz;
    const float3 vRaw = (xp - xi) * invDt;
    const float speed = length(vRaw);
    float3 vi = speed > MaxVelocity ? vRaw * (MaxVelocity / speed) : vRaw;
    const int3 c = PbfCellOf(xp);
    const float h = SmoothingRadius;
    const float h2 = h * h;
    const float h3 = h2 * h;
    const float h6 = h3 * h3;
    const float h9 = h6 * h3;
    float3 accum = float3(0.0f, 0.0f, 0.0f); float weightSum = 0.0f;
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)GridX - 1);
    [loop] for (int dz = -1; dz <= 1; ++dz)
    [loop] for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)GridY || gz >= (int)GridZ) continue;
        const uint row = GridX * ((uint)gy + GridY * (uint)gz);
        [loop] for (uint k = CellStart[row + x0]; k < CellStart[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            const float3 d = xp - SortedPositions[k].xyz;
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            const float w = Poly6Raw(r2, h2, h9);
            accum += (SortedVelocities[k].xyz - vi) * w; weightSum += w;
        }
    }
    if (weightSum > 1e-12f) vi += ViscosityC * (accum / weightSum);
    float boundary = BoundaryBasinFraction(xp);
    [loop] for (uint b = 0u; b < BoxCount; ++b)
        boundary += BoundaryBoxFraction(xp, SolidBoxes[b].lo.xyz, SolidBoxes[b].hi.xyz);
    if (boundary > 0.0f) vi *= max(0.0f, 1.0f - WallFriction * ViscosityC * boundary);
    const float cm = ParticleRadius * 0.5f;
    if (xp.y <= BasinMinY + cm + 1e-4f) vi.y = 0.0f;
    if (xp.y < WallTopY) {
        if (xp.x <= BasinMinX + cm + 1e-4f) vi.x = 0.0f;
        else if (xp.x >= BasinMaxX - cm - 1e-4f) vi.x = 0.0f;
        if (xp.z <= BasinMinZ + cm + 1e-4f) vi.z = 0.0f;
        else if (xp.z >= BasinMaxZ - cm - 1e-4f) vi.z = 0.0f;
    }
    const float vs = length(vi);
    if (vs > MaxVelocity) vi *= MaxVelocity / vs;
    Velocities[original] = float4(vi, 0.0f);
    Positions[original] = float4(xp, 1.0f);
}
