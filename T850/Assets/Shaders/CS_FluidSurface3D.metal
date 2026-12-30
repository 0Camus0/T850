#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct FluidConstants {
    uint Width;
    uint Height;
    uint Depth;
    uint Iteration;
    float DeltaTime;
    float CellSize;
    float Viscosity;
    float Gravity;
    float WindX;
    float WindY;
    float WindZ;
    float Damping;
    float SurfaceLevel;
    float TimeValue;
    float PressureScale;
    float Padding0;
    float OpenCeiling;
    float OpenCeilingPad0;
    float OpenCeilingPad1;
    float OpenCeilingPad2;
};

struct GeometryConstants {
    float BasinMinY;
    float WaterPlaneY;
    float WorldOriginX;
    float WorldOriginZ;
};

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    texture3d<float> tex1 [[id(1)]];
    texture3d<float> tex2 [[id(2)]];
    constant GeometryConstants* ubo3 [[id(3)]];
    texture2d<float, access::write> tex4 [[id(4)]];
    const device uint* ro5 [[id(5)]];
};

struct Column {
    float elevation;
    float bodyTop;
    float waterAbove;
    bool hasBody;
    bool wet;
};

static bool IsSolid(constant FluidConstants* cb, const device uint* mask, int3 cell) {
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= (int)cb->Width || cell.y >= (int)cb->Height || cell.z >= (int)cb->Depth)
        return true;
    return mask[(uint)cell.x + cb->Width * ((uint)cell.y + cb->Height * (uint)cell.z)] != 0u;
}

static Column ReadColumn(constant FluidConstants* cb, constant GeometryConstants* geo,
                         texture3d<float> alphaTex, const device uint* mask, int x, int z) {
    Column col;
    col.elevation = geo->WaterPlaneY;
    col.bodyTop = geo->WaterPlaneY;
    col.waterAbove = 0.0f;
    col.hasBody = false;
    col.wet = false;
    if (x < 0 || z < 0 || x >= (int)cb->Width || z >= (int)cb->Depth) return col;
    float water = 0.0f;
    float pendingSolid = 0.0f;
    bool belowOpen = false;
    bool inBody = false;
    for (uint j = 0; j < cb->Height; ++j) {
        const int3 c = int3(x, int(j), z);
        if (IsSolid(cb, mask, c)) {
            if (belowOpen) { col.hasBody = true; col.waterAbove = 0.0f; inBody = true; }
            if (inBody) col.bodyTop = geo->BasinMinY + float(j + 1u) * cb->CellSize;
            pendingSolid += 1.0f;
            belowOpen = false;
            continue;
        }
        inBody = false;
        belowOpen = true;
        const float a = saturate(alphaTex.read(uint3(x, int(j), z)).x);
        water += a;
        col.waterAbove += a;
        if (a >= 0.5f) { water += pendingSolid; pendingSolid = 0.0f; }
    }
    if (!col.hasBody) col.waterAbove = 0.0f;
    col.wet = water > 0.001f;
    if (col.wet) col.elevation = geo->BasinMinY + water * cb->CellSize;
    return col;
}

static constant int INPAINT_REACH = 8;

static float ColumnElevation(constant FluidConstants* cb, constant GeometryConstants* geo,
                             texture3d<float> alphaTex, const device uint* mask, int x, int z) {
    const Column own = ReadColumn(cb, geo, alphaTex, mask, x, z);
    if (!own.hasBody) return own.elevation;
    const int2 directions[8] = {
        int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1),
        int2(1, 1), int2(-1, 1), int2(1, -1), int2(-1, -1)};
    float sum = 0.0f;
    float count = 0.0f;
    for (int d = 0; d < 8; ++d) {
        for (int s = 1; s <= INPAINT_REACH; ++s) {
            const Column neighbour = ReadColumn(cb, geo, alphaTex, mask,
                                                x + directions[d].x * s, z + directions[d].y * s);
            if (neighbour.hasBody) continue;
            if (neighbour.wet) { sum += neighbour.elevation; count += 1.0f; }
            break;
        }
    }
    const float ring = count > 0.0f ? sum / count : own.elevation;
    const float overBody = own.bodyTop + own.waterAbove * cb->CellSize;
    return mix(ring, overBody, saturate(own.waterAbove));
}

static float SurfaceFoam(constant FluidConstants* cb, texture3d<float> velTex, int x, int z, int surfaceRow) {
    float divergence = 0.0f;
    const int3 hi = int3((int)cb->Width - 1, (int)cb->Height - 1, (int)cb->Depth - 1);
    x = clamp(x, 0, hi.x);
    z = clamp(z, 0, hi.z);
    for (int row = surfaceRow - 2; row <= surfaceRow; ++row) {
        const int3 c = int3(x, clamp(row, 0, hi.y), z);
        const float3 plus = velTex.read(uint3(c)).xyz;
        float uMinus = 0.0f, vMinus = 0.0f, wMinus = 0.0f;
        if (c.x > 0) uMinus = velTex.read(uint3(c - int3(1, 0, 0))).x;
        if (c.y > 0) vMinus = velTex.read(uint3(c - int3(0, 1, 0))).y;
        if (c.z > 0) wMinus = velTex.read(uint3(c - int3(0, 0, 1))).z;
        divergence += ((plus.x - uMinus) + (plus.y - vMinus) + (plus.z - wMinus)) / cb->CellSize;
    }
    return saturate(divergence * 0.35f);
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               uint3 gtid [[thread_position_in_threadgroup]],
               uint3 groupId [[threadgroup_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    threadgroup float s_elevation[10][10];
    const uint flat = gtid.x + 8u * gtid.y;
    for (uint slot = flat; slot < 100u; slot += 64u) {
        const int tx = int(slot % 10u);
        const int tz = int(slot / 10u);
        s_elevation[tz][tx] = ColumnElevation(cb, args.ubo3, args.tex2, args.ro5,
                                              int(groupId.x) * 8 + tx - 1, int(groupId.y) * 8 + tz - 1);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (gid.x >= cb->Width || gid.y >= cb->Depth) return;
    const int cx = (int)gid.x;
    const int cz = (int)gid.y;
    float e[3][3];
    for (int dz = -1; dz <= 1; ++dz)
    for (int dx = -1; dx <= 1; ++dx)
        e[dz + 1][dx + 1] = s_elevation[int(gtid.y) + 1 + dz][int(gtid.x) + 1 + dx];
    const float elevation = (1.0f / 16.0f) *
        (e[0][0] + 2.0f * e[0][1] + e[0][2] +
         2.0f * e[1][0] + 4.0f * e[1][1] + 2.0f * e[1][2] +
         e[2][0] + 2.0f * e[2][1] + e[2][2]);
    const float height = elevation - args.ubo3->WaterPlaneY;
    const float slopeX = (1.0f / 8.0f) * 0.5f *
        ((e[0][2] + 2.0f * e[1][2] + e[2][2]) - (e[0][0] + 2.0f * e[1][0] + e[2][0]));
    const float slopeZ = (1.0f / 8.0f) * 0.5f *
        ((e[2][0] + 2.0f * e[2][1] + e[2][2]) - (e[0][0] + 2.0f * e[0][1] + e[0][2]));
    const int surfaceRow = clamp(int((elevation - args.ubo3->BasinMinY) / cb->CellSize),
                                 1, (int)cb->Height - 1);
    const float foam = (SurfaceFoam(cb, args.tex1, cx - 1, cz, surfaceRow) +
                        SurfaceFoam(cb, args.tex1, cx, cz, surfaceRow) +
                        SurfaceFoam(cb, args.tex1, cx + 1, cz, surfaceRow)) * (1.0f / 3.0f);
    args.tex4.write(float4(height, foam, slopeX, slopeZ), gid.xy);
}
