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
    texture3d<float, access::write> tex2 [[id(2)]];
    const device uint* ro3 [[id(3)]];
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

static float DownFlux(constant FluidConstants* cb, texture3d<float> tex, const device uint* mask, int3 lower) {
    const int3 upper = lower + int3(0, 1, 0);
    if (IsSolidCell(cb, mask, lower) || IsSolidCell(cb, mask, upper)) return 0.0f;
    const float c = saturate(cb->Padding0 * cb->DeltaTime / cb->CellSize);
    const float alphaLower = saturate(tex.read(uint3(lower)).x);
    const float alphaUpper = saturate(tex.read(uint3(upper)).x);
    return c * (1.0f - alphaLower) * alphaUpper;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    if (IsSolidCell(cb, args.ro3, cell)) { args.tex2.write(0.0f, gid); return; }
    const float alpha = saturate(args.tex1.read(uint3(cell)).x);
    args.tex2.write(saturate(alpha + DownFlux(cb, args.tex1, args.ro3, cell) -
                             DownFlux(cb, args.tex1, args.ro3, cell - int3(0, 1, 0))), gid);
}
