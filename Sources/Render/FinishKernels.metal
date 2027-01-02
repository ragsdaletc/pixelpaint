#include <metal_stdlib>
#include "BlendCommon.h"
using namespace metal;

// What the Smooth texture style needs before a texture can be filtered: every pixel beside a UV island gets the
// color of the island's nearest pixel, so filtering never mixes in what lies next to it. FinishedMaps.swift runs these.

struct MeshVertex { float3 position; float3 normal; float2 uv; float4 tangent; };

/// The material's triangles as they lie on its texture.
vertex float4 cover_vertex(uint vid [[vertex_id]], const device MeshVertex *verts [[buffer(0)]]) {
    float2 uv = verts[vid].uv;
    return float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
}

/// Every pixel on an island starts out as its own nearest.
fragment ushort2 cover_fragment(float4 position [[position]]) { return ushort2(position.xy); }

constant ushort kNone = 0xFFFF;

/// One round of jump flooding: takes the nearest of what nine pixels, `jump` apart, know of.
kernel void finish_spread(texture2d<ushort, access::read> from [[texture(0)]],
                          texture2d<ushort, access::write> to [[texture(1)]],
                          constant int& jump [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    int2 size = int2(from.get_width(), from.get_height()), at = int2(gid);
    if (any(at >= size)) { return; }
    ushort2 best = ushort2(kNone);
    int shortest = INT_MAX;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 p = at + int2(x, y) * jump;
            if (any(p < 0) || any(p >= size)) { continue; }
            ushort2 known = from.read(uint2(p)).xy;
            if (known.x == kNone) { continue; }
            int2 away = int2(known) - at;
            int far = away.x * away.x + away.y * away.y;
            if (far < shortest) { shortest = far; best = known; }
        }
    }
    to.write(ushort4(best, 0, 0), gid);
}

/// Where a pixel gets its value from. Without any UVs on this texture it keeps its own.
static uint2 source(texture2d<ushort, access::read> nearest, uint2 p, uint padded) {
    if (padded == 0) { return p; }
    ushort2 q = nearest.read(p).xy;
    return q.x == kNone ? p : uint2(q);
}

// setup: x = whether `nearest` counts, y = whether only one value and the alpha are kept, zw = where the part to do begins.
kernel void finish_channel(texture2d<float, access::read> painted [[texture(0)]],
                           texture2d<float, access::write> finished [[texture(1)]],
                           texture2d<ushort, access::read> nearest [[texture(2)]],
                           constant uint4& setup [[buffer(0)]], uint2 place [[thread_position_in_grid]]) {
    uint2 gid = place + setup.zw;
    if (gid.x >= painted.get_width() || gid.y >= painted.get_height()) { return; }
    float4 c = painted.read(source(nearest, gid, setup.x));
    finished.write(setup.y != 0 ? float4(c.r, c.a, 0.0, 0.0) : c, gid);
}

/// A part of the next smaller version of a texture.
kernel void finish_smaller(texture2d<float, access::read> from [[texture(0)]],
                           texture2d<float, access::write> to [[texture(1)]],
                           constant uint2& start [[buffer(0)]], uint2 place [[thread_position_in_grid]]) {
    uint2 gid = place + start;
    if (gid.x >= to.get_width() || gid.y >= to.get_height()) { return; }
    uint2 end = uint2(from.get_width(), from.get_height()) - 1;
    uint2 a = min(gid * 2, end), b = min(gid * 2 + 1, end);
    to.write((from.read(a) + from.read(uint2(b.x, a.y)) + from.read(uint2(a.x, b.y)) + from.read(b)) * 0.25, gid);
}

/// The normal map from Height, in the same form as height_to_normal_fragment's, out of eight neighbors instead of four.
/// `over`: what the layers' Normal channel adds up to.
/// params: x = height fill, y = strength.
kernel void finish_normal(texture2d<float, access::read> height [[texture(0)]],
                          texture2d<float, access::write> finished [[texture(1)]],
                          texture2d<ushort, access::read> nearest [[texture(2)]],
                          texture2d<float, access::read> over [[texture(3)]],
                          constant uint4& setup [[buffer(0)]], constant float4& params [[buffer(1)]],
                          uint2 place [[thread_position_in_grid]]) {
    uint2 gid = place + setup.zw;
    uint padded = setup.x;
    if (gid.x >= finished.get_width() || gid.y >= finished.get_height()) { return; }
    // One that isn't there is a single clear pixel.
    int2 end = int2(height.get_width(), height.get_height()) - 1;
    int2 at = int2(source(nearest, gid, padded));
    float h[9];
    for (int i = 0; i < 9; ++i) {
        int2 p = clamp(at + int2(i % 3 - 1, i / 3 - 1), int2(0), int2(finished.get_width(), finished.get_height()) - 1);
        float4 t = height.read(uint2(min(int2(source(nearest, uint2(p), padded)), end)));
        h[i] = params.x * (1.0 - t.a) + t.r;
    }
    float dx = (h[2] + 2.0 * h[5] + h[8] - h[0] - 2.0 * h[3] - h[6]) * 0.25;
    float dy = (h[6] + 2.0 * h[7] + h[8] - h[0] - 2.0 * h[1] - h[2]) * 0.25;
    float3 n = normalize(float3(-dx * params.y, -dy * params.y, 1.0));
    float4 c = over.read(uint2(min(at, int2(over.get_width(), over.get_height()) - 1)));
    if (c.a > 0.0) { n = combineNormals(n, decodeNormal(c.rgb + flatNormalColor() * (1.0 - c.a))); }
    finished.write(float4(n * 0.5 + 0.5, 1.0), gid);
}
