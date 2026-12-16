#include <metal_stdlib>
using namespace metal;

// Must match the Swift structs (MeshData.swift, ViewportView.swift, UVView.swift).
struct Vertex { float3 position; float3 normal; float2 uv; float4 tangent; };
struct FrameUniforms { float4x4 viewProj; float4 cameraPos; float4 lightDir; float4 params; };
struct MaterialUniforms {
    float4 baseFill;
    float4 emissiveFill;
    float4 scalars;   // roughness, metallic, opacity, ao fills
    float4 params;    // height fill, normal strength, emissive strength, material index
    float4 view;      // view mode, alpha cutoff, -, -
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
                              constant MaterialUniforms& mat [[buffer(2)]]) {
    int mode = int(mat.view.x + 0.5);
    float3 baseS = channelValue(baseTex, in.uv, mat.baseFill).rgb;
    float rough = channelValue(roughTex, in.uv, float4(mat.scalars.x)).r;
    float metal = channelValue(metalTex, in.uv, float4(mat.scalars.y)).r;
    float opacity = channelValue(opacityTex, in.uv, float4(mat.scalars.z)).r;
    float ao = channelValue(aoTex, in.uv, float4(mat.scalars.w)).r;
    float height = channelValue(heightTex, in.uv, float4(mat.params.x)).r;
    float3 emissiveS = channelValue(emissiveTex, in.uv, mat.emissiveFill).rgb;
    float3 nTex = normalTex.sample(pixelSampler, in.uv).xyz;

    if ((mode == 0 || mode == 1) && opacity < mat.view.y) { discard_fragment(); }

    switch (mode) {
        case 1: return float4(baseS, 1.0);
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
    float3 lightColor = float3(1.0, 0.96, 0.9) * 2.2;
    float3 direct = (kd * base / M_PI_F + spec) * lightColor * NdotL;

    // Simple sky/ground environment for ambient light and reflections, darkened by AO.
    float3 sky = float3(0.45, 0.50, 0.60);
    float3 ground = float3(0.18, 0.16, 0.14);
    float3 ambDiffuse = mix(ground, sky, N.y * 0.5 + 0.5);
    float3 R = reflect(-V, N);
    float3 env = mix(mix(ground, sky, R.y * 0.5 + 0.5), ambDiffuse, rough);
    float3 Fr = F0 + (max(float3(1.0 - rough), F0) - F0) * pow(1.0 - NdotV, 5.0);
    float3 ambient = (ambDiffuse * base * (1.0 - metal) + env * Fr) * ao;

    float3 emissive = pow(emissiveS, float3(2.2)) * mat.params.z;
    float3 c = direct + ambient + emissive;
    c = c / (1.0 + c);
    return float4(pow(c, float3(1.0 / 2.2)), 1.0);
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
    o.b = float4(in.worldPos, 1.0);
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

fragment float4 uv_line_fragment(LineOut in [[stage_in]]) {
    return float4(1.0, 1.0, 1.0, 0.35);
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

// Mirrors BlendMath in Blend.swift. Mode numbers are BlendMode raw values.
static float colorBurnF(float b, float s) {
    if (b >= 1.0) { return 1.0; }
    if (s <= 0.0) { return 0.0; }
    return 1.0 - min(1.0, (1.0 - b) / s);
}

static float colorDodgeF(float b, float s) {
    if (b <= 0.0) { return 0.0; }
    if (s >= 1.0) { return 1.0; }
    return min(1.0, b / (1.0 - s));
}

static float hardLightF(float s, float b) {
    if (s <= 0.5) { return 2.0 * s * b; }
    float s2 = 2.0 * s - 1.0;
    return b + s2 - b * s2;
}

static float softLightF(float b, float s) {
    if (s <= 0.5) { return b - (1.0 - 2.0 * s) * b * (1.0 - b); }
    float d = b <= 0.25 ? ((16.0 * b - 12.0) * b + 4.0) * b : sqrt(b);
    return b + (2.0 * s - 1.0) * (d - b);
}

static float separableF(int mode, float b, float s) {
    switch (mode) {
        case 3: return b * s;                                   // multiply
        case 4: return min(b, s);                               // darken
        case 5: return b + s - 1.0;                             // linear burn
        case 6: return colorBurnF(b, s);
        case 7: return b - s;                                   // subtract
        case 8: return s <= 0.0 ? 1.0 : min(1.0, b / s);        // divide
        case 9: return b + s - b * s;                           // screen
        case 10: return max(b, s);                              // lighten
        case 11: return b + s;                                  // add
        case 12: return colorDodgeF(b, s);
        case 13: return hardLightF(b, s);                       // overlay
        case 14: return softLightF(b, s);
        case 15: return hardLightF(s, b);
        case 16: return b + 2.0 * s - 1.0;                      // linear light
        case 17: return s <= 0.5 ? colorBurnF(b, 2.0 * s) : colorDodgeF(b, 2.0 * (s - 0.5)); // vivid
        case 18: return s <= 0.5 ? min(b, 2.0 * s) : max(b, 2.0 * s - 1.0);                  // pin
        case 19: return abs(b - s);                             // difference
        case 20: return b + s - 2.0 * b * s;                    // exclusion
        case 25: return b + (s - 0.5) * 2.0;                    // signed add
        default: return s;
    }
}

static float3 rgb2hsvB(float3 c);
static float3 hsv2rgbB(float3 hsv);

static float3 blendColor(int mode, float3 cb, float3 cs, bool isColor) {
    float3 r;
    if (mode >= 21 && mode <= 24) {
        if (!isColor) {
            r = cs;
        } else {
            float3 hb = rgb2hsvB(cb), hs = rgb2hsvB(cs), o;
            if (mode == 21) { o = float3(hs.x, hb.y, hb.z); }
            else if (mode == 22) { o = float3(hb.x, hs.y, hb.z); }
            else if (mode == 23) { o = float3(hs.x, hs.y, hb.z); }
            else { o = float3(hb.x, hb.y, hs.z); }
            r = hsv2rgbB(o);
        }
    } else {
        r = float3(separableF(mode, cb.x, cs.x), separableF(mode, cb.y, cs.y), separableF(mode, cb.z, cs.z));
    }
    return clamp(r, 0.0, 1.0);
}

static float3 rgb2hsvB(float3 c) {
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

static float3 hsv2rgbB(float3 hsv) {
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

struct BlendParams {
    float4 a; // opacity, blend mode, source premultiplied, has mask
    float4 b; // is color channel, has outer (passthrough group) mask, -, -
};

// Blends one layer onto the target, reading the target's current value directly
// (Apple GPU programmable blending). Target is premultiplied; layer is straight alpha
// unless it's a group result (premultiplied).
fragment float4 layer_blend_fragment(FSOut in [[stage_in]],
                                     float4 dst [[color(0)]],
                                     texture2d<float> layer [[texture(0)]],
                                     texture2d<float> mask [[texture(1)]],
                                     texture2d<float> outerMask [[texture(2)]],
                                     constant BlendParams& p [[buffer(0)]]) {
    float4 s = layer.sample(pixelSampler, in.uv);
    float sa = s.a;
    float3 cs = s.rgb;
    if (p.a.z > 0.5) { cs = sa > 0.0 ? s.rgb / sa : float3(0.0); }
    float m = p.a.w > 0.5 ? mask.sample(pixelSampler, in.uv).r : 1.0;
    if (p.b.y > 0.5) { m *= outerMask.sample(pixelSampler, in.uv).r; }
    float k = p.a.x * m;
    int mode = int(p.a.y + 0.5);

    if (mode == 1) { // replace: painted pixels replace what's below, alpha included
        float cov = (sa > 0.0 ? 1.0 : 0.0) * k;
        return mix(dst, float4(cs * sa, sa), cov);
    }

    float a = sa * k;
    float ab = dst.a;
    float3 cb = ab > 0.0 ? dst.rgb / ab : float3(0.0);
    float3 b = blendColor(mode, cb, cs, p.b.x > 0.5);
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
vertex LineOut wire3d_vertex(uint vid [[vertex_id]],
                             const device float4* points [[buffer(0)]],
                             constant FrameUniforms& frame [[buffer(1)]]) {
    float3 p = points[vid].xyz;
    float3 toEye = frame.cameraPos.xyz - p;
    float dist = length(toEye);
    p += toEye / max(dist, 1e-6) * dist * 0.002;
    LineOut o;
    o.position = frame.viewProj * float4(p, 1.0);
    return o;
}

fragment float4 wire3d_fragment(LineOut in [[stage_in]]) {
    return float4(1.0, 1.0, 1.0, 0.45);
}

// Stencil image drawn over the 3D view; uv_quad_vertex places it (viewSize.z = opacity).
fragment float4 stencil_fragment(UVOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 constant UVUniforms& u [[buffer(0)]]) {
    float4 t = tex.sample(pixelSampler, in.uv);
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
