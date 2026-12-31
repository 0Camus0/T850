#version 430
// GENERATED from CS_PbfSortedDensity.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=16f3ac870d0fd818808c4739a1ecddbf2248f250b7823b4d952e696171999552; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 1, std430) readonly buffer CellStartBuf { uint _data[]; } CellStart;
layout(binding = 2, std430) readonly buffer SortedPositionsBuf { vec4 _data[]; } SortedPositions;
layout(binding = 3, std430) readonly buffer SortedIdsBuf { uint _data[]; } SortedIds;
layout(binding = 4, std430) buffer SortedLambdaBuf { vec4 _data[]; } SortedLambda;
struct SolidBox { vec4 lo; vec4 hi; };
layout(binding = 5, std430) readonly buffer SolidBoxesBuf { SolidBox _data[]; } SolidBoxes;

ivec3 PbfCellOf(vec3 p) {
    float inv = 1.0 / cb.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - cb.GridOriginX) * inv)), 0, int(cb.GridX) - 1),
                 clamp(int(floor((p.y - cb.GridOriginY) * inv)), 0, int(cb.GridY) - 1),
                 clamp(int(floor((p.z - cb.GridOriginZ) * inv)), 0, int(cb.GridZ) - 1));
}
float KernelScaleValue() { return max(cb.RestScale, 1e-6); }
float Poly6Scaled(float r2) {
    float h = cb.SmoothingRadius;
    if (r2 >= h * h) return 0.0;
    float d = h * h - r2;
    return (315.0 / (64.0 * 3.14159265 * pow(h, 9.0))) * d * d * d / KernelScaleValue();
}
vec3 PairOffset(vec3 d, uint i, uint j) {
    if (dot(d, d) > 1e-8) return d;
    uint h = (i * 73856093u) ^ (j * 19349663u);
    h ^= h >> 13; h *= 16777619u; h ^= h >> 15;
    vec3 raw = vec3(float(h & 255u) - 127.5,
                    float((h >> 8) & 255u) - 127.5,
                    float((h >> 16) & 255u) - 127.5);
    return raw * (1.0e-4 / max(length(raw), 1e-3));
}
vec3 SpikyGrad(vec3 d) {
    float r = length(d), h = cb.SmoothingRadius;
    if (r <= 1e-6 || r >= h) return vec3(0.0);
    float s = -45.0 / (3.14159265 * pow(h, 6.0)) * (h - r) * (h - r) / r;
    return d * (s / KernelScaleValue());
}
float BoundaryDensity(float u) {
    float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    float p = (1.0 - u) - (4.0 / 3.0) * (1.0 - u3) + (6.0 / 5.0) * (1.0 - u5)
            - (4.0 / 7.0) * (1.0 - u7) + (1.0 / 9.0) * (1.0 - u9);
    return 0.5 * p * (315.0 / 128.0);
}
float BoundarySlope(float u) {
    float w = 1.0 - u * u, w2 = w * w;
    return -(315.0 / (256.0 * cb.SmoothingRadius)) * w2 * w2;
}
void BoundaryAccumulate(float d, vec3 n, inout float density, inout vec3 gradSum, inout float gradSqSum) {
    if (d <= 0.0 || d >= cb.SmoothingRadius) return;
    float u = d / cb.SmoothingRadius, slope = BoundarySlope(u);
    density += BoundaryDensity(u); gradSum += slope * n; gradSqSum += slope * slope;
}
void BoundaryAccumulateBasin(vec3 p, inout float density, inout vec3 gradSum, inout float gradSqSum) {
    if (p.x > cb.BasinMinX && p.x < cb.BasinMaxX && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ)
        BoundaryAccumulate(p.y - cb.BasinMinY, vec3(0.0, 1.0, 0.0), density, gradSum, gradSqSum);
    if (p.y < cb.WallTopY && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ) {
        BoundaryAccumulate(p.x - cb.BasinMinX, vec3(1.0, 0.0, 0.0), density, gradSum, gradSqSum);
        BoundaryAccumulate(cb.BasinMaxX - p.x, vec3(-1.0, 0.0, 0.0), density, gradSum, gradSqSum);
    }
    if (p.y < cb.WallTopY && p.x > cb.BasinMinX && p.x < cb.BasinMaxX) {
        BoundaryAccumulate(p.z - cb.BasinMinZ, vec3(0.0, 0.0, 1.0), density, gradSum, gradSqSum);
        BoundaryAccumulate(cb.BasinMaxZ - p.z, vec3(0.0, 0.0, -1.0), density, gradSum, gradSqSum);
    }
}
void BoundaryAccumulateBox(vec3 p, vec3 lo, vec3 hi, inout float density, inout vec3 gradSum, inout float gradSqSum) {
    vec3 dv = p - clamp(p, lo, hi); float d = length(dv);
    if (d <= 1e-5 || d >= cb.SmoothingRadius) return;
    BoundaryAccumulate(d, dv / d, density, gradSum, gradSqSum);
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= cb.ParticleCount) return;
    if (SortedPositions._data[i].w < 0.5) { SortedLambda._data[i] = vec4(0.0); return; }
    vec3 pi = SortedPositions._data[i].xyz;
    ivec3 c = PbfCellOf(pi);
    float h2 = cb.SmoothingRadius * cb.SmoothingRadius;
    float density = 0.0; vec3 gradSum = vec3(0.0); float gradSqSum = 0.0; uint neighbours = 0u;
    uint x0 = uint(max(c.x - 1, 0)), x1 = uint(min(c.x + 1, int(cb.GridX) - 1));
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= int(cb.GridY) || gz >= int(cb.GridZ)) continue;
        uint row = cb.GridX * (uint(gy) + cb.GridY * uint(gz));
        for (uint k = CellStart._data[row + x0]; k < CellStart._data[row + x1 + 1u]; ++k) {
            vec3 d = PairOffset(pi - SortedPositions._data[k].xyz, SortedIds._data[i], SortedIds._data[k]);
            float r2 = dot(d, d);
            if (r2 >= h2) continue;
            density += Poly6Scaled(r2);
            vec3 g = SpikyGrad(d);
            gradSum += g; gradSqSum += dot(g, g); ++neighbours;
        }
    }
    BoundaryAccumulateBasin(pi, density, gradSum, gradSqSum);
    for (uint b = 0u; b < cb.BoxCount; ++b)
        BoundaryAccumulateBox(pi, SolidBoxes._data[b].lo.xyz, SolidBoxes._data[b].hi.xyz, density, gradSum, gradSqSum);
    float denom = dot(gradSum, gradSum) + gradSqSum + cb.StiffnessEps * cb.RestDenomReference;
    float constraint = max(density / cb.RestDensity - 1.0, 0.0);
    SortedLambda._data[i] = vec4(denom > 0.0 ? -constraint / denom : 0.0, density, dot(gradSum, gradSum), float(neighbours));
}
