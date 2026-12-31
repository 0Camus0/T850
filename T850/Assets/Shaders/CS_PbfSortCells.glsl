#version 430
// GENERATED from CS_PbfSortCells.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=f53ac6d387935b928a3829a719dd17275875dc379bde6225aee9c40706cfb1ab; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
layout(binding = 2, std430) readonly buffer BlockSumsBuf { uint _data[]; } BlockSums;
layout(binding = 3, std430) buffer CellStartBuf { uint _data[]; } CellStart;
shared uint a[256];
void main() {
    uint bins = cb.GridX * cb.GridY * cb.GridZ + 2u;
    uint i = gl_WorkGroupID.x * 256u + gl_LocalInvocationIndex;
    uint l = gl_LocalInvocationIndex;
    uint v = i < bins ? Counts._data[i] : 0u;
    a[l] = v;
    barrier();
    for (uint s = 1u; s < 256u; s <<= 1u) {
        uint srcVal = (l & s) != 0u ? a[(l & ~(s - 1u)) - 1u] : 0u;
        barrier();
        a[l] += srcVal;
        barrier();
    }
    if (i < bins) CellStart._data[i] = BlockSums._data[gl_WorkGroupID.x] + a[l] - v;
}
