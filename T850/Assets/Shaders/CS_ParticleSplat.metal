#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct ParticleConstants {
    uint ParticleCount;
    uint OutputWidth;
    uint OutputHeight;
    uint Iteration;            // MODE_STAMP | MODE_RESOLVE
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
    uint Shape;                // 0 sphere, 1 sprite, 2 streak
    uint Blend;                // 0 additive, 1 alpha
    uint Source;               // 0 procedural, 1 buffer
    float ScreenSpace;         // 1 = screen-space fluid: the splat resolve can stand down
    float TileCountX;
    float TileCountY;
    uint FrameIndex;           // stamped into TileMasks so stale tiles from earlier frames are ignored
    float ProjScaleY;          // Projection.m[1][1]
    float Style;               // 0 shaded, 1 wireframe, 2 flat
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
    const device float4* ro1 [[id(1)]];               // Positions
    device float4* rw2 [[id(2)]];                     // Projected
    device uint* rw3 [[id(3)]];                       // TileMasks
    texture2d<float, access::write> tex4 [[id(4)]];   // OutputTexture (rgba16float)
    texture2d<float> tex5 [[id(5)]];                  // SceneDepth
};

#define TILE 8u
#define SHAPE_SPHERE 0u
#define SHAPE_SPRITE 1u
#define SHAPE_STREAK 2u
#define MODE_STAMP   0u
#define MODE_RESOLVE 1u

// Row-vector view-projection: ViewProjection[k] holds row k.
static float4 Transform(float3 p, constant ParticleConstants* cb) {
    return p.x * cb->ViewProjection[0] + p.y * cb->ViewProjection[1] +
           p.z * cb->ViewProjection[2] + cb->ViewProjection[3];
}

static float Hash(uint n) {
    n = (n << 13u) ^ n;
    n = n * (n * n * 15731u + 789221u) + 1376312589u;
    return float(n & 0x7fffffffu) / 2147483647.0f;
}

static float ProceduralAge(uint i, constant ParticleConstants* cb) {
    if (cb->Lifetime <= 1e-4f) return 0.0f;
    const float phase = Hash(i * 9781u + 17u);
    return fract(cb->TimeSeconds / cb->Lifetime + phase);
}

static float3 RampColor(float t, constant ParticleConstants* cb) {
    t = saturate(t);
    const float s = t * 3.0f;
    const uint k = min((uint)floor(s), 2u);
    const float f = s - float(k);
    const float3 a = k == 0u ? float3(cb->Color0) : (k == 1u ? float3(cb->Color1) : float3(cb->Color2));
    const float3 b = k == 0u ? float3(cb->Color1) : (k == 1u ? float3(cb->Color2) : float3(cb->Color3));
    return mix(a, b, f);
}

static void ProceduralParticle(uint i, constant ParticleConstants* cb,
                               thread float3& position, thread float3& velocity, thread float& age) {
    age = ProceduralAge(i, cb);
    const float angle = Hash(i * 6271u + 43u) * 6.28318530718f;
    const float radialSeed = Hash(i * 3253u + 91u);
    const float radialDistance = cb->Spread * radialSeed * (0.2f + age);
    const float wobble = sin(cb->TimeSeconds * (1.0f + Hash(i * 1877u + 7u) * 2.0f) + angle) *
                         cb->Spread * 0.25f;

    const float3 local = float3(cos(angle) * radialDistance + wobble,
                                age * cb->Rise,
                                sin(angle) * radialDistance - wobble * 0.5f);
    position = float3(cb->EmitterPosition) + local;
    const float riseSpeed = cb->Rise / max(cb->Lifetime, 1e-4f);
    velocity = float3(-sin(angle) * radialDistance * 2.0f,
                      riseSpeed,
                      cos(angle) * radialDistance * 2.0f);
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleConstants* cb = args.ubo0;
    const uint threadGridWidth = ((cb->OutputWidth + 63u) / 64u) * 64u;
    const uint flat = id.x + id.y * threadGridWidth;
    const uint i = flat;

    if (cb->Iteration == MODE_STAMP) {
        if (i >= cb->ParticleCount) return;

        float3 position;
        float3 velocity;
        float age = 1.0f;
        if (cb->Source == 0u) {
            ProceduralParticle(i, cb, position, velocity, age);
        } else {
            // w = alive flag. Retired particles are parked at y = -1000.
            if (args.ro1[i].w < 0.5f) {
                args.rw2[i] = float4(0.0f, 0.0f, -1.0f, 0.0f);
                return;
            }
            position = args.ro1[i].xyz;
            velocity = float3(0.0f, 0.0f, 0.0f);
            age = 1.0f;
        }

        const float4 clip = Transform(position, cb);
        if (clip.w <= 1e-4f) {
            args.rw2[i] = float4(0.0f, 0.0f, -1.0f, 0.0f);   // negative radius = culled
            return;
        }

        const float2 ndc = clip.xy / clip.w;
        const float2 uv = float2(ndc.x * 0.5f + 0.5f, 0.5f - ndc.y * 0.5f);
        const float sizeScale = mix(cb->SizeScaleMin, cb->SizeScaleMax, age);
        // Projected radius in pixels: R * P11 * (H/2) / w.
        const float radiusPx = cb->Radius * sizeScale * cb->ProjScaleY * 0.5f *
                               float(cb->OutputHeight) / max(clip.w, 1e-3f);
        args.rw2[i] = float4(uv, radiusPx, clip.w);

        // Stamp the frame index into every tile the splat radius covers.
        const float2 centrePx = uv * float2(float(cb->OutputWidth), float(cb->OutputHeight));
        const float reach = radiusPx;
        const int tx0 = (int)floor((centrePx.x - reach) / float(TILE));
        const int tx1 = (int)floor((centrePx.x + reach) / float(TILE));
        const int ty0 = (int)floor((centrePx.y - reach) / float(TILE));
        const int ty1 = (int)floor((centrePx.y + reach) / float(TILE));
        const int maxTx = (int)max(cb->TileCountX - 1.0f, 0.0f);
        const int maxTy = (int)max(cb->TileCountY - 1.0f, 0.0f);
        for (int ty = max(ty0, 0); ty <= min(ty1, maxTy); ++ty)
        for (int tx = max(tx0, 0); tx <= min(tx1, maxTx); ++tx)
            atomic_fetch_max_explicit(
                (device atomic_uint*)&args.rw3[tx + int(cb->TileCountX) * ty],
                cb->FrameIndex, memory_order_relaxed);
        return;
    }

    // MODE_RESOLVE: one thread per pixel.
    if (id.x >= cb->OutputWidth || id.y >= cb->OutputHeight) return;
    const uint pixelX = id.x;
    const uint pixelY = id.y;
    const uint2 imagePixel = uint2(pixelX, pixelY);
    const float2 pixelCentre = float2(float(pixelX) + 0.5f, float(pixelY) + 0.5f);
    const uint tileX = pixelX / TILE;
    const uint tileY = pixelY / TILE;
    const uint tile = tileX + uint(cb->TileCountX) * tileY;
    if (args.rw3[tile] != cb->FrameIndex) {
        args.tex4.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
        return;
    }

    // Linear view depth of the opaque scene at this pixel.
    const float rawDepth = args.tex5.read(uint2(pixelX, pixelY)).x;
    const float sceneZ = rawDepth > 0.0f && abs(rawDepth - cb->ProjA) > 1e-9f
        ? cb->ProjB / (rawDepth - cb->ProjA) : 1.0e9f;

    const float2 tileMin = float2(float(tileX * TILE), float(tileY * TILE));
    const float2 tileMax = tileMin + float2(float(TILE), float(TILE));
    float3 accumColor = float3(0.0f, 0.0f, 0.0f);
    float weightSum = 0.0f;

    for (uint j = 0u; j < cb->ParticleCount; ++j) {
        const float4 proj = args.rw2[j];
        if (proj.z <= 0.0f) continue;
        const float2 centrePx = proj.xy * float2(float(cb->OutputWidth), float(cb->OutputHeight));
        const float r = proj.z;
        if (centrePx.x + r < tileMin.x || centrePx.x - r > tileMax.x ||
            centrePx.y + r < tileMin.y || centrePx.y - r > tileMax.y)
            continue;

        const float2 delta = pixelCentre - centrePx;
        const float inner = r * (1.0f - saturate(cb->Softness));
        float d;
        if (cb->Shape == SHAPE_SPRITE) {
            d = max(abs(delta.x), abs(delta.y));
        } else if (cb->Shape == SHAPE_STREAK) {
            d = length(delta * float2(1.0f, 0.25f));
        } else {
            d = length(delta);
        }
        float shape;
        if (cb->Style >= 1.5f) {
            shape = d <= r ? 1.0f : 0.0f;
        } else if (cb->Style >= 0.5f) {
            const float ring = r * (1.0f - 0.12f);
            const float width = max(1.0f, r * 0.10f);
            shape = 1.0f - smoothstep(0.0f, width, abs(d - ring));
        } else {
            shape = 1.0f - smoothstep(inner, max(r, inner + 1e-4f), d);
        }
        if (shape <= 0.0f) continue;

        // Soft-particle occlusion: compare the splat's FRONT surface with the scene depth.
        float occlusion = 1.0f;
        if (cb->DepthBias > 0.0f) {
            const float frontZ = proj.w - cb->Radius;
            occlusion = saturate((sceneZ - frontZ) / cb->DepthBias);
            if (occlusion <= 0.0f) continue;
        }

        const float variation = Hash(j * 2654435761u) * 0.35f;
        const float age = cb->Source == 0u ? ProceduralAge(j, cb) : variation;
        const float3 tint = RampColor(age, cb);

        if (cb->Blend == 0u) {
            accumColor += tint * shape * occlusion * cb->Intensity;
        } else {
            const float weight = shape * occlusion;
            accumColor += tint * weight;
            weightSum += weight;
        }
    }

    float accumAlpha = 0.0f;
    if (cb->Blend != 0u && weightSum > 1e-5f) {
        accumColor /= weightSum;
        accumAlpha = cb->Opacity * (1.0f - exp(-weightSum * 0.35f));
    }

    if (cb->Blend == 0u) {
        if (dot(accumColor, accumColor) <= 1e-6f) {
            args.tex4.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
            return;
        }
        args.tex4.write(float4(accumColor, 1.0f), imagePixel);
        return;
    }
    if (accumAlpha <= 0.001f) {
        args.tex4.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
        return;
    }
    args.tex4.write(float4(accumColor, accumAlpha), imagePixel);
}
