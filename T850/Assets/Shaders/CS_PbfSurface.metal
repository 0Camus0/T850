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

struct T850Args {
    constant PbfConstants* ubo0 [[id(0)]];
    const device float4* ro1 [[id(1)]];
    device int* rw3 [[id(2)]];
    texture2d<float, access::write> tex4 [[id(3)]];
};

static constant uint MODE_COLUMN = 0u;
static constant uint MODE_SLOPE = 1u;

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfConstants* cb = args.ubo0;
    const uint sw = cb->SurfaceWidth;
    const uint sd = cb->SurfaceDepth;
    if (cb->Iteration == MODE_COLUMN) {
        const uint i = gid.x;
        if (i >= cb->ParticleCount) return;
        const float3 p = args.ro1[i].xyz;
        const float cellX = (cb->BasinMaxX - cb->BasinMinX) / max((float)sw - 1.0f, 1.0f);
        const float cellZ = (cb->BasinMaxZ - cb->BasinMinZ) / max((float)sd - 1.0f, 1.0f);
        const float u = (p.x - cb->BasinMinX) / cellX;
        const float v = (p.z - cb->BasinMinZ) / cellZ;
        const int ctx = (int)floor(u);
        const int ctz = (int)floor(v);
        const float radiusTexels = 2.0f;
        const float radius2 = radiusTexels * radiusTexels;
        for (int dz = -2; dz <= 2; ++dz)
        for (int dx = -2; dx <= 2; ++dx) {
            const int tx = ctx + dx;
            const int tz = ctz + dz;
            if (tx < 0 || tz < 0 || tx >= (int)sw || tz >= (int)sd) continue;
            const float ddx = u - (float)tx;
            const float ddz = v - (float)tz;
            const float r2 = ddx * ddx + ddz * ddz;
            if (r2 > radius2) continue;
            const float w = 1.0f - r2 / radius2;
            if (w <= 0.0f) continue;
            const uint slot = (uint)tx + sw * (uint)tz;
            const float h = max(p.y - cb->BasinMinY, 0.0f);
            atomic_fetch_max_explicit((device atomic_int*)&args.rw3[slot * 2u + 0u], as_type<int>(h), memory_order_relaxed);
            atomic_fetch_add_explicit((device atomic_int*)&args.rw3[slot * 2u + 1u], (int)max(w * 256.0f, 1.0f), memory_order_relaxed);
        }
        return;
    }
    const uint slot = gid.x;
    if (slot >= sw * sd) return;
    const uint tx = slot % sw;
    const uint tz = slot / sw;
    const float cellX = (cb->BasinMaxX - cb->BasinMinX) / max((float)sw - 1.0f, 1.0f);
    const float cellZ = (cb->BasinMaxZ - cb->BasinMinZ) / max((float)sd - 1.0f, 1.0f);
    const float hMax = as_type<float>(args.rw3[slot * 2u + 0u]);
    const float wSum = (float)args.rw3[slot * 2u + 1u];
    const bool wetColumn = wSum > 0.5f;
    float h = 0.0f;
    float wAcc = 0.0f;
    for (int oz = -1; oz <= 1; ++oz)
    for (int ox = -1; ox <= 1; ++ox) {
        const int sx = (int)tx + ox;
        const int sz = (int)tz + oz;
        if (sx < 0 || sz < 0 || sx >= (int)sw || sz >= (int)sd) continue;
        const uint sIdx = (uint)sx + sw * (uint)sz;
        const float ws = (float)args.rw3[sIdx * 2u + 1u];
        if (ws <= 0.5f) continue;
        const float hs = as_type<float>(args.rw3[sIdx * 2u + 0u]);
        const float wgt = (ox == 0 && oz == 0) ? 4.0f : ((ox == 0 || oz == 0) ? 2.0f : 1.0f);
        h += hs * wgt;
        wAcc += wgt;
    }
    h = (wAcc > 0.0f) ? ((h / wAcc) + cb->BasinMinY - cb->WaterPlaneY) : 0.0f;
    const uint xm = tx > 0u ? slot - 1u : slot;
    const uint xp = tx + 1u < sw ? slot + 1u : slot;
    const uint zm = tz > 0u ? slot - sw : slot;
    const uint zp = tz + 1u < sd ? slot + sw : slot;
    const float wxm = (float)args.rw3[xm * 2u + 1u];
    const float wxp = (float)args.rw3[xp * 2u + 1u];
    const float wzm = (float)args.rw3[zm * 2u + 1u];
    const float wzp = (float)args.rw3[zp * 2u + 1u];
    const float hxm = wxm > 0.5f ? (as_type<float>(args.rw3[xm * 2u + 0u]) + cb->BasinMinY - cb->WaterPlaneY) : h;
    const float hxp = wxp > 0.5f ? (as_type<float>(args.rw3[xp * 2u + 0u]) + cb->BasinMinY - cb->WaterPlaneY) : h;
    const float hzm = wzm > 0.5f ? (as_type<float>(args.rw3[zm * 2u + 0u]) + cb->BasinMinY - cb->WaterPlaneY) : h;
    const float hzp = wzp > 0.5f ? (as_type<float>(args.rw3[zp * 2u + 0u]) + cb->BasinMinY - cb->WaterPlaneY) : h;
    const float hx = (hxp - hxm) / (2.0f * cellX);
    const float hz = (hzp - hzm) / (2.0f * cellZ);
    const bool wet = wetColumn || wAcc > 0.0f;
    args.tex4.write(float4(wet ? h : 0.0f, 0.0f, wet ? hx : 0.0f, wet ? hz : 0.0f), uint2(tx, tz));
}
