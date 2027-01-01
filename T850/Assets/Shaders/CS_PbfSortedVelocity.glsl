#version 430
// GENERATED from CS_PbfSortedVelocity.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=125e60e0392a420476823cb66a4deb598783974400edcaffa57a168957bc9f96; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
    float WallFriction;
} _50;

layout(binding = 4, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

layout(binding = 2, std430) readonly buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 7, std430) buffer Velocities
{
    vec4 _data[];
} Velocities_1;

layout(binding = 6, std430) buffer Positions
{
    vec4 _data[];
} Positions_1;

layout(binding = 1, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 3, std430) readonly buffer SortedVelocities
{
    vec4 _data[];
} SortedVelocities_1;

layout(binding = 5, std430) readonly buffer SolidBoxes
{
    SolidBox _data[];
} SolidBoxes_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / _50.SmoothingRadius;
    return ivec3(clamp(int(floor((p.x - _50.GridOriginX) * inv)), 0, int(_50.GridX) - 1), clamp(int(floor((p.y - _50.GridOriginY) * inv)), 0, int(_50.GridY) - 1), clamp(int(floor((p.z - _50.GridOriginZ) * inv)), 0, int(_50.GridZ) - 1));
}

float Poly6Raw(float r2, float h2, float h9)
{
    if (r2 >= h2)
    {
        return 0.0;
    }
    float d = h2 - r2;
    return (((315.0 / (201.0619354248046875 * h9)) * d) * d) * d;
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

float BoundaryDensityAt(float d)
{
    float param = clamp(d / _50.SmoothingRadius, 0.0, 1.0);
    return BoundaryDensity(param);
}

float BoundaryBasinFraction(vec3 p)
{
    float f = 0.0;
    if ((((p.x > _50.BasinMinX) && (p.x < _50.BasinMaxX)) && (p.z > _50.BasinMinZ)) && (p.z < _50.BasinMaxZ))
    {
        float param = p.y - _50.BasinMinY;
        f += BoundaryDensityAt(param);
    }
    if (((p.y < _50.WallTopY) && (p.z > _50.BasinMinZ)) && (p.z < _50.BasinMaxZ))
    {
        float param_1 = p.x - _50.BasinMinX;
        f += BoundaryDensityAt(param_1);
        float param_2 = _50.BasinMaxX - p.x;
        f += BoundaryDensityAt(param_2);
    }
    if (((p.y < _50.WallTopY) && (p.x > _50.BasinMinX)) && (p.x < _50.BasinMaxX))
    {
        float param_3 = p.z - _50.BasinMinZ;
        f += BoundaryDensityAt(param_3);
        float param_4 = _50.BasinMaxZ - p.z;
        f += BoundaryDensityAt(param_4);
    }
    return f;
}

float BoundaryBoxFraction(vec3 p, vec3 lo, vec3 hi)
{
    float param = length(p - clamp(p, lo, hi));
    return BoundaryDensityAt(param);
}

void _CS(uvec3 id)
{
    uint i = id.x;
    if (i >= _50.ParticleCount)
    {
        return;
    }
    uint original = SortedIds_1._data[i];
    float invDt = 1.0 / max(_50.DeltaTime, 9.9999999747524270787835121154785e-07);
    if (SortedPositions_1._data[i].w < 0.5)
    {
        Velocities_1._data[original] = vec4(0.0);
        Positions_1._data[original] = vec4(SortedPositions_1._data[i].xyz, 0.0);
        return;
    }
    vec3 xi = Positions_1._data[original].xyz;
    vec3 xp = SortedPositions_1._data[i].xyz;
    vec3 vRaw = (xp - xi) * invDt;
    float speed = length(vRaw);
    vec3 _413 = vRaw * (_50.MaxVelocity / speed);
    bvec3 _416 = bvec3(speed > _50.MaxVelocity);
    vec3 vi = vec3(_416.x ? _413.x : vRaw.x, _416.y ? _413.y : vRaw.y, _416.z ? _413.z : vRaw.z);
    vec3 param = xp;
    ivec3 c = PbfCellOf(param);
    float h = _50.SmoothingRadius;
    float h2 = h * h;
    float h3 = h2 * h;
    float h6 = h3 * h3;
    float h9 = h6 * h3;
    vec3 accum = vec3(0.0);
    float weightSum = 0.0;
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_50.GridX) - 1)));
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_50.GridY))) || (gz >= int(_50.GridZ)))
            {
                continue;
            }
            uint row = _50.GridX * (uint(gy) + (_50.GridY * uint(gz)));
            uint _525 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_525]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                if (k == i)
                {
                    continue;
                }
                vec3 d = xp - SortedPositions_1._data[k].xyz;
                float r2 = dot(d, d);
                if (r2 >= h2)
                {
                    continue;
                }
                float param_1 = r2;
                float param_2 = h2;
                float param_3 = h9;
                float w = Poly6Raw(param_1, param_2, param_3);
                accum += ((SortedVelocities_1._data[k].xyz - vi) * w);
                weightSum += w;
            }
        }
    }
    if (weightSum > 9.9999999600419720025001879548654e-13)
    {
        vi += ((accum / vec3(weightSum)) * _50.ViscosityC);
    }
    vec3 param_4 = xp;
    float boundary = BoundaryBasinFraction(param_4);
    SPIRV_CROSS_LOOP
    for (uint b = 0u; b < _50.BoxCount; b++)
    {
        vec3 param_5 = xp;
        vec3 param_6 = SolidBoxes_1._data[b].lo.xyz;
        vec3 param_7 = SolidBoxes_1._data[b].hi.xyz;
        boundary += BoundaryBoxFraction(param_5, param_6, param_7);
    }
    if (boundary > 0.0)
    {
        vi *= max(0.0, 1.0 - ((_50.WallFriction * _50.ViscosityC) * boundary));
    }
    float cm = _50.ParticleRadius * 0.5;
    if (xp.y <= ((_50.BasinMinY + cm) + 9.9999997473787516355514526367188e-05))
    {
        vi.y = 0.0;
    }
    if (xp.y < _50.WallTopY)
    {
        if (xp.x <= ((_50.BasinMinX + cm) + 9.9999997473787516355514526367188e-05))
        {
            vi.x = 0.0;
        }
        else
        {
            if (xp.x >= ((_50.BasinMaxX - cm) - 9.9999997473787516355514526367188e-05))
            {
                vi.x = 0.0;
            }
        }
        if (xp.z <= ((_50.BasinMinZ + cm) + 9.9999997473787516355514526367188e-05))
        {
            vi.z = 0.0;
        }
        else
        {
            if (xp.z >= ((_50.BasinMaxZ - cm) - 9.9999997473787516355514526367188e-05))
            {
                vi.z = 0.0;
            }
        }
    }
    float vs = length(vi);
    if (vs > _50.MaxVelocity)
    {
        vi *= (_50.MaxVelocity / vs);
    }
    Velocities_1._data[original] = vec4(vi, 0.0);
    Positions_1._data[original] = vec4(xp, 1.0);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

