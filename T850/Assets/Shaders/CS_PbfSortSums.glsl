#version 430
// GENERATED from CS_PbfSortSums.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=0c8d073af1fcd4fccd735942f4fcfb8d2735325c4d85ddee4acf9bb04633e5c6; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

layout(binding = 0, std140) uniform PbfConstants
{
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
} cb;

layout(binding = 1, std430) readonly buffer CountsBuf { uint _data[]; } Counts;
layout(binding = 2, std430) buffer BlockSumsBuf { uint _data[]; } BlockSums;
shared uint total;
void main() {
    uint bins = cb.GridX * cb.GridY * cb.GridZ + 2u;
    if (gl_LocalInvocationIndex == 0u) total = 0u;
    memoryBarrierShared(); barrier();
    uint i = gl_WorkGroupID.x * 256u + gl_LocalInvocationIndex;
    if (i < bins) atomicAdd(total, Counts._data[i]);
    barrier();
    if (gl_LocalInvocationIndex == 0u) BlockSums._data[gl_WorkGroupID.x] = total;
}
