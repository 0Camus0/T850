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

static constant uint T8_MAX_VELOCITY_RESET = 0xFFFFFFFFu;

kernel void CS(uint3 gid [[thread_position_in_grid]],
               uint index [[thread_index_in_threadgroup]],
               constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    threadgroup float g_partial[64];
    if (cb->Iteration == T8_MAX_VELOCITY_RESET) {
        if (gid.x == 0u && gid.y == 0u && gid.z == 0u) args.rw2[0] = 0u;
        return;
    }
    float sum = 0.0f;
    if (gid.x < cb->Width && gid.y < cb->Height && gid.z < cb->Depth) {
        const float3 velocity = args.tex1.read(gid).xyz;
        sum = abs(velocity.x) + abs(velocity.y) + abs(velocity.z);
        if (!(sum >= 0.0f) || sum > 1.0e6f) sum = 1.0e6f;
    }
    g_partial[index] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32u; stride > 0u; stride >>= 1u) {
        if (index < stride) g_partial[index] = max(g_partial[index], g_partial[index + stride]);
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (index == 0u)
        atomic_fetch_max_explicit((device atomic_uint*)&args.rw2[0], as_type<uint>(g_partial[0]), memory_order_relaxed);
}
