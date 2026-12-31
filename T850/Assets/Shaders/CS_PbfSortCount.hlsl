// T850 PBF sorted path: assign each particle a (cell, in-cell slot). Retired particles
// go to the sentinel bin cells; the atomic slot is the only order-sensitive part, as in BuildGrid.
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
RWStructuredBuffer<uint> Counts : register(u0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<float4> Predicted : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
RWStructuredBuffer<uint2> Slots : register(u1);

int3 PbfCellOf(float3 p)
{
    const float inv = 1.0f / SmoothingRadius;
    return int3(clamp((int)floor((p.x - GridOriginX) * inv), 0, (int)GridX - 1),
                clamp((int)floor((p.y - GridOriginY) * inv), 0, (int)GridY - 1),
                clamp((int)floor((p.z - GridOriginZ) * inv), 0, (int)GridZ - 1));
}
[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    if (i >= ParticleCount) return;
    const uint cells = GridX * GridY * GridZ;
    uint cell = cells;
    if (Predicted[i].w >= 0.5f) {
        const int3 c = PbfCellOf(Predicted[i].xyz);
        cell = (uint)c.x + GridX * ((uint)c.y + GridY * (uint)c.z);
    }
    uint slot = 0u;
    InterlockedAdd(Counts[cell], 1u, slot);
    Slots[i] = uint2(cell, slot);
}
