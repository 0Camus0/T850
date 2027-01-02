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
    texture3d<float> tex5 [[id(5)]];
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

static bool IsAboveTop(constant FluidConstants* cb, int3 cell) {
    return cell.y >= (int)cb->Height && cell.x >= 0 && cell.x < (int)cb->Width &&
           cell.z >= 0 && cell.z < (int)cb->Depth;
}

static bool IsLiquid(constant FluidConstants* cb, texture3d<float> alphaTex, const device uint* mask, int3 cell) {
    if (IsSolidCell(cb, mask, cell)) return false;
    return saturate(alphaTex.read(uint3(cell)).x) >= T8_LIQUID_THRESHOLD;
}

static float AlphaAt(constant FluidConstants* cb, texture3d<float> alphaTex, int3 cell) {
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= (int)cb->Width || cell.y >= (int)cb->Height || cell.z >= (int)cb->Depth) return 0.0f;
    return saturate(alphaTex.read(uint3(cell)).x);
}

static float Theta(float aL, float aN) {
    return clamp((aL - 0.5f) / max(aL - aN, 1e-4f), 0.1f, 1.0f);
}

static void AccumulateNeighbour(constant FluidConstants* cb, texture3d<float> presTex, texture3d<float> alphaTex,
                                const device uint* mask, int3 n, float aC, thread float& sum, thread float& diag) {
    if (cb->OpenCeiling > 0.5f && IsAboveTop(cb, n)) { diag += 1.0f; return; }
    if (IsSolidCell(cb, mask, n)) return;
    if (IsLiquid(cb, alphaTex, mask, n)) { sum += presTex.read(uint3(n)).x; diag += 1.0f; return; }
    diag += 1.0f / Theta(aC, AlphaAt(cb, alphaTex, n));
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    if (!IsLiquid(cb, args.tex5, args.ro4, cell)) { args.tex3.write(0.0f, gid); return; }
    const float center = args.tex1.read(uint3(cell)).x;
    if ((((int)cell.x + (int)cell.y + (int)cell.z) & 1) != int(cb->Iteration & 1u)) {
        args.tex3.write(center, gid); return;
    }
    const float aC = AlphaAt(cb, args.tex5, cell);
    float sum = 0.0f;
    float diag = 0.0f;
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(-1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(0, 1, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(0, -1, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(0, 0, 1), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex5, args.ro4, cell + int3(0, 0, -1), aC, sum, diag);
    const float divergence = args.tex2.read(uint3(cell)).x;
    const float target = diag > 0.0f ? (sum - divergence * cb->PressureScale) / diag : 0.0f;
    const float omega = clamp(cb->Padding0, 0.05f, 1.99f);
    args.tex3.write(mix(center, target, omega), gid);
}
