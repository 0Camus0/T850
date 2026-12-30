#include <metal_stdlib>
using namespace metal;

// T850-THREADGROUP: 64 1 1

struct FluidConstants {
    uint Width;
    uint Height;
    uint Depth;
    uint Iteration;
    float DeltaTime;
    float CellSize;
    float Viscosity;
    float Gravity;
    float WindX;
    float WindY;
    float WindZ;
    float Damping;
    float SurfaceLevel;
    float TimeValue;
    float PressureScale;
    float Padding0;
    float OpenCeiling;
    float OpenCeilingPad0;
    float OpenCeilingPad1;
    float OpenCeilingPad2;
};

struct BodyLevelConstants {
    float BasinMinX;
    float BasinMinY;
    float BasinMinZ;
    float WaterPlaneY;
    float StepX;
    float StepY;
    float StepZ;
    uint BodyCount;
};

struct T850Args {
    constant FluidConstants* ubo0 [[id(0)]];
    constant BodyLevelConstants* ubo1 [[id(1)]];
    texture2d<float> tex2 [[id(2)]];
    texture3d<float> tex3 [[id(3)]];
    const device uint* ro4 [[id(4)]];
    const device float4* ro5 [[id(5)]];
    device float4* rw6 [[id(6)]];
};
kernel void CS(uint3 gid [[thread_position_in_grid]], constant T850Args& args [[buffer(0)]]) {
    constant FluidConstants* cb = args.ubo0;
    constant BodyLevelConstants* level = args.ubo1;
    if (gid.x >= level->BodyCount) return;
    const float4 body = args.ro5[gid.x];
    float4 result = float4(0.0f, 0.0f, 0.0f, 0.0f);
    if (body.w > 0.0f) {
        const float inner = body.w * 1.05f;
        const float outer = body.w * 2.0f + level->StepX;
        const int x0 = max((int)floor((body.x - outer - level->BasinMinX) / level->StepX), 0);
        const int x1 = min((int)ceil((body.x + outer - level->BasinMinX) / level->StepX), (int)cb->Width - 1);
        const int z0 = max((int)floor((body.z - outer - level->BasinMinZ) / level->StepZ), 0);
        const int z1 = min((int)ceil((body.z + outer - level->BasinMinZ) / level->StepZ), (int)cb->Depth - 1);
        const int bodyRow = clamp((int)((body.y - level->BasinMinY) / level->StepY), 0, (int)cb->Height - 1);
        float sumLevel = 0.0f, sumU = 0.0f, sumW = 0.0f, count = 0.0f;
        for (int z = z0; z <= z1; ++z) {
        for (int x = x0; x <= x1; ++x) {
            const float dx = level->BasinMinX + (float(x) + 0.5f) * level->StepX - body.x;
            const float dz = level->BasinMinZ + (float(z) + 0.5f) * level->StepZ - body.z;
            const float distance = sqrt(dx * dx + dz * dz);
            if (distance < inner || distance > outer) continue;
            const float surf = args.tex2.read(uint2((uint)x, (uint)z)).x;
            const int topRow = clamp((int)((level->WaterPlaneY + surf - level->BasinMinY) / level->StepY), 0, (int)cb->Height - 1);
            if (args.ro4[(uint)x + cb->Width * ((uint)topRow + cb->Height * (uint)z)] != 0u) continue;
            const float4 v = args.tex3.read(uint3((uint)x, (uint)min(topRow, bodyRow), (uint)z));
            sumLevel += surf;
            sumU += v.x;
            sumW += v.z;
            count += 1.0f;
        }}
        if (count > 0.0f) result = float4(sumLevel / count, sumU / count, sumW / count, count);
    }
    args.rw6[gid.x] = result;
}
