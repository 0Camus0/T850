// T850 PBF sorted path: exclusive prefix scan of the per-block sums (single 256-thread group).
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
RWStructuredBuffer<uint> BlockSums : register(u0);

// Exclusive prefix over ALL block sums, not just the first 256: grids up to
// the 256 MB limit have up to 2048 blocks, and a 256-entry shared scan left
// BlockSums[256..] as raw sums, corrupting CellStart for large grids. One
// thread scans serially (at most 2048 entries); the other 255 return at
// once. Dispatch is still a single group (see PbfFluid::StepSorted).
[numthreads(256, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID, uint lane : SV_GroupIndex)
{
    if (lane != 0u) return;
    const uint bins = GridX * GridY * GridZ + 2u;
    const uint blocks = (bins + 255u) / 256u;
    uint running = 0u;
    [loop] for (uint i = 0u; i < blocks; ++i) {
        const uint v = BlockSums[i];
        BlockSums[i] = running;
        running += v;
    }
}
