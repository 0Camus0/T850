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

struct StampConstants {
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    uint BodyCount;
    float StepX;
    float StepY;
    float StepZ;
    float StampPad;
};

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    constant StampConstants* ubo1 [[id(1)]];
    const device uint* ro2 [[id(2)]];
    const device float4* ro3 [[id(3)]];
    device uint* rw4 [[id(4)]];
};
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    constant StampConstants* stamp = args.ubo1;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const uint index = gid.x + cb->Width * (gid.y + cb->Height * gid.z);
    uint value = args.ro2[index];
    if (value == 0u) {
        const float px = stamp->BasinMinX + (float(gid.x) + 0.5f) * stamp->StepX;
        const float py = stamp->BasinMinY + (float(gid.y) + 0.5f) * stamp->StepY;
        const float pz = stamp->BasinMinZ + (float(gid.z) + 0.5f) * stamp->StepZ;
        for (uint body = 0u; body < stamp->BodyCount; ++body) {
            const float4 sphere = args.ro3[body];
            if (sphere.w <= 0.0f) continue;
            const float dx = px - sphere.x;
            const float dy = py - sphere.y;
            const float dz = pz - sphere.z;
            if (dx * dx + dy * dy + dz * dz <= sphere.w * sphere.w) value = 2u + body;
        }
    }
    args.rw4[index] = value;
}
