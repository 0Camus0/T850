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

static float FetchComponent(constant FluidConstants* cb, texture3d<float> tex, int3 n, int c) {
    const int3 dim = int3((int)cb->Width, (int)cb->Height, (int)cb->Depth);
    if (c == 0) {
        if (n.x < 0 || n.x > dim.x - 1) return 0.0f;
        n.y = clamp(n.y, 0, dim.y - 1);
        n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).x;
    }
    if (c == 1) {
        if (n.y < 0 || n.y > dim.y - 1) return 0.0f;
        n.x = clamp(n.x, 0, dim.x - 1);
        n.z = clamp(n.z, 0, dim.z - 1);
        return tex.read(uint3(n)).y;
    }
    if (n.z < 0 || n.z > dim.z - 1) return 0.0f;
    n.x = clamp(n.x, 0, dim.x - 1);
    n.y = clamp(n.y, 0, dim.y - 1);
    return tex.read(uint3(n)).z;
}

static float3 ComponentOffset(int c) {
    if (c == 0) return float3(1.0f, 0.5f, 0.5f);
    if (c == 1) return float3(0.5f, 1.0f, 0.5f);
    return float3(0.5f, 0.5f, 1.0f);
}

static float SampleComponent(constant FluidConstants* cb, texture3d<float> tex, float3 p, int c) {
    const float3 l = p - ComponentOffset(c);
    const float3 base = floor(l);
    const float3 f = l - base;
    const int3 i0 = int3(base);
    const float c000 = FetchComponent(cb, tex, i0 + int3(0, 0, 0), c);
    const float c100 = FetchComponent(cb, tex, i0 + int3(1, 0, 0), c);
    const float c010 = FetchComponent(cb, tex, i0 + int3(0, 1, 0), c);
    const float c110 = FetchComponent(cb, tex, i0 + int3(1, 1, 0), c);
    const float c001 = FetchComponent(cb, tex, i0 + int3(0, 0, 1), c);
    const float c101 = FetchComponent(cb, tex, i0 + int3(1, 0, 1), c);
    const float c011 = FetchComponent(cb, tex, i0 + int3(0, 1, 1), c);
    const float c111 = FetchComponent(cb, tex, i0 + int3(1, 1, 1), c);
    const float x00 = mix(c000, c100, f.x);
    const float x10 = mix(c010, c110, f.x);
    const float x01 = mix(c001, c101, f.x);
    const float x11 = mix(c011, c111, f.x);
    const float y0 = mix(x00, x10, f.y);
    const float y1 = mix(x01, x11, f.y);
    return mix(y0, y1, f.z);
}

static float3 SampleVelocity(constant FluidConstants* cb, texture3d<float> tex, float3 p) {
    return float3(SampleComponent(cb, tex, p, 0), SampleComponent(cb, tex, p, 1),
                  SampleComponent(cb, tex, p, 2));
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const int3 cell = (int3)gid;
    float u = 0.0f, v = 0.0f, w = 0.0f;
    if (!IsSolidFace(cb, args.ro3, cell, 0)) {
        const float3 x = float3(float(cell.x) + 1.0f, float(cell.y) + 0.5f, float(cell.z) + 0.5f);
        const float3 vel = SampleVelocity(cb, args.tex1, x);
        u = SampleComponent(cb, args.tex1, x - vel * (cb->DeltaTime / cb->CellSize), 0);
    }
    if (!IsSolidFace(cb, args.ro3, cell, 1)) {
        const float3 x = float3(float(cell.x) + 0.5f, float(cell.y) + 1.0f, float(cell.z) + 0.5f);
        const float3 vel = SampleVelocity(cb, args.tex1, x);
        v = SampleComponent(cb, args.tex1, x - vel * (cb->DeltaTime / cb->CellSize), 1);
    }
    if (!IsSolidFace(cb, args.ro3, cell, 2)) {
        const float3 x = float3(float(cell.x) + 0.5f, float(cell.y) + 0.5f, float(cell.z) + 1.0f);
        const float3 vel = SampleVelocity(cb, args.tex1, x);
        w = SampleComponent(cb, args.tex1, x - vel * (cb->DeltaTime / cb->CellSize), 2);
    }
    args.tex2.write(float4(u, v, w, 0.0f), gid);
}
