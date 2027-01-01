// The post process, which changes the finished picture of the 3D view. Like ShaderMaterial.h it isn't part of the app's
// build: ShaderProgram.swift compiles it on the iPad, with the graph's code where GeneratedShader.h is included.
// HAS_NODES says whether that code has shaderPost or shaderNode.
#include <metal_stdlib>
using namespace metal;

// Must match PostUniforms in ScenePicture.swift.
struct PostUniforms {
    float4 info; // seconds, -, the picture's size in pixels
    float4 lens; // turns depth into distance
};

/// The finished picture, as the graph's code reads it. Places go from 0 to 1, from the top left.
struct SceneView {
    texture2d<float> color;
    depth2d<float> depth;
    texture2d<float> normal;
    float4 lens;
    float2 size;

    uint2 Pixel(float2 uv) { return uint2(clamp(uv * size, float2(0.0), size - 1.0)); }
    float4 Color(float2 uv) {
        constexpr sampler smoothSampler(filter::linear, address::clamp_to_edge);
        return float4(color.sample(smoothSampler, uv).rgb, 1.0);
    }
    /// In meters. Where there's nothing it's as far as it gets.
    float Depth(float2 uv) {
        float d = depth.read(Pixel(uv));
        return d >= 1.0 ? 100000.0 : min((lens.x - d * lens.y) / (lens.z - d * lens.w), 100000.0);
    }
    /// In the axes the app shows, where Z is up.
    float3 Normal(float2 uv) {
        float4 n = normal.read(Pixel(uv));
        return n.a > 0.5 ? normalize(n.xyz * 2.0 - 1.0) : float3(0.0);
    }
};

#include "GeneratedShader.h"

struct PostVertex {
    float4 position [[position]];
    float2 uv;
};

/// One triangle over all of what's drawn on. `part`: which part of the picture that shows, as origin and size.
vertex PostVertex post_vertex(uint vid [[vertex_id]], constant float4& part [[buffer(0)]]) {
    float2 at = float2(vid == 1 ? 2.0 : 0.0, vid == 2 ? 2.0 : 0.0);
    PostVertex o;
    o.position = float4(at.x * 2.0 - 1.0, 1.0 - at.y * 2.0, 0.0, 1.0);
    o.uv = part.xy + at * part.zw;
    return o;
}

#define POST_ARGUMENTS PostVertex in [[stage_in]], \
    texture2d<float> color [[texture(0)]], depth2d<float> depth [[texture(1)]], texture2d<float> normal [[texture(2)]], \
    texture2d<float> picture0 [[texture(24)]], texture2d<float> picture1 [[texture(25)]], \
    texture2d<float> picture2 [[texture(26)]], texture2d<float> picture3 [[texture(27)]], \
    texture2d<float> picture4 [[texture(28)]], texture2d<float> picture5 [[texture(29)]], \
    constant float4 *V [[buffer(7)]], constant PostUniforms& u [[buffer(8)]]

#define PICTURE(T) { T, float4(0.0), 1.0f, 1.0f, 0.0f, 0.0f }
// The point, the picture and the graph's own pictures. There are no layers here, so their maps stay empty.
#define POST_START \
    ShaderPoint at = {}; \
    at.UV = in.uv; \
    at.Time = u.info.x; \
    at.TextureSize = u.info.zw; \
    SceneView scene = { color, depth, normal, u.lens, u.info.zw }; \
    ShaderMaps maps = { \
        PICTURE(picture0), PICTURE(picture0), PICTURE(picture0), PICTURE(picture0), \
        PICTURE(picture0), PICTURE(picture0), PICTURE(picture0), PICTURE(picture0), \
        PICTURE(picture0), PICTURE(picture1), PICTURE(picture2), PICTURE(picture3), PICTURE(picture4), PICTURE(picture5) };

struct PostPixel {
    float4 color [[color(0)]];
    /// The model's own, so what's drawn afterwards still goes behind it.
    float depth [[depth(any)]];
};

#if !HAS_NODES
fragment PostPixel post_fragment(POST_ARGUMENTS) {
    POST_START
    PostPixel o;
    o.color = float4(saturate(shaderPost(at, maps, scene, V)), 1.0);
    o.depth = depth.read(uint2(in.position.xy));
    return o;
}
#else
/// As in shader_node_fragment, and 6: a distance.
static float4 shownNode(float4 v, int look) {
    if (look == 5) { return v; }
    if (look == 6) { return float4(float3(saturate(v.x / (v.x + 3.0))), 1.0); }
    if (look == 0) { return float4(float3(saturate(v.x)), 1.0); }
    if (look == 1) { return float4(saturate(v.xyz), 1.0); }
    if (look == 3) { return float4(v.xyz * 0.5 + 0.5, 1.0); }
    return float4(mix(float3(0.2), saturate(v.rgb), saturate(v.a)), 1.0);
}

fragment PostPixel post_node_fragment(POST_ARGUMENTS, constant int4& pick [[buffer(9)]]) {
    POST_START
    PostPixel o;
    o.color = shownNode(shaderNode(pick.x, at, maps, scene, V), pick.y);
    o.depth = depth.read(uint2(in.position.xy));
    return o;
}

fragment float4 post_thumbnail_fragment(POST_ARGUMENTS, constant int4& pick [[buffer(9)]]) {
    POST_START
    return shownNode(shaderNode(pick.x, at, maps, scene, V), pick.y);
}
#endif
