// T850 pool fluid: pressure solve step 3 of 3. Writes the packed pressure back to the
// volume that the gradient pass reads. Every domain cell was written by the setup pass and
// updated in place by the sweeps, so the volume receives the packed sweeps' pressure field
// (the same field the ping-pong pair computes, equal up to compiler rounding).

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
StructuredBuffer<float> PackedPressure : register(t0);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
#ifdef T850_SPIRV
[[spv::nonreadable]]
[[spv::format_r32f]]
#endif
RWTexture3D<float> PressureOut : register(u0);

uint HalfWidth() { return (Width + 1u) / 2u; }
uint RowStride() { return HalfWidth() + 2u; }
uint SliceStride() { return RowStride() * (Height + 2u); }
uint ColourStride() { return SliceStride() * (Depth + 2u); }
uint PackedIndex(uint i, uint y, uint z) { return (i + 1u) + RowStride() * (y + 1u) + SliceStride() * (z + 1u); }

[numthreads(4, 4, 4)]
void CS(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= Width || id.y >= Height || id.z >= Depth)
        return;
    PressureOut[id] = PackedPressure[((id.x + id.y + id.z) & 1u) * ColourStride() +
                                     PackedIndex(id.x >> 1u, id.y, id.z)];
}
