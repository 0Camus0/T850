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

static float AlphaAt(constant FluidConstants* cb, texture3d<float> tex, const device uint* mask, int3 cell) {
    if (IsSolidCell(cb, mask, cell)) return 0.0f;
    return saturate(tex.read(uint3(cell)).x);
}

static float FaceVelocity(constant FluidConstants* cb, texture3d<float> tex, int3 n, int c) {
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

static float FaceFluxOut(constant FluidConstants* cb, texture3d<float> velTex, texture3d<float> alphaTex,
                         const device uint* mask, int3 cell, int3 offset, int axis, float outwardSign) {
    (void)offset;
    const int3 step = (axis == 0) ? int3(1, 0, 0) : ((axis == 1) ? int3(0, 1, 0) : int3(0, 0, 1));
    const bool plusFace = outwardSign > 0.0f;
    const int3 lower = plusFace ? cell : cell - step;
    const int3 upper = lower + step;
    if (IsSolidCell(cb, mask, lower) || IsSolidCell(cb, mask, upper)) return 0.0f;
    const float u = FaceVelocity(cb, velTex, lower, axis);
    const float alphaLower = AlphaAt(cb, alphaTex, mask, lower);
    const float alphaUpper = AlphaAt(cb, alphaTex, mask, upper);
    float flux = 0.0f;
    if (u != 0.0f) {
        const float cfl = min(abs(u) * cb->DeltaTime / cb->CellSize, 1.0f);
        const bool forward = u > 0.0f;
        const float alphaDonor = forward ? alphaLower : alphaUpper;
        const float alphaReceiver = forward ? alphaUpper : alphaLower;
        const int3 farCell = forward ? (lower - step) : (upper + step);
        const float alphaFar = AlphaAt(cb, alphaTex, mask, farCell);
        const float d1 = alphaDonor - alphaFar;
        const float d2 = alphaReceiver - alphaDonor;
        const float slope = (d1 * d2 > 0.0f) ? (abs(d1) < abs(d2) ? d1 : d2) : 0.0f;
        const float faceAlpha = clamp(alphaDonor + 0.5f * slope * (1.0f - cfl), 0.0f, 1.0f);
        const float amount = min(cfl * faceAlpha, alphaDonor);
        const float rate = amount * cb->CellSize / max(cb->DeltaTime, 1e-8f);
        flux = forward ? rate : -rate;
    }
    const float s = abs(u);
    const float faceAverage = 0.5f * (alphaLower + alphaUpper);
    const float direction = clamp((alphaUpper - alphaLower) * 4.0f, -1.0f, 1.0f);
    flux += cb->Padding0 * s * faceAverage * (1.0f - faceAverage) * direction;
    return plusFace ? flux : -flux;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    if (IsSolidCell(cb, args.ro4, cell)) { args.tex3.write(0.0f, gid); return; }
    const float center = AlphaAt(cb, args.tex2, args.ro4, cell);
    const float dtOverH = cb->DeltaTime / cb->CellSize;
    const float fluxOut =
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(1, 0, 0), 0, 1.0f) +
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(-1, 0, 0), 0, -1.0f) +
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(0, 1, 0), 1, 1.0f) +
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(0, -1, 0), 1, -1.0f) +
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(0, 0, 1), 2, 1.0f) +
        FaceFluxOut(cb, args.tex1, args.tex2, args.ro4, cell, int3(0, 0, -1), 2, -1.0f);
    args.tex3.write(saturate(center - dtOverH * fluxOut), gid);
}
