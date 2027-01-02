#version 430
// GENERATED from CS_FluidPressureSweep3D.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=9dcd6429073ab2eee0ab73d1532e6a05b0df4a6887cb7b68c74320dd4a745bd4; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
layout(local_size_x = 64, local_size_y = 2, local_size_z = 2) in;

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
} _32;

layout(binding = 2, std430) readonly buffer PackedStencil
{
    vec2 _data[];
} PackedStencil_1;

layout(binding = 1, std430) buffer PackedPressure
{
    float _data[];
} PackedPressure_1;

uint HalfWidth()
{
    return (_32.Width + 1u) / 2u;
}

uint RowStride()
{
    return HalfWidth() + 2u;
}

uint SliceStride()
{
    return RowStride() * (_32.Height + 2u);
}

uint PackedIndex(uint i, uint y, uint z)
{
    return ((i + 1u) + (RowStride() * (y + 1u))) + (SliceStride() * (z + 1u));
}

uint ColourStride()
{
    return SliceStride() * (_32.Depth + 2u);
}

void _CS(uvec3 id)
{
    if (((id.x >= HalfWidth()) || (id.y >= _32.Height)) || (id.z >= _32.Depth))
    {
        return;
    }
    uint parity = _32.Iteration & 1u;
    uint odd = ((id.y + id.z) + parity) & 1u;
    uint param = id.x;
    uint param_1 = id.y;
    uint param_2 = id.z;
    uint local = PackedIndex(param, param_1, param_2);
    uint own = (parity * ColourStride()) + local;
    vec2 stencil = PackedStencil_1._data[own];
    uint other = ((1u - parity) * ColourStride()) + local;
    float center = PackedPressure_1._data[own];
    float omega = clamp(_32.Padding0, 0.0500000007450580596923828125, 1.9900000095367431640625);
    if (stencil.y <= 0.0)
    {
        PackedPressure_1._data[own] = mix(center, 0.0, omega);
        return;
    }
    float sum = 0.0;
    sum += PackedPressure_1._data[other + odd];
    sum += PackedPressure_1._data[(other + odd) - 1u];
    sum += PackedPressure_1._data[other + RowStride()];
    sum += PackedPressure_1._data[other - RowStride()];
    sum += PackedPressure_1._data[other + SliceStride()];
    sum += PackedPressure_1._data[other - SliceStride()];
    float target = (sum - (stencil.x * _32.PressureScale)) / stencil.y;
    PackedPressure_1._data[own] = mix(center, target, omega);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

