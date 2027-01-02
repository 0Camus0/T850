// RGBA8 colour + shared exponent in alpha.
//  Input is clamped to [0, 65504] per channel; NaN -> 0. E (alpha byte) = 0 => zero.
//  Otherwise E = e + 64, e = ceil(log2(max(rgb))) clamped to [-63, 16] (E in 1..80).
//  rgb8 = round(rgb / 2^e * 255) per channel, stored as rgb8/255 in R,G,B.
static bool T850IsNan(float v) {
    // Metal compiles with fast math, where isnan() may be optimized away: test the bits.
    return (as_type<uint>(v) & 0x7fffffffu) > 0x7f800000u;
}
static float T850ClampEmissive(float v) {
    return T850IsNan(v) ? 0.0f : clamp(v, 0.0f, 65504.0f);
}
static float4 T850EncodeEmissive(float3 c) {
    c = float3(T850ClampEmissive(c.r), T850ClampEmissive(c.g), T850ClampEmissive(c.b));
    float m = max(c.r, max(c.g, c.b));
    if (!(m > 0.0f)) return float4(0.0f);
    float e = clamp(ceil(log2(m)), -63.0f, 16.0f);
    float3 mi = clamp(floor(c * exp2(-e) * 255.0f + 0.5f), 0.0f, 255.0f);
    float E = e + 64.0f; // 1..80
    return float4(mi / 255.0f, E / 255.0f);
}
static float3 T850DecodeEmissive(float4 p) {
    float E = min(floor(p.a * 255.0f + 0.5f), 80.0f); // decoder clamp keeps exp2 safe
    if (E <= 0.0f) return float3(0.0f);
    float3 m = floor(p.rgb * 255.0f + 0.5f);
    return (m / 255.0f) * exp2(E - 64.0f);
}
