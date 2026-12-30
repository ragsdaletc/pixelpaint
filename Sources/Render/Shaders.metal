#include <metal_stdlib>
using namespace metal;
#include "../Nodes/Projection.h"
#include "BlendCommon.h"

// Must match the Swift structs (MeshData.swift, ViewportView.swift, UVView.swift).
struct Vertex { float3 position; float3 normal; float2 uv; float4 tangent; };
struct FrameUniforms { float4x4 viewProj; float4 cameraPos; float4 lightDir; float4 params; };
struct MaterialUniforms {
    float4 baseFill;
    float4 emissiveFill;
    float4 scalars;   // roughness, metallic, opacity, ao fills
    float4 params;    // height fill, normal strength, emissive strength, material index
    float4 view;      // view mode, solid from this opacity up, object, 1 = see-through pass
};
struct LightingUniforms {
    float4 light;       // main light radiance, exposure multiplier
    float4 environment; // which, strength, sine and cosine of the rotation
};
struct UVUniforms { float4 originSize; float4 viewSize; float4 fill; }; // viewSize.z: 1 = show texture raw

// Hard pixels everywhere: nearest filtering, no mipmaps.
constexpr sampler pixelSampler(filter::nearest, address::clamp_to_edge);

// MARK: - 3D mesh

struct MeshOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normal;
    float4 tangent;
    float2 uv;
};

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

// Layer composites are premultiplied; show the material's fill where unpainted.
static float4 channelValue(texture2d<float> tex, float2 uv, float4 fill) {
    float4 t = tex.sample(pixelSampler, uv);
    return float4(fill.rgb * (1.0 - t.a) + t.rgb, 1.0);
}

#include "SurfaceShader.h"

// MARK: - Surroundings

// A step and a rectangular lamp, both softened over `blur`.
static float softStep(float x, float blur) { return 0.5 + 0.5 * tanh(clamp(x / blur, -4.0, 4.0)); }
static float lamp(float3 dir, float3 toward, float2 halfSize, float blur) {
    float3 u = normalize(cross(float3(0, 1, 0), toward));
    float3 v = cross(toward, u);
    float x = dot(dir, u), y = dot(dir, v);
    return (softStep(x + halfSize.x, blur) - softStep(x - halfSize.x, blur))
         * (softStep(y + halfSize.y, blur) - softStep(y - halfSize.y, blur))
         * softStep(dot(dir, toward), max(blur, 0.05));
}

/// Light arriving around `dir`, blurred the way a surface this rough would reflect it.
/// At roughness 1 it's also what a matte surface facing `dir` receives.
static float3 surroundings(float3 dir, float rough, constant LightingUniforms& light) {
    float s = light.environment.z, c = light.environment.w;
    dir = float3(c * dir.x - s * dir.z, dir.y, s * dir.x + c * dir.z);
    float blur = 0.012 + rough * rough;
    float up = softStep(dir.y, blur);
    float high = softStep(dir.y - 0.35, 0.3 + blur);
    int kind = int(light.environment.x + 0.5);
    if (kind == 1) { // Outdoor: blue sky, bright toward one side of the horizon
        float3 sky = mix(float3(0.62, 0.72, 0.85), float3(0.16, 0.32, 0.72), high);
        float3 glow = float3(1.5, 1.15, 0.8) * lamp(dir, normalize(float3(0.8, 0.22, 0.55)), float2(0.7, 0.2), max(blur, 0.2));
        return mix(float3(0.13, 0.11, 0.085), sky, up) + glow;
    }
    if (kind == 2) { // Overcast: soft and even, brightest overhead
        return mix(float3(0.16, 0.155, 0.15), mix(float3(0.42, 0.44, 0.47), float3(0.72, 0.74, 0.77), high), up);
    }
    // Studio: a dim room with a large soft lamp, a tall strip and a cool one behind
    float3 room = mix(float3(0.06), mix(float3(0.15), float3(0.10), high), up);
    room += float3(3.2, 3.1, 3.0) * lamp(dir, normalize(float3(0.45, 0.85, 0.55)), float2(0.42, 0.28), blur);
    room += float3(2.4, 2.35, 2.3) * lamp(dir, normalize(float3(-0.9, 0.15, 0.45)), float2(0.13, 0.6), blur);
    room += float3(1.3, 1.5, 1.8) * lamp(dir, normalize(float3(0.35, 0.25, -0.9)), float2(0.5, 0.2), blur);
    return room;
}

/// How much of the surroundings a surface reflects (Karis' fit, used by Unreal on mobile).
static float3 environmentReflectance(float3 F0, float rough, float NdotV) {
    float4 r = rough * float4(-1.0, -0.0275, -0.572, 0.022) + float4(1.0, 0.0425, 1.04, -0.04);
    float k = min(r.x * r.x, exp2(-9.28 * NdotV)) * r.x + r.y;
    float2 ab = float2(-1.04, 1.04) * k + r.zw;
    return max(F0 * ab.x + ab.y, 0.0);
}

/// A filmic curve fitted to Unreal's default tone mapper: middle gray stays, highlights roll off.
static float3 filmic(float3 c) {
    c *= 0.723;
    return clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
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
    float3 baseS = channelValue(baseTex, in.uv, mat.baseFill).rgb;
    float rough = channelValue(roughTex, in.uv, float4(mat.scalars.x)).r;
    float metal = channelValue(metalTex, in.uv, float4(mat.scalars.y)).r;
    float opacity = channelValue(opacityTex, in.uv, float4(mat.scalars.z)).r;
    float ao = channelValue(aoTex, in.uv, float4(mat.scalars.w)).r;
    float height = channelValue(heightTex, in.uv, float4(mat.params.x)).r;
    float3 emissiveS = channelValue(emissiveTex, in.uv, mat.emissiveFill).rgb;
    if (surfaceFrame[0].x > 0) {
        float4 channel[7];
        for (int k=0;k<7;++k) channel[k] = float4(-1);
        evalSurface(in,surfaceFrame,surfaceCode,surfaceImages,surfaceScene,channel);
        if (channel[0].a >= 0) baseS = channel[0].rgb+mat.baseFill.rgb*(1-channel[0].a);
        if (channel[1].a >= 0) rough = channel[1].r+mat.scalars.x*(1-channel[1].a);
        if (channel[2].a >= 0) metal = channel[2].r+mat.scalars.y*(1-channel[2].a);
        if (channel[3].a >= 0) opacity = channel[3].r+mat.scalars.z*(1-channel[3].a);
        if (channel[5].a >= 0) emissiveS = channel[5].rgb+mat.emissiveFill.rgb*(1-channel[5].a);
        if (channel[6].a >= 0) ao = channel[6].r+mat.scalars.w*(1-channel[6].a);
    }
    float3 nTex = normalTex.sample(pixelSampler, in.uv).xyz;

    // Solid texels draw first and write depth. Partly see-through ones blend over them in a
    // second pass, so hard cutouts stay crisp and need no sorting.
    bool blended = mat.view.w > 0.5;
    if (mode == 0 || mode == 1) {
        if (blended ? (opacity <= 0.002 || opacity >= mat.view.y) : opacity < mat.view.y) { discard_fragment(); }
    }
    float alpha = blended ? opacity : 1.0;

    switch (mode) {
        case 1: return float4(baseS, alpha);
        case 2: return float4(float3(rough), 1.0);
        case 3: return float4(float3(metal), 1.0);
        case 4: return float4(float3(opacity), 1.0);
        case 5: return float4(float3(height), 1.0);
        case 6: return float4(nTex, 1.0);
        case 7: return float4(emissiveS, 1.0);
        case 8: return float4(float3(ao), 1.0);
        default: break;
    }

    float3 base = pow(baseS, float3(2.2));
    rough = clamp(rough, 0.04, 1.0);
    metal = clamp(metal, 0.0, 1.0);

    // Normal mapping. Tangent-space normal: x along +u, y along +v (down the texture).
    float3 N = normalize(in.normal);
    if (!front) { N = -N; }
    float3 T = in.tangent.xyz - N * dot(N, in.tangent.xyz);
    if (dot(T, T) > 1e-8) {
        T = normalize(T);
        float3 B = cross(N, T) * (in.tangent.w < 0.0 ? -1.0 : 1.0);
        float3 nt = nTex * 2.0 - 1.0;
        N = normalize(T * nt.x + B * nt.y + N * nt.z);
    }

    float3 V = normalize(frame.cameraPos.xyz - in.worldPos);
    float3 L = normalize(frame.lightDir.xyz);
    float3 H = normalize(V + L);
    float NdotL = max(dot(N, L), 0.0);
    float NdotV = max(dot(N, V), 1e-4);
    float NdotH = max(dot(N, H), 0.0);
    float VdotH = max(dot(V, H), 0.0);

    // Cook-Torrance GGX
    float a = rough * rough;
    float a2 = a * a;
    float d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    float D = a2 / (M_PI_F * d * d);
    float k = (rough + 1.0) * (rough + 1.0) / 8.0;
    float G = (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));
    float3 F0 = mix(float3(0.04), base, metal);
    float3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
    float3 spec = D * G * F / (4.0 * NdotV * max(NdotL, 1e-4));
    float3 kd = (1.0 - F) * (1.0 - metal);
    float3 direct = (kd * base / M_PI_F + spec) * lighting.light.rgb * NdotL;

    // Ambient light and reflections from the surroundings, darkened by AO.
    float3 R = reflect(-V, N);
    float3 ambDiffuse, env, Fr;
    if (lighting.environment.x > 2.5) { // Simple: plain sky and ground
        float3 sky = float3(0.45, 0.50, 0.60);
        float3 ground = float3(0.18, 0.16, 0.14);
        ambDiffuse = mix(ground, sky, N.y * 0.5 + 0.5);
        env = mix(mix(ground, sky, R.y * 0.5 + 0.5), ambDiffuse, rough);
        Fr = F0 + (max(float3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);
    } else {
        ambDiffuse = surroundings(N, 1.0, lighting);
        env = surroundings(R, rough, lighting);
        Fr = environmentReflectance(F0, rough, NdotV);
    }
    float3 ambient = (ambDiffuse * base * (1.0 - metal) + env * Fr) * ao * lighting.environment.y;

    float3 emissive = pow(emissiveS, float3(2.2)) * mat.params.z;
    float3 c = (direct + ambient + emissive) * lighting.light.w;
    c = filmic(c);
    return float4(pow(c, float3(1.0 / 2.2)), alpha);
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
        float4 channel[7];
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

struct BlendParams {
    float4 a; // opacity, blend mode, source premultiplied, has mask
    float4 b; // is color channel, has outer mask, preview mode, wrap
    float4 rotation; // w: adjusts the stack below
    ImageProjection projection;
};

// Blends one layer onto the target, reading the target's current value directly
// (Apple GPU programmable blending). Target is premultiplied; layer is straight alpha
// unless it's a group result (premultiplied).
fragment float4 layer_blend_fragment(FSOut in [[stage_in]],
                                     float4 dst [[color(0)]],
                                     texture2d<float> layer [[texture(0)]],
                                     texture2d<float> mask [[texture(1)]],
                                     texture2d<float> outerMask [[texture(2)]],
                                     texture2d<float> coords [[texture(3)]],
                                     texture2d<float> surfaceNormals [[texture(4)]],
                                     constant BlendParams& p [[buffer(0)]]) {
    float4 s;
    float2 uv = in.uv;
    if (p.b.z > 0.5) {
        ImageProjection projection = p.projection;
        if (p.b.z < 1.5) {
            s = projectionRead(layer, uv - 0.5, projection);
        } else {
            float4 point = coords.sample(pixelSampler, uv);
            if (point.w < 0.5) return dst;
            s = projectionSample(layer, point.xyz, surfaceNormals.sample(pixelSampler, uv).xyz, projection);
        }
    } else {
        s = layer.sample(pixelSampler, uv);
    }
    float sa = s.a;
    float3 cs = s.rgb;
    if (p.a.z > 0.5) { cs = sa > 0.0 ? s.rgb / sa : float3(0.0); }
    float m = p.a.w > 0.5 ? mask.sample(pixelSampler, in.uv).r : 1.0;
    if (p.b.y > 0.5) { m *= outerMask.sample(pixelSampler, in.uv).r; }
    float k = p.a.x * m;
    int mode = int(p.a.y + 0.5);

    if (mode == 1 && p.rotation.w < 0.5) { // replace: painted pixels replace what's below, alpha included
        float cov = (sa > 0.0 ? 1.0 : 0.0) * k;
        return mix(dst, float4(cs * sa, sa), cov);
    }

    float a = sa * k;
    float ab = dst.a;
    float3 cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
    float3 b = blendColor(mode, cb, cs, p.b.x > 0.5);
    if (p.rotation.w > 0.5) {
        return float4(mix(dst.rgb, (mode == 1 ? cs : b) * ab, a), ab);
    }
    float3 co = a * (1.0 - ab) * cs + a * ab * b + (1.0 - a) * dst.rgb;
    return float4(co, a + ab * (1.0 - a));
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
fragment float4 height_to_normal_fragment(FSOut in [[stage_in]],
                                          texture2d<float> h [[texture(0)]],
                                          constant float4& params [[buffer(0)]]) {
    int2 c = int2(in.position.xy);
    float fill = params.x;
    float dx = heightAt(h, c + int2(1, 0), fill) - heightAt(h, c - int2(1, 0), fill);
    float dy = heightAt(h, c + int2(0, 1), fill) - heightAt(h, c - int2(0, 1), fill);
    float3 n = normalize(float3(-dx * params.y, -dy * params.y, 1.0));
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

// Stencil image drawn over the 3D view; uv_quad_vertex places it (viewSize.z = opacity).
fragment float4 stencil_fragment(UVOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 constant UVUniforms& u [[buffer(0)]]) {
    float4 t = tex.sample(pixelSampler, in.uv);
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
fragment float4 layer_adjust_fragment(FSOut in [[stage_in]],
                                      float4 dst [[color(0)]],
                                      texture2d<float> mask [[texture(1)]],
                                      constant AdjustParams& p [[buffer(0)]]) {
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
    float m = p.a.z > 0.5 ? mask.sample(pixelSampler, in.uv).r : 1.0;
    float k = p.a.x * m;
    return float4(mix(c, r, k) * dst.a, dst.a);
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
