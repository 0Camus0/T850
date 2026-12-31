#version 430
// GENERATED from CS_PbfUnsort.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=41f0089a256f12520d5df9cbab03fe0629fff807763383716878e720b4e210bd; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
} cb;

layout(binding = 1, std430) readonly buffer SortedPositionsBuf { vec4 _data[]; } SortedPositions;
layout(binding = 2, std430) readonly buffer SortedIdsBuf { uint _data[]; } SortedIds;
layout(binding = 3, std430) readonly buffer SortedLambdaBuf { vec4 _data[]; } SortedLambda;
layout(binding = 4, std430) buffer PredictedBuf { vec4 _data[]; } Predicted;
layout(binding = 5, std430) buffer LambdaBuf { vec4 _data[]; } Lambda;
void main() {
    uint k = gl_GlobalInvocationID.x;
    if (k >= cb.ParticleCount) return;
    Predicted._data[SortedIds._data[k]] = SortedPositions._data[k];
    Lambda._data[SortedIds._data[k]] = SortedLambda._data[k];
}
