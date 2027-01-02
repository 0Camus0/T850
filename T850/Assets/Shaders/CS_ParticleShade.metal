#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct ParticleShadeConstants {
    uint OutputWidth;
    uint OutputHeight;
    uint Mode;               // 0 splat, 1 screen space, 2 screen space with surfel normals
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
    float4 FluidTint;
    float4 SunDirection;
    float4 SunColor;
    float4 CameraRight;
    float4 CameraUp;
    float4 CameraForward;
    float4 ReflectionColor;
    float4 ShadeParams;
    float4 FluidColor;
    float4 SkyHorizon;
    float4 RippleParams;
    float4 CausticParams;
    float4 EnvParams;
    float4 PoolMin;
    float4 PoolMax;
    float4 LightParams;
    float4 ScatterParams;
    float4 FoamParams;
    float4 WetParams;
    uint4 GridParams;
    float4 RippleFlow;
    uint ThicknessShift;
    float ThicknessPad0;
    float ThicknessPad1;
    float ThicknessPad2;
};

struct RefractionHit {
    float2 pixel;
    float sceneZ;
    float distanceMetres;
    float visible;
    float3 world;
};

struct T850Args {
    constant ParticleShadeConstants* ubo0 [[id(0)]];
    texture2d<float> tex6 [[id(1)]];                  // SceneDepth
    texture2d<float> tex3 [[id(2)]];                  // SceneColor
    sampler smp4 [[id(3)]];                           // LinearSampler
    texture2d<float> tex9 [[id(4)]];                  // SceneNormal
    texture2d<float> tex1 [[id(5)]];                  // SurfaceDepth
    texture2d<float> tex2 [[id(6)]];                  // FluidThickness
    texture2d<float> tex15 [[id(7)]];                 // FluidNormal
    const device uint* ro11 [[id(8)]];                // AuxBits
    texturecube<float> tex7 [[id(9)]];                // EnvironmentMap
    const device float* ro12 [[id(10)]];              // CausticField
    const device uint* ro13 [[id(11)]];               // Wetness
    texture2d<float> tex8 [[id(12)]];                 // SceneAlbedo
    texture2d<float> tex10 [[id(13)]];                // SceneShadow
    device uint* rw14 [[id(14)]];                     // WhitewaterBits
    texture2d<float, access::write> tex5 [[id(15)]];  // OutputTexture (rgba16float)
};

#define PI 3.14159265f
#define FresnelGatingF0 0.03f
#define FresnelGatingF1 0.06f

static float3 SkyGradient(float3 directionWorld, constant ParticleShadeConstants* cb) {
    const float elevation = directionWorld.y;
    const float3 sky = mix(cb->SkyHorizon.rgb, cb->ReflectionColor.rgb,
                           float3(smoothstep(0.0f, 0.65f, elevation)));
    return mix(cb->SkyHorizon.rgb * 0.35f, sky, float3(smoothstep(-0.12f, 0.02f, elevation)));
}

static float3 EnvRadiance(float3 directionWorld, float mip, constant ParticleShadeConstants* cb,
                          sampler LinearSampler, texturecube<float> EnvironmentMap, float EnvMaxMip) {
    if (cb->EnvParams.x <= 0.0f) return SkyGradient(directionWorld, cb);
    const float3 d = float3(-directionWorld.x, directionWorld.y, -directionWorld.z);
    return EnvironmentMap.sample(LinearSampler, d, level(clamp(mip, 0.0f, EnvMaxMip))).xyz * cb->EnvParams.x;
}

static float3 SkyIrradiance(constant ParticleShadeConstants* cb, sampler LinearSampler,
                            texturecube<float> EnvironmentMap, float EnvMaxMip) {
    const float mip = max(EnvMaxMip - 1.0f, 0.0f);
    float3 sum = EnvRadiance(float3(0.0f, 1.0f, 0.0f), mip, cb, LinearSampler, EnvironmentMap, EnvMaxMip) * 2.0f;
    sum += EnvRadiance(normalize(float3(0.7f, 0.7f, 0.0f)), mip, cb, LinearSampler, EnvironmentMap, EnvMaxMip);
    sum += EnvRadiance(normalize(float3(-0.7f, 0.7f, 0.0f)), mip, cb, LinearSampler, EnvironmentMap, EnvMaxMip);
    sum += EnvRadiance(normalize(float3(0.0f, 0.7f, 0.7f)), mip, cb, LinearSampler, EnvironmentMap, EnvMaxMip);
    sum += EnvRadiance(normalize(float3(0.0f, 0.7f, -0.7f)), mip, cb, LinearSampler, EnvironmentMap, EnvMaxMip);
    return sum / 6.0f;
}

static void ComputeSkyIrradiance(bool compute, thread float3& result,
                                 constant ParticleShadeConstants* cb, sampler LinearSampler,
                                 texturecube<float> EnvironmentMap, float EnvMaxMip,
                                 threadgroup float3& g_skyIrradiance) {
    if (compute) g_skyIrradiance = SkyIrradiance(cb, LinearSampler, EnvironmentMap, EnvMaxMip);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    result = g_skyIrradiance;
}

static float3 ToWorld(float3 v, constant ParticleShadeConstants* cb) {
    return cb->CameraRight.xyz * v.x + cb->CameraUp.xyz * v.y + cb->CameraForward.xyz * v.z;
}

static float3 ToView(float3 w, constant ParticleShadeConstants* cb) {
    return float3(dot(w, cb->CameraRight.xyz), dot(w, cb->CameraUp.xyz), dot(w, cb->CameraForward.xyz));
}

static float3 CameraPosition(constant ParticleShadeConstants* cb) {
    return float3(cb->CameraRight.w, cb->CameraUp.w, cb->CameraForward.w);
}

static float Focal(constant ParticleShadeConstants* cb) {
    return 0.5f * float(cb->OutputHeight) * max(cb->ProjScaleY, 1e-4f);
}

static float3 ViewPosition(float2 pixel, float z, constant ParticleShadeConstants* cb) {
    const float f = Focal(cb);
    return float3((pixel.x - 0.5f * float(cb->OutputWidth)) * z / f,
                  -(pixel.y - 0.5f * float(cb->OutputHeight)) * z / f, z);
}

static float2 ProjectToPixel(float3 q, constant ParticleShadeConstants* cb) {
    const float f = Focal(cb);
    return float2(q.x * f / q.z + 0.5f * float(cb->OutputWidth),
                  -q.y * f / q.z + 0.5f * float(cb->OutputHeight));
}

static bool OnScreen(float2 pixel, constant ParticleShadeConstants* cb) {
    return pixel.x >= 0.0f && pixel.y >= 0.0f &&
           pixel.x < float(cb->OutputWidth) && pixel.y < float(cb->OutputHeight);
}

static int2 ClampPixel(int2 p, constant ParticleShadeConstants* cb) {
    return clamp(p, int2(0, 0), int2(int(cb->OutputWidth) - 1, int(cb->OutputHeight) - 1));
}

static int3 SceneTexel(int2 p, constant ParticleShadeConstants* cb) {
    const int2 c = ClampPixel(p, cb);
    return int3(c.x, c.y, 0);
}

static float LinearSceneDepth(int2 p, constant ParticleShadeConstants* cb, texture2d<float> SceneDepth) {
    const float raw = SceneDepth.read(uint2(SceneTexel(p, cb).xy)).x;
    return raw > 0.0f && abs(raw - cb->ProjA) > 1e-9f ? cb->ProjB / (raw - cb->ProjA) : 1.0e9f;
}

static float3 SampleScene(float2 pixel, constant ParticleShadeConstants* cb,
                          texture2d<float> SceneColor, sampler LinearSampler) {
    const float2 uv = saturate(pixel / float2(float(cb->OutputWidth), float(cb->OutputHeight)));
    return SceneColor.sample(LinearSampler, uv, level(0.0f)).xyz;
}

static float3 SceneNormalWorld(int2 p, constant ParticleShadeConstants* cb, texture2d<float> SceneNormal) {
    const float3 n = SceneNormal.read(uint2(SceneTexel(p, cb).xy)).xyz * 2.0f - 1.0f;
    const float len = length(n);
    return len > 1.0e-3f ? n / len : float3(0.0f, 1.0f, 0.0f);
}

static float Luminance(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static int2 FluidTexelOf(float2 pixel, constant ParticleShadeConstants* cb, uint2 FluidSize) {
    const float2 scaled = pixel * float2(FluidSize) / float2(float(cb->OutputWidth), float(cb->OutputHeight));
    return clamp(int2(floor(scaled)), int2(0, 0), int2(FluidSize) - int2(1));
}

static float LoadFluidDepthTexel(int2 t, uint2 FluidSize, texture2d<float> SurfaceDepth) {
    const int2 c = clamp(t, int2(0, 0), int2(FluidSize) - int2(1));
    return SurfaceDepth.read(uint2(c)).x;
}

static float4 LoadFluidThicknessTexel(int2 t, uint2 FluidSize, texture2d<float> FluidThickness) {
    const int2 c = clamp(t, int2(0, 0), int2(FluidSize) - int2(1));
    return FluidThickness.read(uint2(c));
}

static float4 LoadFluidNormalTexel(int2 t, uint2 FluidSize, texture2d<float> FluidNormal) {
    const int2 c = clamp(t, int2(0, 0), int2(FluidSize) - int2(1));
    return FluidNormal.read(uint2(c));
}

// Depth-aware bilinear upsample at a full-resolution pixel position.
static void SampleFluid(float2 pixel, thread float& z, thread float4& thickness,
                        constant ParticleShadeConstants* cb, uint2 FluidSize,
                        texture2d<float> SurfaceDepth, texture2d<float> FluidThickness) {
    const float2 f = pixel * float2(FluidSize) / float2(float(cb->OutputWidth), float(cb->OutputHeight)) - 0.5f;
    const int2 t0 = int2(floor(f));
    const float2 w = f - float2(t0);
    const float d00 = LoadFluidDepthTexel(t0, FluidSize, SurfaceDepth);
    const float d10 = LoadFluidDepthTexel(t0 + int2(1, 0), FluidSize, SurfaceDepth);
    const float d01 = LoadFluidDepthTexel(t0 + int2(0, 1), FluidSize, SurfaceDepth);
    const float d11 = LoadFluidDepthTexel(t0 + int2(1, 1), FluidSize, SurfaceDepth);
    const float4 bw = float4((1.0f - w.x) * (1.0f - w.y), w.x * (1.0f - w.y),
                             (1.0f - w.x) * w.y, w.x * w.y);
    const float4 d = float4(d00, d10, d01, d11);
    float front = 1.0e9f;
    for (int k = 0; k < 4; ++k)
        if (d[k] > 0.0f) front = min(front, d[k]);
    float4 valid = float4(0.0f, 0.0f, 0.0f, 0.0f);
    for (int j = 0; j < 4; ++j)
        valid[j] = (d[j] > 0.0f && d[j] < front + max(0.25f, 0.03f * front)) ? bw[j] : 0.0f;
    const float sum = valid.x + valid.y + valid.z + valid.w;
    if (sum <= 1.0e-4f) {
        z = 0.0f;
        thickness = float4(0.0f, 0.0f, 0.0f, 0.0f);
        return;
    }
    z = dot(valid, d) / sum;
    const float4 t00 = LoadFluidThicknessTexel(t0, FluidSize, FluidThickness);
    const float4 t10 = LoadFluidThicknessTexel(t0 + int2(1, 0), FluidSize, FluidThickness);
    const float4 t01 = LoadFluidThicknessTexel(t0 + int2(0, 1), FluidSize, FluidThickness);
    const float4 t11 = LoadFluidThicknessTexel(t0 + int2(1, 1), FluidSize, FluidThickness);
    thickness.rgb = (t00.rgb * valid.x + t10.rgb * valid.y + t01.rgb * valid.z + t11.rgb * valid.w) / sum;
    thickness.a = dot(bw, float4(t00.a, t10.a, t01.a, t11.a));
}

// 13-tap disc gather of the stored surfel normals one projected particle radius wide.
static float4 SampleFluidNormal(float2 pixel, constant ParticleShadeConstants* cb, uint2 FluidSize,
                                texture2d<float> SurfaceDepth, texture2d<float> FluidThickness,
                                texture2d<float> FluidNormal) {
    float zc;
    float4 unusedThickness;
    SampleFluid(pixel, zc, unusedThickness, cb, FluidSize, SurfaceDepth, FluidThickness);
    if (zc <= 0.0f) return float4(0.0f, 0.0f, 0.0f, 0.0f);
    const float radiusPx = clamp(max(cb->ShadeParams.y, 1.0e-3f) * Focal(cb) / zc * cb->EnvParams.y,
                                 1.0f, 48.0f);
    const float2 scale = float2(FluidSize) / float2(float(cb->OutputWidth), float(cb->OutputHeight));
    const float tolerance = max(0.25f, 0.03f * zc);
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float weightSum = 0.0f;
    for (int k = 0; k < 13; ++k) {
        float2 offset = float2(0.0f, 0.0f);
        if (k > 0) {
            const float ring = k <= 6 ? 0.5f : 1.0f;
            const float angle = 6.2831853f * (float(k <= 6 ? k : k - 6) / 6.0f) + (k <= 6 ? 0.0f : 0.5236f);
            offset = ring * radiusPx * float2(cos(angle), sin(angle));
        }
        const int2 t = int2(floor((pixel + offset) * scale));
        const float d = LoadFluidDepthTexel(t, FluidSize, SurfaceDepth);
        if (d <= 0.0f || abs(d - zc) > tolerance) continue;
        const float4 n = LoadFluidNormalTexel(t, FluidSize, FluidNormal);
        const float r2 = dot(offset, offset) / max(radiusPx * radiusPx, 1.0e-4f);
        const float w = exp(-2.0f * r2) * n.w;
        sum += n * w;
        weightSum += w;
    }
    if (weightSum <= 1.0e-4f) return float4(0.0f, 0.0f, 0.0f, 0.0f);
    sum /= weightSum;
    sum.w = min(sum.w, 1.0f);
    return sum;
}

static float LoadDepth(int2 p, constant ParticleShadeConstants* cb, uint2 FluidSize,
                       texture2d<float> SurfaceDepth, texture2d<float> FluidThickness) {
    float z;
    float4 unused;
    SampleFluid(float2(ClampPixel(p, cb)) + 0.5f, z, unused, cb, FluidSize, SurfaceDepth, FluidThickness);
    return z;
}

static float4 LoadAuxTexel(int2 t, constant ParticleShadeConstants* cb, uint2 FluidSize,
                           const device uint* AuxBits) {
    const uint shift = min(cb->ThicknessShift, 1u);
    const uint widthT = (FluidSize.x + (1u << shift) - 1u) >> shift;
    const uint heightT = (FluidSize.y + (1u << shift) - 1u) >> shift;
    const int2 c = clamp(t >> int2(uint2(shift)), int2(0, 0),
                         int2(int(widthT), int(heightT)) - int2(1));
    const uint base = (uint(c.x) + uint(c.y) * widthT) * 4u;
    return float4(float(AuxBits[base + 0u]) / 65535.0f,
                  float(AuxBits[base + 1u]) / 1024.0f,
                  float(AuxBits[base + 2u]) / 1024.0f,
                  float(AuxBits[base + 3u]) / 1024.0f);
}

static float4 LoadAux(float2 pixel, constant ParticleShadeConstants* cb, uint2 FluidSize,
                      const device uint* AuxBits) {
    const int2 t = FluidTexelOf(pixel, cb, FluidSize);
    const float4 centre = LoadAuxTexel(t, cb, FluidSize, AuxBits);
    float foam = centre.x * 4.0f;
    for (int k = 0; k < 4; ++k) {
        const int2 axis = k < 2 ? int2(k * 2 - 1, 0) : int2(0, (k - 2) * 2 - 1);
        const int2 diagonal = int2((k & 1) ? 1 : -1, (k & 2) ? 1 : -1);
        foam += LoadAuxTexel(t + axis, cb, FluidSize, AuxBits).x * 2.0f +
                LoadAuxTexel(t + diagonal, cb, FluidSize, AuxBits).x;
    }
    return float4(foam / 16.0f, centre.yzw);
}

static bool UnderWater(int2 pixel, constant ParticleShadeConstants* cb, texture2d<float> SceneDepth,
                       uint2 FluidSize, texture2d<float> SurfaceDepth,
                       texture2d<float> FluidThickness) {
    const int2 t = FluidTexelOf(float2(pixel) + 0.5f, cb, FluidSize);
    const float water = LoadFluidDepthTexel(t, FluidSize, SurfaceDepth);
    return water > 0.0f && LoadFluidThicknessTexel(t, FluidSize, FluidThickness).a > 0.5f &&
           LinearSceneDepth(pixel, cb, SceneDepth) >= water + 0.05f;
}

static float3 Tangent(int2 base, float3 p, float z, int2 offset, float edge,
                      constant ParticleShadeConstants* cb, uint2 FluidSize,
                      texture2d<float> SurfaceDepth, texture2d<float> FluidThickness) {
    const float zf = LoadDepth(base + offset, cb, FluidSize, SurfaceDepth, FluidThickness);
    const float zb = LoadDepth(base - offset, cb, FluidSize, SurfaceDepth, FluidThickness);
    const bool front = zf > 0.0f && abs(zf - z) < edge;
    const bool back = zb > 0.0f && abs(z - zb) < edge;
    const float3 df = front ? ViewPosition(float2(base + offset) + 0.5f, zf, cb) - p
                            : float3(0.0f, 0.0f, 0.0f);
    const float3 db = back ? p - ViewPosition(float2(base - offset) + 0.5f, zb, cb)
                           : float3(0.0f, 0.0f, 0.0f);
    if (front && back) return 0.5f * (df + db);
    return front ? df : db;
}

static uint Pcg(uint v) {
    const uint state = v * 747796405u + 2891336453u;
    const uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

static float Hash01(uint v) {
    return float(Pcg(v) >> 8u) * (1.0f / 16777216.0f);
}

static float2 RippleGradient(float2 xz, float time, float metresPerPixel, float slope,
                             thread float& lostVariance, constant ParticleShadeConstants* cb) {
    float2 gradient = float2(0.0f, 0.0f);
    lostVariance = 0.0f;
    const float longest = max(cb->RippleParams.y, 0.01f);
    const float speed = cb->RippleParams.z;
    const float ratios[6] = { 1.0f, 0.613f, 0.377f, 0.239f, 0.149f, 0.093f };
    for (int k = 0; k < 6; ++k) {
        const float wavelength = longest * ratios[k];
        const float amplitude = slope * powr(0.78f, float(k));
        const float resolve = saturate(wavelength / max(metresPerPixel * 6.0f, 1.0e-5f) - 1.0f);
        const float angle = 0.6f + 6.2831853f * Hash01(uint(k) * 7919u + 17u);
        const float2 direction = float2(cos(angle), sin(angle));
        const float waveNumber = 6.2831853f / wavelength;
        const float omega = sqrt(9.81f * waveNumber) * speed;
        const float phase = dot(direction, xz) * waveNumber + omega * time +
                            6.2831853f * Hash01(uint(k) * 104729u + 3u);
        gradient += direction * (amplitude * resolve * cos(phase));
        lostVariance += 0.5f * amplitude * amplitude * (1.0f - resolve * resolve);
    }
    return gradient;
}

static float CausticPattern(float2 xz, float time, constant ParticleShadeConstants* cb) {
    const float scale = 6.2831853f / max(cb->CausticParams.y, 0.05f);
    const float speed = cb->CausticParams.z;
    float2 p = xz * scale;
    const float2 warp = float2(sin(p.y * 0.73f + time * 0.9f * speed),
                               sin(p.x * 0.61f - time * 1.1f * speed));
    p += 0.9f * warp;
    const float a = 1.0f - abs(sin(p.x + time * 0.6f * speed) * sin(p.y * 1.13f - time * 0.4f * speed));
    const float b = 1.0f - abs(sin((p.x + p.y) * 0.71f - time * 0.5f * speed) *
                               sin((p.x - p.y) * 0.83f + time * 0.7f * speed));
    return powr(saturate(a * b), 6.0f);
}

static float CausticFocus(float2 xz, constant ParticleShadeConstants* cb,
                          const device float* CausticField) {
    const uint sw = cb->GridParams.z;
    const uint sd = cb->GridParams.w;
    if (sw < 2u || sd < 2u) return 1.0f;
    const float2 g = (xz - cb->PoolMin.xz) /
                     max(cb->PoolMax.xz - cb->PoolMin.xz, float2(1.0e-3f, 1.0e-3f)) *
                     float2(float(sw - 1u), float(sd - 1u));
    const float2 c = clamp(g, float2(0.0f, 0.0f), float2(float(sw - 1u), float(sd - 1u)) - 1.0e-3f);
    const uint2 t = uint2(c);
    const float2 f = c - float2(t);
    const uint i = t.x + t.y * sw;
    const float a = mix(CausticField[i], CausticField[i + 1u], f.x);
    const float b = mix(CausticField[i + sw], CausticField[i + sw + 1u], f.x);
    return mix(a, b, f.y);
}

static float4 BSplineWeights(float f) {
    const float f2 = f * f;
    const float f3 = f2 * f;
    return float4(1.0f - 3.0f * f + 3.0f * f2 - f3,
                  4.0f - 6.0f * f2 + 3.0f * f3,
                  1.0f + 3.0f * f + 3.0f * f2 - 3.0f * f3,
                  f3) * (1.0f / 6.0f);
}

static float WetnessAt(float2 xz, constant ParticleShadeConstants* cb, const device uint* Wetness) {
    const int ww = int(cb->GridParams.x);
    const int wh = int(cb->GridParams.y);
    if (ww < 4 || wh < 4 || cb->WetParams.z <= 0.0f) return 0.0f;
    const float2 g = (xz - cb->WetParams.xy) / float2(cb->WetParams.z) - float2(0.5f);
    if (g.x < -1.0f || g.y < -1.0f || g.x > float(ww) || g.y > float(wh)) return 0.0f;
    const int2 t = int2(floor(g));
    const float2 f = g - float2(t);
    const float4 wx = BSplineWeights(f.x);
    const float4 wy = BSplineWeights(f.y);
    float sum = 0.0f;
    for (int y = 0; y < 4; ++y) {
        const int row = t.y - 1 + y;
        if (row < 0 || row >= wh) continue;
        float rowSum = 0.0f;
        for (int x = 0; x < 4; ++x) {
            const int column = t.x - 1 + x;
            if (column >= 0 && column < ww)
                rowSum += wx[x] * float(Wetness[uint(column + row * ww)]);
        }
        sum += wy[y] * rowSum;
    }
    return sum / 65535.0f;
}

static float FoamCells(float2 p, float time) {
    const float2 cell = floor(p);
    const float2 f = p - cell;
    float d1 = 8.0f;
    float d2 = 8.0f;
    for (int y = -1; y <= 1; ++y)
    for (int x = -1; x <= 1; ++x) {
        const float2 o = float2(float(x), float(y));
        const int2 c = int2(cell + o);
        const uint h = Pcg(uint(c.x + 4096) * 1973u + uint(c.y + 4096) * 9277u + 1u);
        const float2 r = float2(float(h & 0xFFFFu), float(h >> 16u)) / float2(65535.0f);
        const float2 jitter = float2(0.5f) + 0.42f * sin(float2(time * 0.5f) + 6.2831853f * r);
        const float d = length(o + jitter - f);
        if (d < d1) { d2 = d1; d1 = d; }
        else if (d < d2) { d2 = d; }
    }
    return 1.0f - smoothstep(0.0f, 0.2f, d2 - d1);
}

static float FoamLace(float2 xz, float time, float cellPixels, constant ParticleShadeConstants* cb) {
    const float2 p = xz / float2(max(cb->FoamParams.y, 0.02f));
    const float lace = max(FoamCells(p, time), 0.7f * FoamCells(p * 2.3f + float2(7.1f), time * 1.3f));
    return mix(0.4f, lace, saturate((cellPixels - 2.0f) / 4.0f));
}

static float PoolBoxHit(float3 o, float3 d, thread float3& faceNormal,
                        constant ParticleShadeConstants* cb) {
    faceNormal = float3(0.0f, 1.0f, 0.0f);
    if (o.x < cb->PoolMin.x || o.x > cb->PoolMax.x || o.z < cb->PoolMin.z || o.z > cb->PoolMax.z)
        return 1.0e3f;
    float t = 1.0e3f;
    float candidate = 1.0e3f;
    if (d.x > 1.0e-4f) candidate = (cb->PoolMax.x - o.x) / d.x;
    else if (d.x < -1.0e-4f) candidate = (cb->PoolMin.x - o.x) / d.x;
    if (candidate < t) { t = candidate; faceNormal = float3(d.x > 0.0f ? -1.0f : 1.0f, 0.0f, 0.0f); }
    candidate = 1.0e3f;
    if (d.z > 1.0e-4f) candidate = (cb->PoolMax.z - o.z) / d.z;
    else if (d.z < -1.0e-4f) candidate = (cb->PoolMin.z - o.z) / d.z;
    if (candidate < t) { t = candidate; faceNormal = float3(0.0f, 0.0f, d.z > 0.0f ? -1.0f : 1.0f); }
    if (d.y < -1.0e-4f) {
        candidate = (cb->PoolMin.y - o.y) / d.y;
        if (candidate < t) { t = candidate; faceNormal = float3(0.0f, 1.0f, 0.0f); }
    }
    return max(t, 0.0f);
}

static float PoolBoxExit(float3 o, float3 d, constant ParticleShadeConstants* cb) {
    float3 faceNormal;
    return PoolBoxHit(o, d, faceNormal, cb);
}

static bool SeesPoint(float3 world, thread float2& pixel, thread float& sceneZ,
                      constant ParticleShadeConstants* cb, texture2d<float> SceneDepth) {
    pixel = float2(0.5f, 0.5f);
    sceneZ = 1.0e9f;
    const float3 v = ToView(world - CameraPosition(cb), cb);
    if (v.z <= 0.05f) return false;
    const float2 px = ProjectToPixel(v, cb);
    if (!OnScreen(px, cb)) return false;
    pixel = floor(px) + 0.5f;
    sceneZ = LinearSceneDepth(int2(pixel), cb, SceneDepth);
    return abs(sceneZ - v.z) < 0.02f * v.z + 0.03f;
}

static float FaceRoom(float3 start, float3 dir, constant ParticleShadeConstants* cb) {
    return (dir.y > 0.5f ? cb->PoolMin.w - start.y :
            dir.x > 0.5f ? cb->PoolMax.x - start.x :
            dir.x < -0.5f ? start.x - cb->PoolMin.x :
            dir.z > 0.5f ? cb->PoolMax.z - start.z : start.z - cb->PoolMin.z) - 0.03f;
}

static bool WalkFace(float3 start, float3 walk, thread float2& pixel, thread float& sceneZ,
                     constant ParticleShadeConstants* cb, texture2d<float> SceneDepth) {
    pixel = float2(0.5f, 0.5f);
    sceneZ = 1.0e9f;
    const float room = FaceRoom(start, walk, cb);
    float hidden = 0.0f;
    float step = 0.06f;
    for (int k = 0; k < 40 && hidden < room; ++k) {
        float seen = min(hidden + step, room);
        if (SeesPoint(start + walk * seen, pixel, sceneZ, cb, SceneDepth)) {
            for (int r = 0; r < 4; ++r) {
                const float mid = 0.5f * (hidden + seen);
                float2 midPixel;
                float midZ;
                if (SeesPoint(start + walk * mid, midPixel, midZ, cb, SceneDepth)) {
                    seen = mid;
                    pixel = midPixel;
                    sceneZ = midZ;
                } else {
                    hidden = mid;
                }
            }
            return true;
        }
        hidden = seen;
        step = min(step * 1.2f, 0.3f);
    }
    return false;
}

static uint SameFaceStandIn(float3 hitWorld, float3 faceNormal, thread float2& pixel,
                            thread float& sceneZ, constant ParticleShadeConstants* cb,
                            texture2d<float> SceneDepth, uint2 FluidSize,
                            texture2d<float> SurfaceDepth, texture2d<float> FluidThickness) {
    if (SeesPoint(hitWorld, pixel, sceneZ, cb, SceneDepth)) return 1u;
    const float3 away = hitWorld - CameraPosition(cb);
    const float3 centre = 0.5f * (cb->PoolMin.xyz + cb->PoolMax.xyz);
    const float3 awayX = float3(away.x >= 0.0f ? 1.0f : -1.0f, 0.0f, 0.0f);
    const float3 awayZ = float3(0.0f, 0.0f, away.z >= 0.0f ? 1.0f : -1.0f);
    const float3 inX = float3(centre.x >= hitWorld.x ? 1.0f : -1.0f, 0.0f, 0.0f);
    const float3 inZ = float3(0.0f, 0.0f, centre.z >= hitWorld.z ? 1.0f : -1.0f);
    const float3 up = float3(0.0f, 1.0f, 0.0f);
    float3 walkA, shiftA, walkB, shiftB;
    if (abs(faceNormal.y) > 0.5f) {
        const bool zFirst = abs(away.z) >= abs(away.x);
        walkA = zFirst ? awayZ : awayX;
        shiftA = zFirst ? inX : inZ;
        walkB = zFirst ? awayX : awayZ;
        shiftB = zFirst ? inZ : inX;
    } else {
        const bool xWall = abs(faceNormal.x) > 0.5f;
        walkA = xWall ? awayZ : awayX;
        shiftA = up;
        walkB = up;
        shiftB = xWall ? inZ : inX;
    }
    const float roomA = FaceRoom(hitWorld, shiftA, cb);
    const float roomB = FaceRoom(hitWorld, shiftB, cb);
    for (int attempt = 0; attempt < 11; ++attempt) {
        if (attempt == 1) {
            const float3 v = ToView(hitWorld - CameraPosition(cb), cb);
            if (v.z > 0.05f) {
                const float2 px = ProjectToPixel(v, cb);
                if (OnScreen(px, cb) && UnderWater(int2(px), cb, SceneDepth, FluidSize,
                                                    SurfaceDepth, FluidThickness)) {
                    pixel = floor(px) + 0.5f;
                    sceneZ = LinearSceneDepth(int2(pixel), cb, SceneDepth);
                    if (sceneZ < v.z) return 2u;
                }
            }
            continue;
        }
        const bool useB = attempt == 2 || (attempt >= 3 && (attempt & 1) == 0);
        const float shift = attempt < 3 ? 0.0f : 0.4f * exp2(float((attempt - 3) / 2));
        if (shift >= (useB ? roomB : roomA)) continue;
        if (WalkFace(hitWorld + (useB ? shiftB : shiftA) * shift, useB ? walkB : walkA,
                     pixel, sceneZ, cb, SceneDepth))
            return 1u;
    }
    return 0u;
}

static RefractionHit MarchRefraction(float3 origin, float3 direction, float maxDistance,
                                     float3 originWorld, float2 startPixel,
                                     constant ParticleShadeConstants* cb, texture2d<float> SceneDepth,
                                     uint2 FluidSize, texture2d<float> SurfaceDepth,
                                     texture2d<float> FluidThickness) {
    RefractionHit hit;
    hit.pixel = startPixel;
    hit.sceneZ = LinearSceneDepth(int2(startPixel), cb, SceneDepth);
    hit.distanceMetres = 0.0f;
    hit.visible = 0.0f;
    hit.world = originWorld;
    float2 lastGood = startPixel;
    float lastGoodZ = hit.sceneZ;
    float previous = 0.0f;
    for (int k = 1; k <= 16; ++k) {
        const float s = float(k) / 16.0f;
        const float t = maxDistance * s * sqrt(s);
        const float3 q = origin + direction * t;
        if (q.z <= 0.05f) break;
        const float2 px = ProjectToPixel(q, cb);
        if (!OnScreen(px, cb)) break;
        const float sceneZ = LinearSceneDepth(int2(px), cb, SceneDepth);
        if (q.z >= sceneZ) {
            if (!UnderWater(int2(px), cb, SceneDepth, FluidSize, SurfaceDepth, FluidThickness))
                break;   // hidden behind something above the water
            float lo = previous;
            float hi = t;
            for (int r = 0; r < 5; ++r) {
                const float mid = 0.5f * (lo + hi);
                const float3 m = origin + direction * mid;
                if (m.z >= LinearSceneDepth(int2(ProjectToPixel(m, cb)), cb, SceneDepth)) hi = mid;
                else lo = mid;
            }
            hit.pixel = clamp(ProjectToPixel(origin + direction * hi, cb),
                              float2(0.5f, 0.5f),
                              float2(float(cb->OutputWidth), float(cb->OutputHeight)) - 0.5f);
            hit.sceneZ = LinearSceneDepth(int2(hit.pixel), cb, SceneDepth);
            hit.distanceMetres = hi;
            hit.visible = 1.0f;
            hit.world = CameraPosition(cb) + ToWorld(ViewPosition(hit.pixel, hit.sceneZ, cb), cb);
            return hit;
        }
        // Both corners of the bilinear footprint, or the filter blends in the coping lip.
        if (UnderWater(int2(px - 0.5f), cb, SceneDepth, FluidSize, SurfaceDepth, FluidThickness) &&
            UnderWater(int2(px + 0.5f), cb, SceneDepth, FluidSize, SurfaceDepth, FluidThickness)) {
            lastGood = px;
            lastGoodZ = sceneZ;
        }
        previous = t;
    }
    const float3 directionWorld = ToWorld(direction, cb);
    float3 faceNormal;
    const float boxDistance = PoolBoxHit(originWorld, directionWorld, faceNormal, cb);
    if (boxDistance < 100.0f) {
        const float3 boxHit = originWorld + directionWorld * boxDistance;
        float2 standInPixel;
        float standInZ;
        const uint standIn = SameFaceStandIn(boxHit, faceNormal, standInPixel, standInZ, cb,
                                             SceneDepth, FluidSize, SurfaceDepth, FluidThickness);
        if (standIn != 0u) {
            hit.pixel = standInPixel;
            hit.sceneZ = standInZ;
            hit.world = standIn == 1u
                ? boxHit
                : CameraPosition(cb) + ToWorld(ViewPosition(standInPixel, standInZ, cb), cb);
            hit.distanceMetres = standIn == 1u ? boxDistance : length(hit.world - originWorld);
            hit.visible = 1.0f;
            return hit;
        }
    }
    hit.pixel = lastGood;
    hit.sceneZ = lastGoodZ;
    hit.distanceMetres = min(boxDistance, maxDistance);
    hit.world = originWorld + directionWorld * hit.distanceMetres;
    return hit;
}

static float PhaseRelative(float cosine, float g) {
    const float g2 = g * g;
    return (1.0f - g2) / powr(max(1.0f + g2 - 2.0f * g * cosine, 1.0e-4f), 1.5f);
}

static float3 SubmergedRadiance(RefractionHit hit, float surfaceY, float3 sunWorld, float3 sunDown,
                                float time, thread float3& lightInfo,
                                constant ParticleShadeConstants* cb, texture2d<float> SceneColor,
                                sampler LinearSampler, texture2d<float> SceneNormal,
                                const device float* CausticField, texture2d<float> SceneAlbedo,
                                texture2d<float> SceneShadow) {
    const float3 colour = SampleScene(hit.pixel, cb, SceneColor, LinearSampler);
    lightInfo = float3(0.0f, 1.0f, 0.5f);
    if (hit.visible < 0.5f || hit.sceneZ > 1.0e8f) return colour;
    const int2 hp = int2(hit.pixel);
    const float3 floorWorld = hit.world;
    const float depth = surfaceY - floorWorld.y;
    if (depth <= 0.01f) return colour;
    const float3 albedo = SceneAlbedo.read(uint2(SceneTexel(hp, cb).xy)).xyz;
    const float3 n = SceneNormalWorld(hp, cb, SceneNormal);
    const float shadow = SceneShadow.read(uint2(SceneTexel(hp, cb).xy)).x;
    const float3 direct = albedo * (saturate(dot(n, sunWorld)) * shadow * 0.96f / PI) * cb->SunColor.rgb;
    const float directFraction = saturate(Luminance(direct) / max(Luminance(colour), 1.0e-4f));
    const float cosine = max(-sunDown.y, 0.2f);
    const float3 one = float3(1.0f, 1.0f, 1.0f);
    const float3 sunTransmit = mix(one, exp(-cb->FluidTint.rgb * depth / cosine), cb->LightParams.x);
    const float3 ambientTransmit = mix(one, exp(-cb->FluidTint.rgb * depth * 1.2f), cb->LightParams.x);
    float caustic = 1.0f;
    if (cb->CausticParams.x > 0.0f && directFraction > 0.0f) {
        const float2 entry = floorWorld.xz - sunDown.xz / cosine * depth;
        const float fade = exp(-depth / max(cb->CausticParams.w, 0.05f)) *
                           smoothstep(0.02f, 0.15f, depth);
        const float web = max(1.0f + cb->CausticParams.x * fade *
                                      (CausticPattern(entry, time, cb) * 2.4f - 0.3f), 0.0f);
        caustic = min(web * powr(max(CausticFocus(entry, cb, CausticField), 0.05f), cb->LightParams.y), 2.5f);
    }
    lightInfo = float3(directFraction, Luminance(sunTransmit), 0.5f * caustic);
    return colour * ((1.0f - directFraction) * ambientTransmit + directFraction * sunTransmit * caustic);
}

static float SurfaceSunVisibility(float3 surfaceWorld, float3 sunDown,
                                  constant ParticleShadeConstants* cb, texture2d<float> SceneDepth,
                                  texture2d<float> SceneShadow) {
    const float cosine = max(-sunDown.y, 0.2f);
    const float depth = max(surfaceWorld.y - cb->PoolMin.y, 0.05f);
    const float3 v = ToView(surfaceWorld + sunDown * (depth / cosine) - CameraPosition(cb), cb);
    if (v.z <= 0.1f) return 1.0f;
    const float2 px = ProjectToPixel(v, cb);
    if (!OnScreen(px, cb)) return 1.0f;
    if (abs(LinearSceneDepth(int2(px), cb, SceneDepth) - v.z) > 0.15f * v.z + 0.1f) return 1.0f;
    return SceneShadow.read(uint2(SceneTexel(int2(px), cb).xy)).x;
}

static float3 InScatter(float3 viewWorld, float3 sunWorld, float3 sunDown, float sunVisibility,
                        float3 skyAmbient, constant ParticleShadeConstants* cb) {
    const float phase = PhaseRelative(dot(sunDown, -viewWorld), cb->ScatterParams.z);
    const float3 light = skyAmbient * cb->ScatterParams.y +
                         cb->SunColor.rgb * (cb->ScatterParams.x * 0.25f * phase *
                                             saturate(sunWorld.y) * sunVisibility);
    return cb->FluidColor.rgb * light;
}

static float3 WhitewaterLight(float3 sunWorld, float sunVisibility, float3 skyAmbient,
                              constant ParticleShadeConstants* cb) {
    const float3 light = 0.85f * (cb->SunColor.rgb * (saturate(sunWorld.y) * sunVisibility / PI) + skyAmbient);
    return mix(float3(Luminance(light)), light, float3(0.5f));
}

static float3 SampleSceneGlossy(float2 pixel, float radiusPx, constant ParticleShadeConstants* cb,
                                texture2d<float> SceneColor, sampler LinearSampler) {
    const float r = clamp(radiusPx, 0.0f, 12.0f);
    const float h = 0.5f * r;
    float3 c = 2.0f * SampleScene(pixel, cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(h, h), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(-h, h), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(h, -h), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(-h, -h), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(r, 0.0f), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(-r, 0.0f), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(0.0f, r), cb, SceneColor, LinearSampler);
    c += SampleScene(pixel + float2(0.0f, -r), cb, SceneColor, LinearSampler);
    return c * 0.1f;
}

static float TraceReflection(float3 origin, float3 direction, float coneTan,
                             thread float3& hitColor, constant ParticleShadeConstants* cb,
                             texture2d<float> SceneDepth, texture2d<float> SceneColor,
                             sampler LinearSampler, texture2d<float> SceneNormal) {
    hitColor = float3(0.0f, 0.0f, 0.0f);
    if (cb->ReflectionDistance <= 0.0f) return 0.0f;
    const float facing = smoothstep(-0.02f, 0.12f, direction.z);
    if (facing <= 0.0f) return 0.0f;

    const float focal = Focal(cb);
    float stepLength = max(0.004f * origin.z, 0.01f);
    float t = 0.5f * stepLength;
    float lastT = -1.0f;
    bool exited = false;
    for (int k = 0; k < 80; ++k) {
        const float previous = t;
        t += stepLength;
        stepLength *= 1.07f;
        if (t > cb->ReflectionDistance) return 0.0f;
        const float3 q = origin + direction * t;
        if (q.z <= 0.05f) return 0.0f;
        const float2 pixel = ProjectToPixel(q, cb);
        if (!OnScreen(pixel, cb)) { exited = true; break; }
        lastT = t;
        const float sceneZ = LinearSceneDepth(int2(pixel), cb, SceneDepth);
        if (sceneZ < 1.0e8f && q.z > sceneZ && q.z - sceneZ < max(2.0f * stepLength, 0.25f)) {
            float lo = previous;
            float hi = t;
            for (int r = 0; r < 6; ++r) {
                const float mid = 0.5f * (lo + hi);
                const float3 m = origin + direction * mid;
                if (m.z > LinearSceneDepth(int2(ProjectToPixel(m, cb)), cb, SceneDepth)) hi = mid;
                else lo = mid;
            }
            const float3 h = origin + direction * hi;
            const float2 hitPixel = ProjectToPixel(h, cb);
            if (dot(ToView(SceneNormalWorld(int2(hitPixel), cb, SceneNormal), cb), direction) > 0.1f)
                continue;
            hitColor = SampleSceneGlossy(hitPixel, coneTan * hi * focal / max(h.z, 0.05f), cb,
                                         SceneColor, LinearSampler);
            return facing;
        }
    }
    if (!exited || lastT < 0.0f) return 0.0f;

    const float3 q = origin + direction * lastT;
    const float2 exitPixel = ProjectToPixel(q, cb);
    const float exitZ = LinearSceneDepth(int2(exitPixel), cb, SceneDepth);
    hitColor = SampleSceneGlossy(exitPixel, coneTan * lastT * focal / max(q.z, 0.05f), cb,
                                 SceneColor, LinearSampler);
    if (exitZ > 1.0e8f) return facing;
    const float ahead = exitZ - q.z;
    if (ahead <= 0.0f) return facing;
    return facing * exp(-(ahead / max(direction.z, 1.0e-3f)) / 3.0f);
}

static float3 WetSurface(float3 colour, float2 pixel, float sceneZ, float3 viewWorld, float wet,
                         constant ParticleShadeConstants* cb, texture2d<float> SceneDepth,
                         texture2d<float> SceneColor, sampler LinearSampler,
                         texture2d<float> SceneNormal, texturecube<float> EnvironmentMap,
                         float EnvMaxMip) {
    const float pores = saturate(wet * 2.0f);
    const float film = smoothstep(0.45f, 1.0f, wet);
    const float3 darkened = colour * mix(1.0f, 0.5f, pores);
    if (film <= 0.0f) return darkened;
    const float3 up = float3(0.0f, 1.0f, 0.0f);
    const float cosine = saturate(dot(up, -viewWorld));
    const float fresnel = (0.02f + 0.98f * powr(1.0f - cosine, 5.0f)) * film;
    const float3 r = reflect(viewWorld, up);
    float3 hit;
    const float hitWeight = TraceReflection(ViewPosition(pixel, sceneZ, cb), ToView(r, cb), 0.04f,
                                            hit, cb, SceneDepth, SceneColor, LinearSampler, SceneNormal);
    const float3 reflected = mix(EnvRadiance(r, 1.0f, cb, LinearSampler, EnvironmentMap, EnvMaxMip),
                                 hit, float3(hitWeight));
    return mix(darkened, reflected, float3(fresnel));
}

static float3 PoolSurfaceBehind(float3 pointWorld, float3 directionWorld, float3 sunWorld,
                                float3 sunDown, float time, float3 skyAmbient,
                                constant ParticleShadeConstants* cb, texture2d<float> SceneDepth,
                                texture2d<float> SceneColor, sampler LinearSampler,
                                texture2d<float> SceneNormal, uint2 FluidSize,
                                texture2d<float> SurfaceDepth, texture2d<float> FluidThickness,
                                texturecube<float> EnvironmentMap, float EnvMaxMip,
                                const device float* CausticField, texture2d<float> SceneAlbedo,
                                texture2d<float> SceneShadow) {
    float lost;
    const float distanceWorld = length(pointWorld - CameraPosition(cb));
    const float2 g = RippleGradient(pointWorld.xz, time, distanceWorld / Focal(cb),
                                    cb->RippleParams.x * cb->RippleFlow.y, lost, cb);
    const float3 n = normalize(float3(-g.x, 1.0f, -g.y));
    const float3 pView = ToView(pointWorld - CameraPosition(cb), cb);
    const float3 rWorld = reflect(directionWorld, n);
    float3 hitColour;
    const float hitWeight = TraceReflection(pView, ToView(rWorld, cb), 0.02f, hitColour, cb,
                                            SceneDepth, SceneColor, LinearSampler, SceneNormal);
    const float3 reflected = mix(EnvRadiance(rWorld, 0.0f, cb, LinearSampler, EnvironmentMap, EnvMaxMip),
                                 hitColour, float3(hitWeight));
    float3 tWorld = refract(directionWorld, n, 1.0f / 1.33f);
    if (dot(tWorld, tWorld) < 1.0e-6f) tWorld = directionWorld;
    const RefractionHit hit = MarchRefraction(pView, ToView(tWorld, cb), 4.0f, pointWorld,
                                              ProjectToPixel(pView, cb), cb, SceneDepth, FluidSize,
                                              SurfaceDepth, FluidThickness);
    float3 lightInfo;
    const float3 below = SubmergedRadiance(hit, pointWorld.y, sunWorld, sunDown, time, lightInfo,
                                           cb, SceneColor, LinearSampler, SceneNormal,
                                           CausticField, SceneAlbedo, SceneShadow);
    const float3 transmit = exp(-cb->FluidTint.rgb * max(hit.distanceMetres, 0.05f));
    const float3 refracted = below * transmit +
                             InScatter(directionWorld, sunWorld, sunDown, 1.0f, skyAmbient, cb) *
                                 (float3(1.0f) - transmit);
    const float fresnel = 0.02f + 0.98f * powr(1.0f - saturate(dot(n, -directionWorld)),
                                               max(cb->FresnelPower, 1.0f));
    return mix(refracted, reflected, float3(fresnel));
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    threadgroup float3 g_skyIrradiance;
    constant ParticleShadeConstants* cb = args.ubo0;
    const bool shade = cb->Mode != 0u;
    const bool inRange = id.x < cb->OutputWidth && id.y < cb->OutputHeight;
    const bool xFirst = (id.x & 7u) == 0u;
    const bool computeSky = shade && inRange &&
        (xFirst ? (id.y & 7u) == 0u : ((id.x + 1u) & 7u) == 0u);
    float EnvMaxMip = 0.0f;
    float3 skyAmbient;
    ComputeSkyIrradiance(computeSky, skyAmbient, cb, args.smp4, args.tex7, EnvMaxMip, g_skyIrradiance);

    if (!inRange) return;
    if (cb->Mode == 0u) return;   // Splat mode: leave the splat target untouched.

    const uint2 FluidSize = uint2(args.tex1.get_width(), args.tex1.get_height());
    EnvMaxMip = float(max(args.tex7.get_num_mip_levels(), 1u) - 1u);

    const uint2 imagePixel = uint2(id.x, id.y);
    const int2 base = int2(id.xy);
    const float2 pixelCentre = float2(id.xy) + 0.5f;
    const float particleRadius = max(cb->ShadeParams.y, 1.0e-3f);
    const float time = cb->ShadeParams.z;

    // Secondary particles splatted this frame: read, then clear for the next frame.
    const uint wwBase = (id.x + id.y * cb->OutputWidth) * 4u;
    const float sprayCover = float(args.rw14[wwBase + 0u]) / 4096.0f;
    const float foamCover = float(args.rw14[wwBase + 1u]) / 4096.0f;
    const float bubbleCover = float(args.rw14[wwBase + 2u]) / 4096.0f;
    const float sparkle = float(args.rw14[wwBase + 3u]) / 65535.0f;
    if (sprayCover > 0.0f) args.rw14[wwBase + 0u] = 0u;
    if (foamCover > 0.0f) args.rw14[wwBase + 1u] = 0u;
    if (bubbleCover > 0.0f) args.rw14[wwBase + 2u] = 0u;
    if (sparkle > 0.0f) args.rw14[wwBase + 3u] = 0u;

    const float3 sunWorld = normalize(ToWorld(normalize(cb->SunDirection.xyz), cb));
    float3 sunDown = refract(-sunWorld, float3(0.0f, 1.0f, 0.0f), 1.0f / 1.33f);
    if (dot(sunDown, sunDown) < 1.0e-6f || sunWorld.y <= 0.0f) sunDown = float3(0.0f, -1.0f, 0.0f);
    const float sprayAlpha = saturate(1.0f - exp(-2.5f * sprayCover)) * saturate(cb->FoamParams.w);

    float z;
    float4 thicknessData;
    SampleFluid(pixelCentre, z, thicknessData, cb, FluidSize, args.tex1, args.tex2);
    const float sceneZ = LinearSceneDepth(base, cb, args.tex6);
    const bool hasWater = z > 0.0f && thicknessData.a > 0.001f && z < sceneZ - 0.002f;

    if (!hasWater) {
        // An opaque pixel or the sky: a wet deck, and secondary spray in front of it.
        float wet = 0.0f;
        float3 colour = SampleScene(pixelCentre, cb, args.tex3, args.smp4);
        if (sceneZ < 1.0e8f && cb->WetParams.w > 0.0f) {
            const float3 world = CameraPosition(cb) + ToWorld(ViewPosition(pixelCentre, sceneZ, cb), cb);
            const float3 n = SceneNormalWorld(base, cb, args.tex9);
            if (n.y > 0.6f && world.y > cb->PoolMin.y + 0.2f) {
                wet = saturate((WetnessAt(world.xz, cb, args.ro13) * cb->WetParams.w - 0.01f) / 0.99f);
                if (wet > 0.001f)
                    colour = WetSurface(colour, pixelCentre, sceneZ,
                                        normalize(world - CameraPosition(cb)), wet, cb,
                                        args.tex6, args.tex3, args.smp4, args.tex9, args.tex7, EnvMaxMip);
            }
        }
        if (cb->DebugView == 9u) { args.tex5.write(float4(wet, wet, wet, 1.0f), imagePixel); return; }
        if (wet <= 0.001f && sprayAlpha <= 0.001f) {
            if (cb->ShadeParams.x > 0.5f) args.tex5.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
            return;
        }
        const float3 spray = WhitewaterLight(sunWorld, 1.0f, skyAmbient, cb);
        if (wet > 0.001f) args.tex5.write(float4(mix(colour, spray, float3(sprayAlpha)), 1.0f), imagePixel);
        else args.tex5.write(float4(spray, sprayAlpha), imagePixel);
        return;
    }

    // ---- Geometry ----
    const float3 p = ViewPosition(pixelCentre, z, cb);
    const float3 view = normalize(p);
    const float3 toCamera = -view;
    const float texelPixels = max(float(cb->OutputHeight) / float(max(FluidSize.y, 1u)), 1.0f);
    const int stencil = clamp(int(cb->NormalStep * texelPixels + 0.5f), 1, 16);
    const float edge = 2.0f * particleRadius * max(cb->NormalStep, 1.0f);
    float3 tangentX = Tangent(base, p, z, int2(stencil, 0), edge, cb, FluidSize, args.tex1, args.tex2);
    float3 tangentY = Tangent(base, p, z, int2(0, stencil), edge, cb, FluidSize, args.tex1, args.tex2);
    const float normalScale = max(cb->NormalScale, 0.0f);
    tangentX.x *= normalScale; tangentX.y *= normalScale;
    tangentY.x *= normalScale; tangentY.y *= normalScale;
    if (length(tangentX) < 1e-6f) tangentX = float3(1.0f, 0.0f, 0.0f);
    if (length(tangentY) < 1e-6f) tangentY = float3(0.0f, -1.0f, 0.0f);
    float3 macroNormal = normalize(cross(tangentX, tangentY));
    if (dot(macroNormal, toCamera) < 0.0f) macroNormal = -macroNormal;

    // Surfel splatting (Mode 2): the front layer's blended ellipsoid normal.
    if (cb->Mode == 2u) {
        const float4 surfel = SampleFluidNormal(pixelCentre, cb, FluidSize, args.tex1, args.tex2, args.tex15);
        const float len = length(surfel.xyz);
        if (len > 1.0e-3f) {
            float3 n = surfel.xyz / len;
            if (dot(n, toCamera) < 0.0f) n = -n;
            macroNormal = normalize(mix(macroNormal, n, float3(saturate(surfel.w * 4.0f))));
        }
    }

    // Whitewater carried by the fluid particles on this ray.
    const float chordRaw = max(thicknessData.r, 1.0e-4f);
    const float4 aux = LoadAux(pixelCentre, cb, FluidSize, args.ro11);
    const float foamFluid = aux.x;
    const float aeration = saturate(aux.y / chordRaw);
    const float agitation = saturate(aux.z / chordRaw);
    const float sprayFluid = saturate(aux.w / chordRaw);

    // Ripples on water that faces up, as strong as the local flow is agitated.
    const float3 viewWorld = ToWorld(view, cb);
    const float3 surfaceWorld = CameraPosition(cb) + ToWorld(p, cb);
    const float3 macroWorld = ToWorld(macroNormal, cb);
    const float metresPerPixel = z / Focal(cb) / max(abs(dot(macroNormal, toCamera)), 0.08f);
    const float rippleWeight = smoothstep(0.75f, 0.95f, macroWorld.y) *
                               saturate(1.0f - length(p) / max(cb->RippleParams.w, 0.01f));
    const float slope = cb->RippleParams.x * mix(cb->RippleFlow.y, 1.0f + cb->RippleFlow.x, agitation) *
                        rippleWeight;
    float3 normal = macroNormal;
    float lostVariance = 0.0f;
    if (slope > 0.0f) {
        const float2 g = RippleGradient(surfaceWorld.xz, time, metresPerPixel, slope, lostVariance, cb);
        normal = normalize(ToView(normalize(macroWorld + float3(-g.x, 0.0f, -g.y)), cb));
        if (dot(normal, toCamera) < 0.02f) normal = macroNormal;
    }
    lostVariance *= cb->RippleFlow.z;

    if (cb->DebugView == 1u) { args.tex5.write(float4(normal * 0.5f + 0.5f, 1.0f), imagePixel); return; }
    if (cb->DebugView == 2u) { args.tex5.write(float4(float3(saturate(z / 12.0f)), 1.0f), imagePixel); return; }

    // ---- Water column and refraction ----
    const float gap = sceneZ < 1.0e8f ? max(sceneZ - z, 0.0f) / max(view.z, 0.05f) : 1.0e4f;
    const float chord = chordRaw * max(cb->ThicknessScale, 0.0f);
    const float filled = smoothstep(0.45f, 0.8f, chord / max(gap, 1.0e-3f));
    const float sunVisibility = SurfaceSunVisibility(surfaceWorld, sunDown, cb, args.tex6, args.tex10);

    float3 transmitted = refract(view, normal, 1.0f / 1.33f);
    if (dot(transmitted, transmitted) < 1e-6f) transmitted = view;
    const float bend = saturate(cb->Refraction) * mix(0.3f, 1.0f, filled);
    const float3 bent = normalize(mix(view, transmitted, float3(bend)));
    const float boxExit = PoolBoxExit(surfaceWorld, ToWorld(bent, cb), cb);
    const float marchLength = clamp(max(gap * 1.2f + 0.2f, boxExit < 100.0f ? boxExit * 1.1f + 0.1f : 0.0f),
                                    0.3f, max(cb->MaxTravel, 0.3f) * 2.0f);
    const RefractionHit hit = MarchRefraction(p, bent, marchLength, surfaceWorld, pixelCentre, cb,
                                              args.tex6, FluidSize, args.tex1, args.tex2);
    float3 lightInfo;
    float3 background = SubmergedRadiance(hit, surfaceWorld.y, sunWorld, sunDown, time, lightInfo,
                                          cb, args.tex3, args.smp4, args.tex9, args.ro12,
                                          args.tex8, args.tex10);
    const float waterPath = mix(chord, max(hit.distanceMetres, chord), filled);

    // Water in the air over the pool: the pool surface behind it is a second interface.
    if (filled < 0.5f) {
        const float3 bentWorld = ToWorld(bent, cb);
        if (bentWorld.y < -0.02f) {
            const float tPlane = (cb->PoolMin.w - surfaceWorld.y) / bentWorld.y;
            const float3 planePoint = surfaceWorld + bentWorld * tPlane;
            const bool overPool = planePoint.x > cb->PoolMin.x && planePoint.x < cb->PoolMax.x &&
                                  planePoint.z > cb->PoolMin.z && planePoint.z < cb->PoolMax.z;
            if (tPlane > chord && overPool && (hit.visible < 0.5f || tPlane < hit.distanceMetres))
                background = mix(background,
                                 PoolSurfaceBehind(planePoint, bentWorld, sunWorld, sunDown, time,
                                                   skyAmbient, cb, args.tex6, args.tex3, args.smp4,
                                                   args.tex9, FluidSize, args.tex1, args.tex2,
                                                   args.tex7, EnvMaxMip, args.ro12, args.tex8,
                                                   args.tex10),
                                 float3(saturate(1.0f - 2.0f * filled)));
        }
    }

    // Beer-Lambert over the water path; entrained air scatters (milky) and blocks the view.
    const float air = saturate(aeration * cb->ScatterParams.w + bubbleCover * cb->FoamParams.z * 0.3f);
    const float3 transmittance = exp(-waterPath * max(cb->FluidTint.rgb, float3(0.0f))) *
                                 (1.0f - 0.85f * air);
    const float3 whitewaterLight = WhitewaterLight(sunWorld, sunVisibility, skyAmbient, cb);
    const float3 inscatter = mix(InScatter(viewWorld, sunWorld, sunDown, sunVisibility, skyAmbient, cb),
                                 whitewaterLight * 0.8f, float3(air));
    float3 refracted = background * transmittance + (float3(1.0f) - transmittance) * inscatter;
    refracted += whitewaterLight * ((sparkle * 1.5f + bubbleCover * 0.15f) * saturate(cb->FoamParams.z));

    if (cb->DebugView == 3u) { args.tex5.write(float4(float3(saturate(waterPath / 4.0f)), 1.0f), imagePixel); return; }
    if (cb->DebugView == 4u) { args.tex5.write(float4(float3(thicknessData.a), 1.0f), imagePixel); return; }
    if (cb->DebugView == 6u) { args.tex5.write(float4(refracted, 1.0f), imagePixel); return; }
    if (cb->DebugView == 7u) {
        args.tex5.write(float4(saturate(foamFluid + foamCover), air,
                               saturate(sprayFluid + sprayCover), 1.0f), imagePixel);
        return;
    }
    if (cb->DebugView == 8u) { args.tex5.write(float4(lightInfo, 1.0f), imagePixel); return; }

    // ---- Reflection ----
    const float coneTan = 0.015f + 2.0f * sqrt(lostVariance);
    const float3 reflectedView = reflect(view, normal);
    const float3 reflectedWorld = ToWorld(reflectedView, cb);

    const float3 fresnelNormal = normalize(macroNormal + normal);
    const float cosine = saturate(dot(fresnelNormal, toCamera));
    const float fresnel = 0.02f + 0.98f * powr(1.0f - cosine, max(cb->FresnelPower, 1.0f));

    const float ssrWeight = smoothstep(FresnelGatingF0, FresnelGatingF1, fresnel);
    float3 hitColor = float3(0.0f, 0.0f, 0.0f);
    float hitWeight = 0.0f;
    if (ssrWeight > 0.0f)
        hitWeight = TraceReflection(p, reflectedView, coneTan, hitColor, cb, args.tex6, args.tex3,
                                    args.smp4, args.tex9);
    const float envMip = clamp(log2(max(coneTan * 256.0f, 1.0f)), 0.0f, EnvMaxMip);
    const float3 reflected = mix(
        EnvRadiance(reflectedWorld, envMip, cb, args.smp4, args.tex7, EnvMaxMip),
        hitColor, float3(hitWeight * ssrWeight));
    if (cb->DebugView == 5u) { args.tex5.write(float4(reflected, 1.0f), imagePixel); return; }

    float3 color = mix(refracted, reflected, float3(saturate(fresnel)));

    // Sun glint: normalised Blinn-Phong whose lobe widens by the unresolved slope variance.
    const float3 sun = normalize(cb->SunDirection.xyz);
    const float3 halfVector = normalize(sun + toCamera);
    const float baseExponent = max(cb->ShadeParams.w, 8.0f);
    const float roughness2 = 2.0f / (baseExponent + 2.0f) + 2.0f * lostVariance;
    const float exponent = max(2.0f / roughness2 - 2.0f, 4.0f);
    const float glint = powr(saturate(dot(normal, halfVector)), exponent) * (exponent + 8.0f) / (8.0f * PI);
    color += cb->SunColor.rgb * glint * cb->Specular * fresnel * sunVisibility *
             saturate(dot(normal, sun) * 4.0f);

    // Thin crests and sheets seen toward the sun glow: sunlight passing through the water.
    const float thin = (1.0f - filled) * exp(-chord * 1.5f) * (1.0f - exp(-chord * 6.0f));
    const float forward = PhaseRelative(dot(sunWorld, viewWorld), 0.6f);
    color += cb->SunColor.rgb * cb->FluidColor.rgb *
             (cb->LightParams.w * 0.6f * thin * forward * sunVisibility * (1.0f - fresnel));

    // The meniscus where the water meets a wall.
    const float contact = (1.0f - smoothstep(0.004f, 0.035f, gap)) * filled * cb->LightParams.z;
    color = mix(color, color * 1.25f + skyAmbient * 0.08f, float3(saturate(contact)));

    // Surface foam: the solver's carried foam plus the secondary foam density, drawn as lace.
    const float foamCoverage = saturate(1.0f - exp(-(foamFluid * 1.2f + foamCover * 1.5f)));
    if (foamCoverage > 0.02f && cb->FoamParams.x > 0.0f) {
        const float cellPixels = cb->FoamParams.y * Focal(cb) / max(z, 0.1f);
        const float lace = FoamLace(surfaceWorld.xz, time, cellPixels, cb);
        const float foamMask = saturate(foamCoverage * (0.55f + 0.9f * (lace - 0.4f))) *
                               saturate(cb->FoamParams.x);
        color = mix(color, whitewaterLight * mix(0.85f, 1.0f, lace), float3(foamMask));
    }

    // Spray: isolated fluid particles classified by the solver.
    const float spray = smoothstep(0.15f, 0.6f, sprayFluid) * saturate(cb->Foam * 1.6f);
    color = mix(color, whitewaterLight, float3(spray * 0.9f));
    color = mix(color, whitewaterLight, float3(sprayAlpha));

    const float alpha = saturate(thicknessData.a) * (1.0f - 0.35f * spray);
    args.tex5.write(float4(color, max(alpha, sprayAlpha)), imagePixel);
}
