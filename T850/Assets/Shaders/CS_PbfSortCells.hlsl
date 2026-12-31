// T850 PBF sorted path: exclusive prefix scan inside each 256-bin block, offset by the
// (already scanned) block sums. CellStart[i] is the first sorted slot of bin i.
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
StructuredBuffer<uint> Counts : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<uint> BlockSums : register(t1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
RWStructuredBuffer<uint> CellStart : register(u0);
groupshared uint a[256];
[numthreads(256, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID, uint lane : SV_GroupIndex, uint3 group : SV_GroupID)
{    const uint bins = GridX * GridY * GridZ + 2u;
    const uint i = group.x * 256u + lane;
    const uint v = i < bins ? Counts[i] : 0u;
    a[lane] = v;
    GroupMemoryBarrierWithGroupSync();
    for (uint s = 1u; s < 256u; s <<= 1u) {
        const uint srcVal = (lane & s) != 0u ? a[(lane & ~(s - 1u)) - 1u] : 0u;
        GroupMemoryBarrierWithGroupSync();
        a[lane] += srcVal;
        GroupMemoryBarrierWithGroupSync();
    }
    if (i < bins) CellStart[i] = BlockSums[group.x] + a[lane] - v;
}
