#version 430
// GENERATED from CS_PbfSortCells.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=f61f868780cfb2176df79fa266e7e8f7536e76607db7522850ef96ea01e6dbb8; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 3, std430) buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 2, std430) readonly buffer BlockSums
{
    uint _data[];
} BlockSums_1;

shared uint a[256];

void _CS(uvec3 id, uint lane, uvec3 group)
{
    uint bins = ((_20.GridX * _20.GridY) * _20.GridZ) + 2u;
    uint i = (group.x * 256u) + lane;
    uint countIndex = min(i, (bins - 1u));
    uint v = (i < bins) ? Counts_1._data[countIndex] : 0u;
    a[lane] = v;
    barrier();
    for (uint s = 1u; s < 256u; s = s << 1u)
    {
        uint srcIndex = ((lane & (~(s - 1u))) - 1u) & 255u;
        uint srcVal = ((lane & s) != 0u) ? a[srcIndex] : 0u;
        barrier();
        a[lane] += srcVal;
        barrier();
    }
    if (i < bins)
    {
        CellStart_1._data[i] = (BlockSums_1._data[group.x] + a[lane]) - v;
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

