#version 430
// GENERATED from CS_PbfSortBlocks.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=6073402827b3c24b7035599d05eff8ce7545b79085c1df06f3e7083c549c38fc; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
#if defined(GL_EXT_control_flow_attributes)
#extension GL_EXT_control_flow_attributes : require
#define SPIRV_CROSS_FLATTEN [[flatten]]
#define SPIRV_CROSS_BRANCH [[dont_flatten]]
#define SPIRV_CROSS_UNROLL [[unroll]]
#define SPIRV_CROSS_LOOP [[dont_unroll]]
#else
#define SPIRV_CROSS_FLATTEN
#define SPIRV_CROSS_BRANCH
#define SPIRV_CROSS_UNROLL
#define SPIRV_CROSS_LOOP
#endif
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
} _26;

layout(binding = 1, std430) buffer BlockSums
{
    uint _data[];
} BlockSums_1;

void _CS(uvec3 id, uint lane)
{
    if (lane != 0u)
    {
        return;
    }
    uint bins = ((_26.GridX * _26.GridY) * _26.GridZ) + 2u;
    uint blocks = (bins + 255u) / 256u;
    uint running = 0u;
    SPIRV_CROSS_LOOP
    for (uint i = 0u; i < blocks; i++)
    {
        uint v = BlockSums_1._data[i];
        BlockSums_1._data[i] = running;
        running += v;
    }
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uint lane = gl_LocalInvocationIndex;
    uvec3 param = id;
    uint param_1 = lane;
    _CS(param, param_1);
}

