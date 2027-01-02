// T850 PBF sorted path: secondary (diffuse) particles: spray, foam and air bubbles.
//
// Sorted-neighbour form of CS_PbfDiffuse. Runs on the sorted arrays produced by the
// substep (CellStart, SortedPositions, SortedIds) and reads the final velocities by
// original id, so it needs no fixed-capacity neighbour grid. One thread per pool slot.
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

// Two float4 per secondary particle: [0] position, life (<= 0 = free slot), [1] velocity, class.
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
RWStructuredBuffer<float4> Diffuse : register(u0);
#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
RWStructuredBuffer<uint> Wetness : register(u1);      // 0..65535 per texel

int3 PbfCellOf(float3 p)
{
    const float inv = 1.0f / max(CellSize, 1.0e-4f);
    return int3(clamp((int)floor((p.x - GridOriginX) * inv), 0, (int)GridX - 1),
                clamp((int)floor((p.y - GridOriginY) * inv), 0, (int)GridY - 1),
                clamp((int)floor((p.z - GridOriginZ) * inv), 0, (int)GridZ - 1));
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
    const uint kSlot = id.x;
    if (kSlot >= DiffuseCapacity) return;
    const float4 state = Diffuse[kSlot * 2u + 0u];
    if (state.w <= 0.0f) return;
    float3 x = state.xyz;
    float3 v = Diffuse[kSlot * 2u + 1u].xyz;
    float life = state.w;
    const float dt = DeltaTime;

    // Fluid neighbours: count and kernel-weighted mean velocity.
    const float h = max(CellSize, 1.0e-4f);
    const float invH = 1.0f / h;
    const float h2 = h * h;
    const int3 c = PbfCellOf(x);
    const uint x0 = (uint)max(c.x - 1, 0), x1 = (uint)min(c.x + 1, (int)GridX - 1);
    float neighbours = 0.0f;
    float weightSum = 0.0f;
    float3 fluidVelocity = float3(0.0f, 0.0f, 0.0f);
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
            const float3 d = x - pj.xyz;
            const float r2 = dot(d, d);
            if (r2 >= h2) continue;
            const float w = 1.0f - sqrt(r2) * invH;
            weightSum += w;
            fluidVelocity += Velocities[SortedIds[k]].xyz * w;
            neighbours += 1.0f;
        }
    }
    fluidVelocity /= max(weightSum, 1.0e-6f);

    const float3 gravity = float3(0.0f, -Gravity, 0.0f);
    float kind;
    if (neighbours < 6.0f) {
        kind = 0.0f;                                   // spray
        v += gravity * dt;
        v *= max(1.0f - SprayDrag * dt, 0.0f);
        life -= dt;
    } else if (neighbours <= 20.0f) {
        kind = 1.0f;                                   // foam
        v = fluidVelocity;
        life -= dt;
    } else {
        kind = 2.0f;                                   // bubble
        v += -BubbleBuoyancy * gravity * dt + BubbleDrag * (fluidVelocity - v);
        life -= dt;
    }
    x += v * dt;

    // Collisions: inside the basin footprint the walls and the floor hold everything below
    // the coping; outside it the deck catches spray, which wets it.
    const bool inside = x.x > BasinMinX && x.x < BasinMaxX && x.z > BasinMinZ && x.z < BasinMaxZ;
    if (inside) {
        if (x.y < BasinMinY + 0.01f) {
            x.y = BasinMinY + 0.01f;
            v.y = max(v.y, 0.0f);
        }
    } else if (x.y < max(DeckY, BasinMaxY) + 0.01f) {
        StampWetness(x.xz, 0.35f + 0.65f * saturate(life));
        life = 0.0f;
    }
    const float3 centre = 0.5f * float3(BasinMinX + BasinMaxX, BasinMinY + BasinMaxY, BasinMinZ + BasinMaxZ);
    // Bit-pattern finiteness: `isfinite` lowers to OpIsNan, which Tint's SPIR-V reader aborts
    // on (WebGPU). See CS_FluidDiagnostics3D.hlsl.
    const uint3 xBits = asuint(x);
    const bool xFinite = all((xBits & 0x7F800000u) != 0x7F800000u);
    if (x.y < BasinMinY - 0.5f || any(abs(x - centre) > 25.0f) || !xFinite) life = 0.0f;

    Diffuse[kSlot * 2u + 0u] = float4(x, life);
    Diffuse[kSlot * 2u + 1u] = float4(v, kind);
}
