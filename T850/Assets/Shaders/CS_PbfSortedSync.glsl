#version 430
// GENERATED from CS_PbfSortedSync.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=480800285cfa9caf693fb9b3d39024b02efa60a7dc384bdf0df57309dd423b08; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 3, std430) buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 2, std430) readonly buffer Positions
{
    vec4 _data[];
} Positions_1;

layout(binding = 1, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

void _CS(uvec3 id)
{
    uint k = id.x;
    if (k >= _22.ParticleCount)
    {
        return;
    }
    SortedPositions_1._data[k] = Positions_1._data[SortedIds_1._data[k]];
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

