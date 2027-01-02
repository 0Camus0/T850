// T850 pool fluid: pressure solve step 2 of 3. One red-black Gauss-Seidel half sweep with
// SOR, in place, over the packed colour arrays of CS_FluidPressureSetup3D. Same arithmetic
// and neighbour order as CS_FluidPressure3D (identical on Apple GPUs and MoltenVK; other
// compilers can round differently): every neighbour is read from the other colour's array
// in the same +x, -x, +y, -y, +z, -z order, and a non-liquid cell holds 0 so adding it
// changes nothing.
//
// The two colour arrays share one buffer (ColourStride apart). A sweep reads the other
// colour and writes only its own colour, so no cell is read and written by one dispatch.

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(0, 0)]]
#endif
cbuffer FluidConstants : register(b0)
{
    uint Width;
    uint Height;
    uint Depth;
    // Packed as sweep * 2 + parity (nothing else reads this field).
    uint Iteration;
    float DeltaTime;
    float CellSize;
    float Viscosity;
    float Gravity;
    float WindX;
    float WindY;
    float WindZ;
    float Damping;
    float SurfaceLevel;
    float TimeValue;
    float PressureScale;
    // Successive over-relaxation factor for this pass.
    float Padding0;
    // 1 when the rows above the domain are open air, 0 for a closed ceiling.
    float OpenCeiling;
    float OpenCeilingPad0;
    float OpenCeilingPad1;
    float OpenCeilingPad2;
};

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(1, 0)]]
#endif
RWStructuredBuffer<float> PackedPressure : register(u0);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
// (divergence, diagonal). A diagonal <= 0 means the sweep's target is 0.
StructuredBuffer<float2> PackedStencil : register(t0);

uint HalfWidth() { return (Width + 1u) / 2u; }
uint RowStride() { return HalfWidth() + 2u; }
uint SliceStride() { return RowStride() * (Height + 2u); }
uint ColourStride() { return SliceStride() * (Depth + 2u); }
uint PackedIndex(uint i, uint y, uint z) { return (i + 1u) + RowStride() * (y + 1u) + SliceStride() * (z + 1u); }

[numthreads(64, 2, 2)]
void CS(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= HalfWidth() || id.y >= Height || id.z >= Depth)
        return;
    const uint parity = Iteration & 1u;
    const uint odd = (id.y + id.z + parity) & 1u;
    const uint local = PackedIndex(id.x, id.y, id.z);
    const uint own = parity * ColourStride() + local;
    const float2 stencil = PackedStencil[own];
    const uint other = (1u - parity) * ColourStride() + local;
    const float center = PackedPressure[own];
    const float omega = clamp(Padding0, 0.05f, 1.99f);
    if (stencil.y <= 0.0f)
    {
        // Legacy target = 0 when the diagonal is not positive. Non-liquid cells have
        // diagonal 0 and pressure 0, so they stay at 0 through this same relaxation.
        PackedPressure[own] = lerp(center, 0.0f, omega);
        return;
    }
    float sum = 0.0f;
    sum += PackedPressure[other + odd];
    sum += PackedPressure[other + odd - 1u];
    sum += PackedPressure[other + RowStride()];
    sum += PackedPressure[other - RowStride()];
    sum += PackedPressure[other + SliceStride()];
    sum += PackedPressure[other - SliceStride()];
    const float target = (sum - stencil.x * PressureScale) / stencil.y;
    PackedPressure[own] = lerp(center, target, omega);
}
