#version 430
// GENERATED from CS_PbfSortedSolve.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=16173724d75b20ed0b04da0ca4f2f3a86f4eba54b3c49fe136d8e7d9dc093167; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
} _73;

layout(binding = 5, std430) readonly buffer SolidBoxes
{
    SolidBox _data[];
} SolidBoxes_1;

layout(binding = 2, std430) readonly buffer SortedPositionsIn
{
    vec4 _data[];
} SortedPositionsIn_1;

layout(binding = 6, std430) buffer SortedPositionsOut
{
    vec4 _data[];
} SortedPositionsOut_1;

layout(binding = 4, std430) readonly buffer SortedLambda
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

float KernelScaleValue()
{
    return max(_73.RestScale, 9.9999999747524270787835121154785e-07);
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

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / _73.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - _73.GridOriginX) * inv)), 0, int(_73.GridX) - 1), clamp(int(floor((p.y - _73.GridOriginY) * inv)), 0, int(_73.GridY) - 1), clamp(int(floor((p.z - _73.GridOriginZ) * inv)), 0, int(_73.GridZ) - 1));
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
    return ((-(315.0 / (256.0 * _73.SmoothingRadius))) * w2) * w2;
}

vec3 BoundaryGradient(float d, vec3 n)
{
    if ((d <= 0.0) || (d >= _73.SmoothingRadius))
    {
        return vec3(0.0);
    }
    float param = d / _73.SmoothingRadius;
    return n * BoundarySlope(param);
}

vec3 BoundaryGradientBasin(vec3 p)
{
    vec3 g = vec3(0.0);
    if ((((p.x > _73.BasinMinX) && (p.x < _73.BasinMaxX)) && (p.z > _73.BasinMinZ)) && (p.z < _73.BasinMaxZ))
    {
        float param = p.y - _73.BasinMinY;
        vec3 param_1 = vec3(0.0, 1.0, 0.0);
        g += BoundaryGradient(param, param_1);
    }
    if (((p.y < _73.WallTopY) && (p.z > _73.BasinMinZ)) && (p.z < _73.BasinMaxZ))
    {
        float param_2 = p.x - _73.BasinMinX;
        vec3 param_3 = vec3(1.0, 0.0, 0.0);
        g += BoundaryGradient(param_2, param_3);
        float param_4 = _73.BasinMaxX - p.x;
        vec3 param_5 = vec3(-1.0, 0.0, 0.0);
        g += BoundaryGradient(param_4, param_5);
    }
    if (((p.y < _73.WallTopY) && (p.x > _73.BasinMinX)) && (p.x < _73.BasinMaxX))
    {
        float param_6 = p.z - _73.BasinMinZ;
        vec3 param_7 = vec3(0.0, 0.0, 1.0);
        g += BoundaryGradient(param_6, param_7);
        float param_8 = _73.BasinMaxZ - p.z;
        vec3 param_9 = vec3(0.0, 0.0, -1.0);
        g += BoundaryGradient(param_8, param_9);
    }
    return g;
}

vec3 BoundaryGradientBox(vec3 p, vec3 lo, vec3 hi)
{
    vec3 dv = p - clamp(p, lo, hi);
    float d = length(dv);
    if ((d <= 9.9999997473787516355514526367188e-06) || (d >= _73.SmoothingRadius))
    {
        return vec3(0.0);
    }
    float param = d;
    vec3 param_1 = dv / vec3(d);
    return BoundaryGradient(param, param_1);
}

vec3 Collide(inout vec3 p, vec3 prev)
{
    float m = _73.ParticleRadius * 0.5;
    bool insideFootprint = (((p.x > (_73.BasinMinX - m)) && (p.x < (_73.BasinMaxX + m))) && (p.z > (_73.BasinMinZ - m))) && (p.z < (_73.BasinMaxZ + m));
    if (insideFootprint)
    {
        p.y = max(p.y, _73.BasinMinY + m);
        if (p.y < _73.WallTopY)
        {
            p.x = clamp(p.x, _73.BasinMinX + m, _73.BasinMaxX - m);
            p.z = clamp(p.z, _73.BasinMinZ + m, _73.BasinMaxZ - m);
        }
    }
    else
    {
        p.y = max(p.y, (_73.WaterPlaneY + 0.1599999964237213134765625) + m);
    }
    SPIRV_CROSS_LOOP
    for (uint b = 0u; b < _73.BoxCount; b++)
    {
        vec3 lo = SolidBoxes_1._data[b].lo.xyz;
        vec3 hi = SolidBoxes_1._data[b].hi.xyz;
        if ((((((p.x <= lo.x) || (p.x >= hi.x)) || (p.y <= lo.y)) || (p.y >= hi.y)) || (p.z <= lo.z)) || (p.z >= hi.z))
        {
            continue;
        }
        int axis = -1;
        float push = 0.0;
        float _sign = 0.0;
        if (prev.x <= lo.x)
        {
            axis = 0;
            _sign = -1.0;
            push = p.x - lo.x;
        }
        else
        {
            if (prev.x >= hi.x)
            {
                axis = 0;
                _sign = 1.0;
                push = hi.x - p.x;
            }
            else
            {
                if (prev.y <= lo.y)
                {
                    axis = 1;
                    _sign = -1.0;
                    push = p.y - lo.y;
                }
                else
                {
                    if (prev.y >= hi.y)
                    {
                        axis = 1;
                        _sign = 1.0;
                        push = hi.y - p.y;
                    }
                    else
                    {
                        if (prev.z <= lo.z)
                        {
                            axis = 2;
                            _sign = -1.0;
                            push = p.z - lo.z;
                        }
                        else
                        {
                            if (prev.z >= hi.z)
                            {
                                axis = 2;
                                _sign = 1.0;
                                push = hi.z - p.z;
                            }
                        }
                    }
                }
            }
        }
        if (axis < 0)
        {
            float dxLo = p.x - lo.x;
            float dxHi = hi.x - p.x;
            float dyLo = p.y - lo.y;
            float dyHi = hi.y - p.y;
            float dzLo = p.z - lo.z;
            float dzHi = hi.z - p.z;
            float best = dxLo;
            axis = 0;
            _sign = -1.0;
            if (dxHi < best)
            {
                best = dxHi;
                axis = 0;
                _sign = 1.0;
            }
            if (dyLo < best)
            {
                best = dyLo;
                axis = 1;
                _sign = -1.0;
            }
            if (dyHi < best)
            {
                best = dyHi;
                axis = 1;
                _sign = 1.0;
            }
            if (dzLo < best)
            {
                best = dzLo;
                axis = 2;
                _sign = -1.0;
            }
            if (dzHi < best)
            {
                best = dzHi;
                axis = 2;
                _sign = 1.0;
            }
            push = best;
        }
        push = min(push + m, _73.ParticleRadius * 0.0500000007450580596923828125);
        if (axis == 0)
        {
            p.x += (_sign * push);
        }
        else
        {
            if (axis == 1)
            {
                p.y += (_sign * push);
            }
            else
            {
                p.z += (_sign * push);
            }
        }
    }
    return p;
}

void _CS(uvec3 id)
{
    uint i = id.x;
    if (i >= _73.ParticleCount)
    {
        return;
    }
    if (SortedPositionsIn_1._data[i].w < 0.5)
    {
        SortedPositionsOut_1._data[i] = vec4(SortedPositionsIn_1._data[i].xyz, 0.0);
        return;
    }
    vec3 pi = SortedPositionsIn_1._data[i].xyz;
    float lambdaI = SortedLambda_1._data[i].x;
    float h = _73.SmoothingRadius;
    float h2 = h * h;
    float h3 = h2 * h;
    float h6 = h3 * h3;
    float h9 = h6 * h3;
    float dq = 0.300000011920928955078125 * h;
    float param = dq * dq;
    float param_1 = h2;
    float param_2 = h9;
    float wDq = Poly6Scaled(param, param_1, param_2);
    float invWDq = (wDq > 9.9999999600419720025001879548654e-13) ? (1.0 / wDq) : 0.0;
    vec3 param_3 = pi;
    ivec3 c = PbfCellOf(param_3);
    vec3 dp = vec3(0.0);
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_73.GridX) - 1)));
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_73.GridY))) || (gz >= int(_73.GridZ)))
            {
                continue;
            }
            uint row = _73.GridX * (uint(gy) + (_73.GridY * uint(gz)));
            uint _995 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_995]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                if (k == i)
                {
                    continue;
                }
                vec3 param_4 = pi - SortedPositionsIn_1._data[k].xyz;
                uint param_5 = SortedIds_1._data[i];
                uint param_6 = SortedIds_1._data[k];
                vec3 d = PairOffset(param_4, param_5, param_6);
                float r2 = dot(d, d);
                if (r2 >= h2)
                {
                    continue;
                }
                vec3 param_7 = d;
                float param_8 = h;
                float param_9 = h6;
                vec3 g = SpikyGrad(param_7, param_8, param_9);
                float param_10 = r2;
                float param_11 = h2;
                float param_12 = h9;
                float scorr = (r2 < ((0.810000002384185791015625 * _73.ParticleRadius) * _73.ParticleRadius)) ? ((-_73.ArtPressureK) * pow(Poly6Scaled(param_10, param_11, param_12) * invWDq, _73.ArtPressureN)) : 0.0;
                dp += (g * ((lambdaI + SortedLambda_1._data[k].x) + scorr));
            }
        }
    }
    vec3 param_13 = pi;
    dp += (BoundaryGradientBasin(param_13) * (2.0 * lambdaI));
    SPIRV_CROSS_LOOP
    for (uint b = 0u; b < _73.BoxCount; b++)
    {
        vec3 param_14 = pi;
        vec3 param_15 = SolidBoxes_1._data[b].lo.xyz;
        vec3 param_16 = SolidBoxes_1._data[b].hi.xyz;
        dp += (BoundaryGradientBox(param_14, param_15, param_16) * (2.0 * lambdaI));
    }
    dp *= (1.0 / _73.RestDensity);
    float maxStep = _73.ParticleRadius * 0.100000001490116119384765625;
    float l = length(dp);
    if (l > maxStep)
    {
        dp *= (maxStep / l);
    }
    vec3 param_17 = pi + dp;
    vec3 param_18 = pi;
    vec3 _1169 = Collide(param_17, param_18);
    SortedPositionsOut_1._data[i] = vec4(_1169, 1.0);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

