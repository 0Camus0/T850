#include <metal_stdlib>
using namespace metal;

#include "include/GBufferEmissive.inc"

// Mesh fragment shader for iOS. COLOR4 is RGBA8 with a shared exponent in alpha, so emissive is packed.

static float4 T850EncodeGbufferEmissive(float3 rgb) { return T850EncodeEmissive(rgb); }

#include "include/FS_MeshCommon.inc"
