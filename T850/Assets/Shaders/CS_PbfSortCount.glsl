#version 430
// GENERATED from CS_PbfSortCount.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=0351ea1a882877034c915c49c239eedd6ee08421c7011d74e193bb9abb6ed69d; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
} _27;

layout(binding = 2, std430) readonly buffer Predicted
{
    vec4 _data[];
} Predicted_1;

layout(binding = 1, std430) buffer Counts
{
    uint _data[];
} Counts_1;

layout(binding = 3, std430) buffer Slots
{
    uvec2 _data[];
} Slots_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / _27.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - _27.GridOriginX) * inv)), 0, int(_27.GridX) - 1), clamp(int(floor((p.y - _27.GridOriginY) * inv)), 0, int(_27.GridY) - 1), clamp(int(floor((p.z - _27.GridOriginZ) * inv)), 0, int(_27.GridZ) - 1));
}

void _CS(uvec3 id)
{
    uint i = id.x;
    if (i >= _27.ParticleCount)
    {
        return;
    }
    uint cells = (_27.GridX * _27.GridY) * _27.GridZ;
    uint cell = cells;
    if (Predicted_1._data[i].w >= 0.5)
    {
        vec3 param = Predicted_1._data[i].xyz;
        ivec3 c = PbfCellOf(param);
        cell = uint(c.x) + (_27.GridX * (uint(c.y) + (_27.GridY * uint(c.z))));
    }
    uint slot = 0u;
    uint _159 = atomicAdd(Counts_1._data[cell], 1u);
    slot = _159;
    Slots_1._data[i] = uvec2(cell, slot);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

