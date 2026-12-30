#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct PbfConstants {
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
};

struct SolidBox { float4 lo; float4 hi; };

struct T850Args {
    constant PbfConstants* ubo0 [[id(0)]];
    device float4* rw1 [[id(1)]];
    device float4* rw2 [[id(2)]];
    device float4* rw3 [[id(3)]];
    const device SolidBox* ro4 [[id(4)]];
    const device float4* ro5 [[id(5)]];
};
static float3 Collide(constant PbfConstants* cb, const device SolidBox* boxes, float3 p, float3 prev) {
    const float m = cb->ParticleRadius * 0.5f;
    const bool insideFootprint = p.x > cb->BasinMinX - m && p.x < cb->BasinMaxX + m &&
                                 p.z > cb->BasinMinZ - m && p.z < cb->BasinMaxZ + m;
    if (insideFootprint) {
        p.y = max(p.y, cb->BasinMinY + m);
        if (p.y < cb->WallTopY) {
            p.x = clamp(p.x, cb->BasinMinX + m, cb->BasinMaxX - m);
            p.z = clamp(p.z, cb->BasinMinZ + m, cb->BasinMaxZ - m);
        }
    } else {
        const float deckY = cb->WaterPlaneY + 0.16f;
        p.y = max(p.y, deckY + m);
    }
    for (uint b = 0u; b < cb->BoxCount; ++b) {
        const float3 lo = boxes[b].lo.xyz;
        const float3 hi = boxes[b].hi.xyz;
        if (p.x <= lo.x || p.x >= hi.x || p.y <= lo.y || p.y >= hi.y || p.z <= lo.z || p.z >= hi.z) continue;
        int axis = -1; float push = 0.0f; float sign = 0.0f;
        if (prev.x <= lo.x)      { axis = 0; sign = -1.0f; push = p.x - lo.x; }
        else if (prev.x >= hi.x) { axis = 0; sign =  1.0f; push = hi.x - p.x; }
        else if (prev.y <= lo.y) { axis = 1; sign = -1.0f; push = p.y - lo.y; }
        else if (prev.y >= hi.y) { axis = 1; sign =  1.0f; push = hi.y - p.y; }
        else if (prev.z <= lo.z) { axis = 2; sign = -1.0f; push = p.z - lo.z; }
        else if (prev.z >= hi.z) { axis = 2; sign =  1.0f; push = hi.z - p.z; }
        if (axis < 0) {
            const float dxLo = p.x - lo.x, dxHi = hi.x - p.x;
            const float dyLo = p.y - lo.y, dyHi = hi.y - p.y;
            const float dzLo = p.z - lo.z, dzHi = hi.z - p.z;
            float best = dxLo; axis = 0; sign = -1.0f;
            if (dxHi < best) { best = dxHi; axis = 0; sign = 1.0f; }
            if (dyLo < best) { best = dyLo; axis = 1; sign = -1.0f; }
            if (dyHi < best) { best = dyHi; axis = 1; sign = 1.0f; }
            if (dzLo < best) { best = dzLo; axis = 2; sign = -1.0f; }
            if (dzHi < best) { best = dzHi; axis = 2; sign = 1.0f; }
            push = best;
        }
        push = min(push + m, cb->ParticleRadius * 0.05f);
        if (axis == 0) p.x += sign * push;
        else if (axis == 1) p.y += sign * push;
        else p.z += sign * push;
    }
    return p;
}


kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    if (args.rw1[i].w < 0.5f) {
        args.rw3[i] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        args.rw2[i] = float4(args.rw1[i].xyz, 0.0f);
        return;
    }
    float3 v = args.rw3[i].xyz;
    v.y -= cb->Gravity * cb->DeltaTime;
    {
        const float3 p0 = args.rw1[i].xyz;
        const float windSpeed = length(float2(cb->WindX, cb->WindZ));
        const float neighbours = args.ro5[i].w;
        const bool freeSurface = neighbours > 0.5f && neighbours < 27.0f;
        if (windSpeed > 0.0f && freeSurface && p0.y > cb->WaterPlaneY - cb->ParticleRadius) {
            const float3 windDir = float3(cb->WindX / windSpeed, 0.0f, cb->WindZ / windSpeed);
            const float3 rel = windDir * windSpeed - v;
            const float drag = cb->WindStrength * 1.56e-6f * length(rel.xz) / max(cb->ParticleRadius, 1.0e-4f);
            v += float3(rel.x, 0.0f, rel.z) * min(drag * cb->DeltaTime, 0.5f);
        }
    }
    const float speed = length(v);
    if (speed > cb->MaxVelocity) v *= cb->MaxVelocity / speed;
    args.rw3[i] = float4(v, 0.0f);
    const float3 p = args.rw1[i].xyz + v * cb->DeltaTime;
    args.rw2[i] = float4(Collide(cb, args.ro4, p, args.rw1[i].xyz), 1.0f);
}
