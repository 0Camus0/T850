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

struct ObjectConstants {
    uint BodyCount;
    uint ObjectPad0;
    uint ObjectPad1;
    uint ObjectPad2;
};

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    texture3d<float> tex1 [[id(1)]];
    texture3d<float> tex2 [[id(2)]];
    texture3d<float, access::write> tex3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
    texture3d<float> tex5 [[id(5)]];
    constant ObjectConstants* ubo6 [[id(6)]];
    const device float4* ro7 [[id(7)]];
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

static bool IsBodyCell(constant FluidConstants* cb, const device uint* mask, constant ObjectConstants* obj,
                       int3 cell, thread uint& bodyIndex) {
    bodyIndex = 0u;
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= (int)cb->Width || cell.y >= (int)cb->Height || cell.z >= (int)cb->Depth) return false;
    const uint maskValue = mask[CellIndex(cb, cell)];
    if (maskValue < 2u) return false;
    bodyIndex = min(maskValue - 2u, obj->BodyCount - 1u);
    return true;
}

static float AlphaAt(constant FluidConstants* cb, texture3d<float> alphaTex, int3 cell) {
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= (int)cb->Width || cell.y >= (int)cb->Height || cell.z >= (int)cb->Depth) return 0.0f;
    return saturate(alphaTex.read(uint3(cell)).x);
}

static float Theta(float aL, float aAir) {
    return clamp((aL - 0.5f) / max(aL - aAir, 1e-4f), 0.1f, 1.0f);
}

static float PressureForFace(constant FluidConstants* cb, texture3d<float> presTex, texture3d<float> alphaTex,
                             const device uint* mask, int3 liquidCell, int3 otherCell) {
    if (IsLiquid(cb, alphaTex, mask, otherCell)) return presTex.read(uint3(otherCell)).x;
    const float pL = presTex.read(uint3(liquidCell)).x;
    return pL * (1.0f - 1.0f / Theta(AlphaAt(cb, alphaTex, liquidCell), AlphaAt(cb, alphaTex, otherCell)));
}

static float SolidBoundaryValue(constant FluidConstants* cb, const device uint* mask, constant ObjectConstants* obj,
                                const device float4* bodies, int3 solidCell, int axis) {
    uint bodyIndex = 0u;
    if (IsBodyCell(cb, mask, obj, solidCell, bodyIndex)) return bodies[bodyIndex][axis];
    return 0.0f;
}

static float FaceValue(constant FluidConstants* cb, texture3d<float> presTex, texture3d<float> alphaTex,
                       const device uint* mask, constant ObjectConstants* obj, const device float4* bodies,
                       int3 a, int3 b, int axis, float inputValue) {
    if (IsSolidCell(cb, mask, a)) return SolidBoundaryValue(cb, mask, obj, bodies, a, axis);
    if (IsSolidCell(cb, mask, b) && !(cb->OpenCeiling > 0.5f && IsAboveTop(cb, b)))
        return SolidBoundaryValue(cb, mask, obj, bodies, b, axis);
    const bool aLiquid = IsLiquid(cb, alphaTex, mask, a);
    const bool bLiquid = IsLiquid(cb, alphaTex, mask, b);
    if (!aLiquid && !bLiquid) return inputValue;
    float pA, pB;
    if (aLiquid) pA = presTex.read(uint3(a)).x;
    else pA = PressureForFace(cb, presTex, alphaTex, mask, b, a);
    if (bLiquid) pB = presTex.read(uint3(b)).x;
    else if (cb->OpenCeiling > 0.5f && IsAboveTop(cb, b)) pB = 0.0f;
    else pB = PressureForFace(cb, presTex, alphaTex, mask, a, b);
    return inputValue - cb->DeltaTime * (pB - pA) / cb->CellSize;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    const float4 velocity = args.tex1.read(gid);
    const float u = FaceValue(cb, args.tex2, args.tex5, args.ro4, args.ubo6, args.ro7, cell, cell + int3(1, 0, 0), 0, velocity.x);
    const float v = FaceValue(cb, args.tex2, args.tex5, args.ro4, args.ubo6, args.ro7, cell, cell + int3(0, 1, 0), 1, velocity.y);
    const float w = FaceValue(cb, args.tex2, args.tex5, args.ro4, args.ubo6, args.ro7, cell, cell + int3(0, 0, 1), 2, velocity.z);
    args.tex3.write(float4(clamp(u, -12.0f, 12.0f), clamp(v, -12.0f, 12.0f), clamp(w, -12.0f, 12.0f), 0.0f), gid);
}
