#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct ParticleConstants {
    uint ParticleCount;
    uint OutputWidth;
    uint OutputHeight;
    uint Iteration;
    float ParticleRadius;
    float DepthBias;
    float Opacity;
    float Pad0;
    packed_float3 CameraPosition;
    float Pad1;
    packed_float3 FluidColor;
    float TileCountX;
    float TileCountY;
    float Pad2;
    float Pad3;
    float Pad4;
};

struct T850Args {
    constant ParticleConstants* ubo0 [[id(0)]];
    const device float4* ro1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    device float4* rw3 [[id(3)]];
    device uint* rw4 [[id(4)]];
    const device float* ro5 [[id(5)]];
    texture2d<float, access::write> tex6 [[id(6)]];
};

static constant uint TILE = 8u;
static constant uint MODE_STAMP = 0u;
static constant uint MODE_RESOLVE = 1u;

static float4 Transform(const device float* vp, float3 p) {
    return float4(p.x * vp[0] + p.y * vp[4] + p.z * vp[8] + vp[12],
                  p.x * vp[1] + p.y * vp[5] + p.z * vp[9] + vp[13],
                  p.x * vp[2] + p.y * vp[6] + p.z * vp[10] + vp[14],
                  p.x * vp[3] + p.y * vp[7] + p.z * vp[11] + vp[15]);
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (cb->Iteration == MODE_STAMP) {
        if (i >= cb->ParticleCount) return;
        const float4 clip = Transform(args.ro5, args.ro1[i].xyz);
        if (clip.w <= 1e-4f) { args.rw3[i] = float4(0.0f, 0.0f, -1.0f, 0.0f); return; }
        const float2 ndc = clip.xy / clip.w;
        const float2 uv = float2(ndc.x * 0.5f + 0.5f, 0.5f - ndc.y * 0.5f);
        const float radiusPx = cb->ParticleRadius * (float)cb->OutputHeight / max(clip.w, 1e-3f);
        args.rw3[i] = float4(uv, radiusPx, clip.w);
        if (uv.x < 0.0f || uv.x > 1.0f || uv.y < 0.0f || uv.y > 1.0f) return;
        const uint tx = min((uint)(uv.x * (float)(cb->OutputWidth / TILE)), (uint)max(cb->TileCountX - 1.0f, 0.0f));
        const uint ty = min((uint)(uv.y * (float)(cb->OutputHeight / TILE)), (uint)max(cb->TileCountY - 1.0f, 0.0f));
        const uint tile = tx + (uint)cb->TileCountX * ty;
        atomic_fetch_or_explicit((device atomic_uint*)&args.rw4[tile], 1u, memory_order_relaxed);
        return;
    }
    const uint2 pixel = uint2(i % cb->OutputWidth, i / cb->OutputWidth);
    if (i >= cb->OutputWidth * cb->OutputHeight) return;
    const uint tileX = pixel.x / TILE;
    const uint tileY = pixel.y / TILE;
    const uint tile = tileX + (uint)cb->TileCountX * tileY;
    if (args.rw4[tile] == 0u) { args.tex6.write(float4(0.0f, 0.0f, 0.0f, 0.0f), pixel); return; }
    const float2 pixelCentre = float2(pixel) + 0.5f;
    float3 accumColor = float3(0.0f);
    float accumAlpha = 0.0f;
    const float2 tileMin = float2((float)(tileX * TILE), (float)(tileY * TILE));
    const float2 tileMax = tileMin + float2((float)TILE, (float)TILE);
    for (uint j = 0u; j < cb->ParticleCount; ++j) {
        const float4 proj = args.rw3[j];
        if (proj.z <= 0.0f) continue;
        const float2 centrePx = proj.xy * float2((float)cb->OutputWidth, (float)cb->OutputHeight);
        const float r = proj.z;
        if (centrePx.x + r < tileMin.x || centrePx.x - r > tileMax.x ||
            centrePx.y + r < tileMin.y || centrePx.y - r > tileMax.y) continue;
        const float2 delta = pixelCentre - centrePx;
        const float dist = length(delta);
        if (dist > r) continue;
        const float edge = saturate(1.0f - dist / max(r, 1e-3f));
        const float shape = smoothstep(0.0f, 0.35f, edge);
        const float speed = length(args.ro2[j].xyz);
        const float3 tint = mix(float3(cb->FluidColor), float3(1.0f, 1.0f, 1.0f), saturate(speed / 8.0f) * 0.35f);
        const float weight = shape * cb->Opacity * saturate(1.0f - accumAlpha);
        accumColor += tint * weight;
        accumAlpha += weight;
    }
    if (accumAlpha <= 0.001f) { args.tex6.write(float4(0.0f, 0.0f, 0.0f, 0.0f), pixel); return; }
    args.tex6.write(float4(accumColor / max(accumAlpha, 1e-4f), saturate(accumAlpha)), pixel);
}
