#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct ParticleConstants {
    uint ParticleCount;
    uint OutputWidth;
    uint OutputHeight;
    uint Iteration;
    float Radius;
    float Opacity;
    float Intensity;
    float Softness;
    float DepthBias;
    float Lifetime;
    float Spread;
    float Rise;
    float TimeSeconds;
    float SizeScaleMin;
    float SizeScaleMax;
    uint Shape;
    uint Blend;
    uint Source;
    float ScreenSpace;
    float TileCountX;
    float TileCountY;
    uint FrameIndex;
    float ProjScaleY;
    float Style;
    float DepthRadiusScale;
    float InvPackingFactor;
    float ProjA;
    float ProjB;
    packed_float3 Color0;
    float Color0Pad;
    packed_float3 Color1;
    float Color1Pad;
    packed_float3 Color2;
    float Color2Pad;
    packed_float3 Color3;
    float Color3Pad;
    packed_float3 EmitterPosition;
    float EmitterPad;
    float4 ViewProjection[4];
    uint ThicknessShift;
    float ThicknessPad0;
    float ThicknessPad1;
    float ThicknessPad2;
};

struct T850Args {
    constant ParticleConstants* ubo0 [[id(0)]];
    device uint* rw1 [[id(1)]];
    device uint* rw2 [[id(2)]];
    device uint* rw3 [[id(3)]];
};

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleConstants* cb = args.ubo0;
    if (id.x >= cb->OutputWidth || id.y >= cb->OutputHeight) return;
    const uint pixel = id.x + id.y * cb->OutputWidth;
    // All ones sorts above every positive float's bits and every packed particle key.
    args.rw1[pixel] = 0xFFFFFFFFu;
    // WO-P1: the thickness and aux accumulators may live on a grid half the depth grid;
    // clear exactly the entries the splat can write (the first Wt*Ht, aux 4x that).
    const uint shift = min(cb->ThicknessShift, 1u);
    const uint widthT = (cb->OutputWidth + (1u << shift) - 1u) >> shift;
    args.rw2[pixel] = 0u;
    const uint tIndex = (id.x >> shift) + (id.y >> shift) * widthT;
    const uint a = tIndex * 4u;
    args.rw3[a + 0u] = 0u;
    args.rw3[a + 1u] = 0u;
    args.rw3[a + 2u] = 0u;
    args.rw3[a + 3u] = 0u;
}
