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

static constant float T8_LIQUID_THRESHOLD = 0.5f;

static void AddSplit(constant FluidConstants* cb, device uint* sums, uint entry, uint component, float value) {
    (void)cb;
    const uint wholeBits = uint(floor(value));
    const uint fracBits = uint((value - floor(value)) * 65536.0f);
    if (component == 0u) {
        atomic_fetch_add_explicit((device atomic_uint*)&sums[entry * 4u + 0u], wholeBits, memory_order_relaxed);
        atomic_fetch_add_explicit((device atomic_uint*)&sums[entry * 4u + 1u], fracBits, memory_order_relaxed);
    } else {
        atomic_fetch_add_explicit((device atomic_uint*)&sums[entry * 4u + 2u], wholeBits, memory_order_relaxed);
        atomic_fetch_add_explicit((device atomic_uint*)&sums[entry * 4u + 3u], fracBits, memory_order_relaxed);
    }
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               uint index [[thread_index_in_threadgroup]],
               constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    threadgroup float3 g_partial[64];
    float3 value = float3(0.0f);
    if (gid.x < cb->Width && gid.y < cb->Height && gid.z < cb->Depth) {
        const float alpha = args.tex1.read(gid).x;
        value.x = alpha;
        if (alpha >= T8_LIQUID_THRESHOLD && alpha < 0.999f)
            value.yz = float2(1.0f - alpha, alpha);
    }
    g_partial[index] = value;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32u; stride > 0u; stride >>= 1u) {
        if (index < stride) g_partial[index] += g_partial[index + stride];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (index == 0u) {
        const uint entry = (cb->Iteration & 1u) * 2u;
        const float3 sum = max(g_partial[0], float3(0.0f));
        AddSplit(cb, args.rw2, entry, 0u, sum.x);
        AddSplit(cb, args.rw2, entry, 1u, sum.y);
        AddSplit(cb, args.rw2, entry + 1u, 0u, sum.z);
    }
}
