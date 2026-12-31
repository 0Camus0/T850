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
} cb;

layout(binding = 1, std430) buffer CountsBuf { uint _data[]; } Counts;
layout(binding = 2, std430) readonly buffer PredictedBuf { vec4 _data[]; } Predicted;
layout(binding = 3, std430) buffer SlotsBuf { uvec2 _data[]; } Slots;

ivec3 PbfCellOf(vec3 p) {
    float inv = 1.0 / cb.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - cb.GridOriginX) * inv)), 0, int(cb.GridX) - 1),
                 clamp(int(floor((p.y - cb.GridOriginY) * inv)), 0, int(cb.GridY) - 1),
                 clamp(int(floor((p.z - cb.GridOriginZ) * inv)), 0, int(cb.GridZ) - 1));
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= cb.ParticleCount) return;
    uint cells = cb.GridX * cb.GridY * cb.GridZ;
    uint cell = cells;
    if (Predicted._data[i].w >= 0.5) {
        ivec3 c = PbfCellOf(Predicted._data[i].xyz);
        cell = uint(c.x) + cb.GridX * (uint(c.y) + cb.GridY * uint(c.z));
    }
    uint slot = atomicAdd(Counts._data[cell], 1u);
    Slots._data[i] = uvec2(cell, slot);
}
