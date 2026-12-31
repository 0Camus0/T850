#version 430
// GENERATED from CS_PbfSortedSolve.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=255bdf980f93423b2249b937784570ad4286eb521243e8898b3ce35fbf8f838f; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
layout(binding = 2, std430) readonly buffer SortedPositionsInBuf { vec4 _data[]; } SortedPositionsIn;
layout(binding = 3, std430) readonly buffer SortedIdsBuf { uint _data[]; } SortedIds;
layout(binding = 4, std430) readonly buffer SortedLambdaBuf { vec4 _data[]; } SortedLambda;
struct SolidBox { vec4 lo; vec4 hi; };
layout(binding = 5, std430) readonly buffer SolidBoxesBuf { SolidBox _data[]; } SolidBoxes;
layout(binding = 6, std430) buffer SortedPositionsOutBuf { vec4 _data[]; } SortedPositionsOut;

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
float BoundarySlope(float u) {
    float w = 1.0 - u * u, w2 = w * w;
    return -(315.0 / (256.0 * cb.SmoothingRadius)) * w2 * w2;
}
vec3 BoundaryGradient(float d, vec3 n) {
    if (d <= 0.0 || d >= cb.SmoothingRadius) return vec3(0.0);
    return BoundarySlope(d / cb.SmoothingRadius) * n;
}
vec3 BoundaryGradientBasin(vec3 p) {
    vec3 g = vec3(0.0);
    if (p.x > cb.BasinMinX && p.x < cb.BasinMaxX && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ)
        g += BoundaryGradient(p.y - cb.BasinMinY, vec3(0.0, 1.0, 0.0));
    if (p.y < cb.WallTopY && p.z > cb.BasinMinZ && p.z < cb.BasinMaxZ) {
        g += BoundaryGradient(p.x - cb.BasinMinX, vec3(1.0, 0.0, 0.0));
        g += BoundaryGradient(cb.BasinMaxX - p.x, vec3(-1.0, 0.0, 0.0));
    }
    if (p.y < cb.WallTopY && p.x > cb.BasinMinX && p.x < cb.BasinMaxX) {
        g += BoundaryGradient(p.z - cb.BasinMinZ, vec3(0.0, 0.0, 1.0));
        g += BoundaryGradient(cb.BasinMaxZ - p.z, vec3(0.0, 0.0, -1.0));
    }
    return g;
}
vec3 BoundaryGradientBox(vec3 p, vec3 lo, vec3 hi) {
    vec3 dv = p - clamp(p, lo, hi); float d = length(dv);
    if (d <= 1e-5 || d >= cb.SmoothingRadius) return vec3(0.0);
    return BoundaryGradient(d, dv / d);
}
vec3 Collide(vec3 p, vec3 prev) {
    float m = cb.ParticleRadius * 0.5;
    bool insideFootprint = p.x > cb.BasinMinX - m && p.x < cb.BasinMaxX + m &&
                           p.z > cb.BasinMinZ - m && p.z < cb.BasinMaxZ + m;
    if (insideFootprint) {
        p.y = max(p.y, cb.BasinMinY + m);
        if (p.y < cb.WallTopY) {
            p.x = clamp(p.x, cb.BasinMinX + m, cb.BasinMaxX - m);
            p.z = clamp(p.z, cb.BasinMinZ + m, cb.BasinMaxZ - m);
        }
    } else {
        p.y = max(p.y, cb.WaterPlaneY + 0.16 + m);
    }
    for (uint b = 0u; b < cb.BoxCount; ++b) {
        vec3 lo = SolidBoxes._data[b].lo.xyz, hi = SolidBoxes._data[b].hi.xyz;
        if (p.x <= lo.x || p.x >= hi.x || p.y <= lo.y || p.y >= hi.y || p.z <= lo.z || p.z >= hi.z) continue;
        int axis = -1; float push = 0.0, sign = 0.0;
        if (prev.x <= lo.x)      { axis = 0; sign = -1.0; push = p.x - lo.x; }
        else if (prev.x >= hi.x) { axis = 0; sign =  1.0; push = hi.x - p.x; }
        else if (prev.y <= lo.y) { axis = 1; sign = -1.0; push = p.y - lo.y; }
        else if (prev.y >= hi.y) { axis = 1; sign =  1.0; push = hi.y - p.y; }
        else if (prev.z <= lo.z) { axis = 2; sign = -1.0; push = p.z - lo.z; }
        else if (prev.z >= hi.z) { axis = 2; sign =  1.0; push = hi.z - p.z; }
        if (axis < 0) {
            float dxLo = p.x - lo.x, dxHi = hi.x - p.x;
            float dyLo = p.y - lo.y, dyHi = hi.y - p.y;
            float dzLo = p.z - lo.z, dzHi = hi.z - p.z;
            float best = dxLo; axis = 0; sign = -1.0;
            if (dxHi < best) { best = dxHi; axis = 0; sign = 1.0; }
            if (dyLo < best) { best = dyLo; axis = 1; sign = -1.0; }
            if (dyHi < best) { best = dyHi; axis = 1; sign = 1.0; }
            if (dzLo < best) { best = dzLo; axis = 2; sign = -1.0; }
            if (dzHi < best) { best = dzHi; axis = 2; sign = 1.0; }
            push = best;
        }
        push = min(push + m, cb.ParticleRadius * 0.05);
        if (axis == 0) p.x += sign * push;
        else if (axis == 1) p.y += sign * push;
        else p.z += sign * push;
    }
    return p;
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= cb.ParticleCount) return;
    if (SortedPositionsIn._data[i].w < 0.5) { SortedPositionsOut._data[i] = vec4(SortedPositionsIn._data[i].xyz, 0.0); return; }
    vec3 pi = SortedPositionsIn._data[i].xyz;
    float lambdaI = SortedLambda._data[i].x;
    float dq = 0.3 * cb.SmoothingRadius;
    float wDq = Poly6Scaled(dq * dq);
    float invWDq = wDq > 1e-12 ? 1.0 / wDq : 0.0;
    ivec3 c = PbfCellOf(pi);
    vec3 dp = vec3(0.0);
    float h2 = cb.SmoothingRadius * cb.SmoothingRadius;
    uint x0 = uint(max(c.x - 1, 0)), x1 = uint(min(c.x + 1, int(cb.GridX) - 1));
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= int(cb.GridY) || gz >= int(cb.GridZ)) continue;
        uint row = cb.GridX * (uint(gy) + cb.GridY * uint(gz));
        for (uint k = CellStart._data[row + x0]; k < CellStart._data[row + x1 + 1u]; ++k) {
            if (k == i) continue;
            vec3 d = PairOffset(pi - SortedPositionsIn._data[k].xyz, SortedIds._data[i], SortedIds._data[k]);
            float r2 = dot(d, d);
            if (r2 >= h2) continue;
            vec3 g = SpikyGrad(d);
            float scorr = r2 < 0.81 * cb.ParticleRadius * cb.ParticleRadius
                ? -cb.ArtPressureK * pow(Poly6Scaled(r2) * invWDq, cb.ArtPressureN) : 0.0;
            dp += (lambdaI + SortedLambda._data[k].x + scorr) * g;
        }
    }
    dp += (2.0 * lambdaI) * BoundaryGradientBasin(pi);
    for (uint b = 0u; b < cb.BoxCount; ++b)
        dp += (2.0 * lambdaI) * BoundaryGradientBox(pi, SolidBoxes._data[b].lo.xyz, SolidBoxes._data[b].hi.xyz);
    dp *= (1.0 / cb.RestDensity);
    float maxStep = cb.ParticleRadius * 0.1;
    float l = length(dp);
    if (l > maxStep) dp *= maxStep / l;
    SortedPositionsOut._data[i] = vec4(Collide(pi + dp, pi), 1.0);
}
