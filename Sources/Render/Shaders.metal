#include <metal_stdlib>
using namespace metal;
#include "../Nodes/Projection.h"
#include "BlendCommon.h"
#include "BlockRead.h"

#include "MaterialShading.h"

// Must match UVView.swift.
struct UVUniforms { float4 originSize; float4 viewSize; float4 fill; }; // viewSize.z: 1 = show texture raw, w: 1 = smooth texture

// MARK: - 3D mesh

vertex MeshOut mesh_vertex(uint vid [[vertex_id]],
                           const device Vertex* verts [[buffer(0)]],
                           constant FrameUniforms& frame [[buffer(1)]]) {
    Vertex v = verts[vid];
    MeshOut o;
    o.position = frame.viewProj * float4(v.position, 1.0);
    o.worldPos = v.position;
    o.normal = v.normal;
    o.tangent = v.tangent;
    o.uv = v.uv;
    return o;
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]],
                              bool front [[front_facing]],
                              texture2d<float> baseTex [[texture(0)]],
                              texture2d<float> roughTex [[texture(1)]],
                              texture2d<float> metalTex [[texture(2)]],
                              texture2d<float> opacityTex [[texture(3)]],
                              texture2d<float> normalTex [[texture(4)]],
                              texture2d<float> emissiveTex [[texture(5)]],
                              texture2d<float> aoTex [[texture(6)]],
                              texture2d<float> heightTex [[texture(7)]],
                              constant FrameUniforms& frame [[buffer(1)]],
                              constant float4 *surfaceFrame [[buffer(3)]],
                              device const float4 *surfaceCode [[buffer(4)]],
                              device const float4 *surfaceScene [[buffer(5)]],
                              array<texture2d<float>,16> surfaceImages [[texture(8)]],
                              constant LightingUniforms& lighting [[buffer(6)]],
                              constant MaterialUniforms& mat [[buffer(2)]]) {
    if (frame.params.y > 3.5) {
        float2 cell = floor(in.uv * frame.params.zw);
        float shade = fract((cell.x + cell.y) * 0.5) < 0.25 ? 0.57 : 0.18;
        return float4(shade,shade,shade,1);
    }
    if (frame.params.y > 2.5) { return front ? float4(0.18,0.42,1,1) : float4(1,0.18,0.12,1); }
    if (frame.params.y > 0.5) {
        float diffuse = abs(dot(normalize(in.normal), normalize(float3(0.4, 0.75, 0.6))));
        float3 clay = float3(0.70, 0.75, 0.80) * (0.42 + 0.58 * diffuse);
        return float4(clay, frame.params.y > 1.5 ? frame.params.z : 1.0);
    }
    int mode = int(mat.view.x + 0.5);
    PaintedLayers p = paintedLayers(in.uv, baseTex, roughTex, metalTex, opacityTex, normalTex, emissiveTex, aoTex, heightTex, mat);
    addLiveLayers(in, surfaceFrame, surfaceCode, surfaceImages, surfaceScene, mat, p);
    if ((mode == 0 || mode == 1) && skipsPass(p.opacity, mat)) { discard_fragment(); }
    float alpha = mat.view.w > 0.5 ? p.opacity : 1.0;

    switch (mode) {
        case 1: return float4(p.base, alpha);
        case 2: return float4(float3(p.rough), 1.0);
        case 3: return float4(float3(p.metal), 1.0);
        case 4: return float4(float3(p.opacity), 1.0);
        case 5: return float4(float3(p.height), 1.0);
        case 6: return float4(p.normal, 1.0);
        case 7: return float4(p.emissive, 1.0);
        case 8: return float4(float3(p.ao), 1.0);
        default: break;
    }

    LitSurface s = litLayers(p, mat);
    return float4(shadeSurface(in, s, bentNormal(in, front, s.normal), frame, lighting), alpha);
}

/// Which way the model faces, for a post process that asks (ViewportView+Post.swift).
fragment float4 mesh_normal_fragment(MeshOut in [[stage_in]],
                                     bool front [[front_facing]],
                                     texture2d<float> baseTex [[texture(0)]],
                                     texture2d<float> roughTex [[texture(1)]],
                                     texture2d<float> metalTex [[texture(2)]],
                                     texture2d<float> opacityTex [[texture(3)]],
                                     texture2d<float> normalTex [[texture(4)]],
                                     texture2d<float> emissiveTex [[texture(5)]],
                                     texture2d<float> aoTex [[texture(6)]],
                                     texture2d<float> heightTex [[texture(7)]],
                                     constant FrameUniforms& frame [[buffer(1)]],
                                     constant float4 *surfaceFrame [[buffer(3)]],
                                     device const float4 *surfaceCode [[buffer(4)]],
                                     device const float4 *surfaceScene [[buffer(5)]],
                                     array<texture2d<float>,16> surfaceImages [[texture(8)]],
                                     constant MaterialUniforms& mat [[buffer(2)]]) {
    if (frame.params.y > 0.5) { return keptNormal(normalize(in.normal) * (front ? 1.0 : -1.0)); }
    PaintedLayers p = paintedLayers(in.uv, baseTex, roughTex, metalTex, opacityTex, normalTex, emissiveTex, aoTex, heightTex, mat);
    addLiveLayers(in, surfaceFrame, surfaceCode, surfaceImages, surfaceScene, mat, p);
    if (skipsPass(p.opacity, mat)) { discard_fragment(); }
    return keptNormal(bentNormal(in, front, litLayers(p, mat).normal));
}

// Inspect a step: a node's result shown unlit, nearest. type: 0 value (broadcast to gray),
// 1 vector, 2 color (straight alpha, over dark gray).
static float3 inspectColor(texture2d<float> tex, float2 uv, int type) {
    uint2 size = uint2(tex.get_width(), tex.get_height());
    uint2 q = min(uint2(clamp(uv, 0.0, 1.0) * float2(size)), size - uint2(1));
    float4 v = tex.read(q);
    if (type == 0) { return float3(clamp(v.x, 0.0, 1.0)); }
    if (type == 3) { return v.xyz*0.5+0.5; }
    if (type == 1) { return clamp(v.xyz, 0.0, 1.0); }
    return mix(float3(0.2), clamp(v.rgb, 0.0, 1.0), clamp(v.a, 0.0, 1.0));
}

// frame.params.x: the node output's type.
fragment float4 mesh_override_fragment(MeshOut in [[stage_in]],
                                       texture2d<float> tex [[texture(0)]],
                                       constant float4 *surfaceFrame [[buffer(3)]],
                              device const float4 *surfaceCode [[buffer(4)]],
                              device const float4 *surfaceScene [[buffer(5)]],
                              array<texture2d<float>,16> surfaceImages [[texture(8)]],
                              constant FrameUniforms& frame [[buffer(1)]]) {
    if (surfaceFrame[0].x > 0) {
        float4 channel[8];
        return evalSurface(in,surfaceFrame,surfaceCode,surfaceImages,surfaceScene,channel);
    }
    return float4(inspectColor(tex, in.uv, int(frame.params.x + 0.5)), 1.0);
}

// Picking: UV + material index in target 0, world position in target 1.
struct PickOut {
    float4 a [[color(0)]];
    float4 b [[color(1)]];
};

fragment PickOut pick_fragment(MeshOut in [[stage_in]],
                               constant MaterialUniforms& mat [[buffer(2)]]) {
    PickOut o;
    o.a = float4(in.uv, mat.params.w, 1.0);
    o.b = float4(in.worldPos, 1.0 + mat.view.z);
    return o;
}

// MARK: - UV view

struct UVOut {
    float4 position [[position]];
    float2 uv;
};

static float4 uvToClip(float2 uv, constant UVUniforms& u) {
    float2 p = u.originSize.xy + uv * u.originSize.zw;
    return float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
}

constant float2 kQuad[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };

vertex UVOut uv_quad_vertex(uint vid [[vertex_id]], constant UVUniforms& u [[buffer(0)]]) {
    UVOut o;
    o.uv = kQuad[vid];
    o.position = uvToClip(o.uv, u);
    return o;
}

fragment float4 uv_quad_fragment(UVOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 constant UVUniforms& u [[buffer(0)]]) {
    float4 t = tex.sample(pixelSampler, in.uv);
    if (u.viewSize.w > 0.5) {
        // Zoomed out, a smooth texture shows the average of the pixels behind each dot. Zoomed in, its real pixels.
        float2 wide = float2(length(dfdx(in.uv)), length(dfdy(in.uv)));
        int2 n = int2(clamp(ceil(wide * float2(tex.get_width(), tex.get_height())), 1.0, 8.0));
        if (n.x * n.y > 1) {
            t = float4(0.0);
            for (int y = 0; y < n.y; ++y) {
                for (int x = 0; x < n.x; ++x) { t += tex.sample(pixelSampler, in.uv + ((float2(x, y) + 0.5) / float2(n) - 0.5) * wide, level(0.0)); }
            }
            t /= float(n.x * n.y);
        }
    }
    if (u.viewSize.z > 0.5) { return float4(t.rgb, 1.0); }
    return float4(u.fill.rgb * (1.0 - t.a) + t.rgb, 1.0);
}

// UV view of an inspected node. u.fill.x: the node output's type.
fragment float4 uv_override_fragment(UVOut in [[stage_in]],
                                     texture2d<float> tex [[texture(0)]],
                                     constant UVUniforms& u [[buffer(0)]]) {
    return float4(inspectColor(tex, in.uv, int(u.fill.x + 0.5)), 1.0);
}

struct LineOut {
    float4 position [[position]];
};

vertex LineOut uv_line_vertex(uint vid [[vertex_id]],
                              constant UVUniforms& u [[buffer(0)]],
                              const device float2* points [[buffer(1)]]) {
    LineOut o;
    o.position = uvToClip(points[vid], u);
    return o;
}

fragment float4 uv_line_fragment(LineOut in [[stage_in]], constant float4 &tint [[buffer(1)]]) {
    return tint;
}

// MARK: - Layer compositing

struct FSOut {
    float4 position [[position]];
    float2 uv;
};

// One triangle covering the whole target; uv.y = 0 at the top row.
vertex FSOut fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    FSOut o;
    o.position = float4(p, 0.0, 1.0);
    o.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return o;
}

// Where a picture comes from: 1 = a texture, 2 = the blocks of an image.
struct BlendParams {
    float4 a; // opacity, blend mode, source premultiplied, where the mask comes from or 0
    float4 b; // 1 = color channel, 2 = normals; the same for the outer mask, preview mode, where the layer comes from
    float4 rotation; // w: adjusts the stack below
    ImageProjection projection;
};

// A layer, its mask and the mask of the group around it.
struct BlendBlocks {
    device const uint* table0; device const uchar* data0;
    device const uint* table1; device const uchar* data1;
    device const uint* table2; device const uchar* data2;
};

// Blends one layer onto the target, reading the target's current value directly
// (Apple GPU programmable blending). Target is premultiplied; layer is straight alpha
// unless it's a group result (premultiplied).
static float4 blendLayer(FSOut in, float4 dst, texture2d<float> layer, texture2d<float> mask, texture2d<float> outerMask,
                         texture2d<float> coords, texture2d<float> surfaceNormals, constant BlendParams& p,
                         constant BlockInfo* info, BlendBlocks blocks) {
    float4 s;
    float2 uv = in.uv;
    uint2 at = uint2(in.position.xy);
    if (p.b.z > 0.5) {
        ImageProjection projection = p.projection;
        if (p.b.z < 1.5) {
            s = projectionRead(layer, uv - 0.5, projection);
        } else {
            float4 point = coords.sample(pixelSampler, uv);
            if (point.w < 0.5) return dst;
            s = projectionSample(layer, point.xyz, surfaceNormals.sample(pixelSampler, uv).xyz, projection);
        }
    } else if (p.b.w > 1.5) {
        s = blockRead(blocks.table0, blocks.data0, info[0], at);
    } else {
        s = layer.sample(pixelSampler, uv);
    }
    float sa = s.a;
    float3 cs = s.rgb;
    if (p.a.z > 0.5) { cs = sa > 0.0 ? s.rgb / sa : float3(0.0); }
    float m = p.a.w > 1.5 ? blockRead(blocks.table1, blocks.data1, info[1], at).r
        : p.a.w > 0.5 ? mask.sample(pixelSampler, in.uv).r : 1.0;
    if (p.b.y > 1.5) { m *= blockRead(blocks.table2, blocks.data2, info[2], at).r; }
    else if (p.b.y > 0.5) { m *= outerMask.sample(pixelSampler, in.uv).r; }
    float k = p.a.x * m;
    int mode = int(p.a.y + 0.5);

    if (mode == 1 && p.rotation.w < 0.5) { // replace: painted pixels replace what's below, alpha included
        float cov = (sa > 0.0 ? 1.0 : 0.0) * k;
        return mix(dst, float4(cs * sa, sa), cov);
    }

    float a = sa * k;
    if (p.b.x > 1.5) {
        if (p.rotation.w > 0.5) { return float4(mix(dst.rgb, cs * dst.a, a), dst.a); }
        return layerNormals(dst, cs, a);
    }
    float ab = dst.a;
    float3 cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
    float3 b = blendColor(mode, cb, cs, p.b.x > 0.5);
    if (p.rotation.w > 0.5) {
        return float4(mix(dst.rgb, (mode == 1 ? cs : b) * ab, a), ab);
    }
    float3 co = a * (1.0 - ab) * cs + a * ab * b + (1.0 - a) * dst.rgb;
    return float4(co, a + ab * (1.0 - a));
}

#define BLEND_INPUTS \
    texture2d<float> layer [[texture(0)]], texture2d<float> mask [[texture(1)]], texture2d<float> outerMask [[texture(2)]], \
    texture2d<float> coords [[texture(3)]], texture2d<float> surfaceNormals [[texture(4)]], \
    constant BlendParams& p [[buffer(0)]], constant BlockInfo* info [[buffer(1)]], \
    device const uint* table0 [[buffer(2)]], device const uchar* data0 [[buffer(3)]], \
    device const uint* table1 [[buffer(4)]], device const uchar* data1 [[buffer(5)]], \
    device const uint* table2 [[buffer(6)]], device const uchar* data2 [[buffer(7)]]

fragment float4 layer_blend_fragment(FSOut in [[stage_in]], float4 dst [[color(0)]], BLEND_INPUTS) {
    BlendBlocks blocks = { table0, data0, table1, data1, table2, data2 };
    return blendLayer(in, dst, layer, mask, outerMask, coords, surfaceNormals, p, info, blocks);
}

// The same for a channel with one value. The target only has that and its alpha.
fragment float2 layer_blend_gray_fragment(FSOut in [[stage_in]], float2 dst [[color(0)]], BLEND_INPUTS) {
    BlendBlocks blocks = { table0, data0, table1, data1, table2, data2 };
    float4 c = blendLayer(in, float4(dst.xxx, dst.y), layer, mask, outerMask, coords, surfaceNormals, p, info, blocks);
    return float2(c.r, c.a);
}

// Empties the part of the target that's mixed again.
fragment float4 layer_clear_fragment(FSOut in [[stage_in]]) { return float4(0.0); }
fragment float2 layer_clear_gray_fragment(FSOut in [[stage_in]]) { return float2(0.0); }

// An image as a texture.
kernel void block_image(texture2d<float, access::write> out [[texture(0)]],
                        constant BlockInfo& info [[buffer(0)]],
                        device const uint* table [[buffer(1)]], device const uchar* data [[buffer(2)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    out.write(blockRead(table, data, info, gid), gid);
}

// Any texture with all four values in it, for what can't read one that only has two.
kernel void plain_copy(texture2d<float, access::read> from [[texture(0)]],
                       texture2d<float, access::write> to [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= to.get_width() || gid.y >= to.get_height()) { return; }
    to.write(from.read(gid), gid);
}

// MARK: - Height to normal

static float heightAt(texture2d<float> h, int2 q, float fill) {
    int2 size = int2(h.get_width(), h.get_height());
    q = clamp(q, int2(0), size - 1);
    float4 t = h.read(uint2(q));
    return fill * (1.0 - t.a) + t.r;
}

// params: x = height fill, y = strength. Output is a tangent-space normal
// (x along +u, y along +v / down the texture), encoded as n * 0.5 + 0.5.
// `painted`: what the layers' Normal channel adds up to.
fragment float4 height_to_normal_fragment(FSOut in [[stage_in]],
                                          texture2d<float> h [[texture(0)]],
                                          texture2d<float> painted [[texture(1)]],
                                          constant float4& params [[buffer(0)]]) {
    int2 c = int2(in.position.xy);
    float fill = params.x;
    float dx = heightAt(h, c + int2(1, 0), fill) - heightAt(h, c - int2(1, 0), fill);
    float dy = heightAt(h, c + int2(0, 1), fill) - heightAt(h, c - int2(0, 1), fill);
    float3 n = normalize(float3(-dx * params.y, -dy * params.y, 1.0));
    float4 over = painted.read(uint2(min(c, int2(painted.get_width(), painted.get_height()) - 1)));
    if (over.a > 0.0) { n = combineNormals(n, decodeNormal(over.rgb + flatNormalColor() * (1.0 - over.a))); }
    return float4(n * 0.5 + 0.5, 1.0);
}

// MARK: - 3D wireframe and stencil overlay

// Model edges, nudged toward the camera so they sit on top of the surface.
struct ModelLineOut { float4 position [[position]]; float size [[point_size]]; };
vertex ModelLineOut wire3d_vertex(uint vid [[vertex_id]],
                             const device float4* points [[buffer(0)]],
                             constant FrameUniforms& frame [[buffer(1)]]) {
    float3 p = points[vid * (frame.params.x > 0.5 ? 4 : 1)].xyz;
    float3 toEye = frame.cameraPos.xyz - p;
    float dist = length(toEye);
    p += toEye / max(dist, 1e-6) * dist * 0.002;
    ModelLineOut o; o.size = frame.params.y > 0.0 ? frame.params.y : 14.0;
    o.position = frame.viewProj * float4(p, 1.0);
    return o;
}

fragment float4 wire3d_fragment(LineOut in [[stage_in]], constant float4 &tint [[buffer(1)]]) {
    return tint;
}

// Stencil image drawn over the 3D view; uv_quad_vertex places it (viewSize.z = opacity, fill.x = 1 for a smooth texture).
fragment float4 stencil_fragment(UVOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 constant UVUniforms& u [[buffer(0)]]) {
    constexpr sampler blend(filter::linear, address::clamp_to_edge);
    float4 t = u.fill.x > 0.5 ? tex.sample(blend, in.uv) : tex.sample(pixelSampler, in.uv);
    return float4(t.rgb, t.a * u.viewSize.z);
}

// The reference picture behind the model. Unlike textures it's smoothed, except when magnified a lot (fill.x = 1).
constexpr sampler pictureSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

fragment float4 backdrop_fragment(UVOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  constant UVUniforms& u [[buffer(0)]]) {
    float4 t = u.fill.x > 0.5 ? tex.sample(pixelSampler, in.uv) : tex.sample(pictureSampler, in.uv);
    return float4(t.rgb, t.a * u.viewSize.z);
}

// MARK: - Adjustment layers

struct AdjustParams {
    float4 a; // opacity, kind (0 hue/sat, 1 levels), has mask, -
    float4 b; // hue degrees, saturation, lightness, -   |  in black, in white, gamma, -
    float4 c; // -                                       |  out black, out white, -, -
};

static float3 rgb2hsv(float3 c) {
    float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b)), d = mx - mn;
    float h = 0.0;
    if (d > 1e-6) {
        if (mx == c.r) { h = (c.g - c.b) / d; }
        else if (mx == c.g) { h = (c.b - c.r) / d + 2.0; }
        else { h = (c.r - c.g) / d + 4.0; }
        h /= 6.0;
        if (h < 0.0) { h += 1.0; }
    }
    return float3(h, mx > 0.0 ? d / mx : 0.0, mx);
}

static float3 hsv2rgb(float3 hsv) {
    float h = hsv.x * 6.0, s = hsv.y, v = hsv.z;
    int i = int(floor(h)) % 6;
    float f = h - floor(h);
    float p = v * (1.0 - s), q = v * (1.0 - s * f), t = v * (1.0 - s * (1.0 - f));
    switch (i) {
        case 0: return float3(v, t, p);
        case 1: return float3(q, v, p);
        case 2: return float3(p, v, t);
        case 3: return float3(p, q, v);
        case 4: return float3(t, p, v);
        default: return float3(v, p, q);
    }
}

// Changes what's already in the target (the layers below), shaped by mask and opacity.
static float4 adjustLayer(FSOut in, float4 dst, texture2d<float> mask, constant AdjustParams& p,
                          constant BlockInfo& info, device const uint* table, device const uchar* data) {
    if (dst.a <= 0.0) { return dst; }
    float3 c = dst.rgb / dst.a;
    float3 r;
    if (p.a.y < 0.5) {
        float3 hsv = rgb2hsv(c);
        hsv.x = fract(hsv.x + p.b.x / 360.0 + 1.0);
        hsv.y = clamp(hsv.y * (1.0 + p.b.y), 0.0, 1.0);
        r = hsv2rgb(hsv);
        r = p.b.z >= 0.0 ? r + (1.0 - r) * p.b.z : r * (1.0 + p.b.z);
        r = clamp(r, 0.0, 1.0);
    } else {
        float range = max(p.b.y - p.b.x, 1e-4);
        float3 t = clamp((c - p.b.x) / range, 0.0, 1.0);
        t = pow(t, float3(1.0 / max(p.b.z, 0.01)));
        r = p.c.x + t * (p.c.y - p.c.x);
    }
    float m = p.a.z > 1.5 ? blockRead(table, data, info, uint2(in.position.xy)).r
        : p.a.z > 0.5 ? mask.sample(pixelSampler, in.uv).r : 1.0;
    float k = p.a.x * m;
    return float4(mix(c, r, k) * dst.a, dst.a);
}

fragment float4 layer_adjust_fragment(FSOut in [[stage_in]], float4 dst [[color(0)]],
                                      texture2d<float> mask [[texture(1)]], constant AdjustParams& p [[buffer(0)]],
                                      constant BlockInfo& info [[buffer(1)]], device const uint* table [[buffer(4)]],
                                      device const uchar* data [[buffer(5)]]) {
    return adjustLayer(in, dst, mask, p, info, table, data);
}

fragment float2 layer_adjust_gray_fragment(FSOut in [[stage_in]], float2 dst [[color(0)]],
                                           texture2d<float> mask [[texture(1)]], constant AdjustParams& p [[buffer(0)]],
                                           constant BlockInfo& info [[buffer(1)]], device const uint* table [[buffer(4)]],
                                           device const uchar* data [[buffer(5)]]) {
    float4 c = adjustLayer(in, float4(dst.xxx, dst.y), mask, p, info, table, data);
    return float2(c.r, c.a);
}

// MARK: - Pencil hover preview

// 1 inside the hovered texels, 2 on their outer edge, 0 elsewhere.
static int hoverState(texture2d<float> t, float2 uv) {
    int w = int(t.get_width()), h = int(t.get_height());
    int2 c = int2(clamp(uv * float2(w, h), float2(0.0), float2(w - 1, h - 1)));
    if (t.read(uint2(c)).r < 0.5) { return 0; }
    int2 n[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
    for (int i = 0; i < 4; i++) {
        int2 q = c + n[i];
        if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h || t.read(uint2(q)).r < 0.5) { return 2; }
    }
    return 1;
}

static float4 hoverColor(int s) {
    if (s == 2) { return float4(0.0, 0.0, 0.0, 0.55); }
    if (s == 1) { return float4(1.0, 1.0, 1.0, 0.35); }
    return float4(0.0);
}

// Drawn over the lit model with the same vertices (depth equal), blended.
fragment float4 hover_mesh_fragment(MeshOut in [[stage_in]], texture2d<float> preview [[texture(0)]]) {
    float4 c = hoverColor(hoverState(preview, in.uv));
    if (c.a <= 0.0) { discard_fragment(); }
    return c;
}

fragment float4 hover_uv_fragment(UVOut in [[stage_in]], texture2d<float> preview [[texture(0)]]) {
    float4 c = hoverColor(hoverState(preview, in.uv));
    if (c.a <= 0.0) { discard_fragment(); }
    return c;
}

// Dashes just inside the edge of the picked texels, as thick on screen at any zoom.
static float4 selectionColor(texture2d<float> t, float2 uv, float2 screen, float thick) {
    int2 size = int2(t.get_width(), t.get_height());
    float2 p = uv * float2(size);
    float2 perPixel = max(fwidth(p), float2(1e-6));
    int2 c = int2(floor(p));
    if (any(c < 0) || any(c >= size) || t.read(uint2(c)).r < 0.5) { return float4(0.0); }
    float2 f = p - floor(p);
    int2 n[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
    float away[4] = { f.x / perPixel.x, (1.0 - f.x) / perPixel.x, f.y / perPixel.y, (1.0 - f.y) / perPixel.y };
    for (int i = 0; i < 4; i++) {
        if (away[i] > thick) { continue; }
        int2 q = c + n[i];
        if (any(q < 0) || any(q >= size) || t.read(uint2(q)).r < 0.5) {
            float dash = fmod(floor((screen.x + screen.y) / 9.0), 2.0);
            return float4(float3(dash), 1.0);
        }
    }
    return float4(0.0);
}

fragment float4 selection_mesh_fragment(MeshOut in [[stage_in]], texture2d<float> picked [[texture(0)]]) {
    float4 c = selectionColor(picked, in.uv, in.position.xy, 3.0);
    if (c.a <= 0.0) { discard_fragment(); }
    return c;
}

fragment float4 selection_uv_fragment(UVOut in [[stage_in]], texture2d<float> picked [[texture(0)]]) {
    float4 c = selectionColor(picked, in.uv, in.position.xy, 3.0);
    if (c.a <= 0.0) { discard_fragment(); }
    return c;
}

// Stencil overlay quad, rotated about its center by viewSize.w radians.
vertex UVOut stencil_vertex(uint vid [[vertex_id]], constant UVUniforms& u [[buffer(0)]]) {
    UVOut o;
    o.uv = kQuad[vid];
    float2 center = u.originSize.xy + u.originSize.zw * 0.5;
    float2 p = u.originSize.xy + o.uv * u.originSize.zw - center;
    float c = cos(u.viewSize.w), s = sin(u.viewSize.w);
    p = float2(p.x * c - p.y * s, p.x * s + p.y * c) + center;
    o.position = float4(p.x / u.viewSize.x * 2.0 - 1.0, 1.0 - p.y / u.viewSize.y * 2.0, 0.0, 1.0);
    return o;
}

fragment float selection_id(MeshOut in [[stage_in]], constant float &key [[buffer(0)]]) {
    return key;
}
vertex float4 outline_vertex(uint vid [[vertex_id]]) {
    return float4(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0, 0, 1);
}
fragment float4 selection_outline(float4 pixel [[position]],texture2d<float,access::read> mask [[texture(0)]],
                                   constant float &radius [[buffer(0)]]) {
    uint2 p = uint2(pixel.xy);
    float key = mask.read(p).r;
    if (key == 0) discard_fragment();
    int2 end = int2(mask.get_width(),mask.get_height())-1;
    int r = int(radius);
    for (int i=0;i<4;i++) {
        int shift = (i&1) ? r : -r;
        int2 q = int2(p) + ((i<2) ? int2(shift,0) : int2(0,shift));
        if (mask.read(uint2(clamp(q,int2(0),end))).r != key)
            return key < 0 ? float4(1,0.72,0.18,1) : float4(1,0.28,0.035,1);
    }
    discard_fragment();
    return 0;
}
