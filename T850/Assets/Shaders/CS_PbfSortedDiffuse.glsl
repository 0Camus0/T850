#version 430
// GENERATED from CS_PbfSortedDiffuse.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=748efd057c65bcd6f658c93aa838674048b9a91a8d96744cecf27ade6ceb5051; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
} _34;

layout(binding = 6, std430) buffer Wetness
{
    uint _data[];
} Wetness_1;

layout(binding = 5, std430) buffer Diffuse
{
    vec4 _data[];
} Diffuse_1;

layout(binding = 1, std430) readonly buffer CellStart
{
    uint _data[];
} CellStart_1;

layout(binding = 2, std430) readonly buffer SortedPositions
{
    vec4 _data[];
} SortedPositions_1;

layout(binding = 4, std430) readonly buffer Velocities
{
    vec4 _data[];
} Velocities_1;

layout(binding = 3, std430) readonly buffer SortedIds
{
    uint _data[];
} SortedIds_1;

ivec3 PbfCellOf(vec3 p)
{
    float inv = 1.0 / max(_34.CellSize, 9.9999997473787516355514526367188e-05);
    return ivec3(clamp(int(floor((p.x - _34.GridOriginX) * inv)), 0, int(_34.GridX) - 1), clamp(int(floor((p.y - _34.GridOriginY) * inv)), 0, int(_34.GridY) - 1), clamp(int(floor((p.z - _34.GridOriginZ) * inv)), 0, int(_34.GridZ) - 1));
}

void StampWetness(vec2 xz, float amount)
{
    if ((_34.WetWidth == 0u) || (_34.WetHeight == 0u))
    {
        return;
    }
    vec2 t = (xz - vec2(_34.WetOriginX, _34.WetOriginZ)) / vec2(max(_34.WetTexelSize, 9.9999997473787516355514526367188e-05));
    ivec2 c = ivec2(floor(t));
    SPIRV_CROSS_UNROLL
    for (int dy = -1; dy <= 1; dy++)
    {
        SPIRV_CROSS_UNROLL
        for (int dx = -1; dx <= 1; dx++)
        {
            ivec2 texel = c + ivec2(dx, dy);
            if ((((texel.x < 0) || (texel.y < 0)) || (texel.x >= int(_34.WetWidth))) || (texel.y >= int(_34.WetHeight)))
            {
                continue;
            }
            float f = clamp(1.0 - (length(t - (vec2(texel) + vec2(0.5))) / 1.60000002384185791015625), 0.0, 1.0);
            uint value = uint(clamp(amount * f, 0.0, 1.0) * 65535.0);
            if (value > 0u)
            {
                uint _225 = atomicMax(Wetness_1._data[uint(texel.x) + (uint(texel.y) * _34.WetWidth)], value);
            }
        }
    }
}

void _CS(uvec3 id)
{
    uint kSlot = id.x;
    if (kSlot >= _34.DiffuseCapacity)
    {
        return;
    }
    vec4 state = Diffuse_1._data[(kSlot * 2u) + 0u];
    if (state.w <= 0.0)
    {
        return;
    }
    vec3 x = state.xyz;
    vec3 v = Diffuse_1._data[(kSlot * 2u) + 1u].xyz;
    float life = state.w;
    float dt = _34.DeltaTime;
    float h = max(_34.CellSize, 9.9999997473787516355514526367188e-05);
    float invH = 1.0 / h;
    float h2 = h * h;
    vec3 param = x;
    ivec3 c = PbfCellOf(param);
    uint x0 = uint(max((c.x - 1), 0));
    uint x1 = uint(min((c.x + 1), (int(_34.GridX) - 1)));
    float neighbours = 0.0;
    float weightSum = 0.0;
    vec3 fluidVelocity = vec3(0.0);
    SPIRV_CROSS_LOOP
    for (int dz = -1; dz <= 1; dz++)
    {
        SPIRV_CROSS_LOOP
        for (int dy = -1; dy <= 1; dy++)
        {
            int gy = c.y + dy;
            int gz = c.z + dz;
            if ((((gy < 0) || (gz < 0)) || (gy >= int(_34.GridY))) || (gz >= int(_34.GridZ)))
            {
                continue;
            }
            uint row = _34.GridX * (uint(gy) + (_34.GridY * uint(gz)));
            uint _378 = row + x0;
            SPIRV_CROSS_LOOP
            for (uint k = CellStart_1._data[_378]; k < CellStart_1._data[(row + x1) + 1u]; k++)
            {
                vec4 pj = SortedPositions_1._data[k];
                if (pj.w < 0.5)
                {
                    continue;
                }
                vec3 d = x - pj.xyz;
                float r2 = dot(d, d);
                if (r2 >= h2)
                {
                    continue;
                }
                float w = 1.0 - (sqrt(r2) * invH);
                weightSum += w;
                fluidVelocity += (Velocities_1._data[SortedIds_1._data[k]].xyz * w);
                neighbours += 1.0;
            }
        }
    }
    fluidVelocity /= vec3(max(weightSum, 9.9999999747524270787835121154785e-07));
    vec3 gravity = vec3(0.0, -_34.Gravity, 0.0);
    float kind;
    if (neighbours < 6.0)
    {
        kind = 0.0;
        v += (gravity * dt);
        v *= max(1.0 - (_34.SprayDrag * dt), 0.0);
        life -= dt;
    }
    else
    {
        if (neighbours <= 20.0)
        {
            kind = 1.0;
            v = fluidVelocity;
            life -= dt;
        }
        else
        {
            kind = 2.0;
            v += (((gravity * (-_34.BubbleBuoyancy)) * dt) + ((fluidVelocity - v) * _34.BubbleDrag));
            life -= dt;
        }
    }
    x += (v * dt);
    bool inside = (((x.x > _34.BasinMinX) && (x.x < _34.BasinMaxX)) && (x.z > _34.BasinMinZ)) && (x.z < _34.BasinMaxZ);
    if (inside)
    {
        if (x.y < (_34.BasinMinY + 0.00999999977648258209228515625))
        {
            x.y = _34.BasinMinY + 0.00999999977648258209228515625;
            v.y = max(v.y, 0.0);
        }
    }
    else
    {
        if (x.y < (max(_34.DeckY, _34.BasinMaxY) + 0.00999999977648258209228515625))
        {
            vec2 param_1 = x.xz;
            float param_2 = 0.3499999940395355224609375 + (0.64999997615814208984375 * clamp(life, 0.0, 1.0));
            StampWetness(param_1, param_2);
            life = 0.0;
        }
    }
    vec3 centre = vec3(_34.BasinMinX + _34.BasinMaxX, _34.BasinMinY + _34.BasinMaxY, _34.BasinMinZ + _34.BasinMaxZ) * 0.5;
    uvec3 xBits = floatBitsToUint(x);
    bool xFinite = all(notEqual((xBits & uvec3(2139095040u)), uvec3(2139095040u)));
    if (((x.y < (_34.BasinMinY - 0.5)) || any(greaterThan(abs(x - centre), vec3(25.0)))) || (!xFinite))
    {
        life = 0.0;
    }
    Diffuse_1._data[(kSlot * 2u) + 0u] = vec4(x, life);
    Diffuse_1._data[(kSlot * 2u) + 1u] = vec4(v, kind);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

