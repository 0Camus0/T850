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
} _20;

layout(binding = 1, std430) readonly buffer Counts
{
    uint _data[];
} Counts_1;

layout(binding = 2, std430) buffer BlockSums
{
    uint _data[];
} BlockSums_1;

shared uint g_total;

void _CS(uvec3 id, uint lane, uvec3 group)
{
    uint bins = ((_20.GridX * _20.GridY) * _20.GridZ) + 2u;
    if (lane == 0u)
    {
        g_total = 0u;
    }
    barrier();
    uint i = (group.x * 256u) + lane;
    if (i < bins)
    {
        uint prev = 0u;
        uint _67 = atomicAdd(g_total, Counts_1._data[i]);
        prev = _67;
    }
    barrier();
    if (lane == 0u)
    {
        BlockSums_1._data[group.x] = g_total;
    }
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uint lane = gl_LocalInvocationIndex;
    uvec3 group = gl_WorkGroupID;
    uvec3 param = id;
    uint param_1 = lane;
    uvec3 param_2 = group;
    _CS(param, param_1, param_2);
}

