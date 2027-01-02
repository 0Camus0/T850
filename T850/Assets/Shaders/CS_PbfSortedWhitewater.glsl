#version 430
// GENERATED from CS_PbfSortedWhitewater.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=df762e28d8a51fa247cf31a26ea8be59e03e5ade85429132106c6844b4fcfb89; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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

layout(binding = 0, std140) uniform PbfWhitewaterConstants
{
    uint ParticleCount;
    uint DiffuseCapacity;
    uint GridX;
    uint GridY;
    uint GridZ;
    uint FrameSeed;
    uint SurfaceWidth;
    uint SurfaceDepth;
    float GridOriginX;
    float GridOriginY;
    float GridOriginZ;
    float CellSize;
    float DeltaTime;
    float Spacing;
    float Gravity;
    float SurfaceNeighbours;
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float BasinMaxX;
    float BasinMaxY;
    float BasinMaxZ;
    float WaterPlaneY;
    float DeckY;
    float TrappedAirMin;
    float TrappedAirMax;
    float CrestMin;
    float CrestMax;
    float EnergyMin;
    float EnergyMax;
    float FoamGain;
    float FoamDecay;
    float AerationGain;
    float AerationDecay;
    float SprayRate;
    float CrestRate;
    float DiffuseLifetime;
    float BubbleBuoyancy;
    float BubbleDrag;
    float SprayDrag;
    float WetOriginX;
    float WetOriginZ;
    float WetTexelSize;
    float WetDecay;
    uint WetWidth;
    uint WetHeight;
    uint Mode;
    float CausticGain;
} _49;

layout(binding = 8, std430) buffer Wetness
{
    uint _data[];
} Wetness_1;

layout(binding = 3, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

layout(binding = 2, std430) readonly buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 5, std430) buffer Whitewater
{
    vec4 _data[];
} Whitewater_1;

layout(binding = 4, std430) readonly buffer Velocities
{
    vec4 _data[];
} Velocities_1;

layout(binding = 1, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 7, std430) buffer Counter
{
    uint _data[];
} Counter_1;

layout(binding = 6, std430) buffer Diffuse
{
    vec4 _data[];
} Diffuse_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / max(_49.CellSize, 9.9999997473787516355514526367188e-05);
    return ivec3(clamp(int(floor((p.x - _49.GridOriginX) * inv)), 0, int(_49.GridX) - 1), clamp(int(floor((p.y - _49.GridOriginY) * inv)), 0, int(_49.GridY) - 1), clamp(int(floor((p.z - _49.GridOriginZ) * inv)), 0, int(_49.GridZ) - 1));
}

float ClampMap(float value, float lo, float hi)
{
    return clamp((value - lo) / max(hi - lo, 9.9999999747524270787835121154785e-07), 0.0, 1.0);
}

uint Pcg(uint v)
{
    uint state = (v * 747796405u) + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

float Random01(inout uint seed)
{
    uint param = seed;
    seed = Pcg(param);
    return float(seed >> 8u) * 5.9604644775390625e-08;
}

void StampWetness(vec2 xz, float amount)
{
    if ((_49.WetWidth == 0u) || (_49.WetHeight == 0u))
    {
        return;
    }
    vec2 t = (xz - vec2(_49.WetOriginX, _49.WetOriginZ)) / vec2(max(_49.WetTexelSize, 9.9999997473787516355514526367188e-05));
    ivec2 c = ivec2(floor(t));
    SPIRV_CROSS_UNROLL
    for (int dy = -1; dy <= 1; dy++)
    {
        SPIRV_CROSS_UNROLL
        for (int dx = -1; dx <= 1; dx++)
        {
            ivec2 texel = c + ivec2(dx, dy);
            if ((((texel.x < 0) || (texel.y < 0)) || (texel.x >= int(_49.WetWidth))) || (texel.y >= int(_49.WetHeight)))
            {
                continue;
            }
            float f = clamp(1.0 - (length(t - (vec2(texel) + vec2(0.5))) / 1.60000002384185791015625), 0.0, 1.0);
            uint value = uint(clamp(amount * f, 0.0, 1.0) * 65535.0);
            if (value > 0u)
            {
                uint _287 = atomicMax(Wetness_1._data[uint(texel.x) + (uint(texel.y) * _49.WetWidth)], value);
            }
        }
    }
}

void _CS(uvec3 id)
{
    uint slot = id.x;
    if (slot >= _49.ParticleCount)
    {
        return;
    }
    uint original = SortedIds_1._data[slot];
    vec4 self = SortedPositions_1._data[slot];
    if (self.w < 0.5)
    {
        Whitewater_1._data[original] = vec4(0.0);
        return;
    }
    vec3 xi = self.xyz;
    vec3 vi = Velocities_1._data[original].xyz;
    float h = max(_49.CellSize, 9.9999997473787516355514526367188e-05);
    float invH = 1.0 / h;
    float h2 = h * h;
    vec3 param = xi;
    ivec3 c = PbfCellOf(param);
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_49.GridX) - 1)));
    float trapped = 0.0;
    vec3 gradient = vec3(0.0);
    float neighbours = 0.0;
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_49.GridY))) || (gz >= int(_49.GridZ)))
            {
                continue;
            }
            uint row = _49.GridX * (uint(gy) + (_49.GridY * uint(gz)));
            uint _442 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_442]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                vec4 pj = SortedPositions_1._data[k];
                if (pj.w < 0.5)
                {
                    continue;
                }
                uint j = SortedIds_1._data[k];
                if (j == original)
                {
                    continue;
                }
                vec3 d = xi - pj.xyz;
                float r2 = dot(d, d);
                if ((r2 >= h2) || (r2 < 1.0000000133514319600180897396058e-10))
                {
                    continue;
                }
                float r = sqrt(r2);
                float w = 1.0 - (r * invH);
                vec3 vij = vi - Velocities_1._data[j].xyz;
                float vlen = length(vij);
                if (vlen > 9.9999997473787516355514526367188e-05)
                {
                    trapped += ((vlen * (1.0 - dot(vij / vec3(vlen), d / vec3(r)))) * w);
                }
                gradient += ((d / vec3(r)) * w);
                neighbours += 1.0;
            }
        }
    }
    float speed = length(vi);
    float surfaceness = 1.0 - clamp(neighbours / max(_49.SurfaceNeighbours, 1.0), 0.0, 1.0);
    float gradientLength = length(gradient);
    vec3 _572 = gradient / vec3(gradientLength);
    bvec3 _575 = bvec3(gradientLength > 9.9999997473787516355514526367188e-05);
    vec3 outwardNormal = vec3(_575.x ? _572.x : vec3(0.0, 1.0, 0.0).x, _575.y ? _572.y : vec3(0.0, 1.0, 0.0).y, _575.z ? _572.z : vec3(0.0, 1.0, 0.0).z);
    float outward = (speed > 0.001000000047497451305389404296875) ? dot(vi / vec3(speed), outwardNormal) : 0.0;
    float crest = (surfaceness * clamp((outward - 0.4000000059604644775390625) / 0.60000002384185791015625, 0.0, 1.0)) * speed;
    float energy = (0.5 * speed) * speed;
    float param_1 = trapped;
    float param_2 = _49.TrappedAirMin;
    float param_3 = _49.TrappedAirMax;
    float trappedPotential = ClampMap(param_1, param_2, param_3);
    float param_4 = crest;
    float param_5 = _49.CrestMin;
    float param_6 = _49.CrestMax;
    float crestPotential = ClampMap(param_4, param_5, param_6);
    float param_7 = energy;
    float param_8 = _49.EnergyMin;
    float param_9 = _49.EnergyMax;
    float energyPotential = ClampMap(param_7, param_8, param_9);
    float source = (trappedPotential + crestPotential) * energyPotential;
    vec4 previous = Whitewater_1._data[original];
    float foam = previous.x * _49.FoamDecay;
    float aeration = previous.y * _49.AerationDecay;
    bool submerged = neighbours >= _49.SurfaceNeighbours;
    if (submerged)
    {
        aeration += (((source * _49.AerationGain) * _49.DeltaTime) + (foam * 0.5));
        foam *= 0.5;
    }
    else
    {
        foam += (((source * _49.FoamGain) * _49.DeltaTime) + (aeration * (1.0 - _49.AerationDecay)));
    }
    float targetAgitation = clamp((speed - 0.0500000007450580596923828125) / 0.800000011920928955078125, 0.0, 1.0);
    float agitation = mix(previous.z, targetAgitation, 1.0 - exp((-_49.DeltaTime) / 0.25));
    Whitewater_1._data[original] = vec4(min(foam, 2.0), min(aeration, 2.0), agitation, trappedPotential);
    if (((_49.DiffuseCapacity > 0u) && (source > 0.0)) && (_49.DeltaTime > 0.0))
    {
        uint seed = ((original * 9781u) + (_49.FrameSeed * 6271u)) + 1u;
        float expected = (energyPotential * ((_49.SprayRate * trappedPotential) + (_49.CrestRate * crestPotential))) * _49.DeltaTime;
        uint emit = uint(expected);
        uint param_10 = seed;
        float _780 = Random01(param_10);
        seed = param_10;
        if (_780 < fract(expected))
        {
            emit++;
        }
        emit = min(emit, 4u);
        if (emit > 0u)
        {
            uint base = 0u;
            uint _799 = atomicAdd(Counter_1._data[0], emit);
            base = _799;
            vec3 _806 = vi / vec3(speed);
            bvec3 _807 = bvec3(speed > 0.001000000047497451305389404296875);
            vec3 axis = vec3(_807.x ? _806.x : vec3(0.0, 1.0, 0.0).x, _807.y ? _806.y : vec3(0.0, 1.0, 0.0).y, _807.z ? _806.z : vec3(0.0, 1.0, 0.0).z);
            bvec3 _816 = bvec3(abs(axis.y) < 0.89999997615814208984375);
            vec3 helper = vec3(_816.x ? vec3(0.0, 1.0, 0.0).x : vec3(1.0, 0.0, 0.0).x, _816.y ? vec3(0.0, 1.0, 0.0).y : vec3(1.0, 0.0, 0.0).y, _816.z ? vec3(0.0, 1.0, 0.0).z : vec3(1.0, 0.0, 0.0).z);
            vec3 e1 = normalize(cross(axis, helper));
            vec3 e2 = cross(axis, e1);
            SPIRV_CROSS_LOOP
            for (uint k_1 = 0u; k_1 < emit; k_1++)
            {
                uint param_11 = seed;
                float _843 = Random01(param_11);
                seed = param_11;
                float radius = (0.5 * _49.Spacing) * sqrt(_843);
                uint param_12 = seed;
                float _851 = Random01(param_12);
                seed = param_12;
                float angle = 6.283185482025146484375 * _851;
                uint param_13 = seed;
                float _857 = Random01(param_13);
                seed = param_13;
                float along = _857;
                vec3 offset = ((e1 * cos(angle)) + (e2 * sin(angle))) * radius;
                vec3 position = (xi + offset) + ((vi * _49.DeltaTime) * along);
                vec3 velocity = vi + (offset * 2.0);
                uint param_14 = seed;
                float _893 = Random01(param_14);
                seed = param_14;
                float life = _49.DiffuseLifetime * (0.5 + _893);
                uint slotOut = (base + k_1) % _49.DiffuseCapacity;
                Diffuse_1._data[(slotOut * 2u) + 0u] = vec4(position, life);
                Diffuse_1._data[(slotOut * 2u) + 1u] = vec4(velocity, 0.0);
            }
        }
    }
    bool outside = (((xi.x < _49.BasinMinX) || (xi.x > _49.BasinMaxX)) || (xi.z < _49.BasinMinZ)) || (xi.z > _49.BasinMaxZ);
    float edge = min(min(xi.x - _49.BasinMinX, _49.BasinMaxX - xi.x), min(xi.z - _49.BasinMinZ, _49.BasinMaxZ - xi.z));
    if (((outside && (xi.y < (_49.DeckY + 0.60000002384185791015625))) && (vi.y < 0.5)) || (((!outside) && (edge < 0.1500000059604644775390625)) && (xi.y > _49.BasinMaxY)))
    {
        vec2 param_15 = xi.xz;
        float param_16 = 1.0;
        StampWetness(param_15, param_16);
    }
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

