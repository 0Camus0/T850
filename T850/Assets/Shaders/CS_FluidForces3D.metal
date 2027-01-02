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
    float ForcingAmplitude;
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
    texture3d<float> tex4 [[id(4)]];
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

static constant float AIR_DENSITY = 1.2f;
static constant float WIND_DRAG_COEFFICIENT = 1.3e-3f;
static constant float WATER_DENSITY = 1000.0f;

static float AlphaAt(constant FluidConstants* cb, texture3d<float> tex, const device uint* mask, int3 cell) {
    if (IsSolidCell(cb, mask, cell)) return 0.0f;
    return saturate(tex.read(uint3(cell)).x);
}

static bool IsTopWetFace(constant FluidConstants* cb, texture3d<float> tex, const device uint* mask,
                         int3 cell, int3 across) {
    const int3 up = int3(0, 1, 0);
    const float wet = 0.5f * (AlphaAt(cb, tex, mask, cell) + AlphaAt(cb, tex, mask, cell + across));
    const float above = 0.5f * (AlphaAt(cb, tex, mask, cell + up) + AlphaAt(cb, tex, mask, cell + across + up));
    return wet >= 0.5f && above < 0.5f;
}

static float NeighbourComponent(constant FluidConstants* cb, texture3d<float> tex, int3 n, int c, float centre) {
    const int3 dim = int3((int)cb->Width, (int)cb->Height, (int)cb->Depth);
    if (c == 0) {
        if (n.x < 0 || n.x > dim.x - 1) return centre;
        n.y = clamp(n.y, 0, dim.y - 1);
        n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).x;
    }
    if (c == 1) {
        if (n.y < 0 || n.y > dim.y - 1) return centre;
        n.x = clamp(n.x, 0, dim.x - 1);
        n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).y;
    }
    if (n.z < 0 || n.z > dim.z - 1) return centre;
    n.x = clamp(n.x, 0, dim.x - 1);
    n.y = clamp(n.y, 0, dim.y - 1);
    return tex.read(uint3(n)).z;
}

static float LaplacianComponent(constant FluidConstants* cb, texture3d<float> tex, int3 cell, int c, float centre) {
    float sum = 0.0f;
    sum += NeighbourComponent(cb, tex, cell + int3(1, 0, 0), c, centre);
    sum += NeighbourComponent(cb, tex, cell - int3(1, 0, 0), c, centre);
    sum += NeighbourComponent(cb, tex, cell + int3(0, 1, 0), c, centre);
    sum += NeighbourComponent(cb, tex, cell - int3(0, 1, 0), c, centre);
    sum += NeighbourComponent(cb, tex, cell + int3(0, 0, 1), c, centre);
    sum += NeighbourComponent(cb, tex, cell - int3(0, 0, 1), c, centre);
    return sum - 6.0f * centre;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    const float4 centre = args.tex1.read(uint3(cell));
    float u = 0.0f, v = 0.0f, w = 0.0f;
    const float diffusion = min(cb->Viscosity * cb->DeltaTime / (cb->CellSize * cb->CellSize), 1.0f / 6.0f);
    if (!IsSolidFace(cb, args.ro3, cell, 0)) u = centre.x + LaplacianComponent(cb, args.tex1, cell, 0, centre.x) * diffusion;
    if (!IsSolidFace(cb, args.ro3, cell, 1)) v = centre.y + LaplacianComponent(cb, args.tex1, cell, 1, centre.y) * diffusion;
    if (!IsSolidFace(cb, args.ro3, cell, 2)) w = centre.z + LaplacianComponent(cb, args.tex1, cell, 2, centre.z) * diffusion;
    if (!IsSolidFace(cb, args.ro3, cell, 1)) v -= cb->Gravity * cb->DeltaTime;
    const float windSpeed = length(float2(cb->WindX, cb->WindZ));
    if (windSpeed > 0.0f) {
        const float windAccel = AIR_DENSITY * WIND_DRAG_COEFFICIENT * windSpeed / (WATER_DENSITY * cb->CellSize);
        if (!IsSolidFace(cb, args.ro3, cell, 0) && IsTopWetFace(cb, args.tex4, args.ro3, cell, int3(1, 0, 0)))
            u += windAccel * cb->WindX * cb->DeltaTime;
        if (!IsSolidFace(cb, args.ro3, cell, 2) && IsTopWetFace(cb, args.tex4, args.ro3, cell, int3(0, 0, 1)))
            w += windAccel * cb->WindZ * cb->DeltaTime;
    }
    const float surfaceY = cb->SurfaceLevel * float(cb->Height);
    if (float(gid.y) > surfaceY - 2.0f) {
        const float gain = max(cb->ForcingAmplitude, 0.0f) * cb->DeltaTime;
        const float stirX = sin(cb->TimeValue * 0.9f + float(gid.x) * 0.31f + float(gid.z) * 0.17f);
        const float stirZ = cos(cb->TimeValue * 0.7f + float(gid.z) * 0.29f + float(gid.x) * 0.13f);
        if (!IsSolidFace(cb, args.ro3, cell, 0)) u += stirX * 0.45f * gain;
        if (!IsSolidFace(cb, args.ro3, cell, 2)) w += stirZ * 0.45f * gain;
        if (!IsSolidFace(cb, args.ro3, cell, 1)) v += stirX * stirZ * 0.25f * gain;
    }
    const float damp = saturate(1.0f - cb->Damping * cb->DeltaTime);
    args.tex2.write(float4(clamp(u * damp, -12.0f, 12.0f), clamp(v * damp, -12.0f, 12.0f),
                           clamp(w * damp, -12.0f, 12.0f), 0.0f), gid);
}
