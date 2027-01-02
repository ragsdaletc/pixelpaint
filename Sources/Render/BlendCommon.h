// Blend math shared by Shaders.metal and the node kernels (Sources/Nodes).
// Mirrors BlendMath in Blend.swift. Mode numbers are BlendMode raw values.
#pragma once
#include <metal_stdlib>
using namespace metal;

// MARK: Normal maps. NormalMath.swift does the same.

static float3 flatNormalColor() { return float3(128.0 / 255.0, 128.0 / 255.0, 1.0); }
static float3 unitNormal(float3 n) { float size = length(n); return size > 1e-6 ? n / size : float3(0.0, 0.0, 1.0); }
static float3 decodeNormal(float3 c) { return unitNormal(float3((c.xy - flatNormalColor().xy) * 2.0, c.z * 2.0 - 1.0)); }
static float3 encodeNormal(float3 n) { return float3(n.xy * 0.5 + flatNormalColor().xy, n.z * 0.5 + 0.5); }

/// Lays `detail` on a surface that is already bent by `base`.
static float3 combineNormals(float3 base, float3 detail) {
    float3 t = base + float3(0.0, 0.0, 1.0);
    float3 u = detail * float3(-1.0, -1.0, 1.0);
    return unitNormal(t * (dot(t, u) / max(t.z, 1e-4)) - u);
}

/// A layer's normal over the ones below it. `below` is multiplied by its alpha.
static float4 layerNormals(float4 below, float3 color, float a) {
    if (a <= 0.0) { return below; }
    float3 none = flatNormalColor();
    float3 under = decodeNormal(below.rgb + none * (1.0 - below.a));
    float3 over = decodeNormal(mix(none, color, a));
    float alpha = a + below.a * (1.0 - a);
    return float4(encodeNormal(combineNormals(under, over)) - none * (1.0 - alpha), alpha);
}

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
