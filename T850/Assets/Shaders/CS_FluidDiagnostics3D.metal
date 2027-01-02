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
    device uint* rw2 [[id(2)]];
};

static constant uint T8_DIAGNOSTICS_RESET = 0xFFFFFFFFu;

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    if (cb->Iteration == T8_DIAGNOSTICS_RESET) {
        if (gid.x == 0u && gid.y == 0u && gid.z == 0u) {
            for (uint k = 0u; k < 8u; ++k) args.rw2[k] = 0u;
        }
        return;
    }
    const float3 velocity = args.tex1.read(gid).xyz;
    const uint3 bits = as_type<uint3>(velocity);
    const bool finite = (bits.x & 0x7F800000u) != 0x7F800000u &&
                        (bits.y & 0x7F800000u) != 0x7F800000u &&
                        (bits.z & 0x7F800000u) != 0x7F800000u;
    const float speed = finite ? length(velocity) : 0.0f;
    const uint fixed = uint(min(speed * 1000.0f, 65535.0f));
    const uint fixedX = uint(clamp((velocity.x + 8.0f) * 1000.0f, 0.0f, 16000.0f));
    atomic_fetch_add_explicit((device atomic_uint*)&args.rw2[0], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&args.rw2[1], fixed, memory_order_relaxed);
    atomic_fetch_max_explicit((device atomic_uint*)&args.rw2[2], fixed, memory_order_relaxed);
    if (!finite) atomic_fetch_add_explicit((device atomic_uint*)&args.rw2[3], 1u, memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&args.rw2[4], fixedX, memory_order_relaxed);
}
