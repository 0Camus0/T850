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

struct CorrectionConstants {
    float ReferenceVolume;
    uint SumSlot;
    float CorrectionPad0;
    float CorrectionPad1;
};

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    texture3d<float> tex1 [[id(1)]];
    constant CorrectionConstants* ubo2 [[id(2)]];
    texture3d<float, access::write> tex3 [[id(3)]];
    device uint4* rw4 [[id(4)]];
};

static constant float T8_LIQUID_THRESHOLD = 0.5f;

static float Unsplit(uint whole, uint frac) {
    return (float)whole + (float)frac * (1.0f / 65536.0f);
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    constant CorrectionConstants* corr = args.ubo2;
    const uint entry = (corr->SumSlot & 1u) * 2u;
    const uint4 sumsA = args.rw4[entry];
    const uint4 sumsB = args.rw4[entry + 1u];
    if (gid.x == 0u && gid.y == 0u && gid.z == 0u) {
        const uint other = ((corr->SumSlot + 1u) & 1u) * 2u;
        args.rw4[other] = uint4(0u, 0u, 0u, 0u);
        args.rw4[other + 1u] = uint4(0u, 0u, 0u, 0u);
    }
    if (gid.x >= cb->Width || gid.y >= cb->Height || gid.z >= cb->Depth) return;
    const float alpha = saturate(args.tex1.read(gid).x);
    const float total = Unsplit(sumsA.x, sumsA.y);
    const float InterfaceHeadroom = Unsplit(sumsA.z, sumsA.w);
    const float InterfaceAlpha = Unsplit(sumsB.x, sumsB.y);
    float VolumeDelta = corr->ReferenceVolume - total;
    if (abs(VolumeDelta) <= 0.5f ||
        (VolumeDelta > 0.0f && InterfaceHeadroom <= 1.0f) ||
        (VolumeDelta < 0.0f && InterfaceAlpha <= 1.0f))
        VolumeDelta = 0.0f;
    if (alpha < T8_LIQUID_THRESHOLD || alpha >= 0.999f) { args.tex3.write(alpha, gid); return; }
    float corrected = alpha;
    if (VolumeDelta > 0.0f && InterfaceHeadroom > 0.0001f)
        corrected = saturate(alpha + VolumeDelta * (1.0f - alpha) / InterfaceHeadroom);
    else if (VolumeDelta < 0.0f && InterfaceAlpha > 0.0001f)
        corrected = saturate(alpha + VolumeDelta * alpha / InterfaceAlpha);
    args.tex3.write(corrected, gid);
}
