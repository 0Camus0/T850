// T850 PBF sorted path: copy the final sorted positions and lambdas back by original id.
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
StructuredBuffer<float4> SortedPositions : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<uint> SortedIds : register(t1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
StructuredBuffer<float4> SortedLambda : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
RWStructuredBuffer<float4> Predicted : register(u0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
RWStructuredBuffer<float4> Lambda : register(u1);

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint k = id.x;
    if (k >= ParticleCount) return;
    Predicted[SortedIds[k]] = SortedPositions[k];
    Lambda[SortedIds[k]] = SortedLambda[k];
}
