// T850 pool fluid: pressure solve step 1 of 3. Classifies every cell once and packs the
// pressure, divergence and free-surface stencil diagonal into two half-width colour arrays
// with a border of zeros for CS_FluidPressureSweep3D. The arithmetic is that of
// CS_FluidPressure3D: the diagonal, theta and the order of neighbour accumulation match it.
//
// Packed layout: one array per colour (parity of x + y + z). In a row the cells of a colour
// are x = 2 * i + ((y + z + colour) & 1), so the six neighbours of a cell all live in the
// other colour's array. Row, slice and colour strides include a one-cell border of zeros so
// the sweep needs no bounds checks; a border cell is never written.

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
Texture3D<float4> PressureIn : register(t0);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(2, 0)]]
#endif
Texture3D<float4> DivergenceIn : register(t1);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(3, 0)]]
#endif
Texture3D<float4> AlphaIn : register(t2);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(4, 0)]]
#endif
StructuredBuffer<uint> WallMask : register(t8);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(5, 0)]]
#endif
RWStructuredBuffer<float> PackedPressure : register(u0);

#if defined(T850_VULKAN) || defined(T850_SPIRV)
[[vk::binding(6, 0)]]
#endif
// (divergence, diagonal). A diagonal <= 0 means the sweep's target is 0 (non-liquid cells
// have diagonal 0 and pressure 0).
RWStructuredBuffer<float2> PackedStencil : register(u1);

#define T8_LIQUID_THRESHOLD 0.5f

uint CellIndex(int3 cell)
{
    return uint(cell.x) + Width * (uint(cell.y) + Height * uint(cell.z));
}

bool IsSolid(int3 cell)
{
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= int(Width) || cell.y >= int(Height) || cell.z >= int(Depth))
        return true;
    return WallMask[CellIndex(cell)] != 0u;
}

// The ceiling is the only open boundary, and only when the solver is told the rows
// above the domain are air. Cells directly above the top row are then air, not a lid;
// every other out-of-range direction is a genuine pool wall.
bool IsAboveTop(int3 cell)
{
    return cell.y >= int(Height) &&
           cell.x >= 0 && cell.x < int(Width) &&
           cell.z >= 0 && cell.z < int(Depth);
}

bool IsLiquid(int3 cell)
{
    if (IsSolid(cell))
        return false;
    return saturate(AlphaIn.Load(int4(cell, 0)).x) >= T8_LIQUID_THRESHOLD;
}

float AlphaAt(int3 cell)
{
    // Above the ceiling alpha is air by definition; HLSL Load() out of bounds is
    // undefined on Vulkan, so return explicitly instead of relying on it.
    if (cell.x < 0 || cell.y < 0 || cell.z < 0 ||
        cell.x >= int(Width) || cell.y >= int(Height) || cell.z >= int(Depth))
        return 0.0f;
    return saturate(AlphaIn.Load(int4(cell, 0)).x);
}

// theta for the interface between liquid cell L and air cell N.
float Theta(float aL, float aN)
{
    return clamp((aL - 0.5f) / max(aL - aN, 1e-4f), 0.1f, 1.0f);
}

void AccumulateNeighbour(int3 n, float aC, inout float sum, inout float diag)
{
    // Open ceiling: a Dirichlet p = 0 boundary. theta is forced to 1 rather than
    // derived from the alpha gradient, because the cell above the domain has no
    // stored alpha -- when the top row is fully wet (alpha = 1) there is no air
    // cell to compute theta against, and the 0.1 clamp would over-soften the
    // diagonal and produce a checkerboard at the lid. diag += 1 also anchors the
    // matrix, so it stays non-singular even with an entirely wet top row.
    if (OpenCeiling > 0.5f && IsAboveTop(n))
    {
        diag += 1.0f;
        return;
    }
    if (IsSolid(n))
        return; // Neumann: face not part of the stencil
    if (IsLiquid(n))
    {
        sum += PressureIn.Load(int4(n, 0)).x;
        diag += 1.0f;
        return;
    }
    // AIR neighbour: ghost value folded into the diagonal.
    const float theta = Theta(aC, AlphaAt(n));
    diag += 1.0f / theta;
}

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
    const int3 cell = int3(id);
    const uint index = ((id.x + id.y + id.z) & 1u) * ColourStride() + PackedIndex(id.x >> 1u, id.y, id.z);
    if (!IsLiquid(cell))
    {
        PackedPressure[index] = 0.0f;
        PackedStencil[index] = float2(0.0f, 0.0f);
        return;
    }
    const float center = PressureIn.Load(int4(cell, 0)).x;
    const float aC = AlphaAt(cell);
    float sum = 0.0f;
    float diag = 0.0f;
    AccumulateNeighbour(cell + int3(1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cell + int3(-1, 0, 0), aC, sum, diag);
    AccumulateNeighbour(cell + int3(0, 1, 0), aC, sum, diag);
    AccumulateNeighbour(cell + int3(0, -1, 0), aC, sum, diag);
    AccumulateNeighbour(cell + int3(0, 0, 1), aC, sum, diag);
    AccumulateNeighbour(cell + int3(0, 0, -1), aC, sum, diag);
    const float divergence = DivergenceIn.Load(int4(cell, 0)).x;
    PackedPressure[index] = center;
    PackedStencil[index] = float2(divergence, diag);
}
