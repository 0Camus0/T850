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
    float SurfelBand;          // metres behind the front surface the surfel pass blends; 0 = off
    packed_float3 Color3;
    float SurfelSharpness;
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
    const device uint* ro1 [[id(1)]];                 // DepthBits
    const device uint* ro2 [[id(2)]];                 // ThicknessBits
    device uint* rw5 [[id(3)]];                       // SurfelBits
    texture2d<float, access::write> tex3 [[id(4)]];   // DepthOut (r32float)
    texture2d<float, access::write> tex4 [[id(5)]];   // ThicknessOut (rgba16float)
    texture2d<float, access::write> tex6 [[id(6)]];   // NormalOut (rgba16float)
};

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleConstants* cb = args.ubo0;
    if (id.x >= cb->OutputWidth || id.y >= cb->OutputHeight) return;

    const uint pix = id.x + id.y * cb->OutputWidth;
    const uint bits = args.ro1[pix];
    // The clear writes all ones (a NaN pattern); anything non-finite is an empty pixel.
    float z = bits < 0x7F800000u ? as_type<float>(bits) : 0.0f;

    // WO-P1: the chord sum may sit on a grid half the depth grid (ThicknessShift == 1).
    const uint shift = min(cb->ThicknessShift, 1u);
    float sum = 0.0f;
    float weightSum = 0.0f;
    if (shift == 0u) {
        // 5x5 binomial blur of the chord sum.
        for (int dy = -2; dy <= 2; ++dy) {
            const int y = int(id.y) + dy;
            const float wy = dy == 0 ? 6.0f : (abs(dy) == 1 ? 4.0f : 1.0f);
            for (int dx = -2; dx <= 2; ++dx) {
                const int x = int(id.x) + dx;
                if (x < 0 || y < 0 || x >= int(cb->OutputWidth) || y >= int(cb->OutputHeight)) continue;
                const float w = wy * (dx == 0 ? 6.0f : (abs(dx) == 1 ? 4.0f : 1.0f));
                sum += float(args.ro2[uint(x) + uint(y) * cb->OutputWidth]) * w;
                weightSum += w;
            }
        }
    } else {
        const uint widthT = (cb->OutputWidth + 1u) >> 1;
        const uint heightT = (cb->OutputHeight + 1u) >> 1;
        const float2 f = (float2(id.xy) + 0.5f) * 0.5f - 0.5f;   // coarse texel centres
        const int2 base = int2(floor(f));
        const float2 w = f - float2(base);
        // (1 - w, w) convolved with [1 2 1] / 4: four taps, k(b-1), k(b), k(b+1), k(b+2).
        const float4 kx = float4((1.0f - w.x) * 0.25f,
                                 (1.0f - w.x) * 0.5f + w.x * 0.25f,
                                 (1.0f - w.x) * 0.25f + w.x * 0.5f,
                                 w.x * 0.25f);
        const float4 ky = float4((1.0f - w.y) * 0.25f,
                                 (1.0f - w.y) * 0.5f + w.y * 0.25f,
                                 (1.0f - w.y) * 0.25f + w.y * 0.5f,
                                 w.y * 0.25f);
        for (int dy = -1; dy <= 2; ++dy) {
            const int y = int(base.y) + dy;
            if (y < 0 || y >= int(heightT)) continue;
            for (int dx = -1; dx <= 2; ++dx) {
                const int x = int(base.x) + dx;
                if (x < 0 || x >= int(widthT)) continue;
                const float weight = ky[dy + 1] * kx[dx + 1];
                sum += float(args.ro2[uint(x) + uint(y) * widthT]) * weight;
                weightSum += weight;
            }
        }
    }
    const float thickness = sum / max(weightSum, 1.0f) * (1.0f / 1024.0f);

    // Coverage is a silhouette anti-alias term, not opacity.
    const float edgeThickness = max(0.7f * cb->Radius * cb->InvPackingFactor, 1.0e-4f);
    const float coverage = z > 0.0f ? smoothstep(0.0f, edgeThickness, thickness) : 0.0f;

    // Surfel resolve (Iteration == 2): the blended front layer.
    float4 normal = float4(0.0f, 0.0f, 0.0f, 0.0f);
    if (cb->Iteration == 2u) {
        const uint base = pix * 5u;
        const uint weightBits = args.rw5[base + 0u];
        if (z > 0.0f && weightBits > 4u) {
            z += cb->SurfelBand * float(args.rw5[base + 1u]) / float(weightBits);
            const float3 nsum = float3(float(as_type<int>(args.rw5[base + 2u])),
                                       float(as_type<int>(args.rw5[base + 3u])),
                                       float(as_type<int>(args.rw5[base + 4u])));
            const float len = length(nsum);
            if (len > 1.0f) normal = float4(nsum / len, saturate(float(weightBits) / 4096.0f));
        }
        args.rw5[base + 0u] = 0u;
        args.rw5[base + 1u] = 0u;
        args.rw5[base + 2u] = 0u;
        args.rw5[base + 3u] = 0u;
        args.rw5[base + 4u] = 0u;
    }

    const uint2 imagePixel = uint2(id.x, id.y);
    args.tex3.write(float4(z), imagePixel);
    args.tex4.write(float4(thickness, 0.0f, 0.0f, coverage), imagePixel);
    args.tex6.write(normal, imagePixel);
}
