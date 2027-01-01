#version 430
// GENERATED from CS_FluidPressureSetup3D.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=b219da34b1ccd82fb9cb87899cb705354e31d1dc706d2645fd4df5d411d412d0; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;

layout(binding = 0, std140) uniform FluidConstants
{
    uint Width;
    uint Height;
    uint Depth;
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
    float Padding0;
    float OpenCeiling;
    float OpenCeilingPad0;
    float OpenCeilingPad1;
    float OpenCeilingPad2;
} _72;

layout(binding = 4, std430) readonly buffer WallMask
{
    uint _data[];
} WallMask_1;

layout(binding = 5, std430) buffer PackedPressure
{
    float _data[];
} PackedPressure_1;

layout(binding = 6, std430) buffer PackedStencil
{
    vec2 _data[];
} PackedStencil_1;

layout(binding = 3) uniform sampler3D SPIRV_Cross_CombinedAlphaInSPIRV_Cross_DummySampler;
layout(binding = 1) uniform sampler3D SPIRV_Cross_CombinedPressureInSPIRV_Cross_DummySampler;
layout(binding = 2) uniform sampler3D SPIRV_Cross_CombinedDivergenceInSPIRV_Cross_DummySampler;

uint HalfWidth()
{
    return (_72.Width + 1u) / 2u;
}

uint RowStride()
{
    return HalfWidth() + 2u;
}

uint SliceStride()
{
    return RowStride() * (_72.Height + 2u);
}

uint ColourStride()
{
    return SliceStride() * (_72.Depth + 2u);
}

uint PackedIndex(uint i, uint y, uint z)
{
    return ((i + 1u) + (RowStride() * (y + 1u))) + (SliceStride() * (z + 1u));
}

uint CellIndex(ivec3 cell)
{
    return uint(cell.x) + (_72.Width * (uint(cell.y) + (_72.Height * uint(cell.z))));
}

bool IsSolid(ivec3 cell)
{
    if ((((((cell.x < 0) || (cell.y < 0)) || (cell.z < 0)) || (cell.x >= int(_72.Width))) || (cell.y >= int(_72.Height))) || (cell.z >= int(_72.Depth)))
    {
        return true;
    }
    ivec3 param = cell;
    return WallMask_1._data[CellIndex(param)] != 0u;
}

bool IsLiquid(ivec3 cell)
{
    ivec3 param = cell;
    if (IsSolid(param))
    {
        return false;
    }
    return clamp(texelFetch(SPIRV_Cross_CombinedAlphaInSPIRV_Cross_DummySampler, ivec4(cell, 0).xyz, ivec4(cell, 0).w).x, 0.0, 1.0) >= 0.5;
}

float AlphaAt(ivec3 cell)
{
    if ((((((cell.x < 0) || (cell.y < 0)) || (cell.z < 0)) || (cell.x >= int(_72.Width))) || (cell.y >= int(_72.Height))) || (cell.z >= int(_72.Depth)))
    {
        return 0.0;
    }
    return clamp(texelFetch(SPIRV_Cross_CombinedAlphaInSPIRV_Cross_DummySampler, ivec4(cell, 0).xyz, ivec4(cell, 0).w).x, 0.0, 1.0);
}

bool IsAboveTop(ivec3 cell)
{
    return ((((cell.y >= int(_72.Height)) && (cell.x >= 0)) && (cell.x < int(_72.Width))) && (cell.z >= 0)) && (cell.z < int(_72.Depth));
}

float Theta(float aL, float aN)
{
    return clamp((aL - 0.5) / max(aL - aN, 9.9999997473787516355514526367188e-05), 0.100000001490116119384765625, 1.0);
}

void AccumulateNeighbour(ivec3 n, float aC, inout float sum, inout float diag)
{
    ivec3 param = n;
    if ((_72.OpenCeiling > 0.5) && IsAboveTop(param))
    {
        diag += 1.0;
        return;
    }
    ivec3 param_1 = n;
    if (IsSolid(param_1))
    {
        return;
    }
    ivec3 param_2 = n;
    if (IsLiquid(param_2))
    {
        sum += texelFetch(SPIRV_Cross_CombinedPressureInSPIRV_Cross_DummySampler, ivec4(n, 0).xyz, ivec4(n, 0).w).x;
        diag += 1.0;
        return;
    }
    ivec3 param_3 = n;
    float param_4 = aC;
    float param_5 = AlphaAt(param_3);
    float theta = Theta(param_4, param_5);
    diag += (1.0 / theta);
}

void _CS(uvec3 id)
{
    if (((id.x >= _72.Width) || (id.y >= _72.Height)) || (id.z >= _72.Depth))
    {
        return;
    }
    ivec3 cell = ivec3(id);
    uint param = id.x >> 1u;
    uint param_1 = id.y;
    uint param_2 = id.z;
    uint index = ((((id.x + id.y) + id.z) & 1u) * ColourStride()) + PackedIndex(param, param_1, param_2);
    ivec3 param_3 = cell;
    if (!IsLiquid(param_3))
    {
        PackedPressure_1._data[index] = 0.0;
        PackedStencil_1._data[index] = vec2(0.0);
        return;
    }
    float center = texelFetch(SPIRV_Cross_CombinedPressureInSPIRV_Cross_DummySampler, ivec4(cell, 0).xyz, ivec4(cell, 0).w).x;
    ivec3 param_4 = cell;
    float aC = AlphaAt(param_4);
    float sum = 0.0;
    float diag = 0.0;
    ivec3 param_5 = cell + ivec3(1, 0, 0);
    float param_6 = aC;
    float param_7 = sum;
    float param_8 = diag;
    AccumulateNeighbour(param_5, param_6, param_7, param_8);
    sum = param_7;
    diag = param_8;
    ivec3 param_9 = cell + ivec3(-1, 0, 0);
    float param_10 = aC;
    float param_11 = sum;
    float param_12 = diag;
    AccumulateNeighbour(param_9, param_10, param_11, param_12);
    sum = param_11;
    diag = param_12;
    ivec3 param_13 = cell + ivec3(0, 1, 0);
    float param_14 = aC;
    float param_15 = sum;
    float param_16 = diag;
    AccumulateNeighbour(param_13, param_14, param_15, param_16);
    sum = param_15;
    diag = param_16;
    ivec3 param_17 = cell + ivec3(0, -1, 0);
    float param_18 = aC;
    float param_19 = sum;
    float param_20 = diag;
    AccumulateNeighbour(param_17, param_18, param_19, param_20);
    sum = param_19;
    diag = param_20;
    ivec3 param_21 = cell + ivec3(0, 0, 1);
    float param_22 = aC;
    float param_23 = sum;
    float param_24 = diag;
    AccumulateNeighbour(param_21, param_22, param_23, param_24);
    sum = param_23;
    diag = param_24;
    ivec3 param_25 = cell + ivec3(0, 0, -1);
    float param_26 = aC;
    float param_27 = sum;
    float param_28 = diag;
    AccumulateNeighbour(param_25, param_26, param_27, param_28);
    sum = param_27;
    diag = param_28;
    float divergence = texelFetch(SPIRV_Cross_CombinedDivergenceInSPIRV_Cross_DummySampler, ivec4(cell, 0).xyz, ivec4(cell, 0).w).x;
    PackedPressure_1._data[index] = center;
    PackedStencil_1._data[index] = vec2(divergence, diag);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

