#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct PbfWhitewaterConstants {
    uint ParticleCount;
    uint DiffuseCapacity;
    uint GridX;
    uint GridY;
    uint GridZ;
    uint FrameSeed;
    uint SurfaceWidth;
    uint SurfaceDepth;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float CellSize;
    float DeltaTime;
    float Spacing;
    float Gravity;
    float SurfaceNeighbours;
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float BasinMaxX;
    float BasinMaxY;
    float BasinMaxZ;
    float WaterPlaneY;
    float DeckY;
    float TrappedAirMin;
    float TrappedAirMax;
    float CrestMin;
    float CrestMax;
    float EnergyMin;
    float EnergyMax;
    float FoamGain;
    float FoamDecay;
    float AerationGain;
    float AerationDecay;
    float SprayRate;
    float CrestRate;
    float DiffuseLifetime;
    float BubbleBuoyancy;
    float BubbleDrag;
    float SprayDrag;
    float WetOriginX;
    float WetOriginZ;
    float WetTexelSize;
    float WetDecay;
    uint WetWidth;
    uint WetHeight;
    uint Mode;
    float CausticGain;
};

struct T850Args {
    constant PbfWhitewaterConstants* ubo0 [[id(0)]];
    const device float4* ro1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    const device uint* ro3 [[id(3)]];
    device float4* rw4 [[id(4)]];
    device uint* rw5 [[id(5)]];
};

static constant uint PBFCellCapacity = 64u;

static uint Pcg(uint v) {
    const uint state = v * 747796405u + 2891336453u;
    const uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

static float Random01(thread uint& seed) {
    seed = Pcg(seed);
    return float(seed >> 8u) * (1.0f / 16777216.0f);
}

static float ClampMap(float value, float lo, float hi) {
    return saturate((value - lo) / max(hi - lo, 1.0e-6f));
}

static void StampWetness(constant PbfWhitewaterConstants* cb, device uint* wetness, float2 xz, float amount) {
    if (cb->WetWidth == 0u || cb->WetHeight == 0u) return;
    const float2 t = (xz - float2(cb->WetOriginX, cb->WetOriginZ)) / max(cb->WetTexelSize, 1.0e-4f);
    const int2 c = int2(floor(t));
    for (int dy = -1; dy <= 1; ++dy)
    for (int dx = -1; dx <= 1; ++dx) {
        const int2 texel = c + int2(dx, dy);
        if (texel.x < 0 || texel.y < 0 || texel.x >= (int)cb->WetWidth || texel.y >= (int)cb->WetHeight) continue;
        const float f = saturate(1.0f - length(t - (float2(texel) + 0.5f)) / 1.6f);
        const uint value = uint(saturate(amount * f) * 65535.0f);
        if (value > 0u) atomic_fetch_max_explicit((device atomic_uint*)&wetness[(uint)texel.x + (uint)texel.y * cb->WetWidth], value, memory_order_relaxed);
    }
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfWhitewaterConstants* cb = args.ubo0;
    const uint k = gid.x;
    if (k >= cb->DiffuseCapacity) return;
    const float4 state = args.rw4[k * 2u + 0u];
    if (state.w <= 0.0f) return;
    float3 x = state.xyz;
    float3 v = args.rw4[k * 2u + 1u].xyz;
    float life = state.w;
    const float dt = cb->DeltaTime;
    const uint cells = cb->GridX * cb->GridY * cb->GridZ;
    const float h = max(cb->CellSize, 1.0e-4f);
    const float invH = 1.0f / h;
    const int cx = (int)floor((x.x - cb->GridOriginX) * invH);
    const int cy = (int)floor((x.y - cb->GridOriginY) * invH);
    const int cz = (int)floor((x.z - cb->GridOriginZ) * invH);
    float neighbours = 0.0f;
    float weightSum = 0.0f;
    float3 fluidVelocity = float3(0.0f);
    for (int dz = -1; dz <= 1; ++dz)
    for (int dy = -1; dy <= 1; ++dy)
    for (int dx = -1; dx <= 1; ++dx) {
        const int gx = cx + dx, gy = cy + dy, gz = cz + dz;
        if (gx < 0 || gy < 0 || gz < 0 || gx >= (int)cb->GridX || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint cell = (uint)gx + cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        const uint count = min(args.ro3[cell], PBFCellCapacity);
        for (uint nn = 0u; nn < count; ++nn) {
            const uint j = args.ro3[cells * PBFCellCapacity + cell * PBFCellCapacity + nn];
            if (j >= cb->ParticleCount) continue;
            const float4 pj = args.ro1[j];
            if (pj.w < 0.5f) continue;
            const float3 d = x - pj.xyz;
            const float r2 = dot(d, d);
            if (r2 >= h * h) continue;
            const float w = 1.0f - sqrt(r2) * invH;
            weightSum += w;
            fluidVelocity += args.ro2[j].xyz * w;
            neighbours += 1.0f;
        }
    }
    fluidVelocity /= max(weightSum, 1.0e-6f);
    const float3 gravity = float3(0.0f, -cb->Gravity, 0.0f);
    float kind;
    if (neighbours < 6.0f) {
        kind = 0.0f;
        v += gravity * dt;
        v *= max(1.0f - cb->SprayDrag * dt, 0.0f);
        life -= dt;
    } else if (neighbours <= 20.0f) {
        kind = 1.0f;
        v = fluidVelocity;
        life -= dt;
    } else {
        kind = 2.0f;
        v += -cb->BubbleBuoyancy * gravity * dt + cb->BubbleDrag * (fluidVelocity - v);
        life -= dt;
    }
    x += v * dt;
    const bool inside = x.x > cb->BasinMinX && x.x < cb->BasinMaxX && x.z > cb->BasinMinZ && x.z < cb->BasinMaxZ;
    if (inside) {
        if (x.y < cb->BasinMinY + 0.01f) { x.y = cb->BasinMinY + 0.01f; v.y = max(v.y, 0.0f); }
    } else if (x.y < max(cb->DeckY, cb->BasinMaxY) + 0.01f) {
        StampWetness(cb, args.rw5, x.xz, 0.35f + 0.65f * saturate(life));
        life = 0.0f;
    }
    const float3 centre = 0.5f * float3(cb->BasinMinX + cb->BasinMaxX, cb->BasinMinY + cb->BasinMaxY, cb->BasinMinZ + cb->BasinMaxZ);
    const uint3 xBits = as_type<uint3>(x);
    const bool xFinite = all((xBits & 0x7F800000u) != 0x7F800000u);
    if (x.y < cb->BasinMinY - 0.5f || any(abs(x - centre) > 25.0f) || !xFinite) life = 0.0f;
    args.rw4[k * 2u + 0u] = float4(x, life);
    args.rw4[k * 2u + 1u] = float4(v, kind);
}
