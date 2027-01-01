#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 2 2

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
    device float* rw1 [[id(1)]];
    const device float2* ro2 [[id(2)]];
};

// Packed layout, see CS_FluidPressureSetup3D.hlsl.
static uint HalfWidth(constant FluidConstants* cb) { return (cb->Width + 1u) / 2u; }
static uint RowStride(constant FluidConstants* cb) { return HalfWidth(cb) + 2u; }
static uint SliceStride(constant FluidConstants* cb) { return RowStride(cb) * (cb->Height + 2u); }
static uint ColourStride(constant FluidConstants* cb) { return SliceStride(cb) * (cb->Depth + 2u); }
static uint PackedIndex(constant FluidConstants* cb, uint i, uint y, uint z) { return (i + 1u) + RowStride(cb) * (y + 1u) + SliceStride(cb) * (z + 1u); }

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= HalfWidth(cb) || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const uint parity = cb->Iteration & 1u;
    const uint odd = (gid.y + gid.z + parity) & 1u;
    const uint local = PackedIndex(cb, gid.x, gid.y, gid.z);
    const uint own = parity * ColourStride(cb) + local;
    const float2 stencil = args.ro2[own];
    const uint other = (1u - parity) * ColourStride(cb) + local;
    const float center = args.rw1[own];
    const float omega = clamp(cb->Padding0, 0.05f, 1.99f);
    if (stencil.y <= 0.0f) {
        args.rw1[own] = mix(center, 0.0f, omega);
        return;
    }
    float sum = 0.0f;
    sum += args.rw1[other + odd];
    sum += args.rw1[other + odd - 1u];
    sum += args.rw1[other + RowStride(cb)];
    sum += args.rw1[other - RowStride(cb)];
    sum += args.rw1[other + SliceStride(cb)];
    sum += args.rw1[other - SliceStride(cb)];
    const float target = (sum - stencil.x * cb->PressureScale) / stencil.y;
    args.rw1[own] = mix(center, target, omega);
}
