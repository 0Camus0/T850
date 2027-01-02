#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 8 8 1

struct ParticleSphereConstants {
    uint OutputWidth;
    uint OutputHeight;
    uint ParticleCount;
    uint Style;            // 0 water, 1 wireframe, 2 flat, 3 lit spheres
    float Radius;
    float Opacity;
    float ProjScaleY;       // Projection.m[1][1]
    float Ambient;          // hemisphere ambient strength (spheres)
    float ProjA;            // Projection.m[2][2], scene depth linearisation
    float ProjB;            // Projection.m[3][2]
    float Refraction;       // refracted path per metre of thickness
    float Specular;
    float FresnelPower;
    float ThicknessScale;
    float InvPackingFactor;
    float Pad0;
    float4 SunDirection;    // view space, toward the light
    float4 SunColor;        // rgb * intensity
    float4 SkyColor;        // sky colour when no sky is on screen; sphere ambient
    float4 WorldUp;         // world +Y in view space
    float4 FluidTint;       // per-metre absorption * absorption scale
    float4 FluidColor;      // scattered fluid colour
    float4 Color0;          // colour ramp (spheres); buffer particles use the first third
    float4 Color1;
    float4 Color2;
    float4 Color3;
};

struct T850Args {
    constant ParticleSphereConstants* ubo0 [[id(0)]];
    const device uint* ro2 [[id(1)]];                 // Keys
    texture2d<float, access::write> tex3 [[id(2)]];   // OutputTexture
    const device float4* ro1 [[id(3)]];               // Projected
};

#define KEY_INDEX_MASK ((1u << 17u) - 1u)
#define MAX_SPLAT_PX 64.0f

static float Hash(uint n) {
    n = (n << 13u) ^ n;
    n = n * (n * n * 15731u + 789221u) + 1376312589u;
    return float(n & 0x7fffffffu) / 2147483647.0f;
}

static float3 RampColor(float t, constant ParticleSphereConstants* cb) {
    t = saturate(t);
    const float s = t * 3.0f;
    const uint k = min((uint)floor(s), 2u);
    const float f = s - float(k);
    const float3 a = k == 0u ? cb->Color0.rgb : (k == 1u ? cb->Color1.rgb : cb->Color2.rgb);
    const float3 b = k == 0u ? cb->Color1.rgb : (k == 1u ? cb->Color2.rgb : cb->Color3.rgb);
    return mix(a, b, f);
}

static float Focal(constant ParticleSphereConstants* cb) {
    return 0.5f * float(cb->OutputHeight) * max(cb->ProjScaleY, 1.0e-4f);
}

static float3 ViewPosition(float2 pixel, float z, constant ParticleSphereConstants* cb) {
    const float f = Focal(cb);
    return float3((pixel.x - 0.5f * float(cb->OutputWidth)) * z / f,
                  -(pixel.y - 0.5f * float(cb->OutputHeight)) * z / f, z);
}

static float4 ShadeSphere(uint index, float3 normal, float3 toCamera,
                          constant ParticleSphereConstants* cb) {
    const float3 albedo = RampColor(Hash(index * 2654435761u) * 0.35f, cb);
    const float3 sun = normalize(cb->SunDirection.xyz);
    const float diffuse = saturate(dot(normal, sun));
    const float up = dot(normal, cb->WorldUp.xyz) * 0.5f + 0.5f;
    const float3 ambient = cb->SkyColor.rgb * (cb->Ambient * mix(0.35f, 1.0f, up));
    const float3 halfVector = normalize(sun + toCamera);
    const float specular = powr(saturate(dot(normal, halfVector)), 48.0f) * 0.4f;
    const float rim = powr(1.0f - saturate(dot(normal, toCamera)), 4.0f) * 0.3f;
    const float3 color = albedo * (cb->SunColor.rgb * diffuse + ambient) +
                         cb->SunColor.rgb * specular + cb->SkyColor.rgb * rim;
    return float4(color, saturate(cb->Opacity));
}

kernel void CS(uint3 id [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant ParticleSphereConstants* cb = args.ubo0;
    if (id.x >= cb->OutputWidth || id.y >= cb->OutputHeight) return;

    const uint2 imagePixel = uint2(id.x, id.y);
    const uint key = args.ro2[id.x + id.y * cb->OutputWidth];
    const uint index = key & KEY_INDEX_MASK;
    if (key == 0xFFFFFFFFu || index >= cb->ParticleCount) {
        args.tex3.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
        return;
    }
    const float4 proj = args.ro1[index];
    const float2 size = float2(float(cb->OutputWidth), float(cb->OutputHeight));
    const float2 pixelCentre = float2(id.xy) + 0.5f;
    const float r = min(proj.z, MAX_SPLAT_PX);
    const float2 offset = (pixelCentre - proj.xy * size) / max(r, 1.0e-3f);
    const float rho2 = dot(offset, offset);
    if (proj.z <= 0.0f || rho2 > 1.0f) {
        args.tex3.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
        return;
    }
    const float bulge = sqrt(1.0f - rho2);

    // Wireframe: an anti-aliased ring at the splat edge, transparent inside.
    if (cb->Style == 1u) {
        const float inner = max(1.0f - 2.0f / max(r, 2.0f), 0.0f);
        const float edge = 1.0f / max(r, 1.0f);
        const float ring = smoothstep(inner - edge, inner + edge, sqrt(rho2));
        const float3 tint = RampColor(Hash(index * 2654435761u) * 0.35f, cb);
        args.tex3.write(float4(tint, saturate(cb->Opacity) * ring), imagePixel);
        return;
    }
    // Flat: one hard-filled, unlit disc per particle, alpha = opacity.
    if (cb->Style == 2u) {
        const float3 tint = RampColor(Hash(index * 2654435761u) * 0.35f, cb);
        args.tex3.write(float4(tint, saturate(cb->Opacity)), imagePixel);
        return;
    }
    if (cb->Style == 3u) {
        // View space: x right, y up, z away from the camera. Pixel y grows down.
        const float3 normal = normalize(float3(offset.x, -offset.y, -bulge));
        const float3 toCamera = -normalize(ViewPosition(pixelCentre, 1.0f, cb));
        args.tex3.write(ShadeSphere(index, normal, toCamera, cb), imagePixel);
        return;
    }
    args.tex3.write(float4(0.0f, 0.0f, 0.0f, 0.0f), imagePixel);
}
