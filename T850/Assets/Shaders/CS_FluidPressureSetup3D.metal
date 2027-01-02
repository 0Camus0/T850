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
    texture3d<float> tex3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
    device float* rw5 [[id(5)]];
    device float2* rw6 [[id(6)]];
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

// Packed layout, see CS_FluidPressureSetup3D.hlsl.
static uint HalfWidth(constant FluidConstants* cb) { return (cb->Width + 1u) / 2u; }
static uint RowStride(constant FluidConstants* cb) { return HalfWidth(cb) + 2u; }
static uint SliceStride(constant FluidConstants* cb) { return RowStride(cb) * (cb->Height + 2u); }
static uint ColourStride(constant FluidConstants* cb) { return SliceStride(cb) * (cb->Depth + 2u); }
static uint PackedIndex(constant FluidConstants* cb, uint i, uint y, uint z) { return (i + 1u) + RowStride(cb) * (y + 1u) + SliceStride(cb) * (z + 1u); }

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    const uint index = ((gid.x + gid.y + gid.z) & 1u) * ColourStride(cb) + PackedIndex(cb, gid.x >> 1u, gid.y, gid.z);
    if (!IsLiquid(cb, args.tex3, args.ro4, cell)) { args.rw5[index] = 0.0f; args.rw6[index] = float2(0.0f, 0.0f); return; }
    const float center = args.tex1.read(gid).x;
    const float aC = AlphaAt(cb, args.tex3, cell);
    float sum = 0.0f;
    float diag = 0.0f;
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(-1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(0, 1, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(0, -1, 0), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(0, 0, 1), aC, sum, diag);
    AccumulateNeighbour(cb, args.tex1, args.tex3, args.ro4, cell + int3(0, 0, -1), aC, sum, diag);
    const float divergence = args.tex2.read(gid).x;
    args.rw5[index] = center;
    args.rw6[index] = float2(divergence, diag);
}
