#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct PbfAnisotropyConstants {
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
};

struct T850Args {
    constant PbfAnisotropyConstants* ubo0 [[id(0)]];
    const device float4* ro1 [[id(1)]];
    const device uint* ro2 [[id(2)]];
    device float4* rw3 [[id(3)]];
    const device float4* ro4 [[id(4)]];
};

static constant uint PBFCellCapacity = 64u;
static constant float BURIED_NEIGHBOURS = 24.0f;
static constant float BURIED_OFFSET = 0.1f;

static void JacobiRotate(thread float& app, thread float& aqq, thread float& apq,
                         thread float& arp, thread float& arq,
                         thread float3& vp, thread float3& vq) {
    if (abs(apq) < 1.0e-14f) return;
    const float theta = 0.5f * (aqq - app) / apq;
    const float t = (theta >= 0.0f ? 1.0f : -1.0f) / (abs(theta) + sqrt(theta * theta + 1.0f));
    const float c = rsqrt(t * t + 1.0f);
    const float s = t * c;
    app -= t * apq;
    aqq += t * apq;
    apq = 0.0f;
    const float rp = arp;
    const float rq = arq;
    arp = c * rp - s * rq;
    arq = s * rp + c * rq;
    const float3 p = vp;
    const float3 q = vq;
    vp = c * p - s * q;
    vq = s * p + c * q;
}

kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant PbfAnisotropyConstants* cb = args.ubo0;
    const uint i = gid.x;
    if (i >= cb->ParticleCount) return;
    const float4 self = args.ro1[i];
    if (self.w < 0.5f) {
        args.rw3[i * 3u + 0u] = float4(0.0f, -1000.0f, 0.0f, 0.0f);
        args.rw3[i * 3u + 1u] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        args.rw3[i * 3u + 2u] = float4(0.0f, 0.0f, 0.0f, 1.0f);
        return;
    }
    const float3 xi = self.xyz;
    const uint cells = cb->GridX * cb->GridY * cb->GridZ;
    const float radius = max(cb->CellSize, 1.0e-4f);
    const float inv = 1.0f / radius;
    const int cx = clamp((int)floor((xi.x - cb->GridOriginX) * inv), 0, (int)cb->GridX - 1);
    const int cy = clamp((int)floor((xi.y - cb->GridOriginY) * inv), 0, (int)cb->GridY - 1);
    const int cz = clamp((int)floor((xi.z - cb->GridOriginZ) * inv), 0, (int)cb->GridZ - 1);
    float weightSum = 0.0f;
    float3 mean = float3(0.0f);
    float sxx = 0.0f, sxy = 0.0f, sxz = 0.0f, syy = 0.0f, syz = 0.0f, szz = 0.0f;
    float neighbours = 0.0f;
    const float r2Max = radius * radius;
    for (int dz = -1; dz <= 1; ++dz)
    for (int dy = -1; dy <= 1; ++dy)
    for (int dx = -1; dx <= 1; ++dx) {
        const int gx = cx + dx, gy = cy + dy, gz = cz + dz;
        if (gx < 0 || gy < 0 || gz < 0 || gx >= (int)cb->GridX || gy >= (int)cb->GridY || gz >= (int)cb->GridZ) continue;
        const uint cell = (uint)gx + cb->GridX * ((uint)gy + cb->GridY * (uint)gz);
        const uint count = min(args.ro2[cell], PBFCellCapacity);
        for (uint k = 0u; k < count; ++k) {
            const uint j = args.ro2[cells * PBFCellCapacity + cell * PBFCellCapacity + k];
            if (j >= cb->ParticleCount) continue;
            const float3 d = args.ro1[j].xyz - xi;
            const float r2 = dot(d, d);
            if (r2 >= r2Max) continue;
            const float q = sqrt(r2) * inv;
            const float w = 1.0f - q * q * q;
            weightSum += w;
            mean += w * d;
            sxx += w * d.x * d.x; sxy += w * d.x * d.y; sxz += w * d.x * d.z;
            syy += w * d.y * d.y; syz += w * d.y * d.z; szz += w * d.z * d.z;
            neighbours += 1.0f;
        }
    }
    const float invW = 1.0f / max(weightSum, 1.0e-6f);
    mean *= invW;
    float a00 = sxx * invW - mean.x * mean.x;
    float a01 = sxy * invW - mean.x * mean.y;
    float a02 = sxz * invW - mean.x * mean.z;
    float a11 = syy * invW - mean.y * mean.y;
    float a12 = syz * invW - mean.y * mean.z;
    float a22 = szz * invW - mean.z * mean.z;
    float3 v0 = float3(1.0f, 0.0f, 0.0f);
    float3 v1 = float3(0.0f, 1.0f, 0.0f);
    float3 v2 = float3(0.0f, 0.0f, 1.0f);
    for (int sweep = 0; sweep < 5; ++sweep) {
        JacobiRotate(a00, a11, a01, a02, a12, v0, v1);
        JacobiRotate(a00, a22, a02, a01, a12, v0, v2);
        JacobiRotate(a11, a22, a12, a01, a02, v1, v2);
    }
    const float referenceVariance = 0.15f * radius * radius;
    float3 stretch = sqrt(max(float3(a00, a11, a22), 0.0f) / referenceVariance);
    const float longest = clamp(max(stretch.x, max(stretch.y, stretch.z)), 1.0e-3f, max(cb->MaxStretch, 1.0f));
    stretch = clamp(stretch, longest / max(cb->MaxRatio, 1.0f), longest);
    const float full = saturate((neighbours - cb->SparseNeighbours) / max(cb->FullNeighbours - cb->SparseNeighbours, 1.0f));
    const float interiorRadius = max(cb->RadiusScale, 0.05f) * cb->Spacing;
    const float sparseRadius = max(cb->SparseScale, 0.05f) * cb->Spacing;
    float3 axes = mix(float3(sparseRadius, sparseRadius, sparseRadius), stretch * interiorRadius, full);
    const float lone = 1.0f - saturate((neighbours - cb->SparseNeighbours) * 0.5f);
    const float speed = length(args.ro4[i].xyz);
    const float keep = 1.0f - lone * (1.0f - smoothstep(0.3f, 1.2f, speed));
    if (keep < 0.1f) {
        args.rw3[i * 3u + 0u] = float4(xi, -1.0f);
        args.rw3[i * 3u + 1u] = float4(0.0f, 0.0f, 0.0f, 0.0f);
        args.rw3[i * 3u + 2u] = float4(0.0f, 0.0f, neighbours, 1.0f - full);
        return;
    }
    axes *= keep;
    const float3 centre = xi + cb->Smoothing * full * mean;
    const float3 invA2 = 1.0f / max(axes * axes, 1.0e-8f);
    const float m00 = invA2.x * v0.x * v0.x + invA2.y * v1.x * v1.x + invA2.z * v2.x * v2.x;
    const float m01 = invA2.x * v0.x * v0.y + invA2.y * v1.x * v1.y + invA2.z * v2.x * v2.y;
    const float m02 = invA2.x * v0.x * v0.z + invA2.y * v1.x * v1.z + invA2.z * v2.x * v2.z;
    const float m11 = invA2.x * v0.y * v0.y + invA2.y * v1.y * v1.y + invA2.z * v2.y * v2.y;
    const float m12 = invA2.x * v0.y * v0.z + invA2.y * v1.y * v1.z + invA2.z * v2.y * v2.z;
    const float m22 = invA2.x * v0.z * v0.z + invA2.y * v1.z * v1.z + invA2.z * v2.z * v2.z;
    const float bound = max(axes.x, max(axes.y, axes.z));
    const bool buried = neighbours >= BURIED_NEIGHBOURS && length(mean) <= BURIED_OFFSET * radius;
    const float storedNeighbours = buried ? -neighbours : neighbours;
    args.rw3[i * 3u + 0u] = float4(centre, bound);
    args.rw3[i * 3u + 1u] = float4(m00, m01, m02, m11);
    args.rw3[i * 3u + 2u] = float4(m12, m22, storedNeighbours, 1.0f - full);
}
