#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 4 4 4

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

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    texture3d<float> tex1 [[id(1)]];
    texture3d<float> tex2 [[id(2)]];
    texture3d<float, access::write> tex3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
};

static uint CellIndex(constant FluidConstants* cb, int3 cell) {
    return (uint)cell.x + cb->Width * ((uint)cell.y + cb->Height * (uint)cell.z);
}

static bool IsSolidCell(constant FluidConstants* cb, const device uint* mask, int3 cell) {
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= (int)cb->Width || cell.y >= (int)cb->Height || cell.z >= (int)cb->Depth)
        return true;
    return mask[CellIndex(cb, cell)] != 0u;
}

static bool IsSolidFace(constant FluidConstants* cb, const device uint* mask, int3 a, int axis) {
    if (IsSolidCell(cb, mask, a)) return true;
    int3 b = a;
    if (axis == 0) b.x += 1; else if (axis == 1) b.y += 1; else b.z += 1;
    return IsSolidCell(cb, mask, b);
}

static constant float T8_LIQUID_THRESHOLD = 0.5f;

static bool InRange(constant FluidConstants* cb, int3 cell) {
    return cell.x >= 0 && cell.y >= 0 && cell.z >= 0 &&
           cell.x < (int)cb->Width && cell.y < (int)cb->Height && cell.z < (int)cb->Depth;
}

static bool IsLiquidCell(constant FluidConstants* cb, texture3d<float> alphaTex, const device uint* mask, int3 cell) {
    if (!InRange(cb, cell) || mask[CellIndex(cb, cell)] != 0u) return false;
    return saturate(alphaTex.read(uint3(cell)).x) >= T8_LIQUID_THRESHOLD;
}

static bool IsLiquidFace(constant FluidConstants* cb, texture3d<float> alphaTex, const device uint* mask, int3 a, int axis) {
    if (IsSolidFace(cb, mask, a, axis)) return false;
    if (IsLiquidCell(cb, alphaTex, mask, a)) return true;
    int3 b = a;
    if (axis == 0) b.x += 1; else if (axis == 1) b.y += 1; else b.z += 1;
    return IsLiquidCell(cb, alphaTex, mask, b);
}

static float FetchComponent(constant FluidConstants* cb, texture3d<float> tex, int3 n, int c) {
    const int3 dim = int3((int)cb->Width, (int)cb->Height, (int)cb->Depth);
    if (c == 0) {
        if (n.x < 0 || n.x > dim.x - 1) return 0.0f;
        n.y = clamp(n.y, 0, dim.y - 1); n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).x;
    }
    if (c == 1) {
        if (n.y < 0 || n.y > dim.y - 1) return 0.0f;
        n.x = clamp(n.x, 0, dim.x - 1); n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).y;
    }
    if (n.z < 0 || n.z > dim.z - 1) return 0.0f;
    n.x = clamp(n.x, 0, dim.x - 1); n.y = clamp(n.y, 0, dim.y - 1);
    return tex.read(uint3(n)).z;
}

static void Accumulate(constant FluidConstants* cb, texture3d<float> velTex, texture3d<float> alphaTex,
                       const device uint* mask, int3 n, int c, thread float& sum, thread uint& count) {
    if (!InRange(cb, n) || !IsLiquidFace(cb, alphaTex, mask, n, c)) return;
    sum += FetchComponent(cb, velTex, n, c);
    ++count;
}

static float ExtrapolateComponent(constant FluidConstants* cb, texture3d<float> velTex, texture3d<float> alphaTex,
                                  const device uint* mask, int3 cell, int c) {
    float sum = 0.0f; uint count = 0u;
    Accumulate(cb, velTex, alphaTex, mask, cell + int3(1, 0, 0), c, sum, count);
    Accumulate(cb, velTex, alphaTex, mask, cell - int3(1, 0, 0), c, sum, count);
    Accumulate(cb, velTex, alphaTex, mask, cell + int3(0, 1, 0), c, sum, count);
    Accumulate(cb, velTex, alphaTex, mask, cell - int3(0, 1, 0), c, sum, count);
    Accumulate(cb, velTex, alphaTex, mask, cell + int3(0, 0, 1), c, sum, count);
    Accumulate(cb, velTex, alphaTex, mask, cell - int3(0, 0, 1), c, sum, count);
    return count > 0u ? sum / float(count) : 0.0f;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    const float4 input = args.tex1.read(uint3(cell));
    float u = input.x, v = input.y, w = input.z;
    if (!IsSolidFace(cb, args.ro4, cell, 0) && !IsLiquidFace(cb, args.tex2, args.ro4, cell, 0))
        u = ExtrapolateComponent(cb, args.tex1, args.tex2, args.ro4, cell, 0);
    if (!IsSolidFace(cb, args.ro4, cell, 1) && !IsLiquidFace(cb, args.tex2, args.ro4, cell, 1))
        v = ExtrapolateComponent(cb, args.tex1, args.tex2, args.ro4, cell, 1);
    if (!IsSolidFace(cb, args.ro4, cell, 2) && !IsLiquidFace(cb, args.tex2, args.ro4, cell, 2))
        w = ExtrapolateComponent(cb, args.tex1, args.tex2, args.ro4, cell, 2);
    args.tex3.write(float4(u, v, w, 0.0f), gid);
}
