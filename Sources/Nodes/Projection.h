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
    float4 size;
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

/// The nearest texel of `picture`, any texture type that can be read.
template <typename T>
static inline float4 projectionRead(T picture, float2 pos, ImageProjection p) {
    float2 v = pos - p.tile.zw;
    float2 uv = float2(p.spin.x * v.x + p.spin.y * v.y, p.spin.x * v.y - p.spin.y * v.x) * p.tile.xy + 0.5;
    int wrap = int(p.spin.w + 0.5);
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
