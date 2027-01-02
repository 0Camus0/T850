#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct ArithmeticConstants {
    uint ElementCount;
    uint Addend;
    uint Multiplier;
    uint XorMask;
};

struct T850Args {
    constant ArithmeticConstants* ubo0 [[id(0)]];
    device uint* rw1 [[id(1)]];
#ifdef COMPUTE_READ_INPUT
    const device uint* ro2 [[id(2)]];
#endif
};

kernel void CS(uint3 gid [[thread_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant ArithmeticConstants* cb = args.ubo0;
    if (gid.x >= cb->ElementCount)
        return;
#ifdef COMPUTE_READ_INPUT
    const uint value = (args.ro2[gid.x] + cb->Addend) * cb->Multiplier;
#else
    const uint value = (gid.x + cb->Addend) * cb->Multiplier;
#endif
    args.rw1[gid.x] = value ^ cb->XorMask;
}
