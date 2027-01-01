#version 430
// GENERATED from CS_PbfSortScatter.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=c68502641833f09e92b7bbd4bf7b8197971b3f0b6ce84d2813da8d95509990f4; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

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
} _22;

layout(binding = 4, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 3, std430) readonly buffer Slots
{
    uvec2 _data[];
} Slots_1;

layout(binding = 5, std430) buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 1, std430) readonly buffer Predicted
{
    vec4 _data[];
} Predicted_1;

layout(binding = 6, std430) buffer SortedVelocities
{
    vec4 _data[];
} SortedVelocities_1;

layout(binding = 2, std430) readonly buffer Velocities
{
    vec4 _data[];
} Velocities_1;

layout(binding = 7, std430) buffer SortedIds
{
    uint _data[];
} SortedIds_1;

void _CS(uvec3 id)
{
    uint i = id.x;
    if (i >= _22.ParticleCount)
    {
        return;
    }
    uint k = CellStart_1._data[Slots_1._data[i].x] + Slots_1._data[i].y;
    SortedPositions_1._data[k] = Predicted_1._data[i];
    SortedVelocities_1._data[k] = Velocities_1._data[i];
    SortedIds_1._data[k] = i;
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

