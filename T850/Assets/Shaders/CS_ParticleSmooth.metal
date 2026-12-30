#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct ParticleSmoothConstants {
    uint OutputWidth;
    uint OutputHeight;
    float Spacing;              // a-trous tap spacing in pixels, 0 = copy
    float WorldRadius;          // filter radius in metres
    float Strength;
    float Tolerance;            // layer threshold in metres
    float RadiusPx;             // upper bound for the projected radius
    float ProjScaleY;           // Projection.m[1][1]
};

struct T850Args {
    constant ParticleSmoothConstants* ubo0 [[id(0)]];
    texture2d<float> tex1 [[id(1)]];
    texture2d<float, access::write> tex2 [[id(2)]];
};

static float LoadDepth(int2 coordinate, constant ParticleSmoothConstants* cb,
                       texture2d<float> Source) {
    if (coordinate.x < 0 || coordinate.y < 0 ||
        coordinate.x >= int(cb->OutputWidth) || coordinate.y >= int(cb->OutputHeight))
        return 0.0f;
    return Source.read(uint2(coordinate)).x;
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleSmoothConstants* cb = args.ubo0;
    if (id.x >= cb->OutputWidth || id.y >= cb->OutputHeight) return;

    const uint2 imagePixel = uint2(id.x, id.y);
    const int2 base = int2(id.xy);
    const float z = LoadDepth(base, cb, args.tex1);
    if (z <= 0.0f || cb->Strength <= 0.0f || cb->Spacing <= 0.0f) {
        args.tex2.write(z, imagePixel);
        return;
    }

    // Pixels per metre at depth z: (H / 2) * P11 / z.
    const float focal = 0.5f * float(cb->OutputHeight) * max(cb->ProjScaleY, 1.0e-4f);
    const float radius = clamp(cb->WorldRadius * focal / z, 1.0f, max(cb->RadiusPx, 1.0f));
    if (cb->Spacing > 0.5f * radius && cb->Spacing > 1.0f) {
        args.tex2.write(z, imagePixel);
        return;
    }
    const int spacing = int(cb->Spacing + 0.5f);
    const float range = max(cb->Tolerance, 1.0e-4f);
    const float rangeFalloff = -1.0f / (range * range);

    // Local depth gradient at this spacing (per pixel).
    const float zl = LoadDepth(base - int2(spacing, 0), cb, args.tex1);
    const float zr = LoadDepth(base + int2(spacing, 0), cb, args.tex1);
    const float zu = LoadDepth(base - int2(0, spacing), cb, args.tex1);
    const float zd = LoadDepth(base + int2(0, spacing), cb, args.tex1);
    const float edge = 2.0f * range;
    const bool l = zl > 0.0f && abs(zl - z) < edge;
    const bool r = zr > 0.0f && abs(zr - z) < edge;
    const bool u = zu > 0.0f && abs(zu - z) < edge;
    const bool d = zd > 0.0f && abs(zd - z) < edge;
    const float s = float(spacing);
    const float gx = (l && r) ? (zr - zl) / (2.0f * s) : (r ? (zr - z) / s : (l ? (z - zl) / s : 0.0f));
    const float gy = (u && d) ? (zd - zu) / (2.0f * s) : (d ? (zd - z) / s : (u ? (z - zu) / s : 0.0f));

    // 5x5 B3-spline in symmetric pairs: the centre plus the 12 taps of one half, mirrored.
    const float centreWeight = 0.375f * 0.375f;
    float sum = z * centreWeight;
    float weightSum = centreWeight;
    for (int k = 0; k < 12; ++k) {
        const int i = k < 2 ? k + 1 : ((k - 2) % 5) - 2;
        const int j = k < 2 ? 0 : (k < 7 ? 1 : 2);
        const float wx = i == 0 ? 0.375f : (abs(i) == 1 ? 0.25f : 0.0625f);
        const float wy = j == 0 ? 0.375f : (abs(j) == 1 ? 0.25f : 0.0625f);
        const int2 offset = int2(i, j) * spacing;
        const float a = LoadDepth(base + offset, cb, args.tex1);
        const float b = LoadDepth(base - offset, cb, args.tex1);
        if (a <= 0.0f || b <= 0.0f) continue;
        const float slope = gx * float(offset.x) + gy * float(offset.y);
        const float da = a - (z + slope);
        const float db = b - (z - slope);
        if (abs(da) > range || abs(db) > range) continue;   // another layer
        const float w = wx * wy * exp((da * da + db * db) * rangeFalloff);
        sum += (a + b) * w;
        weightSum += 2.0f * w;
    }

    args.tex2.write(mix(z, sum / max(weightSum, 1.0e-6f), saturate(cb->Strength)), imagePixel);
}
