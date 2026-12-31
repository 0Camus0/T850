#version 430
// GENERATED from CS_PbfSortedVelocity.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=401e1b09d90fccd0e28ad87d31a3fb5ef141b9aae5059cef975769746ab89ebf; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
    float WallFriction;
} cb;

layout(binding = 1, std430) readonly buffer CellStartBuf { uint _data[]; } CellStart;
layout(binding = 2, std430) readonly buffer SortedPositionsBuf { vec4 _data[]; } SortedPositions;
layout(binding = 3, std430) readonly buffer SortedVelocitiesBuf { vec4 _data[]; } SortedVelocities;
layout(binding = 4, std430) readonly buffer SortedIdsBuf { uint _data[]; } SortedIds;
struct SolidBox { vec4 lo; vec4 hi; };
layout(binding = 5, std430) readonly buffer SolidBoxesBuf { SolidBox _data[]; } SolidBoxes;
layout(binding = 6, std430) buffer PositionsBuf { vec4 _data[]; } Positions;
layout(binding = 7, std430) buffer VelocitiesBuf { vec4 _data[]; } Velocities;

ivec3 PbfCellOf(vec3 p) {
    float inv = 1.0 / cb.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - cb.GridOriginX) * inv)), 0, int(cb.GridX) - 1),
                 clamp(int(floor((p.y - cb.GridOriginY) * inv)), 0, int(cb.GridY) - 1),
                 clamp(int(floor((p.z - cb.GridOriginZ) * inv)), 0, int(cb.GridZ) - 1));
}
float Poly6Raw(float r2) {
    float h = cb.SmoothingRadius;
    if (r2 >= h * h) return 0.0;
    float d = h * h - r2;
    return (315.0 / (64.0 * 3.14159265 * pow(h, 9.0))) * d * d * d;
}
float BoundaryDensity(float u) {
    float u2 = u * u, u3 = u2 * u, u5 = u3 * u2, u7 = u5 * u2, u9 = u7 * u2;
    float p = (1.0 - u) - (4.0 / 3.0) * (1.0 - u3) + (6.0 / 5.0) * (1.0 - u5)
            - (4.0 / 7.0) * (1.0 - u7) + (1.0 / 9.0) * (1.0 - u9);
    return 0.5 * p * (315.0 / 128.0);
}
float BoundaryDensityAt(float d) { return BoundaryDensity(clamp(d / cb.SmoothingRadius, 0.0, 1.0)); }
float BoundaryBasinFraction(vec3 p) {
    float f = 0.0;
    if (p.x > cb.BasinMinX && p.x < cb.BasinMaxX && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ)
        f += BoundaryDensityAt(p.y - cb.BasinMinY);
    if (p.y < cb.WallTopY && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ) {
        f += BoundaryDensityAt(p.x - cb.BasinMinX); f += BoundaryDensityAt(cb.BasinMaxX - p.x);
    }
    if (p.y < cb.WallTopY && p.x > cb.BasinMinX && p.x < cb.BasinMaxX) {
        f += BoundaryDensityAt(p.z - cb.BasinMinZ); f += BoundaryDensityAt(cb.BasinMaxZ - p.z);
    }
    return f;
}
float BoundaryBoxFraction(vec3 p, vec3 lo, vec3 hi) { return BoundaryDensityAt(length(p - clamp(p, lo, hi))); }

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= cb.ParticleCount) return;
    uint original = SortedIds._data[i];
    float invDt = 1.0 / max(cb.DeltaTime, 1e-6);
    if (SortedPositions._data[i].w < 0.5) {
        Velocities._data[original] = vec4(0.0);
        Positions._data[original] = vec4(SortedPositions._data[i].xyz, 0.0);
        return;
    }
    vec3 xi = Positions._data[original].xyz;
    vec3 xp = SortedPositions._data[i].xyz;
    vec3 vRaw = (xp - xi) * invDt;
    float speed = length(vRaw);
    vec3 vi = speed > cb.MaxVelocity ? vRaw * (cb.MaxVelocity / speed) : vRaw;
    ivec3 c = PbfCellOf(xp);
    float h2 = cb.SmoothingRadius * cb.SmoothingRadius;
    vec3 accum = vec3(0.0); float weightSum = 0.0;
    uint x0 = uint(max(c.x - 1, 0)), x1 = uint(min(c.x + 1, int(cb.GridX) - 1));
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= int(cb.GridY) || gz >= int(cb.GridZ)) continue;
        uint row = cb.GridX * (uint(gy) + cb.GridY * uint(gz));
        for (uint k = CellStart._data[row + x0]; k < CellStart._data[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            vec3 d = xp - SortedPositions._data[k].xyz;
            float r2 = dot(d, d);
            if (r2 >= h2) continue;
            float w = Poly6Raw(r2);
            accum += (SortedVelocities._data[k].xyz - vi) * w; weightSum += w;
        }
    }
    if (weightSum > 1e-12) vi += cb.ViscosityC * (accum / weightSum);
    float boundary = BoundaryBasinFraction(xp);
    for (uint b = 0u; b < cb.BoxCount; ++b)
        boundary += BoundaryBoxFraction(xp, SolidBoxes._data[b].lo.xyz, SolidBoxes._data[b].hi.xyz);
    if (boundary > 0.0) vi *= max(0.0, 1.0 - cb.WallFriction * cb.ViscosityC * boundary);
    float cm = cb.ParticleRadius * 0.5;
    if (xp.y <= cb.BasinMinY + cm + 1e-4) vi.y = 0.0;
    if (xp.y < cb.WallTopY) {
        if (xp.x <= cb.BasinMinX + cm + 1e-4) vi.x = 0.0;
        else if (xp.x >= cb.BasinMaxX - cm - 1e-4) vi.x = 0.0;
        if (xp.z <= cb.BasinMinZ + cm + 1e-4) vi.z = 0.0;
        else if (xp.z >= cb.BasinMaxZ - cm - 1e-4) vi.z = 0.0;
    }
    float vs = length(vi);
    if (vs > cb.MaxVelocity) vi *= cb.MaxVelocity / vs;
    Velocities._data[original] = vec4(vi, 0.0);
    Positions._data[original] = vec4(xp, 1.0);
}
