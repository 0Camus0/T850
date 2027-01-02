#version 430
// GENERATED from CS_FluidPressureStore3D.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=8e19c4839dc68b13860a6c77eb7cf1e5067ab9747a265b13568bc7aad7094b0f; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
} _32;

layout(binding = 1, std430) readonly buffer PackedPressure
{
    float _data[];
} PackedPressure_1;

layout(binding = 2, r32f) uniform writeonly image3D PressureOut;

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

uint ColourStride()
{
    return SliceStride() * (_32.Depth + 2u);
}

uint PackedIndex(uint i, uint y, uint z)
{
    return ((i + 1u) + (RowStride() * (y + 1u))) + (SliceStride() * (z + 1u));
}

void _CS(uvec3 id)
{
    if (((id.x >= _32.Width) || (id.y >= _32.Height)) || (id.z >= _32.Depth))
    {
        return;
    }
    uint param = id.x >> 1u;
    uint param_1 = id.y;
    uint param_2 = id.z;
    float storeTemp = PackedPressure_1._data[((((id.x + id.y) + id.z) & 1u) * ColourStride()) + PackedIndex(param, param_1, param_2)];
    imageStore(PressureOut, ivec3(id), vec4(storeTemp));
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

