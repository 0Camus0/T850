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
    const device uint* ro1 [[id(1)]];
    const device float4* ro2 [[id(2)]];
    const device uint* ro3 [[id(3)]];
    const device float4* ro4 [[id(4)]];
    device float4* rw5 [[id(5)]];
    device float4* rw6 [[id(6)]];
    device uint* rw7 [[id(7)]];
    device uint* rw8 [[id(8)]];
};

static int3 PbfCellOf(constant PbfWhitewaterConstants* cb, float3 p) {
    const float inv = 1.0f / max(cb->CellSize, 1.0e-4f);
    return int3(clamp((int)floor((p.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1),
                clamp((int)floor((p.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1),
                clamp((int)floor((p.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1));
}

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
    for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
        const int2 texel = c + int2(dx, dy);
        if (texel.x < 0 || texel.y < 0 || texel.x >= int(cb->WetWidth) || texel.y >= int(cb->WetHeight)) continue;
        const float f = saturate(1.0f - length(t - (float2(texel) + 0.5f)) / 1.6f);
        const uint value = uint(saturate(amount * f) * 65535.0f);
        if (value > 0u) atomic_fetch_max_explicit((device atomic_uint*)&wetness[(uint)texel.x + (uint)texel.y * cb->WetWidth], value, memory_order_relaxed);
    }
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfWhitewaterConstants* cb = args.ubo0;
    const uint slot = gid.x;
    if (slot >= cb->ParticleCount) return;
    const uint original = args.ro3[slot];
    const float4 self = args.ro2[slot];
    if (self.w < 0.5f) {
        args.rw5[original] = float4(0.0f);
        return;
    }
    const float3 xi = self.xyz;
    const float3 vi = args.ro4[original].xyz;

    const float h = max(cb->CellSize, 1.0e-4f);
    const float invH = 1.0f / h;
    const float h2 = h * h;
    const int3 c = PbfCellOf(cb, xi);
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)cb->GridX - 1);
    float trapped = 0.0f;
    float3 gradient = float3(0.0f);
    float neighbours = 0.0f;
    for (int dz = -1; dz <= 1; ++dz) for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint row = cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        for (uint k = args.ro1[row + x0]; k < args.ro1[row + x1 + 1u]; ++k) {
            const float4 pj = args.ro2[k];
            if (pj.w < 0.5f) continue;
            const uint j = args.ro3[k];
            if (j == original) continue;
            const float3 d = xi - pj.xyz;
            const float r2 = dot(d, d);
            if (r2 >= h2 || r2 < 1.0e-10f) continue;
            const float r = sqrt(r2);
            const float w = 1.0f - r * invH;
            const float3 vij = vi - args.ro4[j].xyz;
            const float vlen = length(vij);
            if (vlen > 1.0e-4f) trapped += vlen * (1.0f - dot(vij / vlen, d / r)) * w;
            gradient += d / r * w;
            neighbours += 1.0f;
        }
    }

    const float speed = length(vi);
    const float surfaceness = 1.0f - saturate(neighbours / max(cb->SurfaceNeighbours, 1.0f));
    const float gradientLength = length(gradient);
    const float3 outwardNormal = gradientLength > 1.0e-4f ? gradient / gradientLength : float3(0.0f, 1.0f, 0.0f);
    const float outward = speed > 1.0e-3f ? dot(vi / speed, outwardNormal) : 0.0f;
    const float crest = surfaceness * saturate((outward - 0.4f) / 0.6f) * speed;
    const float energy = 0.5f * speed * speed;
    const float trappedPotential = ClampMap(trapped, cb->TrappedAirMin, cb->TrappedAirMax);
    const float crestPotential = ClampMap(crest, cb->CrestMin, cb->CrestMax);
    const float energyPotential = ClampMap(energy, cb->EnergyMin, cb->EnergyMax);
    const float source = (trappedPotential + crestPotential) * energyPotential;

    const float4 previous = args.rw5[original];
    float foam = previous.x * cb->FoamDecay;
    float aeration = previous.y * cb->AerationDecay;
    const bool submerged = neighbours >= cb->SurfaceNeighbours;
    if (submerged) {
        aeration += source * cb->AerationGain * cb->DeltaTime + foam * 0.5f;
        foam *= 0.5f;
    } else {
        foam += source * cb->FoamGain * cb->DeltaTime + aeration * (1.0f - cb->AerationDecay);
    }
    const float targetAgitation = saturate((speed - 0.05f) / 0.8f);
    const float agitation = mix(previous.z, targetAgitation, 1.0f - exp(-cb->DeltaTime / 0.25f));
    args.rw5[original] = float4(min(foam, 2.0f), min(aeration, 2.0f), agitation, trappedPotential);

    if (cb->DiffuseCapacity > 0u && source > 0.0f && cb->DeltaTime > 0.0f) {
        uint seed = original * 9781u + cb->FrameSeed * 6271u + 1u;
        const float expected = energyPotential * (cb->SprayRate * trappedPotential + cb->CrestRate * crestPotential) * cb->DeltaTime;
        uint emit = uint(expected);
        if (Random01(seed) < fract(expected)) emit += 1u;
        emit = min(emit, 4u);
        if (emit > 0u) {
            const uint base = atomic_fetch_add_explicit((device atomic_uint*)&args.rw7[0], emit, memory_order_relaxed);
            const float3 axis = speed > 1.0e-3f ? vi / speed : float3(0.0f, 1.0f, 0.0f);
            const float3 helper = abs(axis.y) < 0.9f ? float3(0.0f, 1.0f, 0.0f) : float3(1.0f, 0.0f, 0.0f);
            const float3 e1 = normalize(cross(axis, helper));
            const float3 e2 = cross(axis, e1);
            for (uint k = 0u; k < emit; ++k) {
                const float radius = 0.5f * cb->Spacing * sqrt(Random01(seed));
                const float angle = 6.2831853f * Random01(seed);
                const float along = Random01(seed);
                const float3 offset = radius * (cos(angle) * e1 + sin(angle) * e2);
                const float3 position = xi + offset + vi * cb->DeltaTime * along;
                const float3 velocity = vi + offset * 2.0f;
                const float life = cb->DiffuseLifetime * (0.5f + Random01(seed));
                const uint slotOut = (base + k) % cb->DiffuseCapacity;
                args.rw6[slotOut * 2u + 0u] = float4(position, life);
                args.rw6[slotOut * 2u + 1u] = float4(velocity, 0.0f);
            }
        }
    }

    const bool outside = xi.x < cb->BasinMinX || xi.x > cb->BasinMaxX || xi.z < cb->BasinMinZ || xi.z > cb->BasinMaxZ;
    const float edge = min(min(xi.x - cb->BasinMinX, cb->BasinMaxX - xi.x), min(xi.z - cb->BasinMinZ, cb->BasinMaxZ - xi.z));
    if ((outside && xi.y < cb->DeckY + 0.6f && vi.y < 0.5f) || (!outside && edge < 0.15f && xi.y > cb->BasinMaxY))
        StampWetness(cb, args.rw8, xi.xz, 1.0f);
}
