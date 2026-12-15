#include <metal_stdlib>
using namespace metal;

struct VOut {
    float4 position [[position]];
    float2 uv;
};

constant float2 kPositions[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
// Texture row 0 is the top of the image, so uv.y = 0 at the top.
constant float2 kUVs[4] = { float2(0, 1), float2(1, 1), float2(0, 0), float2(1, 0) };

vertex VOut quad_vertex(uint vid [[vertex_id]], constant float2 &scale [[buffer(0)]]) {
    VOut out;
    out.position = float4(kPositions[vid] * scale, 0, 1);
    out.uv = kUVs[vid];
    return out;
}

fragment float4 quad_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    // Nearest filtering: hard pixels, never blurred.
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    return tex.sample(s, in.uv);
}
