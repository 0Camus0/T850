// T850 PBF sorted path: zero per-bin particle counts (bins = cells + 2 sentinel bins).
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

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint i = id.x;
    const uint bins = GridX * GridY * GridZ + 2u;
    if (i < bins) Counts[i] = 0u;
}
