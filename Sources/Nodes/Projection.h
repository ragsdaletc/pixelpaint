// How a picture is laid on a surface. Shared by the compositor's live preview, the kernel that
// previews a layer's graph and the Image node. TextureMapping.swift does the same on the CPU.
#pragma once
#include <metal_stdlib>
using namespace metal;

/// Must match ImageProjection in TextureMapping.swift.
struct ImageProjection {
    float4 tile;    // tiling, offset
    float4 spin;    // cosine, sine, blend sharpness, wrap
    float4 place;   // position, kind
    float4 size;    // w: 0 reads the nearest pixel. Otherwise pixels blend, this many of the picture's behind one dot
    float4 turn;    // quaternion from the model to the projection
};

static inline float3 projectionTurn(float4 q, float3 v) {
    return v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);
}

/// kind follows TextureMapping.Projection: 1 front, 2 side, 3 top, 4 box, 6 cylinder, 7 sphere.
static inline float2 projectionPlane(int kind, float3 q, float3 n) {
    n = abs(n);
    if (kind == 4) { kind = n.z >= max(n.x, n.y) ? 1 : (n.x >= n.y ? 2 : 3); }
    if (kind == 6 && n.y > 0.85) { kind = 3; }
    if (kind == 2) { return float2(q.z, -q.y); }
    if (kind == 3) { return q.xz; }
    if (kind == 6 || kind == 7) {
        float u = abs(q.x) + abs(q.z) < 1e-6 ? 0.0 : atan2(q.x, q.z) / (2.0 * M_PI_F);
        if (kind == 6) { return float2(u, -q.y); }
        float len = length(q);
        return float2(u, len < 1e-6 ? 0.0 : acos(clamp(q.y / len, -1.0, 1.0)) / M_PI_F - 0.5);
    }
    return float2(q.x, -q.y);
}

/// The ways the picture's right and down point at a place, before its own angle.
static inline float2x3 projectionAxes(int kind, float3 q, float3 n) {
    n = abs(n);
    if (kind == 4) { kind = n.z >= max(n.x, n.y) ? 1 : (n.x >= n.y ? 2 : 3); }
    if (kind == 6 && n.y > 0.85) { kind = 3; }
    if (kind == 2) { return float2x3(float3(0, 0, 1), float3(0, -1, 0)); }
    if (kind == 3) { return float2x3(float3(1, 0, 0), float3(0, 0, 1)); }
    if (kind == 6) { return float2x3(float3(q.z, 0, -q.x), float3(0, -1, 0)); }
    if (kind == 7) { return float2x3(float3(q.z, 0, -q.x), float3(q.x * q.y, -(q.x * q.x + q.z * q.z), q.z * q.y)); }
    return float2x3(float3(1, 0, 0), float3(0, -1, 0));
}

/// One pixel of `picture`, also beyond its edges. Its color is multiplied by how much of it there is.
template <typename T>
static inline float4 projectionPixel(T picture, int2 at, int wrap) {
    int2 size = int2(picture.get_width(), picture.get_height());
    if (wrap == 0) { at = ((at % size) + size) % size; }
    else if (wrap == 1) { at = ((at % (2 * size)) + 2 * size) % (2 * size); at = min(at, 2 * size - 1 - at); }
    else if (wrap == 3 && (any(at < 0) || any(at >= size))) { return float4(0.0); }
    float4 c = picture.read(uint2(clamp(at, int2(0), size - 1)));
    return float4(c.rgb * c.a, c.a);
}

/// Blends between the pixels, and takes the average of several where the picture gets smaller.
template <typename T>
static inline float4 projectionBlend(T picture, float2 uv, int wrap, float density) {
    if (any(abs(uv) > 1e5)) { return float4(0.0); }
    float2 at = uv * float2(picture.get_width(), picture.get_height()) - 0.5;
    int n = clamp(int(ceil(density * 0.5)), 1, 6);
    float4 sum = float4(0.0);
    for (int i = 0; i < n * n; ++i) {
        float2 q = at + ((float2(i % n, i / n) + 0.5) / float(n) - 0.5) * (n > 1 ? density : 0.0);
        float2 low = floor(q), part = q - low;
        int2 a = int2(low);
        sum += mix(mix(projectionPixel(picture, a, wrap), projectionPixel(picture, a + int2(1, 0), wrap), part.x),
                   mix(projectionPixel(picture, a + int2(0, 1), wrap), projectionPixel(picture, a + int2(1, 1), wrap), part.x), part.y);
    }
    sum /= float(n * n);
    return sum.a > 1e-5 ? float4(sum.rgb / sum.a, sum.a) : float4(0.0);
}

/// The texel of `picture` at a place, any texture type that can be read.
template <typename T>
static inline float4 projectionRead(T picture, float2 pos, ImageProjection p) {
    float2 v = pos - p.tile.zw;
    float2 uv = float2(p.spin.x * v.x + p.spin.y * v.y, p.spin.x * v.y - p.spin.y * v.x) * p.tile.xy + 0.5;
    int wrap = int(p.spin.w + 0.5);
    if (p.size.w > 0.0) { return projectionBlend(picture, uv, wrap, p.size.w); }
    if (wrap == 0) { uv = fract(uv); }
    else if (wrap == 1) { uv = 1.0 - abs(2.0 * fract(uv * 0.5) - 1.0); }
    else if (wrap == 3 && (any(uv < 0.0) || any(uv > 1.0))) { return float4(0.0); }
    uint2 size = uint2(picture.get_width(), picture.get_height());
    return picture.read(min(uint2(saturate(uv) * float2(size)), size - 1u));
}

/// point: from the model's center, in its largest dimension.
template <typename T>
static inline float4 projectionSample(T picture, float3 point, float3 normal, ImageProjection p) {
    float3 q = projectionTurn(p.turn, point - p.place.xyz) / max(p.size.xyz, 1e-6);
    float3 n = projectionTurn(p.turn, normal);
    int kind = int(p.place.w + 0.5);
    if (kind != 5) { return projectionRead(picture, projectionPlane(kind, q, n), p); }
    float3 w = pow(abs(n), float3(clamp(p.spin.z, 0.1, 64.0)));
    w /= max(w.x + w.y + w.z, 1e-10);
    return w.x * projectionRead(picture, float2(q.z, -q.y), p)
         + w.y * projectionRead(picture, q.xz, p)
         + w.z * projectionRead(picture, float2(q.x, -q.y), p);
}

// MARK: Normal maps. TextureMapping.swift and NormalMath.swift do the same.

static inline float3 projectionAlong(float3 v, float3 normal) {
    v -= normal * dot(normal, v);
    float size = length(v);
    return size > 1e-5 ? v / size : float3(0.0);
}

static inline float3 projectionUnit(float3 n) { float size = length(n); return size > 1e-6 ? n / size : float3(0.0, 0.0, 1.0); }

/// The direction a pixel holds.
static inline float3 projectionNormal(float4 c, bool flip) {
    float3 n = float3((c.xy - 128.0 / 255.0) * 2.0, c.z * 2.0 - 1.0);
    if (flip) { n.y = -n.y; }
    return projectionUnit(n);
}

static inline float4 projectionPacked(float3 n, float alpha) {
    return float4(n.xy * 0.5 + 128.0 / 255.0, n.z * 0.5 + 0.5, alpha);
}

/// One side's part of projectionNormals: where the normal points in the world, and how much of it there is.
template <typename T>
static inline float4 projectionSide(T picture, int kind, float3 q, float3 n, float3 normal, bool flip, ImageProjection p) {
    float4 c = projectionRead(picture, projectionPlane(kind, q, n), p);
    if (c.a <= 0.0) { return float4(0.0); }
    float2x3 axes = projectionAxes(kind, q, n);
    float4 back = float4(-p.turn.xyz, p.turn.w);
    float3 right = projectionTurn(back, (axes[0] * p.spin.x + axes[1] * p.spin.y) * p.size.xyz);
    float3 down = projectionTurn(back, (axes[1] * p.spin.x - axes[0] * p.spin.y) * p.size.xyz);
    float3 t = projectionNormal(c, flip);
    return float4(projectionUnit(projectionAlong(right, normal) * t.x + projectionAlong(down, normal) * t.y + normal * t.z), c.a);
}

/// projectionSample for a normal map. `right` and `down`: how the texture runs along the model there.
template <typename T>
static inline float4 projectionNormals(T picture, float3 point, float3 normal, float3 right, float3 down, bool flip, ImageProjection p) {
    float3 q = projectionTurn(p.turn, point - p.place.xyz) / max(p.size.xyz, 1e-6);
    float3 n = projectionTurn(p.turn, normal);
    int kind = int(p.place.w + 0.5);
    float4 sum = float4(0.0);
    if (kind != 5) {
        sum = projectionSide(picture, kind, q, n, normal, flip, p);
    } else {
        float3 w = pow(abs(n), float3(clamp(p.spin.z, 0.1, 64.0)));
        w /= max(w.x + w.y + w.z, 1e-10);
        sum = w.x * projectionSide(picture, 2, q, n, normal, flip, p)
            + w.y * projectionSide(picture, 3, q, n, normal, flip, p)
            + w.z * projectionSide(picture, 1, q, n, normal, flip, p);
    }
    if (sum.a <= 0.0) { return float4(0.0); }
    return projectionPacked(projectionUnit(float3(dot(sum.xyz, right), dot(sum.xyz, down), dot(sum.xyz, normal))), sum.a);
}
