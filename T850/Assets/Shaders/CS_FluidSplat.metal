#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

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
    float ProjScaleX;          // Projection.m[0][0]
    packed_float3 Color1;
    float AuxEnabled;          // 1 = accumulate the whitewater channels
    packed_float3 Color2;
    float SurfelBand;          // metres behind the front surface to blend; 0 = surfel pass off
    packed_float3 Color3;
    float SurfelSharpness;     // exponent on the ellipsoid's centre weight
    packed_float3 EmitterPosition;
    float Anisotropic;         // 1 = read the ellipsoids from Anisotropy
    float4 ViewProjection[4];
    uint ThicknessShift;
    float ThicknessPad0;
    float ThicknessPad1;
    float ThicknessPad2;
};

struct T850Args {
    texture2d<float> tex2 [[id(0)]];                  // SceneDepth
    constant ParticleConstants* ubo0 [[id(1)]];
    device uint* rw3 [[id(2)]];                       // DepthBits
    device uint* rw8 [[id(3)]];                       // SurfelBits
    const device float4* ro1 [[id(4)]];               // Projected
    device uint* rw4 [[id(5)]];                       // ThicknessBits
    const device float4* ro5 [[id(6)]];               // Anisotropy
    const device float4* ro6 [[id(7)]];               // Whitewater
    device uint* rw7 [[id(8)]];                       // AuxBits
};

#define SURFEL_SCALE 4096.0f
#define KEY_INDEX_BITS 17u
#define KEY_INDEX_MASK ((1u << KEY_INDEX_BITS) - 1u)
#define KEY_DEPTH_MAX 32766.0f

static uint ParticleKey(float zFront, uint index) {
    const float t = saturate((log2(max(zFront, 0.05f)) + 4.321928f) / 14.287712f);   // 0.05..1000 m
    return (uint(t * KEY_DEPTH_MAX) << KEY_INDEX_BITS) | (index & KEY_INDEX_MASK);
}

static float SceneTexelDepth(int x, int y, uint sceneHeight, constant ParticleConstants* cb,
                             texture2d<float> SceneDepth) {
    const float rawDepth = SceneDepth.read(uint2(uint(x), uint(y))).x;
    return rawDepth > 0.0f && abs(rawDepth - cb->ProjA) > 1e-9f
        ? cb->ProjB / (rawDepth - cb->ProjA) : 1.0e30f;
}

static float SceneLinearDepth(int x, int y, uint2 sceneSize, constant ParticleConstants* cb,
                              texture2d<float> SceneDepth) {
    if (sceneSize.x == cb->OutputWidth && sceneSize.y == cb->OutputHeight)
        return SceneTexelDepth(x, y, sceneSize.y, cb, SceneDepth);
    const float2 scale = float2(sceneSize) / float2(float(cb->OutputWidth), float(cb->OutputHeight));
    const int2 lo = int2(floor(float2(float(x), float(y)) * scale));
    const int2 hi = min(int2(ceil(float2(float(x + 1), float(y + 1)) * scale)) - int2(1),
                        int2(sceneSize) - int2(1));
    float farthest = 0.0f;
    for (int sy = lo.y; sy <= min(hi.y, lo.y + 2); ++sy)
        for (int sx = lo.x; sx <= min(hi.x, lo.x + 2); ++sx)
            farthest = max(farthest, SceneTexelDepth(sx, sy, sceneSize.y, cb, SceneDepth));
    return farthest;
}

static float3 ViewFromClip(float4 clip, constant ParticleConstants* cb) {
    return float3(clip.x / max(cb->ProjScaleX, 1.0e-6f),
                  clip.y / max(cb->ProjScaleY, 1.0e-6f), clip.w);
}

static float3 ToViewPoint(float3 p, constant ParticleConstants* cb) {
    return ViewFromClip(p.x * cb->ViewProjection[0] + p.y * cb->ViewProjection[1] +
                        p.z * cb->ViewProjection[2] + cb->ViewProjection[3], cb);
}

// Inverse of a symmetric 3x3 matrix (adjugate over determinant). Matrix layout mirrors the
// translated MSL (SPIRV-Cross column convention).
static float3x3 InverseSymmetric(float3x3 m) {
    const float a = m[0].x, b = m[0].y, c = m[0].z;
    const float d = m[1].y, e = m[1].z, f = m[2].z;
    const float c00 = d * f - e * e;
    const float c01 = c * e - b * f;
    const float c02 = b * e - c * d;
    const float c11 = a * f - c * c;
    const float c12 = b * c - a * e;
    const float c22 = a * d - b * b;
    const float inv = 1.0f / (a * c00 + b * c01 + c * c02);
    return float3x3(float3(c00, c01, c02), float3(c01, c11, c12), float3(c02, c12, c22)) * inv;
}

// Surfel pass: blend this ellipsoid's front hit into the pixel when it lies in the front layer.
static void AccumulateSurfel(uint pix, float3 r, float zFront, float3 c, float3x3 viewM,
                             float3 surfelNormal, float flatness, float centreWeight,
                             constant ParticleConstants* cb, device uint* DepthBits,
                             device uint* SurfelBits) {
    const uint bits = DepthBits[pix];
    if (bits >= 0x7F800000u) return;            // empty (cleared) pixel
    const float dz = max(zFront - as_type<float>(bits), 0.0f);
    if (dz > cb->SurfelBand) return;             // behind the front layer
    const float3 hit = r * zFront;               // view space (r.z == 1)
    const float3 q0 = (hit - c) * viewM;         // quadric gradient: the ellipsoid's own normal
    const float qLen = length(q0);
    float3 q = qLen > 1.0e-6f ? q0 / qLen : surfelNormal;
    if (dot(q, hit) > 0.0f) q = -q;              // face the camera
    const float3 n = normalize(mix(q, surfelNormal, float3(flatness)));
    const float front = 1.0f - dz / cb->SurfelBand;
    const float w = powr(saturate(centreWeight), max(cb->SurfelSharpness, 0.25f)) * front * front;
    if (w < 1.0e-3f) return;
    const uint base = pix * 5u;
    atomic_fetch_add_explicit((device atomic_uint*)&SurfelBits[base + 0u],
                              uint(w * SURFEL_SCALE + 0.5f), memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&SurfelBits[base + 1u],
                              uint(w * (dz / cb->SurfelBand) * SURFEL_SCALE + 0.5f),
                              memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&SurfelBits[base + 2u],
                              uint(int(rint(w * n.x * SURFEL_SCALE))), memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&SurfelBits[base + 3u],
                              uint(int(rint(w * n.y * SURFEL_SCALE))), memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint*)&SurfelBits[base + 4u],
                              uint(int(rint(w * n.z * SURFEL_SCALE))), memory_order_relaxed);
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleConstants* cb = args.ubo0;
    const uint i = id.x;
    if (i >= cb->ParticleCount) return;

    const float4 p = args.ro1[i];
    if (p.z <= 0.0f) return;   // culled by the stamp (dead particle or behind the camera)

    const uint2 sceneSize = uint2(args.tex2.get_width(), args.tex2.get_height());
    const bool surface = cb->ScreenSpace > 0.5f;
    const float2 centre = p.xy * float2(float(cb->OutputWidth), float(cb->OutputHeight));
    const float rPx = min(p.z * float(cb->OutputHeight) / float(max(sceneSize.y, 1u)), 64.0f);
    const float worldThick = max(cb->Radius, 1.0e-4f);
    const int2 screenMax = int2(int(cb->OutputWidth) - 1, int(cb->OutputHeight) - 1);
    // WO-P1: the thickness/whitewater sums live on a grid half the depth grid when shift == 1.
    const uint shift = cb->ScreenSpace > 0.5f ? min(cb->ThicknessShift, 1u) : 0u;
    const float downsample = 1.0f / float(1u << shift);

    if (!surface) {
        // ScreenSpace = 0: nearest-sphere key plus thickness for the particle renderer.
        if (rPx < 0.5f) return;
        const int2 lo = max(int2(floor(centre - rPx)), int2(0, 0));
        const int2 hi = min(int2(ceil(centre + rPx)), screenMax);
        if (lo.x > hi.x || lo.y > hi.y) return;
        const float r2 = max(rPx * rPx, 1.0e-6f);
        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                const float2 delta = float2(float(x) + 0.5f, float(y) + 0.5f) - centre;
                const float d2 = dot(delta, delta);
                if (d2 > r2) continue;
                const float h = sqrt(max(1.0f - d2 / r2, 0.0f));
                const float zFront = p.w - h * worldThick;
                if (zFront >= SceneLinearDepth(x, y, sceneSize, cb, args.tex2)) continue;
                const uint pix = uint(x) + uint(y) * cb->OutputWidth;
                atomic_fetch_min_explicit((device atomic_uint*)&args.rw3[pix],
                                          ParticleKey(zFront, i), memory_order_relaxed);
                atomic_fetch_add_explicit((device atomic_uint*)&args.rw4[pix],
                                          uint(2.0f * h * worldThick * cb->InvPackingFactor * 1024.0f),
                                          memory_order_relaxed);
            }
        }
        return;
    }

    // A settled lone droplet (negative bound from CS_PbfAnisotropy) draws nothing at all.
    const float4 shape0 = cb->Anisotropic > 0.5f ? args.ro5[i * 3u + 0u] : float4(0.0f, 0.0f, 0.0f, 0.0f);
    if (shape0.w < 0.0f) return;

    // WO-P2: buried particles (negative neighbours in the .z of the third component).
    const float buriedMarker = cb->Anisotropic > 0.5f ? args.ro5[i * 3u + 2u].z : 0.0f;

    const bool surfelPass = cb->Iteration == 2u;
    if (surfelPass && cb->SurfelBand <= 0.0f) return;

    const float4 whitewater = cb->AuxEnabled > 0.5f ? args.ro6[i] : float4(0.0f, 0.0f, 0.0f, 0.0f);
    const float spray = cb->AuxEnabled > 0.5f && cb->Anisotropic > 0.5f ? args.ro5[i * 3u + 2u].w : 0.0f;
    const bool hasFoam = whitewater.x > 0.02f;
    const bool hasAir = whitewater.y > 0.02f;
    const bool hasAgitation = whitewater.z > 0.02f;
    const bool hasSpray = spray > 0.02f;
    const bool anyWhitewater = hasFoam || hasAir || hasAgitation || hasSpray;

    // Thickness: isotropic spheres of radius spacing at the simulated position.
    if (!surfelPass && rPx >= 0.5f) {
        const float2 centreT = centre * downsample;
        const float rPxT = shift > 0u ? max(rPx * downsample, 0.75f) : rPx;
        const uint widthT = (cb->OutputWidth + (1u << shift) - 1u) >> shift;
        const uint heightT = (cb->OutputHeight + (1u << shift) - 1u) >> shift;
        const int2 maxT = int2(int(widthT) - 1, int(heightT) - 1);
        const int2 lo = max(int2(floor(centreT - rPxT)), int2(0, 0));
        const int2 hi = min(int2(ceil(centreT + rPxT)), maxT);
        const float r2 = max(rPxT * rPxT, 1.0e-6f);
        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                const float2 delta = float2(float(x) + 0.5f, float(y) + 0.5f) - centreT;
                const float d2 = dot(delta, delta);
                if (d2 > r2) continue;
                const float h = sqrt(max(1.0f - d2 / r2, 0.0f));
                const uint pix = uint(x) + uint(y) * widthT;
                const float chord = 2.0f * h * worldThick * cb->InvPackingFactor;
                atomic_fetch_add_explicit((device atomic_uint*)&args.rw4[pix],
                                          uint(chord * 1024.0f), memory_order_relaxed);
                if (anyWhitewater) {
                    if (hasFoam)
                        atomic_fetch_max_explicit((device atomic_uint*)&args.rw7[pix * 4u + 0u],
                                                  uint(saturate(whitewater.x * h) * 65535.0f),
                                                  memory_order_relaxed);
                    if (hasAir)
                        atomic_fetch_add_explicit((device atomic_uint*)&args.rw7[pix * 4u + 1u],
                                                  uint(min(whitewater.y, 2.0f) * chord * 1024.0f),
                                                  memory_order_relaxed);
                    if (hasAgitation)
                        atomic_fetch_add_explicit((device atomic_uint*)&args.rw7[pix * 4u + 2u],
                                                  uint(whitewater.z * chord * 1024.0f),
                                                  memory_order_relaxed);
                    if (hasSpray)
                        atomic_fetch_add_explicit((device atomic_uint*)&args.rw7[pix * 4u + 3u],
                                                  uint(spray * chord * 1024.0f),
                                                  memory_order_relaxed);
                }
            }
        }
    }

    // Depth. Focal lengths in pixels per metre at view depth 1.
    const float focalY = 0.5f * float(cb->OutputHeight) * max(cb->ProjScaleY, 1.0e-4f);
    const float focalX = 0.5f * float(cb->OutputWidth) * max(cb->ProjScaleX, 1.0e-4f);
    const float2 halfSize = 0.5f * float2(float(cb->OutputWidth), float(cb->OutputHeight));

    if (surfelPass && shape0.w <= 0.0f) return;

    if (shape0.w > 0.0f) {
        // Ellipsoid: (x - c)^T M (x - c) <= 1 in view space, with M_view = R M_world R^T.
        const float4 shape1 = args.ro5[i * 3u + 1u];
        const float4 shape2 = args.ro5[i * 3u + 2u];
        const float3x3 worldM = float3x3(float3(shape1.x, shape1.y, shape1.z),
                                         float3(shape1.y, shape1.w, shape2.x),
                                         float3(shape1.z, shape2.x, shape2.y));
        const float3 ax = ViewFromClip(cb->ViewProjection[0], cb);
        const float3 ay = ViewFromClip(cb->ViewProjection[1], cb);
        const float3 az = ViewFromClip(cb->ViewProjection[2], cb);
        const float3x3 rotation = float3x3(float3(ax.x, ay.x, az.x),
                                           float3(ax.y, ay.y, az.y),
                                           float3(ax.z, ay.z, az.z));
        const float3x3 viewM = transpose(rotation) * (worldM * rotation);
        const float3 c = ToViewPoint(shape0.xyz, cb);
        const float bound = shape0.w;
        if (c.z - bound <= 0.05f) return;   // crosses the near plane
        const float2 cPx = float2(c.x * focalX / c.z, -c.y * focalY / c.z) + halfSize;
        const float bPxRaw = bound * focalY / (c.z - bound);
        const float bPx = min(bPxRaw, 64.0f);
        if (bPx < 0.5f) return;
        if (buriedMarker < 0.0f && bPxRaw < 48.0f) return;
        // Tight screen rectangle from the dual quadric (Sigg et al. 2006).
        const float3x3 shapeS = InverseSymmetric(viewM);
        const float q00 = shapeS[0].x - c.x * c.x;
        const float q11 = shapeS[1].y - c.y * c.y;
        const float q22 = shapeS[2].z - c.z * c.z;
        const float q02 = shapeS[0].z - c.x * c.z;
        const float q12 = shapeS[1].z - c.y * c.z;
        const float rootX = sqrt(max(q02 * q02 - q00 * q22, 0.0f));
        const float rootY = sqrt(max(q12 * q12 - q11 * q22, 0.0f));
        const float2 slopeX = float2(q02 + rootX, q02 - rootX) / q22;
        const float2 slopeY = float2(q12 + rootY, q12 - rootY) / q22;
        const float2 tightLo = float2(min(slopeX.x, slopeX.y) * focalX,
                                      -max(slopeY.x, slopeY.y) * focalY) + halfSize;
        const float2 tightHi = float2(max(slopeX.x, slopeX.y) * focalX,
                                      -min(slopeY.x, slopeY.y) * focalY) + halfSize;
        const int2 lo = max(max(int2(floor(cPx - bPx)), int2(floor(tightLo))), int2(0, 0));
        const int2 hi = min(min(int2(ceil(cPx + bPx)), int2(ceil(tightHi))), screenMax);
        if (lo.x > hi.x || lo.y > hi.y) return;
        // Surfel early out: tap the front depth at the centre and the four corners of [lo, hi].
        if (surfelPass) {
            const int2 cp = max(min(int2(floor(cPx)), screenMax), int2(0, 0));
            const uint2 taps[5] = { uint2(cp),
                                    uint2(uint(lo.x), uint(lo.y)),
                                    uint2(uint(hi.x), uint(lo.y)),
                                    uint2(uint(lo.x), uint(hi.y)),
                                    uint2(uint(hi.x), uint(hi.y)) };
            bool trusted = true;
            float farthest = 0.0f;
            for (int k = 0; k < 5; ++k) {
                const uint bits = args.rw3[taps[k].x + taps[k].y * cb->OutputWidth];
                if (bits >= 0x7F800000u) { trusted = false; break; }
                farthest = max(farthest, as_type<float>(bits));
            }
            if (trusted && c.z - bound > farthest + cb->SurfelBand) return;
        }
        // Disc axis for the surfel normal: six power-iteration steps of the view-space quadric.
        float3 surfelNormal = float3(0.0f, 0.0f, -1.0f);
        float surfelFlatness = 0.0f;
        if (surfelPass) {
            float3 v = ViewFromClip(cb->ViewProjection[1], cb);
            for (int it = 0; it < 6; ++it)
                v = (v / max(length(v), 1.0e-20f)) * viewM;
            const float len = length(v);
            if (len > 1.0e-20f) surfelNormal = v / len;
            if (dot(surfelNormal, c) > 0.0f) surfelNormal = -surfelNormal;   // face the camera
            surfelFlatness = 1.0f - saturate(shape2.w);
        }
        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                const float3 r = float3((float(x) + 0.5f - halfSize.x) / focalX,
                                        -(float(y) + 0.5f - halfSize.y) / focalY, 1.0f);
                const float3 delta = c.z * r - c;
                const float3 mr = r * viewM;
                const float a = dot(r, mr);
                const float b = dot(delta, mr);
                const float cc = dot(delta, delta * viewM) - 1.0f;
                const float disc = b * b - a * cc;
                if (disc < 0.0f || a <= 1.0e-12f) continue;
                const float zFront = c.z + (-b - sqrt(disc)) / a;
                if (zFront <= 0.05f) continue;
                const uint pix = uint(x) + uint(y) * cb->OutputWidth;
                if (surfelPass) {
                    AccumulateSurfel(pix, r, zFront, c, viewM, surfelNormal, surfelFlatness,
                                     disc / a, cb, args.rw3, args.rw8);
                    continue;
                }
                atomic_fetch_min_explicit((device atomic_uint*)&args.rw3[pix],
                                          as_type<uint>(zFront), memory_order_relaxed);
            }
        }
        return;
    }

    // Sphere fallback.
    if (buriedMarker < 0.0f) return;
    const float depthR = rPx * cb->DepthRadiusScale;
    if (depthR < 0.5f) return;
    const float worldDepth = max(cb->Radius * cb->DepthRadiusScale, 1.0e-4f);
    const int2 lo = max(int2(floor(centre - depthR)), int2(0, 0));
    const int2 hi = min(int2(ceil(centre + depthR)), screenMax);
    const float depthR2 = depthR * depthR;
    for (int y = lo.y; y <= hi.y; ++y) {
        for (int x = lo.x; x <= hi.x; ++x) {
            const float2 delta = float2(float(x) + 0.5f, float(y) + 0.5f) - centre;
            const float d2 = dot(delta, delta);
            if (d2 > depthR2) continue;
            const float zFront = p.w - sqrt(max(1.0f - d2 / depthR2, 0.0f)) * worldDepth;
            atomic_fetch_min_explicit(
                (device atomic_uint*)&args.rw3[uint(x) + uint(y) * cb->OutputWidth],
                as_type<uint>(zFront), memory_order_relaxed);
        }
    }
}
