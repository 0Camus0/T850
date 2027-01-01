#version 430
// GENERATED from CS_PbfSortedAnisotropy.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=b64bc0e54594e8c0bd41c730623017347d16332017006bb60d3cf246157a981a; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 0, std140) uniform PbfAnisotropyConstants
{
    uint ParticleCount;
    uint GridX;
    uint GridY;
    uint GridZ;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float CellSize;
    float Spacing;
    float Smoothing;
    float MaxRatio;
    float RadiusScale;
    float SparseScale;
    float FullNeighbours;
    float SparseNeighbours;
    float MaxStretch;
} _37;

layout(binding = 3, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

layout(binding = 2, std430) readonly buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 5, std430) buffer Anisotropy
{
    vec4 _data[];
} Anisotropy_1;

layout(binding = 1, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 4, std430) readonly buffer Velocities
{
    vec4 _data[];
} Velocities_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / max(_37.CellSize, 9.9999997473787516355514526367188e-05);
    return ivec3(clamp(int(floor((p.x - _37.GridOriginX) * inv)), 0, int(_37.GridX) - 1), clamp(int(floor((p.y - _37.GridOriginY) * inv)), 0, int(_37.GridY) - 1), clamp(int(floor((p.z - _37.GridOriginZ) * inv)), 0, int(_37.GridZ) - 1));
}

void JacobiRotate(inout float app, inout float aqq, inout float apq, inout float arp, inout float arq, inout vec3 vp, inout vec3 vq)
{
    if (abs(apq) < 9.9999998245167004418121337039338e-15)
    {
        return;
    }
    float theta = (0.5 * (aqq - app)) / apq;
    float t = ((theta >= 0.0) ? 1.0 : (-1.0)) / (abs(theta) + sqrt((theta * theta) + 1.0));
    float c = inversesqrt((t * t) + 1.0);
    float s = t * c;
    app -= (t * apq);
    aqq += (t * apq);
    apq = 0.0;
    float rp = arp;
    float rq = arq;
    arp = (c * rp) - (s * rq);
    arq = (s * rp) + (c * rq);
    vec3 p = vp;
    vec3 q = vq;
    vp = (p * c) - (q * s);
    vq = (p * s) + (q * c);
}

void _CS(uvec3 id)
{
    uint slot = id.x;
    if (slot >= _37.ParticleCount)
    {
        return;
    }
    uint original = SortedIds_1._data[slot];
    vec4 self = SortedPositions_1._data[slot];
    if (self.w < 0.5)
    {
        Anisotropy_1._data[(original * 3u) + 0u] = vec4(0.0, -1000.0, 0.0, 0.0);
        Anisotropy_1._data[(original * 3u) + 1u] = vec4(0.0);
        Anisotropy_1._data[(original * 3u) + 2u] = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    vec3 xi = self.xyz;
    float radius = max(_37.CellSize, 9.9999997473787516355514526367188e-05);
    vec3 param = xi;
    ivec3 c = PbfCellOf(param);
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_37.GridX) - 1)));
    float weightSum = 1.0;
    vec3 mean = vec3(0.0);
    float sxx = 0.0;
    float sxy = 0.0;
    float sxz = 0.0;
    float syy = 0.0;
    float syz = 0.0;
    float szz = 0.0;
    float neighbours = 1.0;
    float inv = 1.0 / radius;
    float r2Max = radius * radius;
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_37.GridY))) || (gz >= int(_37.GridZ)))
            {
                continue;
            }
            uint row = _37.GridX * (uint(gy) + (_37.GridY * uint(gz)));
            uint _354 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_354]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                if (k == slot)
                {
                    continue;
                }
                vec4 pj = SortedPositions_1._data[k];
                if (pj.w < 0.5)
                {
                    continue;
                }
                vec3 d = pj.xyz - xi;
                float r2 = dot(d, d);
                if (r2 >= r2Max)
                {
                    continue;
                }
                float q = sqrt(r2) * inv;
                float w = 1.0 - ((q * q) * q);
                weightSum += w;
                mean += (d * w);
                sxx += ((w * d.x) * d.x);
                sxy += ((w * d.x) * d.y);
                sxz += ((w * d.x) * d.z);
                syy += ((w * d.y) * d.y);
                syz += ((w * d.y) * d.z);
                szz += ((w * d.z) * d.z);
                neighbours += 1.0;
            }
        }
    }
    float invW = 1.0 / max(weightSum, 9.9999999747524270787835121154785e-07);
    mean *= invW;
    float a00 = (sxx * invW) - (mean.x * mean.x);
    float a01 = (sxy * invW) - (mean.x * mean.y);
    float a02 = (sxz * invW) - (mean.x * mean.z);
    float a11 = (syy * invW) - (mean.y * mean.y);
    float a12 = (syz * invW) - (mean.y * mean.z);
    float a22 = (szz * invW) - (mean.z * mean.z);
    vec3 v0 = vec3(1.0, 0.0, 0.0);
    vec3 v1 = vec3(0.0, 1.0, 0.0);
    vec3 v2 = vec3(0.0, 0.0, 1.0);
    SPIRV_CROSS_UNROLL
    for (int sweep = 0; sweep < 5; sweep++)
    {
        float param_1 = a00;
        float param_2 = a11;
        float param_3 = a01;
        float param_4 = a02;
        float param_5 = a12;
        vec3 param_6 = v0;
        vec3 param_7 = v1;
        JacobiRotate(param_1, param_2, param_3, param_4, param_5, param_6, param_7);
        a00 = param_1;
        a11 = param_2;
        a01 = param_3;
        a02 = param_4;
        a12 = param_5;
        v0 = param_6;
        v1 = param_7;
        float param_8 = a00;
        float param_9 = a22;
        float param_10 = a02;
        float param_11 = a01;
        float param_12 = a12;
        vec3 param_13 = v0;
        vec3 param_14 = v2;
        JacobiRotate(param_8, param_9, param_10, param_11, param_12, param_13, param_14);
        a00 = param_8;
        a22 = param_9;
        a02 = param_10;
        a01 = param_11;
        a12 = param_12;
        v0 = param_13;
        v2 = param_14;
        float param_15 = a11;
        float param_16 = a22;
        float param_17 = a12;
        float param_18 = a01;
        float param_19 = a02;
        vec3 param_20 = v1;
        vec3 param_21 = v2;
        JacobiRotate(param_15, param_16, param_17, param_18, param_19, param_20, param_21);
        a11 = param_15;
        a22 = param_16;
        a12 = param_17;
        a01 = param_18;
        a02 = param_19;
        v1 = param_20;
        v2 = param_21;
    }
    float referenceVariance = (0.1500000059604644775390625 * radius) * radius;
    vec3 stretch = sqrt(max(vec3(a00, a11, a22), vec3(0.0)) / vec3(referenceVariance));
    float longest = clamp(max(stretch.x, max(stretch.y, stretch.z)), 0.001000000047497451305389404296875, max(_37.MaxStretch, 1.0));
    stretch = clamp(stretch, vec3(longest / max(_37.MaxRatio, 1.0)), vec3(longest));
    float full = clamp((neighbours - _37.SparseNeighbours) / max(_37.FullNeighbours - _37.SparseNeighbours, 1.0), 0.0, 1.0);
    float interiorRadius = max(_37.RadiusScale, 0.0500000007450580596923828125) * _37.Spacing;
    float sparseRadius = max(_37.SparseScale, 0.0500000007450580596923828125) * _37.Spacing;
    vec3 axes = mix(vec3(sparseRadius), stretch * interiorRadius, vec3(full));
    float lone = 1.0 - clamp((neighbours - _37.SparseNeighbours) * 0.5, 0.0, 1.0);
    float speed = length(Velocities_1._data[original].xyz);
    float keep = 1.0 - (lone * (1.0 - smoothstep(0.300000011920928955078125, 1.2000000476837158203125, speed)));
    if (keep < 0.100000001490116119384765625)
    {
        Anisotropy_1._data[(original * 3u) + 0u] = vec4(xi, -1.0);
        Anisotropy_1._data[(original * 3u) + 1u] = vec4(0.0);
        Anisotropy_1._data[(original * 3u) + 2u] = vec4(0.0, 0.0, neighbours, 1.0);
        return;
    }
    axes *= keep;
    vec3 centre = xi + (mean * (_37.Smoothing * full));
    vec3 invA2 = vec3(1.0) / max(axes * axes, vec3(9.9999999392252902907785028219223e-09));
    float m00 = (((invA2.x * v0.x) * v0.x) + ((invA2.y * v1.x) * v1.x)) + ((invA2.z * v2.x) * v2.x);
    float m01 = (((invA2.x * v0.x) * v0.y) + ((invA2.y * v1.x) * v1.y)) + ((invA2.z * v2.x) * v2.y);
    float m02 = (((invA2.x * v0.x) * v0.z) + ((invA2.y * v1.x) * v1.z)) + ((invA2.z * v2.x) * v2.z);
    float m11 = (((invA2.x * v0.y) * v0.y) + ((invA2.y * v1.y) * v1.y)) + ((invA2.z * v2.y) * v2.y);
    float m12 = (((invA2.x * v0.y) * v0.z) + ((invA2.y * v1.y) * v1.z)) + ((invA2.z * v2.y) * v2.z);
    float m22 = (((invA2.x * v0.z) * v0.z) + ((invA2.y * v1.z) * v1.z)) + ((invA2.z * v2.z) * v2.z);
    float bound = max(axes.x, max(axes.y, axes.z));
    bool buried = (neighbours >= 24.0) && (length(mean) <= (0.100000001490116119384765625 * radius));
    float storedNeighbours = buried ? (-neighbours) : neighbours;
    Anisotropy_1._data[(original * 3u) + 0u] = vec4(centre, bound);
    Anisotropy_1._data[(original * 3u) + 1u] = vec4(m00, m01, m02, m11);
    Anisotropy_1._data[(original * 3u) + 2u] = vec4(m12, m22, storedNeighbours, 1.0 - full);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

