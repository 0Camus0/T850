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
    const device float* ro1 [[id(1)]];
    texture3d<float, access::write> tex2 [[id(2)]];
};

// Packed layout, see CS_FluidPressureSetup3D.hlsl.
static uint HalfWidth(constant FluidConstants* cb) { return (cb->Width + 1u) / 2u; }
static uint RowStride(constant FluidConstants* cb) { return HalfWidth(cb) + 2u; }
static uint SliceStride(constant FluidConstants* cb) { return RowStride(cb) * (cb->Height + 2u); }
static uint ColourStride(constant FluidConstants* cb) { return SliceStride(cb) * (cb->Depth + 2u); }
static uint PackedIndex(constant FluidConstants* cb, uint i, uint y, uint z) { return (i + 1u) + RowStride(cb) * (y + 1u) + SliceStride(cb) * (z + 1u); }

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    args.tex2.write(args.ro1[((gid.x + gid.y + gid.z) & 1u) * ColourStride(cb) +
                             PackedIndex(cb, gid.x >> 1u, gid.y, gid.z)], gid);
}
