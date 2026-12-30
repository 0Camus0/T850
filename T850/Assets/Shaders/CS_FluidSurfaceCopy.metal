#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct T850Args {
    texture2d<float> tex0 [[id(0)]];
    texture2d<float, access::write> tex1 [[id(1)]];
};
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    if (gid.x >= args.tex1.get_width() || gid.y >= args.tex1.get_height()) return;
    args.tex1.write(args.tex0.read(gid.xy), gid.xy);
}
