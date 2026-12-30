#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct TorchParticleConstants {
    float4x4 ViewProjection;
    float4 EmitterAndTime;
    float4 AdditionalEmitterXZ;
    float4 OutputSizeCountEnabled;
    float4 Motion;
    float4 ParticleColor0;
    float4 ParticleColor1;
    float4 ParticleColor2;
    float4 ShapeTuning;
    float4 WobbleTuning;
    float4 FadeTuning;
    float4 IntensityTuning;
};

struct T850Args {
    constant TorchParticleConstants* ubo0 [[id(0)]];
    texture2d<float, access::write> tex1 [[id(1)]];
    texture2d<float> tex2 [[id(2)]];
};

static float Hash(uint value) {
    value ^= value >> 16;
    value *= 0x7feb352du;
    value ^= value >> 15;
    value *= 0x846ca68bu;
    value ^= value >> 16;
    return (float)(value & 0x00ffffffu) / 16777215.0f;
}

static float3 ParticleColor(constant TorchParticleConstants* cb, uint index) {
    const uint paletteIndex = index % 3u;
    if (paletteIndex == 0u) return cb->ParticleColor0.rgb;
    if (paletteIndex == 1u) return cb->ParticleColor1.rgb;
    return cb->ParticleColor2.rgb;
}

static float3 EmitterPosition(constant TorchParticleConstants* cb, uint emitterIndex) {
    if (emitterIndex == 0u) return cb->EmitterAndTime.xyz;
    if (emitterIndex == 1u) return float3(cb->AdditionalEmitterXZ.xy, cb->EmitterAndTime.y).xzy;
    return float3(cb->AdditionalEmitterXZ.zw, cb->EmitterAndTime.y).xzy;
}

kernel void CS(uint3 gid [[thread_position_in_grid]],
               uint gi [[thread_index_in_threadgroup]],
               uint3 tile [[threadgroup_position_in_grid]],
               constant T850Args& args [[buffer(0)]]) {
    constant TorchParticleConstants* cb = args.ubo0;
    threadgroup float4 ProjectedParticles[64];
    threadgroup float ParticleAges[64];
    threadgroup atomic_uint TileMasks[2];
    const uint2 outputSize = uint2(cb->OutputSizeCountEnabled.xy);
    const bool validPixel = all(gid.xy < outputSize);
    const uint particleCount = uint(cb->OutputSizeCountEnabled.z);
    if (cb->OutputSizeCountEnabled.w < 0.5f || particleCount == 0u) {
        if (validPixel) args.tex1.write(float4(0.0f, 0.0f, 0.0f, 0.0f), gid.xy);
        return;
    }
    const float lifetime = max(cb->Motion.x, 0.001f);
    const float riseHeight = cb->Motion.y;
    const float spread = cb->Motion.z;
    const float baseSize = cb->Motion.w;
    const float time = cb->EmitterAndTime.w;
    const float2 uv = (float2(gid.xy) + 0.5f) / float2(outputSize);
    const float aspect = float(outputSize.x) / max(float(outputSize.y), 1.0f);
    const float2 tileMin = (float2(tile.xy * 8u) + 0.5f) / float2(outputSize);
    const float2 tileMax = (float2(min(tile.xy * 8u + 8u, outputSize)) - 0.5f) / float2(outputSize);
    float sceneDepth = 0.0f;
    if (validPixel) sceneDepth = args.tex2.read(gid.xy).x;
    float3 accumulated = float3(0.0f);
    float accumulatedAlpha = 0.0f;
    const uint emitterCount = min(uint(cb->OutputSizeCountEnabled.w), 3u);
    for (uint batch = 0u; batch < particleCount * emitterCount; batch += 64u) {
        if (gi < 2u) atomic_store_explicit(&TileMasks[gi], 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        const uint seedIndex = batch + gi;
        if (seedIndex < particleCount * emitterCount) {
            const uint emitterIndex = seedIndex / particleCount;
            const float phase = Hash(seedIndex * 9781u + 17u);
            const float age = fract(time / lifetime + phase);
            const float angle = Hash(seedIndex * 6271u + 43u) * 6.28318530718f;
            const float radialSeed = mix(cb->ShapeTuning.x, 1.0f, Hash(seedIndex * 3253u + 91u));
            const float radialDistance = spread * radialSeed * (cb->ShapeTuning.y + age * cb->ShapeTuning.z);
            const float wobble = sin(time * (cb->WobbleTuning.x + Hash(seedIndex * 1877u + 7u) * cb->WobbleTuning.y) + angle) * spread * cb->ShapeTuning.w;
            float3 position = EmitterPosition(cb, emitterIndex);
            position.x += cos(angle) * radialDistance + wobble;
            position.z += sin(angle) * radialDistance - wobble * cb->WobbleTuning.z;
            position.y += age * riseHeight;
            const float4 clip = cb->ViewProjection * float4(position, 1.0f);
            if (clip.w > 0.0001f) {
                const float particleDepth = clip.z / clip.w;
                const float2 ndc = clip.xy / clip.w;
                const float2 centerUv = float2(ndc.x * 0.5f + 0.5f, 0.5f - ndc.y * 0.5f);
                const float radius = baseSize * mix(cb->FadeTuning.x, cb->FadeTuning.y, age) / max(clip.w, cb->WobbleTuning.w);
                const float2 extent = float2(radius / aspect, radius);
                if (particleDepth >= 0.0f && particleDepth <= 1.0f && radius > 0.0f &&
                    all(centerUv + extent >= tileMin) && all(centerUv - extent <= tileMax)) {
                    ProjectedParticles[gi] = float4(centerUv, radius, particleDepth);
                    ParticleAges[gi] = age;
                    atomic_fetch_or_explicit(&TileMasks[gi / 32u], 1u << (gi % 32u), memory_order_relaxed);
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (validPixel) {
            for (uint maskWord = 0u; maskWord < 2u; ++maskWord) {
                uint mask = atomic_load_explicit(&TileMasks[maskWord], memory_order_relaxed);
                while (mask != 0u) {
                    const uint slot = maskWord * 32u + ctz(mask);
                    mask &= mask - 1u;
                    const float4 particle = ProjectedParticles[slot];
                    if (particle.w < sceneDepth) continue;
                    float2 delta = uv - particle.xy;
                    delta.x *= aspect;
                    const float radius = particle.z;
                    const float distanceToEdge = max(abs(delta.x), abs(delta.y));
                    const float pixelWidth = 1.0f / max(float(outputSize.y), 1.0f);
                    const float edgeSoftness = min(pixelWidth, radius * cb->FadeTuning.z);
                    const float shape = 1.0f - smoothstep(max(radius - edgeSoftness, 0.0f), radius, distanceToEdge);
                    const float age = ParticleAges[slot];
                    const float fadeIn = smoothstep(0.0f, cb->FadeTuning.w, age);
                    const float fadeOut = 1.0f - smoothstep(cb->IntensityTuning.x, 1.0f, age);
                    const float intensity = shape * fadeIn * fadeOut;
                    accumulated += ParticleColor(cb, (batch + slot) % particleCount) * intensity * cb->IntensityTuning.y;
                    accumulatedAlpha = max(accumulatedAlpha, intensity);
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (validPixel) args.tex1.write(float4(accumulated, saturate(accumulatedAlpha)), gid.xy);
}
