// T850 PBF sorted path: write predicted positions, velocities and original ids into the
// sorted arrays at CellStart[cell] + slot. All later sorted kernels scan these ranges.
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
StructuredBuffer<float4> Predicted : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<float4> Velocities : register(t1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
StructuredBuffer<uint2> Slots : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
StructuredBuffer<uint> CellStart : register(t3);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
RWStructuredBuffer<float4> SortedPositions : register(u0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
RWStructuredBuffer<float4> SortedVelocities : register(u1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(7, 0)]]
#endif
RWStructuredBuffer<uint> SortedIds : register(u2);

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    if (i >= ParticleCount) return;
    const uint k = CellStart[Slots[i].x] + Slots[i].y;
    SortedPositions[k] = Predicted[i];
    SortedVelocities[k] = Velocities[i];
    SortedIds[k] = i;
}
