#version 430
// GENERATED from CS_PbfSortBlocks.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=6073402827b3c24b7035599d05eff8ce7545b79085c1df06f3e7083c549c38fc; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 1, std430) buffer BlockSumsBuf { uint _data[]; } BlockSums;
// Exclusive prefix over ALL block sums (up to 2048 blocks at the grid
// limit); a 256-entry shared scan left BlockSums[256..] as raw sums.
// Lane 0 scans serially; the rest return at once. Single-group dispatch.
void main() {
    if (gl_LocalInvocationIndex != 0u) return;
    uint bins = cb.GridX * cb.GridY * cb.GridZ + 2u;
    uint blocks = (bins + 255u) / 256u;
    uint running = 0u;
    for (uint i = 0u; i < blocks; ++i) {
        uint v = BlockSums._data[i];
        BlockSums._data[i] = running;
        running += v;
    }
}
