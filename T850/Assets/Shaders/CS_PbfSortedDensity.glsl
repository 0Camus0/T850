#version 430
// GENERATED from CS_PbfSortedDensity.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=106257b8134d228dadb7cea27bf92967935b8c67140bc990240daca4a5a3911d; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
#if defined(GL_EXT_control_flow_attributes)
#extension GL_EXT_control_flow_attributes : require
#define SPIRV_CROSS_FLATTEN [[flatten]]
#define SPIRV_CROSS_BRANCH [[dont_flatten]]
#define SPIRV_CROSS_UNROLL [[unroll]]
#define SPIRV_CROSS_LOOP [[dont_unroll]]
#else
#define SPIRV_CROSS_FLATTEN
#define SPIRV_CROSS_BRANCH
#define SPIRV_CROSS_UNROLL
#define SPIRV_CROSS_LOOP
#endif
layout(local_size_x = 64, local_size_y = 1, local_size_z = 1) in;

struct SolidBox
{
    vec4 lo;
    vec4 hi;
};

layout(binding = 0, std140) uniform PbfConstants
{
    uint ParticleCount;
    uint GridX;
    uint GridY;
    uint GridZ;
    float DeltaTime;
    float SmoothingRadius;
    float ParticleRadius;
    float RestDensity;
    float StiffnessEps;
    float ArtPressureK;
    float ArtPressureN;
    float ViscosityC;
    float Gravity;
    float MaxVelocity;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float BasinMaxX;
    float BasinMaxY;
    float BasinMaxZ;
    uint BoxCount;
    uint Iteration;
    uint SurfaceWidth;
    uint SurfaceDepth;
    float WaterPlaneY;
    float RestScale;
    float RestDenomReference;
    float MinNeighbours;
    float WallTopY;
    float WindX;
    float WindZ;
    float WindStrength;
    float Pad7;
} _80;

layout(binding = 2, std430) readonly buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 4, std430) buffer SortedLambda
{
    vec4 _data[];
} SortedLambda_1;

layout(binding = 1, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 3, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

layout(binding = 5, std430) readonly buffer SolidBoxes
{
    SolidBox _data[];
} SolidBoxes_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / _80.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - _80.GridOriginX) * inv)), 0, int(_80.GridX) - 1), clamp(int(floor((p.y - _80.GridOriginY) * inv)), 0, int(_80.GridY) - 1), clamp(int(floor((p.z - _80.GridOriginZ) * inv)), 0, int(_80.GridZ) - 1));
}

vec3 PairOffset(vec3 d, uint i, uint j)
{
    if (dot(d, d) > 9.9999999392252902907785028219223e-09)
    {
        return d;
    }
    uint h = (i * 73856093u) ^ (j * 19349663u);
    h ^= (h >> uint(13));
    h *= 16777619u;
    h ^= (h >> uint(15));
    vec3 raw = vec3(float(h & 255u) - 127.5, float((h >> uint(8)) & 255u) - 127.5, float((h >> uint(16)) & 255u) - 127.5);
    return raw * (9.9999997473787516355514526367188e-05 / max(length(raw), 0.001000000047497451305389404296875));
}

float KernelScaleValue()
{
    return max(_80.RestScale, 9.9999999747524270787835121154785e-07);
}

float Poly6Scaled(float r2, float h2, float h9)
{
    if (r2 >= h2)
    {
        return 0.0;
    }
    float d = h2 - r2;
    return ((((315.0 / (201.0619354248046875 * h9)) * d) * d) * d) / KernelScaleValue();
}

vec3 SpikyGrad(vec3 d, float h, float h6)
{
    float r = length(d);
    if ((r <= 9.9999999747524270787835121154785e-07) || (r >= h))
    {
        return vec3(0.0);
    }
    float s = ((((-45.0) / (3.1415927410125732421875 * h6)) * (h - r)) * (h - r)) / r;
    return d * (s / KernelScaleValue());
}

float BoundarySlope(float u)
{
    float w = 1.0 - (u * u);
    float w2 = w * w;
    return ((-(315.0 / (256.0 * _80.SmoothingRadius))) * w2) * w2;
}

float BoundaryDensity(float u)
{
    float u2 = u * u;
    float u3 = u2 * u;
    float u5 = u3 * u2;
    float u7 = u5 * u2;
    float u9 = u7 * u2;
    float p = ((((1.0 - u) - (1.33333337306976318359375 * (1.0 - u3))) + (1.2000000476837158203125 * (1.0 - u5))) - (0.571428596973419189453125 * (1.0 - u7))) + (0.111111111938953399658203125 * (1.0 - u9));
    return (0.5 * p) * 2.4609375;
}

void BoundaryAccumulate(float d, vec3 n, inout float density, inout vec3 gradSum, inout float gradSqSum)
{
    if ((d <= 0.0) || (d >= _80.SmoothingRadius))
    {
        return;
    }
    float u = d / _80.SmoothingRadius;
    float param = u;
    float slope = BoundarySlope(param);
    float param_1 = u;
    density += BoundaryDensity(param_1);
    gradSum += (n * slope);
    gradSqSum += (slope * slope);
}

void BoundaryAccumulateBasin(vec3 p, inout float density, inout vec3 gradSum, inout float gradSqSum)
{
    if ((((p.x > _80.BasinMinX) && (p.x < _80.BasinMaxX)) && (p.z > _80.BasinMinZ)) && (p.z < _80.BasinMaxZ))
    {
        float param = p.y - _80.BasinMinY;
        vec3 param_1 = vec3(0.0, 1.0, 0.0);
        float param_2 = density;
        vec3 param_3 = gradSum;
        float param_4 = gradSqSum;
        BoundaryAccumulate(param, param_1, param_2, param_3, param_4);
        density = param_2;
        gradSum = param_3;
        gradSqSum = param_4;
    }
    if (((p.y < _80.WallTopY) && (p.z > _80.BasinMinZ)) && (p.z < _80.BasinMaxZ))
    {
        float param_5 = p.x - _80.BasinMinX;
        vec3 param_6 = vec3(1.0, 0.0, 0.0);
        float param_7 = density;
        vec3 param_8 = gradSum;
        float param_9 = gradSqSum;
        BoundaryAccumulate(param_5, param_6, param_7, param_8, param_9);
        density = param_7;
        gradSum = param_8;
        gradSqSum = param_9;
        float param_10 = _80.BasinMaxX - p.x;
        vec3 param_11 = vec3(-1.0, 0.0, 0.0);
        float param_12 = density;
        vec3 param_13 = gradSum;
        float param_14 = gradSqSum;
        BoundaryAccumulate(param_10, param_11, param_12, param_13, param_14);
        density = param_12;
        gradSum = param_13;
        gradSqSum = param_14;
    }
    if (((p.y < _80.WallTopY) && (p.x > _80.BasinMinX)) && (p.x < _80.BasinMaxX))
    {
        float param_15 = p.z - _80.BasinMinZ;
        vec3 param_16 = vec3(0.0, 0.0, 1.0);
        float param_17 = density;
        vec3 param_18 = gradSum;
        float param_19 = gradSqSum;
        BoundaryAccumulate(param_15, param_16, param_17, param_18, param_19);
        density = param_17;
        gradSum = param_18;
        gradSqSum = param_19;
        float param_20 = _80.BasinMaxZ - p.z;
        vec3 param_21 = vec3(0.0, 0.0, -1.0);
        float param_22 = density;
        vec3 param_23 = gradSum;
        float param_24 = gradSqSum;
        BoundaryAccumulate(param_20, param_21, param_22, param_23, param_24);
        density = param_22;
        gradSum = param_23;
        gradSqSum = param_24;
    }
}

void BoundaryAccumulateBox(vec3 p, vec3 lo, vec3 hi, inout float density, inout vec3 gradSum, inout float gradSqSum)
{
    vec3 dv = p - clamp(p, lo, hi);
    float d = length(dv);
    if ((d <= 9.9999997473787516355514526367188e-06) || (d >= _80.SmoothingRadius))
    {
        return;
    }
    float param = d;
    vec3 param_1 = dv / vec3(d);
    float param_2 = density;
    vec3 param_3 = gradSum;
    float param_4 = gradSqSum;
    BoundaryAccumulate(param, param_1, param_2, param_3, param_4);
    density = param_2;
    gradSum = param_3;
    gradSqSum = param_4;
}

void _CS(uvec3 id)
{
    uint i = id.x;
    if (i >= _80.ParticleCount)
    {
        return;
    }
    if (SortedPositions_1._data[i].w < 0.5)
    {
        SortedLambda_1._data[i] = vec4(0.0);
        return;
    }
    vec3 pi = SortedPositions_1._data[i].xyz;
    vec3 param = pi;
    ivec3 c = PbfCellOf(param);
    float h = _80.SmoothingRadius;
    float h2 = h * h;
    float h3 = h2 * h;
    float h6 = h3 * h3;
    float h9 = h6 * h3;
    float density = 0.0;
    vec3 gradSum = vec3(0.0);
    float gradSqSum = 0.0;
    uint neighbours = 0u;
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_80.GridX) - 1)));
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_80.GridY))) || (gz >= int(_80.GridZ)))
            {
                continue;
            }
            uint row = _80.GridX * (uint(gy) + (_80.GridY * uint(gz)));
            uint _720 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_720]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                vec3 param_1 = pi - SortedPositions_1._data[k].xyz;
                uint param_2 = SortedIds_1._data[i];
                uint param_3 = SortedIds_1._data[k];
                vec3 d = PairOffset(param_1, param_2, param_3);
                float r2 = dot(d, d);
                if (r2 >= h2)
                {
                    continue;
                }
                float param_4 = r2;
                float param_5 = h2;
                float param_6 = h9;
                density += Poly6Scaled(param_4, param_5, param_6);
                vec3 param_7 = d;
                float param_8 = h;
                float param_9 = h6;
                vec3 g = SpikyGrad(param_7, param_8, param_9);
                gradSum += g;
                gradSqSum += dot(g, g);
                neighbours++;
            }
        }
    }
    vec3 param_10 = pi;
    float param_11 = density;
    vec3 param_12 = gradSum;
    float param_13 = gradSqSum;
    BoundaryAccumulateBasin(param_10, param_11, param_12, param_13);
    density = param_11;
    gradSum = param_12;
    gradSqSum = param_13;
    SPIRV_CROSS_LOOP
    for (uint b = 0u; b < _80.BoxCount; b++)
    {
        vec3 param_14 = pi;
        vec3 param_15 = SolidBoxes_1._data[b].lo.xyz;
        vec3 param_16 = SolidBoxes_1._data[b].hi.xyz;
        float param_17 = density;
        vec3 param_18 = gradSum;
        float param_19 = gradSqSum;
        BoundaryAccumulateBox(param_14, param_15, param_16, param_17, param_18, param_19);
        density = param_17;
        gradSum = param_18;
        gradSqSum = param_19;
    }
    float denom = (dot(gradSum, gradSum) + gradSqSum) + (_80.StiffnessEps * _80.RestDenomReference);
    float constraint = max((density / _80.RestDensity) - 1.0, 0.0);
    SortedLambda_1._data[i] = vec4((denom > 0.0) ? ((-constraint) / denom) : 0.0, density, dot(gradSum, gradSum), float(neighbours));
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

