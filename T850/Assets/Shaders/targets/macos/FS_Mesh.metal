#include <metal_stdlib>
using namespace metal;

// Mesh fragment shader for macOS. COLOR4 stays RGBA16F, so emissive is written unchanged.

static float4 T850EncodeGbufferEmissive(float3 rgb) { return float4(rgb, 0.0f); }

#include "include/FS_MeshCommon.inc"
