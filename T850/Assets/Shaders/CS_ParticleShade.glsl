#version 430
// GENERATED from CS_ParticleShade.hlsl by scripts/shaders/generate_gl_compute_twins.ps1, do not edit; hlsl-sha256=0d20aa6734b413f4e5c425de5be096c6dff1e53c3868f28d1af42de63d686dd5; defines=T850_SPIRV=1,T850_VULKAN=1,T850_GL=1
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
layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

struct RefractionHit
{
    vec2 pixel;
    float sceneZ;
    float _distance;
    float visible;
    vec3 world;
};

const float _1935[6] = float[](1.0, 0.612999975681304931640625, 0.3770000040531158447265625, 0.2389999926090240478515625, 0.14900000393390655517578125, 0.093000002205371856689453125);

layout(binding = 0, std140) uniform ParticleShadeConstants
{
    uint OutputWidth;
    uint OutputHeight;
    uint Mode;
    uint DebugView;
    float ProjScaleY;
    float ProjA;
    float ProjB;
    float MaxTravel;
    float ThicknessScale;
    float Refraction;
    float Specular;
    float FresnelPower;
    float NormalScale;
    float Foam;
    float ReflectionDistance;
    float NormalStep;
    vec4 FluidTint;
    vec4 SunDirection;
    vec4 SunColor;
    vec4 CameraRight;
    vec4 CameraUp;
    vec4 CameraForward;
    vec4 ReflectionColor;
    vec4 ShadeParams;
    vec4 FluidColor;
    vec4 SkyHorizon;
    vec4 RippleParams;
    vec4 CausticParams;
    vec4 EnvParams;
    vec4 PoolMin;
    vec4 PoolMax;
    vec4 LightParams;
    vec4 ScatterParams;
    vec4 FoamParams;
    vec4 WetParams;
    uvec4 GridParams;
    vec4 RippleFlow;
    uint ThicknessShift;
    float ThicknessPad0;
    float ThicknessPad1;
    float ThicknessPad2;
} _289;

layout(binding = 11, std430) readonly buffer AuxBits
{
    uint _data[];
} AuxBits_1;

layout(binding = 12, std430) readonly buffer CausticField
{
    float _data[];
} CausticField_1;

layout(binding = 13, std430) readonly buffer Wetness
{
    uint _data[];
} Wetness_1;

layout(binding = 14, std430) buffer WhitewaterBits
{
    uint _data[];
} WhitewaterBits_1;

layout(binding = 5, rgba16f) uniform writeonly image2D OutputTexture;
layout(binding = 7) uniform samplerCube SPIRV_Cross_CombinedEnvironmentMapLinearSampler;
layout(binding = 1) uniform sampler2D SPIRV_Cross_CombinedSurfaceDepthSPIRV_Cross_DummySampler;
layout(binding = 7) uniform samplerCube SPIRV_Cross_CombinedEnvironmentMapSPIRV_Cross_DummySampler;
layout(binding = 2) uniform sampler2D SPIRV_Cross_CombinedFluidThicknessSPIRV_Cross_DummySampler;
layout(binding = 6) uniform sampler2D SPIRV_Cross_CombinedSceneDepthSPIRV_Cross_DummySampler;
layout(binding = 3) uniform sampler2D SPIRV_Cross_CombinedSceneColorLinearSampler;
layout(binding = 9) uniform sampler2D SPIRV_Cross_CombinedSceneNormalSPIRV_Cross_DummySampler;
layout(binding = 15) uniform sampler2D SPIRV_Cross_CombinedFluidNormalSPIRV_Cross_DummySampler;
layout(binding = 10) uniform sampler2D SPIRV_Cross_CombinedSceneShadowSPIRV_Cross_DummySampler;
layout(binding = 8) uniform sampler2D SPIRV_Cross_CombinedSceneAlbedoSPIRV_Cross_DummySampler;

uvec2 FluidSize;
float EnvMaxMip;
shared vec3 g_skyIrradiance;

vec3 SkyGradient(vec3 directionWorld)
{
    float elevation = directionWorld.y;
    vec3 sky = mix(_289.SkyHorizon.xyz, _289.ReflectionColor.xyz, vec3(smoothstep(0.0, 0.64999997615814208984375, elevation)));
    return mix(_289.SkyHorizon.xyz * 0.3499999940395355224609375, sky, vec3(smoothstep(-0.119999997317790985107421875, 0.0199999995529651641845703125, elevation)));
}

vec3 EnvRadiance(vec3 directionWorld, float mip)
{
    if (_289.EnvParams.x <= 0.0)
    {
        vec3 param = directionWorld;
        return SkyGradient(param);
    }
    vec3 d = vec3(-directionWorld.x, directionWorld.y, -directionWorld.z);
    return textureLod(SPIRV_Cross_CombinedEnvironmentMapLinearSampler, d, clamp(mip, 0.0, EnvMaxMip)).xyz * _289.EnvParams.x;
}

vec3 SkyIrradiance()
{
    float mip = max(EnvMaxMip - 1.0, 0.0);
    vec3 param = vec3(0.0, 1.0, 0.0);
    float param_1 = mip;
    vec3 sum = EnvRadiance(param, param_1) * 2.0;
    vec3 param_2 = vec3(0.707106769084930419921875, 0.707106769084930419921875, 0.0);
    float param_3 = mip;
    sum += EnvRadiance(param_2, param_3);
    vec3 param_4 = vec3(-0.707106769084930419921875, 0.707106769084930419921875, 0.0);
    float param_5 = mip;
    sum += EnvRadiance(param_4, param_5);
    vec3 param_6 = vec3(0.0, 0.707106769084930419921875, 0.707106769084930419921875);
    float param_7 = mip;
    sum += EnvRadiance(param_6, param_7);
    vec3 param_8 = vec3(0.0, 0.707106769084930419921875, -0.707106769084930419921875);
    float param_9 = mip;
    sum += EnvRadiance(param_8, param_9);
    return sum / vec3(6.0);
}

void ComputeSkyIrradiance(bool compute, out vec3 result)
{
    if (compute)
    {
        g_skyIrradiance = SkyIrradiance();
    }
    barrier();
    result = g_skyIrradiance;
}

vec3 ToWorld(vec3 v)
{
    return ((_289.CameraRight.xyz * v.x) + (_289.CameraUp.xyz * v.y)) + (_289.CameraForward.xyz * v.z);
}

float LoadFluidDepthTexel(ivec2 t)
{
    ivec2 c = clamp(t, ivec2(0), ivec2(FluidSize) - ivec2(1));
    return texelFetch(SPIRV_Cross_CombinedSurfaceDepthSPIRV_Cross_DummySampler, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).xy, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).z).x;
}

vec4 LoadFluidThicknessTexel(ivec2 t)
{
    ivec2 c = clamp(t, ivec2(0), ivec2(FluidSize) - ivec2(1));
    return texelFetch(SPIRV_Cross_CombinedFluidThicknessSPIRV_Cross_DummySampler, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).xy, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).z);
}

void SampleFluid(vec2 pixel, inout float z, inout vec4 thickness)
{
    vec2 f = ((pixel * vec2(FluidSize)) / vec2(float(_289.OutputWidth), float(_289.OutputHeight))) - vec2(0.5);
    ivec2 t0 = ivec2(floor(f));
    vec2 w = f - vec2(t0);
    ivec2 param = t0;
    float d00 = LoadFluidDepthTexel(param);
    ivec2 param_1 = t0 + ivec2(1, 0);
    float d10 = LoadFluidDepthTexel(param_1);
    ivec2 param_2 = t0 + ivec2(0, 1);
    float d01 = LoadFluidDepthTexel(param_2);
    ivec2 param_3 = t0 + ivec2(1);
    float d11 = LoadFluidDepthTexel(param_3);
    vec4 bw = vec4((1.0 - w.x) * (1.0 - w.y), w.x * (1.0 - w.y), (1.0 - w.x) * w.y, w.x * w.y);
    vec4 d = vec4(d00, d10, d01, d11);
    float front = 1000000000.0;
    SPIRV_CROSS_UNROLL
    for (int k = 0; k < 4; k++)
    {
        if (d[k] > 0.0)
        {
            front = min(front, d[k]);
        }
    }
    vec4 valid = vec4(0.0);
    SPIRV_CROSS_UNROLL
    for (int j = 0; j < 4; j++)
    {
        valid[j] = ((d[j] > 0.0) && (d[j] < (front + max(0.25, 0.02999999932944774627685546875 * front)))) ? bw[j] : 0.0;
    }
    float sum = ((valid.x + valid.y) + valid.z) + valid.w;
    if (sum <= 9.9999997473787516355514526367188e-05)
    {
        z = 0.0;
        thickness = vec4(0.0);
        return;
    }
    z = dot(valid, d) / sum;
    ivec2 param_4 = t0;
    vec4 t00 = LoadFluidThicknessTexel(param_4);
    ivec2 param_5 = t0 + ivec2(1, 0);
    vec4 t10 = LoadFluidThicknessTexel(param_5);
    ivec2 param_6 = t0 + ivec2(0, 1);
    vec4 t01 = LoadFluidThicknessTexel(param_6);
    ivec2 param_7 = t0 + ivec2(1);
    vec4 t11 = LoadFluidThicknessTexel(param_7);
    vec3 _925 = ((((t00.xyz * valid.x) + (t10.xyz * valid.y)) + (t01.xyz * valid.z)) + (t11.xyz * valid.w)) / vec3(sum);
    thickness.x = _925.x;
    thickness.y = _925.y;
    thickness.z = _925.z;
    thickness.w = dot(bw, vec4(t00.w, t10.w, t01.w, t11.w));
}

ivec2 ClampPixel(ivec2 p)
{
    return clamp(p, ivec2(0), ivec2(int(_289.OutputWidth) - 1, int(_289.OutputHeight) - 1));
}

ivec3 SceneTexel(ivec2 p)
{
    ivec2 param = p;
    ivec2 c = ClampPixel(param);
    return ivec3(c.x, int((_289.OutputHeight - 1u) - uint(c.y)), 0);
}

float LinearSceneDepth(ivec2 p)
{
    ivec2 param = p;
    ivec2 param_1 = p;
    float raw = texelFetch(SPIRV_Cross_CombinedSceneDepthSPIRV_Cross_DummySampler, SceneTexel(param).xy, SceneTexel(param_1).z).x;
    return ((raw > 0.0) && (abs(raw - _289.ProjA) > 9.999999717180685365747194737196e-10)) ? (_289.ProjB / (raw - _289.ProjA)) : 1000000000.0;
}

vec3 SampleScene(vec2 pixel)
{
    vec2 uv = clamp(pixel / vec2(float(_289.OutputWidth), float(_289.OutputHeight)), vec2(0.0), vec2(1.0));
    return textureLod(SPIRV_Cross_CombinedSceneColorLinearSampler, vec2(uv.x, 1.0 - uv.y), 0.0).xyz;
}

vec3 CameraPosition()
{
    return vec3(_289.CameraRight.w, _289.CameraUp.w, _289.CameraForward.w);
}

float Focal()
{
    return (0.5 * float(_289.OutputHeight)) * max(_289.ProjScaleY, 9.9999997473787516355514526367188e-05);
}

vec3 ViewPosition(vec2 pixel, float z)
{
    float f = Focal();
    return vec3(((pixel.x - (0.5 * float(_289.OutputWidth))) * z) / f, ((-(pixel.y - (0.5 * float(_289.OutputHeight)))) * z) / f, z);
}

vec3 SceneNormalWorld(ivec2 p)
{
    ivec2 param = p;
    ivec2 param_1 = p;
    vec3 n = (texelFetch(SPIRV_Cross_CombinedSceneNormalSPIRV_Cross_DummySampler, SceneTexel(param).xy, SceneTexel(param_1).z).xyz * 2.0) - vec3(1.0);
    float len = length(n);
    vec3 _520 = n / vec3(len);
    bvec3 _523 = bvec3(len > 0.001000000047497451305389404296875);
    return vec3(_523.x ? _520.x : vec3(0.0, 1.0, 0.0).x, _523.y ? _520.y : vec3(0.0, 1.0, 0.0).y, _523.z ? _520.z : vec3(0.0, 1.0, 0.0).z);
}

vec4 BSplineWeights(float f)
{
    float f2 = f * f;
    float f3 = f2 * f;
    return vec4(((1.0 - (3.0 * f)) + (3.0 * f2)) - f3, (4.0 - (6.0 * f2)) + (3.0 * f3), ((1.0 + (3.0 * f)) + (3.0 * f2)) - (3.0 * f3), f3) * 0.16666667163372039794921875;
}

float WetnessAt(vec2 xz)
{
    int ww = int(_289.GridParams.x);
    int wh = int(_289.GridParams.y);
    if (((ww < 4) || (wh < 4)) || (_289.WetParams.z <= 0.0))
    {
        return 0.0;
    }
    vec2 g = ((xz - _289.WetParams.xy) / vec2(_289.WetParams.z)) - vec2(0.5);
    if ((any(lessThan(g, vec2(-1.0))) || (g.x > float(ww))) || (g.y > float(wh)))
    {
        return 0.0;
    }
    ivec2 t = ivec2(floor(g));
    vec2 f = g - vec2(t);
    float param = f.x;
    vec4 wx = BSplineWeights(param);
    float param_1 = f.y;
    vec4 wy = BSplineWeights(param_1);
    float sum = 0.0;
    SPIRV_CROSS_UNROLL
    for (int y = 0; y < 4; y++)
    {
        int row = (t.y - 1) + y;
        if ((row < 0) || (row >= wh))
        {
            continue;
        }
        float rowSum = 0.0;
        SPIRV_CROSS_UNROLL
        for (int x = 0; x < 4; x++)
        {
            int column = (t.x - 1) + x;
            if ((column >= 0) && (column < ww))
            {
                rowSum += (wx[x] * float(Wetness_1._data[uint(column + (row * ww))]));
            }
        }
        sum += (wy[y] * rowSum);
    }
    return sum / 65535.0;
}

vec3 ToView(vec3 w)
{
    return vec3(dot(w, _289.CameraRight.xyz), dot(w, _289.CameraUp.xyz), dot(w, _289.CameraForward.xyz));
}

vec2 ProjectToPixel(vec3 q)
{
    float f = Focal();
    return vec2(((q.x * f) / q.z) + (0.5 * float(_289.OutputWidth)), (((-q.y) * f) / q.z) + (0.5 * float(_289.OutputHeight)));
}

bool OnScreen(vec2 pixel)
{
    return (((pixel.x >= 0.0) && (pixel.y >= 0.0)) && (pixel.x < float(_289.OutputWidth))) && (pixel.y < float(_289.OutputHeight));
}

vec3 SampleSceneGlossy(vec2 pixel, float radiusPx)
{
    float r = clamp(radiusPx, 0.0, 12.0);
    float h = 0.5 * r;
    vec2 param = pixel;
    vec3 c = SampleScene(param) * 2.0;
    vec2 param_1 = pixel + vec2(h);
    c += SampleScene(param_1);
    vec2 param_2 = pixel + vec2(-h, h);
    c += SampleScene(param_2);
    vec2 param_3 = pixel + vec2(h, -h);
    c += SampleScene(param_3);
    vec2 param_4 = pixel + vec2(-h, -h);
    c += SampleScene(param_4);
    vec2 param_5 = pixel + vec2(r, 0.0);
    c += SampleScene(param_5);
    vec2 param_6 = pixel + vec2(-r, 0.0);
    c += SampleScene(param_6);
    vec2 param_7 = pixel + vec2(0.0, r);
    c += SampleScene(param_7);
    vec2 param_8 = pixel + vec2(0.0, -r);
    c += SampleScene(param_8);
    return c * 0.100000001490116119384765625;
}

float TraceReflection(vec3 origin, vec3 direction, float coneTan, out vec3 hitColor)
{
    hitColor = vec3(0.0);
    if (_289.ReflectionDistance <= 0.0)
    {
        return 0.0;
    }
    float facing = smoothstep(-0.0199999995529651641845703125, 0.119999997317790985107421875, direction.z);
    if (facing <= 0.0)
    {
        return 0.0;
    }
    float focal = Focal();
    float stepLength = max(0.0040000001899898052215576171875 * origin.z, 0.00999999977648258209228515625);
    float t = 0.5 * stepLength;
    float lastT = -1.0;
    bool exited = false;
    SPIRV_CROSS_LOOP
    for (int k = 0; k < 80; k++)
    {
        float previous = t;
        t += stepLength;
        stepLength *= 1.07000005245208740234375;
        if (t > _289.ReflectionDistance)
        {
            return 0.0;
        }
        vec3 q = origin + (direction * t);
        if (q.z <= 0.0500000007450580596923828125)
        {
            return 0.0;
        }
        vec3 param = q;
        vec2 pixel = ProjectToPixel(param);
        vec2 param_1 = pixel;
        if (!OnScreen(param_1))
        {
            exited = true;
            break;
        }
        lastT = t;
        ivec2 param_2 = ivec2(pixel);
        float sceneZ = LinearSceneDepth(param_2);
        if (((sceneZ < 100000000.0) && (q.z > sceneZ)) && ((q.z - sceneZ) < max(2.0 * stepLength, 0.25)))
        {
            float lo = previous;
            float hi = t;
            SPIRV_CROSS_UNROLL
            for (int r = 0; r < 6; r++)
            {
                float mid = 0.5 * (lo + hi);
                vec3 m = origin + (direction * mid);
                vec3 param_3 = m;
                ivec2 param_4 = ivec2(ProjectToPixel(param_3));
                if (m.z > LinearSceneDepth(param_4))
                {
                    hi = mid;
                }
                else
                {
                    lo = mid;
                }
            }
            vec3 h = origin + (direction * hi);
            vec3 param_5 = h;
            vec2 hitPixel = ProjectToPixel(param_5);
            ivec2 param_6 = ivec2(hitPixel);
            vec3 param_7 = SceneNormalWorld(param_6);
            if (dot(ToView(param_7), direction) > 0.100000001490116119384765625)
            {
                continue;
            }
            vec2 param_8 = hitPixel;
            float param_9 = ((coneTan * hi) * focal) / max(h.z, 0.0500000007450580596923828125);
            hitColor = SampleSceneGlossy(param_8, param_9);
            return facing;
        }
    }
    if ((!exited) || (lastT < 0.0))
    {
        return 0.0;
    }
    vec3 q_1 = origin + (direction * lastT);
    vec3 param_10 = q_1;
    vec2 exitPixel = ProjectToPixel(param_10);
    ivec2 param_11 = ivec2(exitPixel);
    float exitZ = LinearSceneDepth(param_11);
    vec2 param_12 = exitPixel;
    float param_13 = ((coneTan * lastT) * focal) / max(q_1.z, 0.0500000007450580596923828125);
    hitColor = SampleSceneGlossy(param_12, param_13);
    if (exitZ > 100000000.0)
    {
        return facing;
    }
    float ahead = exitZ - q_1.z;
    if (ahead <= 0.0)
    {
        return facing;
    }
    return facing * exp((-(ahead / max(direction.z, 0.001000000047497451305389404296875))) / 3.0);
}

vec3 WetSurface(vec3 colour, vec2 pixel, float sceneZ, vec3 viewWorld, float wet)
{
    float pores = clamp(wet * 2.0, 0.0, 1.0);
    float film = smoothstep(0.449999988079071044921875, 1.0, wet);
    vec3 darkened = colour * mix(1.0, 0.5, pores);
    if (film <= 0.0)
    {
        return darkened;
    }
    float cosine = clamp(dot(vec3(0.0, 1.0, 0.0), -viewWorld), 0.0, 1.0);
    float fresnel = (0.0199999995529651641845703125 + (0.980000019073486328125 * pow(1.0 - cosine, 5.0))) * film;
    vec3 r = reflect(viewWorld, vec3(0.0, 1.0, 0.0));
    vec2 param = pixel;
    float param_1 = sceneZ;
    vec3 param_2 = r;
    vec3 param_3 = ViewPosition(param, param_1);
    vec3 param_4 = ToView(param_2);
    float param_5 = 0.039999999105930328369140625;
    vec3 param_6;
    float _3784 = TraceReflection(param_3, param_4, param_5, param_6);
    vec3 hit = param_6;
    float hitWeight = _3784;
    vec3 param_7 = r;
    float param_8 = 1.0;
    vec3 reflected = mix(EnvRadiance(param_7, param_8), hit, vec3(hitWeight));
    return mix(darkened, reflected, vec3(fresnel));
}

float Luminance(vec3 c)
{
    return dot(c, vec3(0.2125999927520751953125, 0.715200006961822509765625, 0.072200000286102294921875));
}

vec3 WhitewaterLight(vec3 sunWorld, float sunVisibility, vec3 skyAmbient)
{
    vec3 light = ((_289.SunColor.xyz * ((clamp(sunWorld.y, 0.0, 1.0) * sunVisibility) / 3.1415927410125732421875)) + skyAmbient) * 0.85000002384185791015625;
    vec3 param = light;
    return mix(vec3(Luminance(param)), light, vec3(0.5));
}

float LoadDepth(ivec2 p)
{
    ivec2 param = p;
    vec2 param_1 = vec2(ClampPixel(param)) + vec2(0.5);
    float param_2;
    vec4 param_3;
    SampleFluid(param_1, param_2, param_3);
    float z = param_2;
    vec4 unused = param_3;
    return z;
}

vec3 Tangent(ivec2 base, vec3 p, float z, ivec2 offset, float edge)
{
    ivec2 param = base + offset;
    float zf = LoadDepth(param);
    ivec2 param_1 = base - offset;
    float zb = LoadDepth(param_1);
    bool front = (zf > 0.0) && (abs(zf - z) < edge);
    bool back = (zb > 0.0) && (abs(z - zb) < edge);
    vec2 param_2 = vec2(base + offset) + vec2(0.5);
    float param_3 = zf;
    vec3 _1497 = ViewPosition(param_2, param_3) - p;
    bvec3 _1499 = bvec3(front);
    vec3 df = vec3(_1499.x ? _1497.x : vec3(0.0).x, _1499.y ? _1497.y : vec3(0.0).y, _1499.z ? _1497.z : vec3(0.0).z);
    vec2 param_4 = vec2(base - offset) + vec2(0.5);
    float param_5 = zb;
    vec3 _1514 = p - ViewPosition(param_4, param_5);
    bvec3 _1515 = bvec3(back);
    vec3 db = vec3(_1515.x ? _1514.x : vec3(0.0).x, _1515.y ? _1514.y : vec3(0.0).y, _1515.z ? _1514.z : vec3(0.0).z);
    if (front && back)
    {
        return (df + db) * 0.5;
    }
    bvec3 _1530 = bvec3(front);
    return vec3(_1530.x ? df.x : db.x, _1530.y ? df.y : db.y, _1530.z ? df.z : db.z);
}

vec4 LoadFluidNormalTexel(ivec2 t)
{
    ivec2 c = clamp(t, ivec2(0), ivec2(FluidSize) - ivec2(1));
    return texelFetch(SPIRV_Cross_CombinedFluidNormalSPIRV_Cross_DummySampler, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).xy, ivec3(c.x, int((FluidSize.y - 1u) - uint(c.y)), 0).z);
}

vec4 SampleFluidNormal(vec2 pixel)
{
    vec2 param = pixel;
    float param_1;
    vec4 param_2;
    SampleFluid(param, param_1, param_2);
    float zc = param_1;
    vec4 unusedThickness = param_2;
    if (zc <= 0.0)
    {
        return vec4(0.0);
    }
    float radiusPx = clamp(((max(_289.ShadeParams.y, 0.001000000047497451305389404296875) * Focal()) / zc) * _289.EnvParams.y, 1.0, 48.0);
    vec2 scale = vec2(FluidSize) / vec2(float(_289.OutputWidth), float(_289.OutputHeight));
    float tolerance = max(0.25, 0.02999999932944774627685546875 * zc);
    vec4 sum = vec4(0.0);
    float weightSum = 0.0;
    SPIRV_CROSS_UNROLL
    for (int k = 0; k < 13; k++)
    {
        vec2 offset = vec2(0.0);
        if (k > 0)
        {
            float ring = (k <= 6) ? 0.5 : 1.0;
            float angle = (6.283185482025146484375 * (float((k <= 6) ? k : (k - 6)) / 6.0)) + ((k <= 6) ? 0.0 : 0.52359998226165771484375);
            offset = vec2(cos(angle), sin(angle)) * (ring * radiusPx);
        }
        ivec2 t = ivec2(floor((pixel + offset) * scale));
        ivec2 param_3 = t;
        float d = LoadFluidDepthTexel(param_3);
        if ((d <= 0.0) || (abs(d - zc) > tolerance))
        {
            continue;
        }
        ivec2 param_4 = t;
        vec4 n = LoadFluidNormalTexel(param_4);
        float r2 = dot(offset, offset) / max(radiusPx * radiusPx, 9.9999997473787516355514526367188e-05);
        float w = exp((-2.0) * r2) * n.w;
        sum += (n * w);
        weightSum += w;
    }
    if (weightSum <= 9.9999997473787516355514526367188e-05)
    {
        return vec4(0.0);
    }
    sum /= vec4(weightSum);
    sum.w = min(sum.w, 1.0);
    return sum;
}

ivec2 FluidTexelOf(vec2 pixel)
{
    vec2 scaled = (pixel * vec2(FluidSize)) / vec2(float(_289.OutputWidth), float(_289.OutputHeight));
    return clamp(ivec2(floor(scaled)), ivec2(0), ivec2(FluidSize) - ivec2(1));
}

vec4 LoadAuxTexel(ivec2 t)
{
    uint shift = min(_289.ThicknessShift, 1u);
    uint widthT = ((FluidSize.x + (1u << shift)) - 1u) >> shift;
    uint heightT = ((FluidSize.y + (1u << shift)) - 1u) >> shift;
    ivec2 c = clamp(t >> ivec2(uvec2(shift)), ivec2(0), ivec2(int(widthT), int(heightT)) - ivec2(1));
    uint base = (uint(c.x) + (uint(c.y) * widthT)) * 4u;
    return vec4(float(AuxBits_1._data[base + 0u]) / 65535.0, float(AuxBits_1._data[base + 1u]) / 1024.0, float(AuxBits_1._data[base + 2u]) / 1024.0, float(AuxBits_1._data[base + 3u]) / 1024.0);
}

vec4 LoadAux(vec2 pixel)
{
    vec2 param = pixel;
    ivec2 t = FluidTexelOf(param);
    ivec2 param_1 = t;
    vec4 centre = LoadAuxTexel(param_1);
    float foam = centre.x * 4.0;
    SPIRV_CROSS_UNROLL
    for (int k = 0; k < 4; k++)
    {
        ivec2 _1232 = ivec2((k * 2) - 1, 0);
        ivec2 _1237 = ivec2(0, ((k - 2) * 2) - 1);
        bvec2 _1239 = bvec2(k < 2);
        ivec2 axis = ivec2(_1239.x ? _1232.x : _1237.x, _1239.y ? _1232.y : _1237.y);
        ivec2 diagonal = ivec2(((k & 1) != int(0u)) ? 1 : (-1), ((k & 2) != int(0u)) ? 1 : (-1));
        ivec2 param_2 = t + axis;
        ivec2 param_3 = t + diagonal;
        foam += ((LoadAuxTexel(param_2).x * 2.0) + LoadAuxTexel(param_3).x);
    }
    return vec4(foam / 16.0, centre.yzw);
}

uint Pcg(uint v)
{
    uint state = (v * 747796405u) + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

float Hash01(uint v)
{
    uint param = v;
    return float(Pcg(param) >> 8u) * 5.9604644775390625e-08;
}

vec2 RippleGradient(vec2 xz, float time, float metresPerPixel, float slope, inout float lostVariance)
{
    vec2 gradient = vec2(0.0);
    lostVariance = 0.0;
    float longest = max(_289.RippleParams.y, 0.00999999977648258209228515625);
    float speed = _289.RippleParams.z;
    SPIRV_CROSS_UNROLL
    for (int k = 0; k < 6; k++)
    {
        float wavelength = longest * _1935[k];
        float amplitude = slope * pow(0.7799999713897705078125, float(k));
        float resolve = clamp((wavelength / max(metresPerPixel * 6.0, 9.9999997473787516355514526367188e-06)) - 1.0, 0.0, 1.0);
        uint param = (uint(k) * 7919u) + 17u;
        float angle = 0.60000002384185791015625 + (6.283185482025146484375 * Hash01(param));
        vec2 direction = vec2(cos(angle), sin(angle));
        float waveNumber = 6.283185482025146484375 / wavelength;
        float omega = sqrt(9.81000041961669921875 * waveNumber) * speed;
        uint param_1 = (uint(k) * 104729u) + 3u;
        float phase = ((dot(direction, xz) * waveNumber) + (omega * time)) + (6.283185482025146484375 * Hash01(param_1));
        gradient += (direction * ((amplitude * resolve) * cos(phase)));
        lostVariance += (((0.5 * amplitude) * amplitude) * (1.0 - (resolve * resolve)));
    }
    return gradient;
}

float SurfaceSunVisibility(vec3 surfaceWorld, vec3 sunDown)
{
    float cosine = max(-sunDown.y, 0.20000000298023223876953125);
    float depth = max(surfaceWorld.y - _289.PoolMin.y, 0.0500000007450580596923828125);
    vec3 param = (surfaceWorld + (sunDown * (depth / cosine))) - CameraPosition();
    vec3 v = ToView(param);
    if (v.z <= 0.100000001490116119384765625)
    {
        return 1.0;
    }
    vec3 param_1 = v;
    vec2 px = ProjectToPixel(param_1);
    vec2 param_2 = px;
    if (!OnScreen(param_2))
    {
        return 1.0;
    }
    ivec2 param_3 = ivec2(px);
    if (abs(LinearSceneDepth(param_3) - v.z) > ((0.1500000059604644775390625 * v.z) + 0.100000001490116119384765625))
    {
        return 1.0;
    }
    ivec2 param_4 = ivec2(px);
    ivec2 param_5 = ivec2(px);
    return texelFetch(SPIRV_Cross_CombinedSceneShadowSPIRV_Cross_DummySampler, SceneTexel(param_4).xy, SceneTexel(param_5).z).x;
}

float PoolBoxHit(vec3 o, vec3 d, out vec3 faceNormal)
{
    faceNormal = vec3(0.0, 1.0, 0.0);
    if ((((o.x < _289.PoolMin.x) || (o.x > _289.PoolMax.x)) || (o.z < _289.PoolMin.z)) || (o.z > _289.PoolMax.z))
    {
        return 1000.0;
    }
    float t = 1000.0;
    float candidate = 1000.0;
    if (d.x > 9.9999997473787516355514526367188e-05)
    {
        candidate = (_289.PoolMax.x - o.x) / d.x;
    }
    else
    {
        if (d.x < (-9.9999997473787516355514526367188e-05))
        {
            candidate = (_289.PoolMin.x - o.x) / d.x;
        }
    }
    if (candidate < t)
    {
        t = candidate;
        faceNormal = vec3((d.x > 0.0) ? (-1.0) : 1.0, 0.0, 0.0);
    }
    candidate = 1000.0;
    if (d.z > 9.9999997473787516355514526367188e-05)
    {
        candidate = (_289.PoolMax.z - o.z) / d.z;
    }
    else
    {
        if (d.z < (-9.9999997473787516355514526367188e-05))
        {
            candidate = (_289.PoolMin.z - o.z) / d.z;
        }
    }
    if (candidate < t)
    {
        t = candidate;
        faceNormal = vec3(0.0, 0.0, (d.z > 0.0) ? (-1.0) : 1.0);
    }
    if (d.y < (-9.9999997473787516355514526367188e-05))
    {
        candidate = (_289.PoolMin.y - o.y) / d.y;
        if (candidate < t)
        {
            t = candidate;
            faceNormal = vec3(0.0, 1.0, 0.0);
        }
    }
    return max(t, 0.0);
}

float PoolBoxExit(vec3 o, vec3 d)
{
    vec3 param = o;
    vec3 param_1 = d;
    vec3 param_2;
    float _2709 = PoolBoxHit(param, param_1, param_2);
    vec3 faceNormal = param_2;
    return _2709;
}

bool UnderWater(ivec2 pixel)
{
    vec2 param = vec2(pixel) + vec2(0.5);
    ivec2 t = FluidTexelOf(param);
    ivec2 param_1 = t;
    float water = LoadFluidDepthTexel(param_1);
    ivec2 param_2 = t;
    ivec2 param_3 = pixel;
    return ((water > 0.0) && (LoadFluidThicknessTexel(param_2).w > 0.5)) && (LinearSceneDepth(param_3) >= (water + 0.0500000007450580596923828125));
}

bool SeesPoint(vec3 world, inout vec2 pixel, inout float sceneZ)
{
    pixel = vec2(0.5);
    sceneZ = 1000000000.0;
    vec3 param = world - CameraPosition();
    vec3 v = ToView(param);
    if (v.z <= 0.0500000007450580596923828125)
    {
        return false;
    }
    vec3 param_1 = v;
    vec2 px = ProjectToPixel(param_1);
    vec2 param_2 = px;
    if (!OnScreen(param_2))
    {
        return false;
    }
    pixel = floor(px) + vec2(0.5);
    ivec2 param_3 = ivec2(pixel);
    sceneZ = LinearSceneDepth(param_3);
    return abs(sceneZ - v.z) < ((0.0199999995529651641845703125 * v.z) + 0.02999999932944774627685546875);
}

float FaceRoom(vec3 start, vec3 dir)
{
    return ((dir.y > 0.5) ? (_289.PoolMin.w - start.y) : ((dir.x > 0.5) ? (_289.PoolMax.x - start.x) : ((dir.x < (-0.5)) ? (start.x - _289.PoolMin.x) : ((dir.z > 0.5) ? (_289.PoolMax.z - start.z) : (start.z - _289.PoolMin.z))))) - 0.02999999932944774627685546875;
}

bool WalkFace(vec3 start, vec3 walk, out vec2 pixel, out float sceneZ)
{
    pixel = vec2(0.5);
    sceneZ = 1000000000.0;
    vec3 param = start;
    vec3 param_1 = walk;
    float room = FaceRoom(param, param_1);
    float hidden = 0.0;
    float _step = 0.0599999986588954925537109375;
    vec2 param_3;
    float param_4;
    vec2 param_6;
    float param_7;
    SPIRV_CROSS_LOOP
    for (int k = 0; (k < 40) && (hidden < room); k++)
    {
        float seen = min(hidden + _step, room);
        vec3 param_2 = start + (walk * seen);
        bool _2838 = SeesPoint(param_2, param_3, param_4);
        pixel = param_3;
        sceneZ = param_4;
        if (_2838)
        {
            SPIRV_CROSS_UNROLL
            for (int r = 0; r < 4; r++)
            {
                float mid = 0.5 * (hidden + seen);
                vec3 param_5 = start + (walk * mid);
                bool _2866 = SeesPoint(param_5, param_6, param_7);
                vec2 midPixel = param_6;
                float midZ = param_7;
                if (_2866)
                {
                    seen = mid;
                    pixel = midPixel;
                    sceneZ = midZ;
                }
                else
                {
                    hidden = mid;
                }
            }
            return true;
        }
        hidden = seen;
        _step = min(_step * 1.2000000476837158203125, 0.300000011920928955078125);
    }
    return false;
}

uint SameFaceStandIn(vec3 hitWorld, vec3 faceNormal, inout vec2 pixel, inout float sceneZ)
{
    vec3 param = hitWorld;
    vec2 param_1;
    float param_2;
    bool _2893 = SeesPoint(param, param_1, param_2);
    pixel = param_1;
    sceneZ = param_2;
    if (_2893)
    {
        return 1u;
    }
    vec3 away = hitWorld - CameraPosition();
    vec3 centre = (_289.PoolMin.xyz + _289.PoolMax.xyz) * 0.5;
    vec3 awayX = vec3((away.x >= 0.0) ? 1.0 : (-1.0), 0.0, 0.0);
    vec3 awayZ = vec3(0.0, 0.0, (away.z >= 0.0) ? 1.0 : (-1.0));
    vec3 inX = vec3((centre.x >= hitWorld.x) ? 1.0 : (-1.0), 0.0, 0.0);
    vec3 inZ = vec3(0.0, 0.0, (centre.z >= hitWorld.z) ? 1.0 : (-1.0));
    vec3 walkA;
    vec3 shiftA;
    vec3 walkB;
    vec3 shiftB;
    if (abs(faceNormal.y) > 0.5)
    {
        bool zFirst = abs(away.z) >= abs(away.x);
        bvec3 _2958 = bvec3(zFirst);
        walkA = vec3(_2958.x ? awayZ.x : awayX.x, _2958.y ? awayZ.y : awayX.y, _2958.z ? awayZ.z : awayX.z);
        bvec3 _2964 = bvec3(zFirst);
        shiftA = vec3(_2964.x ? inX.x : inZ.x, _2964.y ? inX.y : inZ.y, _2964.z ? inX.z : inZ.z);
        bvec3 _2970 = bvec3(zFirst);
        walkB = vec3(_2970.x ? awayX.x : awayZ.x, _2970.y ? awayX.y : awayZ.y, _2970.z ? awayX.z : awayZ.z);
        bvec3 _2976 = bvec3(zFirst);
        shiftB = vec3(_2976.x ? inZ.x : inX.x, _2976.y ? inZ.y : inX.y, _2976.z ? inZ.z : inX.z);
    }
    else
    {
        bool xWall = abs(faceNormal.x) > 0.5;
        bvec3 _2987 = bvec3(xWall);
        walkA = vec3(_2987.x ? awayZ.x : awayX.x, _2987.y ? awayZ.y : awayX.y, _2987.z ? awayZ.z : awayX.z);
        shiftA = vec3(0.0, 1.0, 0.0);
        walkB = vec3(0.0, 1.0, 0.0);
        bvec3 _2992 = bvec3(xWall);
        shiftB = vec3(_2992.x ? inZ.x : inX.x, _2992.y ? inZ.y : inX.y, _2992.z ? inZ.z : inX.z);
    }
    vec3 param_3 = hitWorld;
    vec3 param_4 = shiftA;
    float roomA = FaceRoom(param_3, param_4);
    vec3 param_5 = hitWorld;
    vec3 param_6 = shiftB;
    float roomB = FaceRoom(param_5, param_6);
    vec2 param_14;
    float param_15;
    SPIRV_CROSS_LOOP
    for (int attempt = 0; attempt < 11; attempt++)
    {
        if (attempt == 1)
        {
            vec3 param_7 = hitWorld - CameraPosition();
            vec3 v = ToView(param_7);
            if (v.z > 0.0500000007450580596923828125)
            {
                vec3 param_8 = v;
                vec2 px = ProjectToPixel(param_8);
                vec2 param_9 = px;
                ivec2 param_10 = ivec2(px);
                if (OnScreen(param_9) && UnderWater(param_10))
                {
                    pixel = floor(px) + vec2(0.5);
                    ivec2 param_11 = ivec2(pixel);
                    sceneZ = LinearSceneDepth(param_11);
                    if (sceneZ < v.z)
                    {
                        return 2u;
                    }
                }
            }
            continue;
        }
        bool useB = (attempt == 2) || ((attempt >= 3) && ((attempt & 1) == 0));
        float shift = (attempt < 3) ? 0.0 : (0.4000000059604644775390625 * exp2(float((attempt - 3) / 2)));
        if (shift >= (useB ? roomB : roomA))
        {
            continue;
        }
        bvec3 _3094 = bvec3(useB);
        bvec3 _3102 = bvec3(useB);
        vec3 param_12 = hitWorld + (vec3(_3094.x ? shiftB.x : shiftA.x, _3094.y ? shiftB.y : shiftA.y, _3094.z ? shiftB.z : shiftA.z) * shift);
        vec3 param_13 = vec3(_3102.x ? walkB.x : walkA.x, _3102.y ? walkB.y : walkA.y, _3102.z ? walkB.z : walkA.z);
        bool _3108 = WalkFace(param_12, param_13, param_14, param_15);
        pixel = param_14;
        sceneZ = param_15;
        if (_3108)
        {
            return 1u;
        }
    }
    return 0u;
}

RefractionHit MarchRefraction(vec3 origin, vec3 direction, float maxDistance, vec3 originWorld, vec2 startPixel)
{
    RefractionHit hit;
    hit.pixel = startPixel;
    ivec2 param = ivec2(startPixel);
    hit.sceneZ = LinearSceneDepth(param);
    hit._distance = 0.0;
    hit.visible = 0.0;
    hit.world = originWorld;
    vec2 lastGood = startPixel;
    float lastGoodZ = hit.sceneZ;
    float previous = 0.0;
    SPIRV_CROSS_LOOP
    for (int k = 1; k <= 16; k++)
    {
        float s = float(k) / 16.0;
        float t = (maxDistance * s) * sqrt(s);
        vec3 q = origin + (direction * t);
        if (q.z <= 0.0500000007450580596923828125)
        {
            break;
        }
        vec3 param_1 = q;
        vec2 px = ProjectToPixel(param_1);
        vec2 param_2 = px;
        if (!OnScreen(param_2))
        {
            break;
        }
        ivec2 param_3 = ivec2(px);
        float sceneZ = LinearSceneDepth(param_3);
        if (q.z >= sceneZ)
        {
            ivec2 param_4 = ivec2(px);
            if (!UnderWater(param_4))
            {
                break;
            }
            float lo = previous;
            float hi = t;
            SPIRV_CROSS_UNROLL
            for (int r = 0; r < 5; r++)
            {
                float mid = 0.5 * (lo + hi);
                vec3 m = origin + (direction * mid);
                vec3 param_5 = m;
                ivec2 param_6 = ivec2(ProjectToPixel(param_5));
                if (m.z >= LinearSceneDepth(param_6))
                {
                    hi = mid;
                }
                else
                {
                    lo = mid;
                }
            }
            vec3 param_7 = origin + (direction * hi);
            hit.pixel = clamp(ProjectToPixel(param_7), vec2(0.5), vec2(float(_289.OutputWidth), float(_289.OutputHeight)) - vec2(0.5));
            ivec2 param_8 = ivec2(hit.pixel);
            hit.sceneZ = LinearSceneDepth(param_8);
            hit._distance = hi;
            hit.visible = 1.0;
            vec2 param_9 = hit.pixel;
            float param_10 = hit.sceneZ;
            vec3 param_11 = ViewPosition(param_9, param_10);
            hit.world = CameraPosition() + ToWorld(param_11);
            return hit;
        }
        ivec2 param_12 = ivec2(px - vec2(0.5));
        ivec2 param_13 = ivec2(px + vec2(0.5));
        if (UnderWater(param_12) && UnderWater(param_13))
        {
            lastGood = px;
            lastGoodZ = sceneZ;
        }
        previous = t;
    }
    vec3 param_14 = direction;
    vec3 directionWorld = ToWorld(param_14);
    vec3 param_15 = originWorld;
    vec3 param_16 = directionWorld;
    vec3 param_17;
    float _3309 = PoolBoxHit(param_15, param_16, param_17);
    vec3 faceNormal = param_17;
    float boxDistance = _3309;
    if (boxDistance < 100.0)
    {
        vec3 boxHit = originWorld + (directionWorld * boxDistance);
        vec3 param_18 = boxHit;
        vec3 param_19 = faceNormal;
        vec2 param_20;
        float param_21;
        uint _3331 = SameFaceStandIn(param_18, param_19, param_20, param_21);
        vec2 standInPixel = param_20;
        float standInZ = param_21;
        uint standIn = _3331;
        if (standIn != 0u)
        {
            hit.pixel = standInPixel;
            hit.sceneZ = standInZ;
            vec2 param_22 = standInPixel;
            float param_23 = standInZ;
            vec3 param_24 = ViewPosition(param_22, param_23);
            vec3 _3353 = CameraPosition() + ToWorld(param_24);
            bvec3 _3354 = bvec3(standIn == 1u);
            hit.world = vec3(_3354.x ? boxHit.x : _3353.x, _3354.y ? boxHit.y : _3353.y, _3354.z ? boxHit.z : _3353.z);
            hit._distance = (standIn == 1u) ? boxDistance : length(hit.world - originWorld);
            hit.visible = 1.0;
            return hit;
        }
    }
    hit.pixel = lastGood;
    hit.sceneZ = lastGoodZ;
    hit._distance = min(boxDistance, maxDistance);
    hit.world = originWorld + (directionWorld * hit._distance);
    return hit;
}

float CausticPattern(vec2 xz, float time)
{
    float scale = 6.283185482025146484375 / max(_289.CausticParams.y, 0.0500000007450580596923828125);
    float speed = _289.CausticParams.z;
    vec2 p = xz * scale;
    vec2 warp = vec2(sin((p.y * 0.730000019073486328125) + ((time * 0.89999997615814208984375) * speed)), sin((p.x * 0.61000001430511474609375) - ((time * 1.10000002384185791015625) * speed)));
    p += (warp * 0.89999997615814208984375);
    float a = 1.0 - abs(sin(p.x + ((time * 0.60000002384185791015625) * speed)) * sin((p.y * 1.12999999523162841796875) - ((time * 0.4000000059604644775390625) * speed)));
    float b = 1.0 - abs(sin(((p.x + p.y) * 0.709999978542327880859375) - ((time * 0.5) * speed)) * sin(((p.x - p.y) * 0.829999983310699462890625) + ((time * 0.699999988079071044921875) * speed)));
    return pow(clamp(a * b, 0.0, 1.0), 6.0);
}

float CausticFocus(vec2 xz)
{
    uint sw = _289.GridParams.z;
    uint sd = _289.GridParams.w;
    if ((sw < 2u) || (sd < 2u))
    {
        return 1.0;
    }
    vec2 g = ((xz - _289.PoolMin.xz) / max(_289.PoolMax.xz - _289.PoolMin.xz, vec2(0.001000000047497451305389404296875))) * vec2(float(sw - 1u), float(sd - 1u));
    vec2 c = clamp(g, vec2(0.0), vec2(float(sw - 1u), float(sd - 1u)) - vec2(0.001000000047497451305389404296875));
    uvec2 t = uvec2(c);
    vec2 f = c - vec2(t);
    uint i = t.x + (t.y * sw);
    float a = mix(CausticField_1._data[i], CausticField_1._data[i + 1u], f.x);
    float b = mix(CausticField_1._data[i + sw], CausticField_1._data[(i + sw) + 1u], f.x);
    return mix(a, b, f.y);
}

vec3 SubmergedRadiance(RefractionHit hit, float surfaceY, vec3 sunWorld, vec3 sunDown, float time, out vec3 lightInfo)
{
    vec2 param = hit.pixel;
    vec3 colour = SampleScene(param);
    lightInfo = vec3(0.0, 1.0, 0.5);
    if ((hit.visible < 0.5) || (hit.sceneZ > 100000000.0))
    {
        return colour;
    }
    ivec2 hp = ivec2(hit.pixel);
    vec3 floorWorld = hit.world;
    float depth = surfaceY - floorWorld.y;
    if (depth <= 0.00999999977648258209228515625)
    {
        return colour;
    }
    ivec2 param_1 = hp;
    ivec2 param_2 = hp;
    vec3 albedo = texelFetch(SPIRV_Cross_CombinedSceneAlbedoSPIRV_Cross_DummySampler, SceneTexel(param_1).xy, SceneTexel(param_2).z).xyz;
    ivec2 param_3 = hp;
    vec3 n = SceneNormalWorld(param_3);
    ivec2 param_4 = hp;
    ivec2 param_5 = hp;
    float shadow = texelFetch(SPIRV_Cross_CombinedSceneShadowSPIRV_Cross_DummySampler, SceneTexel(param_4).xy, SceneTexel(param_5).z).x;
    vec3 direct = (albedo * (((clamp(dot(n, sunWorld), 0.0, 1.0) * shadow) * 0.959999978542327880859375) / 3.1415927410125732421875)) * _289.SunColor.xyz;
    vec3 param_6 = direct;
    vec3 param_7 = colour;
    float directFraction = clamp(Luminance(param_6) / max(Luminance(param_7), 9.9999997473787516355514526367188e-05), 0.0, 1.0);
    float cosine = max(-sunDown.y, 0.20000000298023223876953125);
    vec3 sunTransmit = mix(vec3(1.0), exp(((-_289.FluidTint.xyz) * depth) / vec3(cosine)), vec3(_289.LightParams.x));
    vec3 ambientTransmit = mix(vec3(1.0), exp(((-_289.FluidTint.xyz) * depth) * 1.2000000476837158203125), vec3(_289.LightParams.x));
    float caustic = 1.0;
    if ((_289.CausticParams.x > 0.0) && (directFraction > 0.0))
    {
        vec2 entry = floorWorld.xz - ((sunDown.xz / vec2(cosine)) * depth);
        float fade = exp((-depth) / max(_289.CausticParams.w, 0.0500000007450580596923828125)) * smoothstep(0.0199999995529651641845703125, 0.1500000059604644775390625, depth);
        vec2 param_8 = entry;
        float param_9 = time;
        float web = max(1.0 + ((_289.CausticParams.x * fade) * ((CausticPattern(param_8, param_9) * 2.400000095367431640625) - 0.300000011920928955078125)), 0.0);
        vec2 param_10 = entry;
        caustic = min(web * pow(max(CausticFocus(param_10), 0.0500000007450580596923828125), _289.LightParams.y), 2.5);
    }
    vec3 param_11 = sunTransmit;
    lightInfo = vec3(directFraction, Luminance(param_11), 0.5 * caustic);
    return colour * ((ambientTransmit * (1.0 - directFraction)) + ((sunTransmit * directFraction) * caustic));
}

float PhaseRelative(float cosine, float g)
{
    float g2 = g * g;
    return (1.0 - g2) / pow(max((1.0 + g2) - ((2.0 * g) * cosine), 9.9999997473787516355514526367188e-05), 1.5);
}

vec3 InScatter(vec3 viewWorld, vec3 sunWorld, vec3 sunDown, float sunVisibility, vec3 skyAmbient)
{
    float param = dot(sunDown, -viewWorld);
    float param_1 = _289.ScatterParams.z;
    float phase = PhaseRelative(param, param_1);
    vec3 light = (skyAmbient * _289.ScatterParams.y) + (_289.SunColor.xyz * ((((_289.ScatterParams.x * 0.25) * phase) * clamp(sunWorld.y, 0.0, 1.0)) * sunVisibility));
    return _289.FluidColor.xyz * light;
}

vec3 PoolSurfaceBehind(vec3 pointWorld, vec3 directionWorld, vec3 sunWorld, vec3 sunDown, float time, vec3 skyAmbient)
{
    float _distance = length(pointWorld - CameraPosition());
    vec2 param = pointWorld.xz;
    float param_1 = time;
    float param_2 = _distance / Focal();
    float param_3 = _289.RippleParams.x * _289.RippleFlow.y;
    float param_4;
    vec2 _3826 = RippleGradient(param, param_1, param_2, param_3, param_4);
    float lost = param_4;
    vec2 g = _3826;
    vec3 n = normalize(vec3(-g.x, 1.0, -g.y));
    vec3 param_5 = pointWorld - CameraPosition();
    vec3 pView = ToView(param_5);
    vec3 rWorld = reflect(directionWorld, n);
    vec3 param_6 = rWorld;
    vec3 param_7 = pView;
    vec3 param_8 = ToView(param_6);
    float param_9 = 0.0199999995529651641845703125;
    vec3 param_10;
    float _3857 = TraceReflection(param_7, param_8, param_9, param_10);
    vec3 hitColour = param_10;
    float hitWeight = _3857;
    vec3 param_11 = rWorld;
    float param_12 = 0.0;
    vec3 reflected = mix(EnvRadiance(param_11, param_12), hitColour, vec3(hitWeight));
    vec3 tWorld = refract(directionWorld, n, 0.75187969207763671875);
    if (dot(tWorld, tWorld) < 9.9999999747524270787835121154785e-07)
    {
        tWorld = directionWorld;
    }
    vec3 param_13 = tWorld;
    vec3 param_14 = pView;
    vec3 param_15 = pView;
    vec3 param_16 = ToView(param_13);
    float param_17 = 4.0;
    vec3 param_18 = pointWorld;
    vec2 param_19 = ProjectToPixel(param_14);
    RefractionHit hit = MarchRefraction(param_15, param_16, param_17, param_18, param_19);
    RefractionHit param_20 = hit;
    float param_21 = pointWorld.y;
    vec3 param_22 = sunWorld;
    vec3 param_23 = sunDown;
    float param_24 = time;
    vec3 param_25;
    vec3 _3910 = SubmergedRadiance(param_20, param_21, param_22, param_23, param_24, param_25);
    vec3 lightInfo = param_25;
    vec3 below = _3910;
    vec3 transmit = exp((-_289.FluidTint.xyz) * max(hit._distance, 0.0500000007450580596923828125));
    vec3 param_26 = directionWorld;
    vec3 param_27 = sunWorld;
    vec3 param_28 = sunDown;
    float param_29 = 1.0;
    vec3 param_30 = skyAmbient;
    vec3 refracted = (below * transmit) + (InScatter(param_26, param_27, param_28, param_29, param_30) * (vec3(1.0) - transmit));
    float fresnel = 0.0199999995529651641845703125 + (0.980000019073486328125 * pow(1.0 - clamp(dot(n, -directionWorld), 0.0, 1.0), max(_289.FresnelPower, 1.0)));
    return mix(refracted, reflected, vec3(fresnel));
}

float FoamCells(vec2 p, float time)
{
    vec2 cell = floor(p);
    vec2 f = p - cell;
    float d1 = 8.0;
    float d2 = 8.0;
    SPIRV_CROSS_UNROLL
    for (int y = -1; y <= 1; y++)
    {
        SPIRV_CROSS_UNROLL
        for (int x = -1; x <= 1; x++)
        {
            vec2 o = vec2(float(x), float(y));
            ivec2 c = ivec2(cell + o);
            uint param = ((uint(c.x + 4096) * 1973u) + (uint(c.y + 4096) * 9277u)) + 1u;
            uint h = Pcg(param);
            vec2 r = vec2(float(h & 65535u), float(h >> 16u)) / vec2(65535.0);
            vec2 jitter = vec2(0.5) + (sin(vec2(time * 0.5) + (r * 6.283185482025146484375)) * 0.4199999868869781494140625);
            float d = length((o + jitter) - f);
            if (d < d1)
            {
                d2 = d1;
                d1 = d;
            }
            else
            {
                if (d < d2)
                {
                    d2 = d;
                }
            }
        }
    }
    return 1.0 - smoothstep(0.0, 0.20000000298023223876953125, d2 - d1);
}

float FoamLace(vec2 xz, float time, float cellPixels)
{
    vec2 p = xz / vec2(max(_289.FoamParams.y, 0.0199999995529651641845703125));
    vec2 param = p;
    float param_1 = time;
    vec2 param_2 = (p * 2.2999999523162841796875) + vec2(7.099999904632568359375);
    float param_3 = time * 1.2999999523162841796875;
    float lace = max(FoamCells(param, param_1), 0.699999988079071044921875 * FoamCells(param_2, param_3));
    return mix(0.4000000059604644775390625, lace, clamp((cellPixels - 2.0) / 4.0, 0.0, 1.0));
}

void _CS(uvec3 id)
{
    bool shade = _289.Mode != 0u;
    bool inRange = (id.x < _289.OutputWidth) && (id.y < _289.OutputHeight);
    bool xFirst = (id.x & 7u) == 0u;
    bool computeSky = (shade && inRange) && (xFirst ? ((id.y & 7u) == 0u) : (((id.x + 1u) & 7u) == 0u));
    bool param = computeSky;
    vec3 param_1;
    ComputeSkyIrradiance(param, param_1);
    vec3 skyAmbient = param_1;
    if (!inRange)
    {
        return;
    }
    if (_289.Mode == 0u)
    {
        return;
    }
    uvec2 sizeQueryTemp = uvec2(textureSize(SPIRV_Cross_CombinedSurfaceDepthSPIRV_Cross_DummySampler, 0));
    FluidSize.x = sizeQueryTemp.x;
    FluidSize.y = sizeQueryTemp.y;
    uvec2 sizeQueryTemp_1 = uvec2(textureSize(SPIRV_Cross_CombinedEnvironmentMapSPIRV_Cross_DummySampler, int(0u)));
    uint envWidth = sizeQueryTemp_1.x;
    uint envHeight = sizeQueryTemp_1.y;
    uint envLevels = uint(textureQueryLevels(SPIRV_Cross_CombinedEnvironmentMapSPIRV_Cross_DummySampler));
    EnvMaxMip = float(max(envLevels, 1u) - 1u);
    uvec2 imagePixel = uvec2(id.x, (_289.OutputHeight - 1u) - id.y);
    ivec2 base = ivec2(id.xy);
    vec2 pixelCentre = vec2(id.xy) + vec2(0.5);
    float particleRadius = max(_289.ShadeParams.y, 0.001000000047497451305389404296875);
    float time = _289.ShadeParams.z;
    uint wwBase = (id.x + (id.y * _289.OutputWidth)) * 4u;
    float sprayCover = float(WhitewaterBits_1._data[wwBase + 0u]) / 4096.0;
    float foamCover = float(WhitewaterBits_1._data[wwBase + 1u]) / 4096.0;
    float bubbleCover = float(WhitewaterBits_1._data[wwBase + 2u]) / 4096.0;
    float sparkle = float(WhitewaterBits_1._data[wwBase + 3u]) / 65535.0;
    if (sprayCover > 0.0)
    {
        WhitewaterBits_1._data[wwBase + 0u] = 0u;
    }
    if (foamCover > 0.0)
    {
        WhitewaterBits_1._data[wwBase + 1u] = 0u;
    }
    if (bubbleCover > 0.0)
    {
        WhitewaterBits_1._data[wwBase + 2u] = 0u;
    }
    if (sparkle > 0.0)
    {
        WhitewaterBits_1._data[wwBase + 3u] = 0u;
    }
    vec3 param_2 = normalize(_289.SunDirection.xyz);
    vec3 sunWorld = normalize(ToWorld(param_2));
    vec3 sunDown = refract(-sunWorld, vec3(0.0, 1.0, 0.0), 0.75187969207763671875);
    if ((dot(sunDown, sunDown) < 9.9999999747524270787835121154785e-07) || (sunWorld.y <= 0.0))
    {
        sunDown = vec3(0.0, -1.0, 0.0);
    }
    float sprayAlpha = clamp(1.0 - exp((-2.5) * sprayCover), 0.0, 1.0) * clamp(_289.FoamParams.w, 0.0, 1.0);
    vec2 param_3 = pixelCentre;
    float param_4;
    vec4 param_5;
    SampleFluid(param_3, param_4, param_5);
    float z = param_4;
    vec4 thicknessData = param_5;
    ivec2 param_6 = base;
    float sceneZ = LinearSceneDepth(param_6);
    bool hasWater = ((z > 0.0) && (thicknessData.w > 0.001000000047497451305389404296875)) && (z < (sceneZ - 0.00200000009499490261077880859375));
    if (!hasWater)
    {
        float wet = 0.0;
        vec2 param_7 = pixelCentre;
        vec3 colour = SampleScene(param_7);
        if ((sceneZ < 100000000.0) && (_289.WetParams.w > 0.0))
        {
            vec2 param_8 = pixelCentre;
            float param_9 = sceneZ;
            vec3 param_10 = ViewPosition(param_8, param_9);
            vec3 world = CameraPosition() + ToWorld(param_10);
            ivec2 param_11 = base;
            vec3 n = SceneNormalWorld(param_11);
            if ((n.y > 0.60000002384185791015625) && (world.y > (_289.PoolMin.y + 0.20000000298023223876953125)))
            {
                vec2 param_12 = world.xz;
                wet = clamp(((WetnessAt(param_12) * _289.WetParams.w) - 0.00999999977648258209228515625) / 0.9900000095367431640625, 0.0, 1.0);
                if (wet > 0.001000000047497451305389404296875)
                {
                    vec3 param_13 = colour;
                    vec2 param_14 = pixelCentre;
                    float param_15 = sceneZ;
                    vec3 param_16 = normalize(world - CameraPosition());
                    float param_17 = wet;
                    colour = WetSurface(param_13, param_14, param_15, param_16, param_17);
                }
            }
        }
        if (_289.DebugView == 9u)
        {
            vec4 storeTemp = vec4(wet, wet, wet, 1.0);
            imageStore(OutputTexture, ivec2(imagePixel), storeTemp);
            return;
        }
        if ((wet <= 0.001000000047497451305389404296875) && (sprayAlpha <= 0.001000000047497451305389404296875))
        {
            if (_289.ShadeParams.x > 0.5)
            {
                vec4 storeTemp_1 = vec4(0.0);
                imageStore(OutputTexture, ivec2(imagePixel), storeTemp_1);
            }
            return;
        }
        vec3 param_18 = sunWorld;
        float param_19 = 1.0;
        vec3 param_20 = skyAmbient;
        vec3 spray = WhitewaterLight(param_18, param_19, param_20);
        if (wet > 0.001000000047497451305389404296875)
        {
            vec4 storeTemp_2 = vec4(mix(colour, spray, vec3(sprayAlpha)), 1.0);
            imageStore(OutputTexture, ivec2(imagePixel), storeTemp_2);
        }
        else
        {
            vec4 storeTemp_3 = vec4(spray, sprayAlpha);
            imageStore(OutputTexture, ivec2(imagePixel), storeTemp_3);
        }
        return;
    }
    vec2 param_21 = pixelCentre;
    float param_22 = z;
    vec3 p = ViewPosition(param_21, param_22);
    vec3 view = normalize(p);
    vec3 toCamera = -view;
    float texelPixels = max(float(_289.OutputHeight) / float(max(FluidSize.y, 1u)), 1.0);
    int stencil = clamp(int((_289.NormalStep * texelPixels) + 0.5), 1, 16);
    float edge = (2.0 * particleRadius) * max(_289.NormalStep, 1.0);
    ivec2 param_23 = base;
    vec3 param_24 = p;
    float param_25 = z;
    ivec2 param_26 = ivec2(stencil, 0);
    float param_27 = edge;
    vec3 tangentX = Tangent(param_23, param_24, param_25, param_26, param_27);
    ivec2 param_28 = base;
    vec3 param_29 = p;
    float param_30 = z;
    ivec2 param_31 = ivec2(0, stencil);
    float param_32 = edge;
    vec3 tangentY = Tangent(param_28, param_29, param_30, param_31, param_32);
    vec3 _4409 = tangentX;
    vec2 _4411 = _4409.xy * max(_289.NormalScale, 0.0);
    tangentX.x = _4411.x;
    tangentX.y = _4411.y;
    vec3 _4419 = tangentY;
    vec2 _4421 = _4419.xy * max(_289.NormalScale, 0.0);
    tangentY.x = _4421.x;
    tangentY.y = _4421.y;
    if (length(tangentX) < 9.9999999747524270787835121154785e-07)
    {
        tangentX = vec3(1.0, 0.0, 0.0);
    }
    if (length(tangentY) < 9.9999999747524270787835121154785e-07)
    {
        tangentY = vec3(0.0, -1.0, 0.0);
    }
    vec3 macroNormal = normalize(cross(tangentX, tangentY));
    if (dot(macroNormal, toCamera) < 0.0)
    {
        macroNormal = -macroNormal;
    }
    if (_289.Mode == 2u)
    {
        vec2 param_33 = pixelCentre;
        vec4 surfel = SampleFluidNormal(param_33);
        float len = length(surfel.xyz);
        if (len > 0.001000000047497451305389404296875)
        {
            vec3 n_1 = surfel.xyz / vec3(len);
            if (dot(n_1, toCamera) < 0.0)
            {
                n_1 = -n_1;
            }
            macroNormal = normalize(mix(macroNormal, n_1, vec3(clamp(surfel.w * 4.0, 0.0, 1.0))));
        }
    }
    float chordRaw = max(thicknessData.x, 9.9999997473787516355514526367188e-05);
    vec2 param_34 = pixelCentre;
    vec4 aux = LoadAux(param_34);
    float foamFluid = aux.x;
    float aeration = clamp(aux.y / chordRaw, 0.0, 1.0);
    float agitation = clamp(aux.z / chordRaw, 0.0, 1.0);
    float sprayFluid = clamp(aux.w / chordRaw, 0.0, 1.0);
    vec3 param_35 = view;
    vec3 viewWorld = ToWorld(param_35);
    vec3 param_36 = p;
    vec3 surfaceWorld = CameraPosition() + ToWorld(param_36);
    vec3 param_37 = macroNormal;
    vec3 macroWorld = ToWorld(param_37);
    float metresPerPixel = (z / Focal()) / max(abs(dot(macroNormal, toCamera)), 0.07999999821186065673828125);
    float rippleWeight = smoothstep(0.75, 0.949999988079071044921875, macroWorld.y) * clamp(1.0 - (length(p) / max(_289.RippleParams.w, 0.00999999977648258209228515625)), 0.0, 1.0);
    float slope = (_289.RippleParams.x * mix(_289.RippleFlow.y, 1.0 + _289.RippleFlow.x, agitation)) * rippleWeight;
    vec3 normal = macroNormal;
    float lostVariance = 0.0;
    if (slope > 0.0)
    {
        vec2 param_38 = surfaceWorld.xz;
        float param_39 = time;
        float param_40 = metresPerPixel;
        float param_41 = slope;
        float param_42;
        vec2 _4590 = RippleGradient(param_38, param_39, param_40, param_41, param_42);
        lostVariance = param_42;
        vec2 g = _4590;
        vec3 param_43 = normalize(macroWorld + vec3(-g.x, 0.0, -g.y));
        normal = normalize(ToView(param_43));
        if (dot(normal, toCamera) < 0.0199999995529651641845703125)
        {
            normal = macroNormal;
        }
    }
    lostVariance *= _289.RippleFlow.z;
    if (_289.DebugView == 1u)
    {
        vec4 storeTemp_4 = vec4((normal * 0.5) + vec3(0.5), 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_4);
        return;
    }
    if (_289.DebugView == 2u)
    {
        vec4 storeTemp_5 = vec4(vec3(clamp(z / 12.0, 0.0, 1.0)), 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_5);
        return;
    }
    float gap = (sceneZ < 100000000.0) ? (max(sceneZ - z, 0.0) / max(view.z, 0.0500000007450580596923828125)) : 10000.0;
    float chord = chordRaw * max(_289.ThicknessScale, 0.0);
    float filled = smoothstep(0.449999988079071044921875, 0.800000011920928955078125, chord / max(gap, 0.001000000047497451305389404296875));
    vec3 param_44 = surfaceWorld;
    vec3 param_45 = sunDown;
    float sunVisibility = SurfaceSunVisibility(param_44, param_45);
    vec3 transmitted = refract(view, normal, 0.75187969207763671875);
    if (dot(transmitted, transmitted) < 9.9999999747524270787835121154785e-07)
    {
        transmitted = view;
    }
    float bend = clamp(_289.Refraction, 0.0, 1.0) * mix(0.300000011920928955078125, 1.0, filled);
    vec3 bent = normalize(mix(view, transmitted, vec3(bend)));
    vec3 param_46 = bent;
    vec3 param_47 = surfaceWorld;
    vec3 param_48 = ToWorld(param_46);
    float boxExit = PoolBoxExit(param_47, param_48);
    float marchLength = clamp(max((gap * 1.2000000476837158203125) + 0.20000000298023223876953125, (boxExit < 100.0) ? ((boxExit * 1.10000002384185791015625) + 0.100000001490116119384765625) : 0.0), 0.300000011920928955078125, max(_289.MaxTravel, 0.300000011920928955078125) * 2.0);
    vec3 param_49 = p;
    vec3 param_50 = bent;
    float param_51 = marchLength;
    vec3 param_52 = surfaceWorld;
    vec2 param_53 = pixelCentre;
    RefractionHit hit = MarchRefraction(param_49, param_50, param_51, param_52, param_53);
    RefractionHit param_54 = hit;
    float param_55 = surfaceWorld.y;
    vec3 param_56 = sunWorld;
    vec3 param_57 = sunDown;
    float param_58 = time;
    vec3 param_59;
    vec3 _4762 = SubmergedRadiance(param_54, param_55, param_56, param_57, param_58, param_59);
    vec3 lightInfo = param_59;
    vec3 background = _4762;
    float waterPath = mix(chord, max(hit._distance, chord), filled);
    if (filled < 0.5)
    {
        vec3 param_60 = bent;
        vec3 bentWorld = ToWorld(param_60);
        if (bentWorld.y < (-0.0199999995529651641845703125))
        {
            float tPlane = (_289.PoolMin.w - surfaceWorld.y) / bentWorld.y;
            vec3 planePoint = surfaceWorld + (bentWorld * tPlane);
            bool overPool = (((planePoint.x > _289.PoolMin.x) && (planePoint.x < _289.PoolMax.x)) && (planePoint.z > _289.PoolMin.z)) && (planePoint.z < _289.PoolMax.z);
            if (((tPlane > chord) && overPool) && ((hit.visible < 0.5) || (tPlane < hit._distance)))
            {
                vec3 param_61 = planePoint;
                vec3 param_62 = bentWorld;
                vec3 param_63 = sunWorld;
                vec3 param_64 = sunDown;
                float param_65 = time;
                vec3 param_66 = skyAmbient;
                background = mix(background, PoolSurfaceBehind(param_61, param_62, param_63, param_64, param_65, param_66), vec3(clamp(1.0 - (2.0 * filled), 0.0, 1.0)));
            }
        }
    }
    float air = clamp((aeration * _289.ScatterParams.w) + ((bubbleCover * _289.FoamParams.z) * 0.300000011920928955078125), 0.0, 1.0);
    vec3 transmittance = exp(max(_289.FluidTint.xyz, vec3(0.0)) * (-waterPath)) * (1.0 - (0.85000002384185791015625 * air));
    vec3 param_67 = sunWorld;
    float param_68 = sunVisibility;
    vec3 param_69 = skyAmbient;
    vec3 whitewaterLight = WhitewaterLight(param_67, param_68, param_69);
    vec3 param_70 = viewWorld;
    vec3 param_71 = sunWorld;
    vec3 param_72 = sunDown;
    float param_73 = sunVisibility;
    vec3 param_74 = skyAmbient;
    vec3 inscatter = mix(InScatter(param_70, param_71, param_72, param_73, param_74), whitewaterLight * 0.800000011920928955078125, vec3(air));
    vec3 refracted = (background * transmittance) + ((vec3(1.0) - transmittance) * inscatter);
    refracted += (whitewaterLight * (((sparkle * 1.5) + (bubbleCover * 0.1500000059604644775390625)) * clamp(_289.FoamParams.z, 0.0, 1.0)));
    if (_289.DebugView == 3u)
    {
        vec4 storeTemp_6 = vec4(vec3(clamp(waterPath / 4.0, 0.0, 1.0)), 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_6);
        return;
    }
    if (_289.DebugView == 4u)
    {
        vec4 storeTemp_7 = vec4(vec3(thicknessData.w), 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_7);
        return;
    }
    if (_289.DebugView == 6u)
    {
        vec4 storeTemp_8 = vec4(refracted, 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_8);
        return;
    }
    if (_289.DebugView == 7u)
    {
        vec4 storeTemp_9 = vec4(clamp(foamFluid + foamCover, 0.0, 1.0), air, clamp(sprayFluid + sprayCover, 0.0, 1.0), 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_9);
        return;
    }
    if (_289.DebugView == 8u)
    {
        vec4 storeTemp_10 = vec4(lightInfo, 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_10);
        return;
    }
    float coneTan = 0.014999999664723873138427734375 + (2.0 * sqrt(lostVariance));
    vec3 reflectedView = reflect(view, normal);
    vec3 param_75 = reflectedView;
    vec3 reflectedWorld = ToWorld(param_75);
    vec3 fresnelNormal = normalize(macroNormal + normal);
    float cosine = clamp(dot(fresnelNormal, toCamera), 0.0, 1.0);
    float fresnel = 0.0199999995529651641845703125 + (0.980000019073486328125 * pow(1.0 - cosine, max(_289.FresnelPower, 1.0)));
    float ssrWeight = smoothstep(0.02999999932944774627685546875, 0.0599999986588954925537109375, fresnel);
    vec3 hitColor = vec3(0.0);
    float hitWeight = 0.0;
    if (ssrWeight > 0.0)
    {
        vec3 param_76 = p;
        vec3 param_77 = reflectedView;
        float param_78 = coneTan;
        vec3 param_79;
        float _5067 = TraceReflection(param_76, param_77, param_78, param_79);
        hitColor = param_79;
        hitWeight = _5067;
    }
    float envMip = clamp(log2(max(coneTan * 256.0, 1.0)), 0.0, EnvMaxMip);
    vec3 param_80 = reflectedWorld;
    float param_81 = envMip;
    vec3 reflected = mix(EnvRadiance(param_80, param_81), hitColor, vec3(hitWeight * ssrWeight));
    if (_289.DebugView == 5u)
    {
        vec4 storeTemp_11 = vec4(reflected, 1.0);
        imageStore(OutputTexture, ivec2(imagePixel), storeTemp_11);
        return;
    }
    vec3 color = mix(refracted, reflected, vec3(clamp(fresnel, 0.0, 1.0)));
    vec3 sun = normalize(_289.SunDirection.xyz);
    vec3 halfVector = normalize(sun + toCamera);
    float baseExponent = max(_289.ShadeParams.w, 8.0);
    float roughness2 = (2.0 / (baseExponent + 2.0)) + (2.0 * lostVariance);
    float exponent = max((2.0 / roughness2) - 2.0, 4.0);
    float glint = (pow(clamp(dot(normal, halfVector), 0.0, 1.0), exponent) * (exponent + 8.0)) / 25.1327419281005859375;
    color += (((((_289.SunColor.xyz * glint) * _289.Specular) * fresnel) * sunVisibility) * clamp(dot(normal, sun) * 4.0, 0.0, 1.0));
    float thin = ((1.0 - filled) * exp((-chord) * 1.5)) * (1.0 - exp((-chord) * 6.0));
    float param_82 = dot(sunWorld, viewWorld);
    float param_83 = 0.60000002384185791015625;
    float forward = PhaseRelative(param_82, param_83);
    color += ((_289.SunColor.xyz * _289.FluidColor.xyz) * (((((_289.LightParams.w * 0.60000002384185791015625) * thin) * forward) * sunVisibility) * (1.0 - fresnel)));
    float contact = ((1.0 - smoothstep(0.0040000001899898052215576171875, 0.0350000001490116119384765625, gap)) * filled) * _289.LightParams.z;
    color = mix(color, (color * 1.25) + (skyAmbient * 0.07999999821186065673828125), vec3(clamp(contact, 0.0, 1.0)));
    float foamCoverage = clamp(1.0 - exp(-((foamFluid * 1.2000000476837158203125) + (foamCover * 1.5))), 0.0, 1.0);
    if ((foamCoverage > 0.0199999995529651641845703125) && (_289.FoamParams.x > 0.0))
    {
        float cellPixels = (_289.FoamParams.y * Focal()) / max(z, 0.100000001490116119384765625);
        vec2 param_84 = surfaceWorld.xz;
        float param_85 = time;
        float param_86 = cellPixels;
        float lace = FoamLace(param_84, param_85, param_86);
        float foamMask = clamp(foamCoverage * (0.550000011920928955078125 + (0.89999997615814208984375 * (lace - 0.4000000059604644775390625))), 0.0, 1.0) * clamp(_289.FoamParams.x, 0.0, 1.0);
        color = mix(color, whitewaterLight * mix(0.85000002384185791015625, 1.0, lace), vec3(foamMask));
    }
    float spray_1 = smoothstep(0.1500000059604644775390625, 0.60000002384185791015625, sprayFluid) * clamp(_289.Foam * 1.60000002384185791015625, 0.0, 1.0);
    color = mix(color, whitewaterLight, vec3(spray_1 * 0.89999997615814208984375));
    color = mix(color, whitewaterLight, vec3(sprayAlpha));
    float alpha = clamp(thicknessData.w, 0.0, 1.0) * (1.0 - (0.3499999940395355224609375 * spray_1));
    vec4 storeTemp_12 = vec4(color, max(alpha, sprayAlpha));
    imageStore(OutputTexture, ivec2(imagePixel), storeTemp_12);
}

void main()
{
    uvec3 id = gl_GlobalInvocationID;
    uvec3 param = id;
    _CS(param);
}

