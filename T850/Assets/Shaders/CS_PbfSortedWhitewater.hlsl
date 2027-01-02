// T850 PBF sorted path: whitewater sources for the screen-space renderer.
//
// Sorted-neighbour form of CS_PbfWhitewater. Runs on the sorted arrays produced by the
// substep (CellStart, SortedPositions, SortedIds) and reads the final velocities by
// original id, so it needs no fixed-capacity neighbour grid. One thread per sorted slot;
// outputs are written back by original particle id because the renderer reads them
// per particle.
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(0, 0)]]
#endif
cbuffer PbfWhitewaterConstants : register(b0)
{
    uint  ParticleCount;
    uint  DiffuseCapacity;
    uint  GridX;
    uint  GridY;

    uint  GridZ;
    uint  FrameSeed;
    uint  SurfaceWidth;
    uint  SurfaceDepth;

    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float CellSize;           // neighbour radius h (the grid cell)

    float DeltaTime;          // seconds simulated since the previous whitewater update
    float Spacing;            // particle spacing
    float Gravity;            // m/s^2, positive
    float SurfaceNeighbours;  // at or above: an interior (submerged) particle

    float BasinMinX;
    float BasinMinY;          // floor
    float BasinMinZ;
    float BasinMaxX;

    float BasinMaxY;          // coping top
    float BasinMaxZ;
    float WaterPlaneY;
    float DeckY;

    float TrappedAirMin;
    float TrappedAirMax;
    float CrestMin;
    float CrestMax;

    float EnergyMin;
    float EnergyMax;
    float FoamGain;           // foam per second at full potential
    float FoamDecay;          // exp(-dt / foam lifetime)

    float AerationGain;
    float AerationDecay;
    float SprayRate;          // secondary particles per second per fluid particle (trapped air)
    float CrestRate;          // secondary particles per second per fluid particle (crests)

    float DiffuseLifetime;
    float BubbleBuoyancy;
    float BubbleDrag;
    float SprayDrag;

    float WetOriginX;
    float WetOriginZ;
    float WetTexelSize;
    float WetDecay;           // exp(-dt / drying time)

    uint  WetWidth;
    uint  WetHeight;
    uint  Mode;               // CS_PbfFields only
    float CausticGain;        // CS_PbfFields only
};

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(1, 0)]]
#endif
StructuredBuffer<uint> CellStart : register(t0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
StructuredBuffer<float4> SortedPositions : register(t1);   // xyz, w = alive
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
StructuredBuffer<uint> SortedIds : register(t2);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
StructuredBuffer<float4> Velocities : register(t3);        // final velocities, original ids
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
RWStructuredBuffer<float4> Whitewater : register(u0);
// Two float4 per secondary particle: [0] position, life (<= 0 = free slot), [1] velocity, class.
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
RWStructuredBuffer<float4> Diffuse : register(u1);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(7, 0)]]
#endif
RWStructuredBuffer<uint> Counter : register(u2);      // [0] ring cursor
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(8, 0)]]
#endif
RWStructuredBuffer<uint> Wetness : register(u3);      // 0..65535 per texel

int3 PbfCellOf(float3 p)
{
    const float inv = 1.0f / max(CellSize, 1.0e-4f);
    return int3(clamp((int)floor((p.x - GridOriginX) * inv), 0, (int)GridX - 1),
                clamp((int)floor((p.y - GridOriginY) * inv), 0, (int)GridY - 1),
                clamp((int)floor((p.z - GridOriginZ) * inv), 0, (int)GridZ - 1));
}

uint Pcg(uint v)
{
    const uint state = v * 747796405u + 2891336453u;
    const uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

float Random01(inout uint seed)
{
    seed = Pcg(seed);
    return float(seed >> 8u) * (1.0f / 16777216.0f);
}

float ClampMap(float value, float lo, float hi)
{
    return saturate((value - lo) / max(hi - lo, 1.0e-6f));
}

// Marks the wetness map around a landing point (3x3 texels, soft edge).
void StampWetness(float2 xz, float amount)
{
    if (WetWidth == 0u || WetHeight == 0u) return;
    const float2 t = (xz - float2(WetOriginX, WetOriginZ)) / max(WetTexelSize, 1.0e-4f);
    const int2 c = int2(floor(t));
    [unroll]
    for (int dy = -1; dy <= 1; ++dy)
    [unroll]
    for (int dx = -1; dx <= 1; ++dx) {
        const int2 texel = c + int2(dx, dy);
        if (texel.x < 0 || texel.y < 0 || texel.x >= int(WetWidth) || texel.y >= int(WetHeight)) continue;
        const float f = saturate(1.0f - length(t - (float2(texel) + 0.5f)) / 1.6f);
        const uint value = uint(saturate(amount * f) * 65535.0f);
        if (value > 0u) InterlockedMax(Wetness[uint(texel.x) + uint(texel.y) * WetWidth], value);
    }
}

[numthreads(64, 1, 1)]
void CS(uint3 id : SV_DispatchThreadID)
{
    const uint slot = id.x;
    if (slot >= ParticleCount) return;
    const uint original = SortedIds[slot];
    const float4 self = SortedPositions[slot];
    if (self.w < 0.5f) {
        Whitewater[original] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        return;
    }
    const float3 xi = self.xyz;
    const float3 vi = Velocities[original].xyz;

    const float h = max(CellSize, 1.0e-4f);
    const float invH = 1.0f / h;
    const float h2 = h * h;
    const int3 c = PbfCellOf(xi);
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)GridX - 1);
    float trapped = 0.0f;
    float3 gradient = float3(0.0f, 0.0f, 0.0f);
    float neighbours = 0.0f;
    [loop]
    for (int dz = -1; dz <= 1; ++dz)
    [loop]
    for (int dy = -1; dy <= 1; ++dy) {
        const int gy = c.y + dy, gz = c.z + dz;
        if (gy < 0 || gz < 0 || gy >= (int)GridY || gz >= (int)GridZ) continue;
        const uint row = GridX * ((uint)gy + GridY * (uint)gz);
        [loop]
        for (uint k = CellStart[row + x0]; k < CellStart[row + x1 + 1u]; ++k) {
            const float4 pj = SortedPositions[k];
            if (pj.w < 0.5f) continue;
            const uint j = SortedIds[k];
            if (j == original) continue;
            const float3 d = xi - pj.xyz;
            const float r2 = dot(d, d);
            if (r2 >= h2 || r2 < 1.0e-10f) continue;
            const float r = sqrt(r2);
            const float w = 1.0f - r * invH;
            const float3 vij = vi - Velocities[j].xyz;
            const float vlen = length(vij);
            // (1 - v_ij . x_ij) is 2 for particles running into each other, 0 when parting.
            if (vlen > 1.0e-4f) trapped += vlen * (1.0f - dot(vij / vlen, d / r)) * w;
            gradient += d / r * w;   // points away from the neighbours: outward at a surface
            neighbours += 1.0f;
        }
    }

    const float speed = length(vi);
    const float surfaceness = 1.0f - saturate(neighbours / max(SurfaceNeighbours, 1.0f));
    const float gradientLength = length(gradient);
    const float3 outwardNormal = gradientLength > 1.0e-4f ? gradient / gradientLength : float3(0.0f, 1.0f, 0.0f);
    const float outward = speed > 1.0e-3f ? dot(vi / speed, outwardNormal) : 0.0f;
    const float crest = surfaceness * saturate((outward - 0.4f) / 0.6f) * speed;
    const float energy = 0.5f * speed * speed;
    const float trappedPotential = ClampMap(trapped, TrappedAirMin, TrappedAirMax);
    const float crestPotential = ClampMap(crest, CrestMin, CrestMax);
    const float energyPotential = ClampMap(energy, EnergyMin, EnergyMax);
    const float source = (trappedPotential + crestPotential) * energyPotential;

    // Whitewater carried by the fluid: foam at the surface, entrained air below it. Foam that
    // is pulled under becomes air; air that reaches the surface becomes foam again.
    const float4 previous = Whitewater[original];
    float foam = previous.x * FoamDecay;
    float aeration = previous.y * AerationDecay;
    const bool submerged = neighbours >= SurfaceNeighbours;
    if (submerged) {
        aeration += source * AerationGain * DeltaTime + foam * 0.5f;
        foam *= 0.5f;
    } else {
        foam += source * FoamGain * DeltaTime + aeration * (1.0f - AerationDecay);
    }
    const float targetAgitation = saturate((speed - 0.05f) / 0.8f);
    const float agitation = lerp(previous.z, targetAgitation, 1.0f - exp(-DeltaTime / 0.25f));
    Whitewater[original] = float4(min(foam, 2.0f), min(aeration, 2.0f), agitation, trappedPotential);

    // Secondary particles, placed in a cylinder around the velocity (Ihmsen et al. 2012).
    if (DiffuseCapacity > 0u && source > 0.0f && DeltaTime > 0.0f) {
        uint seed = original * 9781u + FrameSeed * 6271u + 1u;
        const float expected = energyPotential * (SprayRate * trappedPotential + CrestRate * crestPotential) * DeltaTime;
        uint emit = uint(expected);
        if (Random01(seed) < frac(expected)) emit += 1u;
        emit = min(emit, 4u);
        if (emit > 0u) {
            uint base = 0u;
            InterlockedAdd(Counter[0], emit, base);
            const float3 axis = speed > 1.0e-3f ? vi / speed : float3(0.0f, 1.0f, 0.0f);
            const float3 helper = abs(axis.y) < 0.9f ? float3(0.0f, 1.0f, 0.0f) : float3(1.0f, 0.0f, 0.0f);
            const float3 e1 = normalize(cross(axis, helper));
            const float3 e2 = cross(axis, e1);
            [loop]
            for (uint k = 0u; k < emit; ++k) {
                const float radius = 0.5f * Spacing * sqrt(Random01(seed));
                const float angle = 6.2831853f * Random01(seed);
                const float along = Random01(seed);
                const float3 offset = radius * (cos(angle) * e1 + sin(angle) * e2);
                const float3 position = xi + offset + vi * DeltaTime * along;
                const float3 velocity = vi + offset * 2.0f;
                const float life = DiffuseLifetime * (0.5f + Random01(seed));
                const uint slotOut = (base + k) % DiffuseCapacity;
                Diffuse[slotOut * 2u + 0u] = float4(position, life);
                Diffuse[slotOut * 2u + 1u] = float4(velocity, 0.0f);
            }
        }
    }

    // Water about to land on the deck or the coping, or splashing over the coping lip.
    const bool outside = xi.x < BasinMinX || xi.x > BasinMaxX || xi.z < BasinMinZ || xi.z > BasinMaxZ;
    const float edge = min(min(xi.x - BasinMinX, BasinMaxX - xi.x), min(xi.z - BasinMinZ, BasinMaxZ - xi.z));
    if ((outside && xi.y < DeckY + 0.6f && vi.y < 0.5f) || (!outside && edge < 0.15f && xi.y > BasinMaxY))
        StampWetness(xi.xz, 1.0f);
}
