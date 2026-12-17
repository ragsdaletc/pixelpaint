// Generator node kernels (Task 7): noise, cells, whiteNoise, gradient,
// shape, bricks, checker, stripes, splatter. One kernel per kind, named "node_" + rawValue,
// taking NODE_ARGS. Conventions: NodeCommon.h.
#include "NodeCommon.h"

// Parameter slots follow NodeParams.packGeneric (spec order): floats/vectors in f[], ints/options
// in i[], seed in info.w.
//
// Coordinate units: with UV coordinates `scale` is repeats across the texture; with Position
// coordinates (texels) `scale` is the feature size in texels. Whether the Coords wire carries
// texels is decided on the CPU (nodeTexelCoords, NodeEvaluator.coordsAreTexels). Noise and cells
// use texel coordinates directly (divided by scale). Every other coordinate generator (gradients,
// shape, bricks, checker, stripes, splatter) is defined on 0...1, so with texel coordinates
// genCoords divides xy by the texture size and they behave as with UV.

static inline float3 genCoords(texture2d<float, access::read> in0, constant NodeParams& p, uint2 gid) {
    float3 c = nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p));
    if (nodeTexelCoords(p)) { c.xy /= float2(max(nodeSize(p), uint2(1))); }
    return c;
}

static inline float3 genScaled(float3 c, float scale, bool texel) {
    float s = max(scale, 1e-3);
    return texel ? c / s : c * s;
}

// MARK: - Noise

static inline float genSmooth(float t) { return t * t * (3.0 - 2.0 * t); }

static inline float valueNoise3(float3 q, uint seed) {
    float3 fl = floor(q);
    int3 c = int3(fl);
    float3 f = q - fl;
    float3 w = float3(genSmooth(f.x), genSmooth(f.y), genSmooth(f.z));
    float v[8];
    for (int k = 0; k < 8; k++) {
        v[k] = hash1(c + int3(k & 1, (k >> 1) & 1, (k >> 2) & 1), seed);
    }
    float x00 = mix(v[0], v[1], w.x);
    float x10 = mix(v[2], v[3], w.x);
    float x01 = mix(v[4], v[5], w.x);
    float x11 = mix(v[6], v[7], w.x);
    return mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z);
}

kernel void node_noise(NODE_ARGS) {
    NODE_GUARD
    bool texel = nodeTexelCoords(p);
    float3 q = genScaled(nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)), p.f[0].x, texel);
    int octaves = clamp(nodeInt(p, 0), 1, 6);
    float gain = clamp(p.f[1].x, 0.0, 1.0);
    float sum = 0.0;
    float norm = 0.0;
    float amp = 1.0;
    for (int o = 0; o < octaves; o++) {
        sum += amp * valueNoise3(q, p.info.w + uint(o) * 101u);
        norm += amp;
        amp *= gain;
        q = q * 2.0 + float3(17.0, 31.0, 7.0);
    }
    float v = norm > 0.0 ? sum / norm : 0.0;
    nodeWrite(out0, gid, nodeValueOut(clamp(v, 0.0, 1.0)));
}

// MARK: - Cells

kernel void node_cells(NODE_ARGS) {
    NODE_GUARD
    bool texel = nodeTexelCoords(p);
    float3 q = genScaled(nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)), p.f[0].x, texel);
    // UV coordinates have z = 0: sample the plane through the feature points (z = 0.5) so a
    // texel at a cell centre can reach distance 0.
    if (!texel) { q.z = 0.5; }
    float jitter = clamp(p.f[1].x, 0.0, 1.0);
    int3 base = int3(floor(q));
    float best = 1e9;
    int3 bestCell = base;
    for (int z = -1; z <= 1; z++) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int3 c = base + int3(x, y, z);
                float3 h = hash3(c, p.info.w);
                float3 pt = float3(c) + 0.5 + (h - 0.5) * jitter;
                float d = distance(q, pt);
                if (d < best) { best = d; bestCell = c; }
            }
        }
    }
    float cell = hash1(bestCell, p.info.w + 1u);
    nodeWrite(out0, gid, nodeValueOut(clamp(best, 0.0, 1.0)));
    nodeWrite(out1, gid, nodeValueOut(cell));
}

// MARK: - White noise

kernel void node_whiteNoise(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(hash3(gid, p.info.w).x));
}

// MARK: - Gradients

/// Slots (spec order): f[0].x angle, f[1].xy center; i: 0 type (linear, radial, angular, diamond,
/// square), 1 repeat, 2 mirror. Repeat formula mirrors NodeMath.gradientRepeat.
kernel void node_gradient(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    int type = nodeInt(p, 0);
    float2 d = c.xy - p.f[1].xy;
    float t;
    if (type == 1) {
        t = 2.0 * length(d);
    } else if (type == 2) {
        t = atan2(d.y, d.x) / (2.0 * M_PI_F) + 0.5;
    } else if (type == 3) {
        t = 2.0 * (fabs(d.x) + fabs(d.y));
    } else if (type == 4) {
        t = 2.0 * max(fabs(d.x), fabs(d.y));
    } else {
        float a = p.f[0].x * (M_PI_F / 180.0);
        t = dot(c.xy - 0.5, float2(cos(a), sin(a))) + 0.5;
    }
    int count = clamp(nodeInt(p, 1), 1, 32);
    float g = clamp(t, 0.0, 1.0) * float(count);
    float r;
    if (nodeInt(p, 2) != 0) {
        r = 1.0 - fabs(fmod(g, 2.0) - 1.0);
    } else {
        r = g >= float(count) ? 1.0 : fract(g);
    }
    nodeWrite(out0, gid, nodeValueOut(r));
}

// MARK: - Shape

/// Signed distance-like value in local space (-0.5...0.5): >= 0 inside. Hard edge, no filtering.
/// kind: 0 square, 1 circle, 2 polygon, 3 star, 4 ring.
static inline float genShapeSDF(float2 q, int kind, int sides, float size) {
    float r = max(size, 1e-4) * 0.5;
    float len = length(q);
    if (kind == 1) { return r - len; }
    if (kind == 4) { return min(r - len, len - r * 0.7); }
    if (kind == 2 || kind == 3) {
        float n = float(clamp(sides, 3, 12));
        float sector = 2.0 * M_PI_F / n;
        float a = atan2(q.y, q.x);
        if (kind == 2) {
            float fold = fmod(a + M_PI_F + sector * 0.5, sector) - sector * 0.5;
            return r * cos(M_PI_F / n) - len * cos(fold);
        }
        float fold = fabs(fmod(a + M_PI_F + sector * 0.5, sector) - sector * 0.5) / (sector * 0.5);
        float rad = r * mix(1.0, 0.4, clamp(fold, 0.0, 1.0));
        return rad - len;
    }
    return r - max(fabs(q.x), fabs(q.y));
}

static inline float2 genRotate(float2 v, float a) {
    float s = sin(a);
    float c = cos(a);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

kernel void node_shape(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float2 q = genRotate(c.xy - 0.5, -p.f[1].x * (M_PI_F / 180.0));
    float d = genShapeSDF(q, nodeInt(p, 0), nodeInt(p, 1), p.f[0].x);
    nodeWrite(out0, gid, nodeValueOut(d >= 0.0 ? 1.0 : 0.0));
}

// MARK: - Bricks

kernel void node_bricks(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float cols = float(max(nodeInt(p, 0), 1));
    float rows = float(max(nodeInt(p, 1), 1));
    float mortar = clamp(p.f[0].x, 0.0, 0.5);
    float rowF = floor(c.y * rows);
    float shift = (int(rowF) & 1) != 0 ? p.f[1].x : 0.0;
    float x = c.x * cols + shift;
    float colF = floor(x);
    float2 f = float2(x - colF, c.y * rows - rowF);
    bool brick = f.x >= mortar && f.x <= 1.0 - mortar && f.y >= mortar && f.y <= 1.0 - mortar;
    float id = hash1(int3(int(colF), int(rowF), 0), p.info.w);
    nodeWrite(out0, gid, nodeValueOut(brick ? 1.0 : 0.0));
    nodeWrite(out1, gid, nodeValueOut(id));
}

// MARK: - Checker and stripes

kernel void node_checker(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float n = float(max(nodeInt(p, 0), 1));
    int cx = int(floor(c.x * n));
    int cy = int(floor(c.y * n));
    nodeWrite(out0, gid, nodeValueOut(((cx + cy) & 1) != 0 ? 1.0 : 0.0));
}

kernel void node_stripes(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float a = p.f[0].x * (M_PI_F / 180.0);
    float t = dot(c.xy, float2(cos(a), sin(a))) * float(max(nodeInt(p, 0), 1));
    nodeWrite(out0, gid, nodeValueOut((t - floor(t)) < 0.5 ? 1.0 : 0.0));
}

// MARK: - Splatter

static inline int genGcd(int a, int b) {
    while (b != 0) { int t = a % b; a = b; b = t; }
    return a;
}

kernel void node_splatter(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    int count = max(nodeInt(p, 0), 1);
    int n = int(ceil(sqrt(float(count))));
    int total = n * n;
    // Spread the used cells over the grid: cell index * stride (coprime to total) mod total.
    int stride = max(int(float(total) * 0.618), 1);
    while (genGcd(stride, total) != 1) { stride++; }
    float2 uv = c.xy * float(n);
    int2 cell = int2(floor(uv));
    float scale = p.f[0].x;
    float scaleJitter = clamp(p.f[1].x, 0.0, 1.0);
    float rotJitter = clamp(p.f[2].x, 0.0, 1.0);
    float valueJitter = clamp(p.f[3].x, 0.0, 1.0);
    int kind = nodeInt(p, 1);
    bool pattern = nodeConnected(p, 1);
    float2 patSize = float2(float(in1.get_width()), float(in1.get_height()));
    // Largest instance (in cells) decides how many neighbour cells can reach this texel.
    float maxSize = max(scale, 0.0) * float(n);
    int radius = int(min(ceil(maxSize * 0.71 + 1.0), 4.0));
    float result = 0.0;
    for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
            int2 id = cell + int2(dx, dy);
            int2 w = int2(((id.x % n) + n) % n, ((id.y % n) + n) % n);
            if (((w.y * n + w.x) * stride) % total >= count) { continue; }
            int3 key = int3(w, 0);
            float3 h1 = hash3(key, p.info.w);
            float3 h2 = hash3(key, p.info.w + 101u);
            float2 center = float2(id) + 0.2 + 0.6 * h1.xy;
            float size = maxSize * (1.0 - scaleJitter * h2.z);
            float angle = h2.x * 2.0 * M_PI_F * rotJitter;
            float value = 1.0 - valueJitter * h2.y;
            float2 local = genRotate(uv - center, -angle) / max(size, 1e-4);
            if (fabs(local.x) >= 0.5 || fabs(local.y) >= 0.5) { continue; }
            float shape = 0.0;
            if (pattern) {
                float2 px = (local + 0.5) * patSize;
                shape = nodeInAt(in1, int2(floor(px))).x;
            } else {
                shape = genShapeSDF(local, kind, 5, 1.0) >= 0.0 ? 1.0 : 0.0;
            }
            result = max(result, shape * value);
        }
    }
    nodeWrite(out0, gid, nodeValueOut(clamp(result, 0.0, 1.0)));
}
