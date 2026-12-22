// Generator node kernels (Task 7): noise (all types), gradient,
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

/// Random unit gradient for a lattice point.
static inline float3 genGrad(int3 c, uint seed) {
    float3 h = hash3(c, seed) * 2.0 - 1.0;
    float l = length(h);
    return l > 1e-4 ? h / l : float3(1.0, 0.0, 0.0);
}

/// Signed Perlin gradient noise, about -1...1.
static inline float perlin3(float3 q, uint seed) {
    float3 fl = floor(q);
    int3 c = int3(fl);
    float3 f = q - fl;
    float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float v[8];
    for (int k = 0; k < 8; k++) {
        int3 o = int3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
        v[k] = dot(genGrad(c + o, seed), f - float3(o));
    }
    float x00 = mix(v[0], v[1], w.x);
    float x10 = mix(v[2], v[3], w.x);
    float x01 = mix(v[4], v[5], w.x);
    float x11 = mix(v[6], v[7], w.x);
    return clamp(mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z) * 1.2, -1.0, 1.0);
}

/// Signed 3D simplex noise, about -1...1.
static inline float simplex3(float3 v, uint seed) {
    const float F3 = 1.0 / 3.0;
    const float G3 = 1.0 / 6.0;
    float s = (v.x + v.y + v.z) * F3;
    int3 i = int3(floor(v + s));
    float t0 = float(i.x + i.y + i.z) * G3;
    float3 x0 = v - (float3(i) - t0);
    int3 i1;
    int3 i2;
    if (x0.x >= x0.y) {
        if (x0.y >= x0.z) { i1 = int3(1, 0, 0); i2 = int3(1, 1, 0); }
        else if (x0.x >= x0.z) { i1 = int3(1, 0, 0); i2 = int3(1, 0, 1); }
        else { i1 = int3(0, 0, 1); i2 = int3(1, 0, 1); }
    } else {
        if (x0.y < x0.z) { i1 = int3(0, 0, 1); i2 = int3(0, 1, 1); }
        else if (x0.x < x0.z) { i1 = int3(0, 1, 0); i2 = int3(0, 1, 1); }
        else { i1 = int3(0, 1, 0); i2 = int3(1, 1, 0); }
    }
    float3 xs[4];
    int3 offs[4];
    xs[0] = x0;
    xs[1] = x0 - float3(i1) + G3;
    xs[2] = x0 - float3(i2) + 2.0 * G3;
    xs[3] = x0 - 1.0 + 3.0 * G3;
    offs[0] = int3(0);
    offs[1] = i1;
    offs[2] = i2;
    offs[3] = int3(1);
    float n = 0.0;
    for (int k = 0; k < 4; k++) {
        float t = 0.6 - dot(xs[k], xs[k]);
        if (t > 0.0) {
            t *= t;
            n += t * t * dot(genGrad(i + offs[k], seed), xs[k]);
        }
    }
    return clamp(45.0 * n, -1.0, 1.0);
}

/// One octave of a fractal type, 0...1. Types: 0 perlin, 1 simplex, 2 value, 5 ridged, 6 billow.
static inline float genOctave(int type, float3 q, uint seed) {
    if (type == 1) { return simplex3(q, seed) * 0.5 + 0.5; }
    if (type == 2) { return valueNoise3(q, seed); }
    float n = perlin3(q, seed);
    if (type == 5) { return 1.0 - fabs(n); }
    if (type == 6) { return fabs(n); }
    return n * 0.5 + 0.5;
}

/// Slots (spec order): f[0].x scale, f[1].xyz offset, f[2].x roughness, f[3].x lacunarity,
/// f[4].x jitter; i: 0 type (perlin, simplex, value, cells, white, ridged, billow), 1 octaves,
/// 2 cellOutput (distance, second, edge, random).
kernel void node_noise(NODE_ARGS) {
    NODE_GUARD
    int type = nodeInt(p, 0);
    if (type == 4) {
        nodeWrite(out0, gid, nodeValueOut(hash3(gid, p.info.w).x));
        return;
    }
    bool texel = nodeTexelCoords(p);
    float3 c = nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)) + p.f[1].xyz;
    float3 q = genScaled(c, p.f[0].x, texel);
    if (type == 3) {
        // UV coordinates have z = 0: sample the plane through the feature points (z = 0.5) so a
        // texel at a cell centre can reach distance 0.
        if (!texel) { q.z = 0.5; }
        float jitter = clamp(p.f[4].x, 0.0, 1.0);
        int3 base = int3(floor(q));
        float f1 = 1e9;
        float f2 = 1e9;
        int3 bestCell = base;
        for (int z = -1; z <= 1; z++) {
            for (int y = -1; y <= 1; y++) {
                for (int x = -1; x <= 1; x++) {
                    int3 cell = base + int3(x, y, z);
                    float3 h = hash3(cell, p.info.w);
                    float3 pt = float3(cell) + 0.5 + (h - 0.5) * jitter;
                    float d = distance(q, pt);
                    if (d < f1) { f2 = f1; f1 = d; bestCell = cell; }
                    else if (d < f2) { f2 = d; }
                }
            }
        }
        int co = nodeInt(p, 2);
        float r = f1;
        if (co == 1) { r = f2; }
        else if (co == 2) { r = f2 - f1; }
        else if (co == 3) { r = hash1(bestCell, p.info.w + 1u); }
        nodeWrite(out0, gid, nodeValueOut(clamp(r, 0.0, 1.0)));
        return;
    }
    if (!texel) { q.z += 0.5; }
    int octaves = clamp(nodeInt(p, 1), 1, 8);
    float gain = clamp(p.f[2].x, 0.0, 1.0);
    float lac = clamp(p.f[3].x, 1.0, 4.0);
    float sum = 0.0;
    float norm = 0.0;
    float amp = 1.0;
    for (int o = 0; o < octaves; o++) {
        sum += amp * genOctave(type, q, p.info.w + uint(o) * 101u);
        norm += amp;
        amp *= gain;
        q *= lac;
    }
    float v = norm > 0.0 ? sum / norm : 0.0;
    nodeWrite(out0, gid, nodeValueOut(clamp(v, 0.0, 1.0)));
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

/// Signed distance-like value in local space: >= 0 inside, in UV units. Hard edge, no filtering.
/// kind: 0 square, 1 circle, 2 polygon, 3 star, 4 ring. `size` is the full width/height,
/// `corner` rounds square, polygon and star corners (0...0.5 of the shape's size).
static inline float genShapeSDF(float2 q, int kind, int sides, float2 size, float corner) {
    size = max(size, float2(1e-4));
    float m = min(size.x, size.y);
    if (kind == 0) {
        float2 b = size * 0.5;
        float rc = min(corner * m, min(b.x, b.y));
        float2 qd = fabs(q) - b + rc;
        return -(length(max(qd, 0.0)) + min(max(qd.x, qd.y), 0.0) - rc);
    }
    // Other shapes are built at unit size (radius 0.5) and stretched to width x height.
    float2 u = q / size;
    float len = length(u);
    float d;
    if (kind == 1) {
        d = 0.5 - len;
    } else if (kind == 4) {
        d = min(0.5 - len, len - 0.35);
    } else {
        float n = float(clamp(sides, 3, 12));
        float sector = 2.0 * M_PI_F / n;
        float fold = fmod(atan2(u.y, u.x) + M_PI_F + sector * 0.5, sector) - sector * 0.5;
        float2 pf = len * float2(cos(fold), sin(fabs(fold)));
        if (kind == 2) {
            float a = 0.5 * cos(M_PI_F / n);
            float rc = min(corner, a);
            float ai = a - rc;
            float hl = ai * tan(M_PI_F / n);
            float2 nearest = float2(ai, clamp(pf.y, -hl, hl));
            float sd = length(pf - nearest);
            if (pf.x < ai && fabs(pf.y) <= hl) { sd = -(ai - pf.x); }
            d = rc - sd;
        } else {
            float rc = min(corner, 0.25);
            float2 tip = float2(0.5 - rc, 0.0);
            float vr = (0.5 - rc) * 0.4;
            float2 val = vr * float2(cos(sector * 0.5), sin(sector * 0.5));
            float2 e = val - tip;
            float t = clamp(dot(pf - tip, e) / dot(e, e), 0.0, 1.0);
            float ud = length(pf - (tip + e * t));
            float side = e.x * (pf.y - tip.y) - e.y * (pf.x - tip.x);
            float sd = side > 0.0 ? -ud : ud;
            d = rc - sd;
        }
    }
    return d * m;
}

static inline float2 genRotate(float2 v, float a) {
    float s = sin(a);
    float c = cos(a);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

/// Slots: f[0].x width, f[1].x height, f[2].x corner, f[3].x rotation (degrees), f[4].x thickness;
/// i: 0 shape, 1 sides, 2 outline. Outline keeps the band of `thickness` inside the edge.
kernel void node_shape(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float2 q = genRotate(c.xy - 0.5, -p.f[3].x * (M_PI_F / 180.0));
    float d = genShapeSDF(q, nodeInt(p, 0), nodeInt(p, 1), float2(p.f[0].x, p.f[1].x), p.f[2].x);
    bool inside = d >= 0.0;
    if (nodeInt(p, 2) != 0) { inside = inside && d < max(p.f[4].x, 1e-4); }
    nodeWrite(out0, gid, nodeValueOut(inside ? 1.0 : 0.0));
}

// MARK: - Bricks

/// Slots: f[0].x mortar, f[1].x row offset, f[2].x size jitter; i: 0 columns, 1 rows; seed in info.w.
/// Cell is one random 0-1 value per brick (constant across it). Size jitter shrinks each
/// brick's body by a random amount, never past the mortar-free middle.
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
    int3 cell = int3(int(colF), int(rowF), 0);
    float shrink = clamp(p.f[2].x, 0.0, 1.0) * hash1(cell, p.info.w + 7u) * (0.5 - mortar) * 0.9;
    float lo = mortar + shrink;
    float hi = 1.0 - mortar - shrink;
    bool brick = f.x >= lo && f.x <= hi && f.y >= lo && f.y <= hi;
    float id = hash1(cell, p.info.w);
    nodeWrite(out0, gid, nodeValueOut(brick ? 1.0 : 0.0));
    nodeWrite(out1, gid, nodeValueOut(id));
}

// MARK: - Checker and stripes

kernel void node_checker(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    int cx = int(floor(c.x * float(max(nodeInt(p, 0), 1))));
    int cy = int(floor(c.y * float(max(nodeInt(p, 1), 1))));
    nodeWrite(out0, gid, nodeValueOut(((cx + cy) & 1) != 0 ? 1.0 : 0.0));
}

kernel void node_stripes(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float a = p.f[0].x * (M_PI_F / 180.0);
    float t = dot(c.xy, float2(cos(a), sin(a))) * float(max(nodeInt(p, 0), 1));
    nodeWrite(out0, gid, nodeValueOut((t - floor(t)) < clamp(p.f[1].x, 0.01, 1.0) ? 1.0 : 0.0));
}

// MARK: - Splatter

static inline int genGcd(int a, int b) {
    while (b != 0) { int t = a % b; a = b; b = t; }
    return a;
}

/// One instance's contribution at `uv` (UV units): shape (or pattern) times its jittered value.
static inline float genSplatInstance(float2 uv, float2 center, float3 h2, float scale, float scaleJitter,
                                     float rotJitter, float valueJitter, float rotation, int kind,
                                     bool pattern, texture2d<float, access::read> pat) {
    float size = scale * (1.0 - scaleJitter * h2.z);
    float angle = rotation + h2.x * 2.0 * M_PI_F * rotJitter;
    float value = 1.0 - valueJitter * h2.y;
    float2 local = genRotate(uv - center, -angle) / max(size, 1e-4);
    if (fabs(local.x) >= 0.5 || fabs(local.y) >= 0.5) { return 0.0; }
    float shape = 0.0;
    if (pattern) {
        float2 patSize = float2(float(pat.get_width()), float(pat.get_height()));
        float2 px = (local + 0.5) * patSize;
        shape = nodeInAt(pat, int2(floor(px))).x;
    } else {
        shape = genShapeSDF(local, kind, 5, float2(1.0), 0.0) >= 0.0 ? 1.0 : 0.0;
    }
    return shape * value;
}

/// Slots (spec order): f[0].x radius, f[1].xy center, f[2].x scale, f[3] position jitter, f[4] scale
/// jitter, f[5] rotation jitter, f[6] value jitter, f[7].x rotation (degrees);
/// i: 0 layout (random, grid, circle), 1 count, 2 columns, 3 rows, 4 align to circle, 5 shape.
/// Base positions mirror NodeMath.splatterCenter; position jitter moves an instance by up to
/// half a cell (half an arc step for circle) either way. Jitter 0 removes that randomness.
kernel void node_splatter(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    int layout = nodeInt(p, 0);
    int count = clamp(nodeInt(p, 1), 1, 512);
    float radiusP = p.f[0].x;
    float2 ctr = p.f[1].xy;
    float scale = p.f[2].x;
    float posJitter = clamp(p.f[3].x, 0.0, 1.0);
    float scaleJitter = clamp(p.f[4].x, 0.0, 1.0);
    float rotJitter = clamp(p.f[5].x, 0.0, 1.0);
    float valueJitter = clamp(p.f[6].x, 0.0, 1.0);
    float rotation = p.f[7].x * (M_PI_F / 180.0);
    bool align = nodeInt(p, 4) != 0;
    int kind = nodeInt(p, 5);
    bool pattern = nodeConnected(p, 1);
    uint seed = p.info.w;
    float result = 0.0;
    if (layout == 2) {
        float arcStep = 2.0 * M_PI_F * radiusP / float(count);
        for (int i = 0; i < count; i++) {
            float theta = 2.0 * M_PI_F * float(i) / float(count);
            float3 h1 = hash3(int3(i, 0, 0), seed);
            float3 h2 = hash3(int3(i, 0, 0), seed + 101u);
            float2 center = ctr + radiusP * float2(cos(theta), sin(theta)) + (h1.xy - 0.5) * arcStep * posJitter;
            float rot = rotation + (align ? theta : 0.0);
            result = max(result, genSplatInstance(c.xy, center, h2, scale, scaleJitter, rotJitter,
                                                  valueJitter, rot, kind, pattern, in1));
        }
    } else {
        int gx;
        int gy;
        if (layout == 1) {
            gx = clamp(nodeInt(p, 2), 1, 64);
            gy = clamp(nodeInt(p, 3), 1, 64);
        } else {
            gx = int(ceil(sqrt(float(count))));
            gy = gx;
        }
        int total = gx * gy;
        // Random layout: spread the used cells over the grid with cell index * stride (coprime to total).
        int stride = 1;
        if (layout == 0) {
            stride = max(int(float(total) * 0.618), 1);
            while (genGcd(stride, total) != 1) { stride++; }
        }
        float2 cells = float2(float(gx), float(gy));
        int2 cell = int2(floor(c.xy * cells));
        // A rotated instance reaches scale * cells * 0.71 cells from its centre, plus 1 for position
        // jitter. The search covers at most +-8 cells (17 x 17 = 289 iterations), so the instance
        // scale is clamped to keep reach = scale * cells * 0.71 + 1 <= 8, i.e.
        // scale <= 7 / (0.71 * max(columns, rows)). Instances then never clip at cell boundaries.
        float reachScale = 7.0 / (0.71 * max(cells.x, cells.y));
        float scaleUsed = min(max(scale, 0.0), reachScale);
        int rx = int(min(ceil(scaleUsed * cells.x * 0.71 + 1.0), 8.0));
        int ry = int(min(ceil(scaleUsed * cells.y * 0.71 + 1.0), 8.0));
        for (int dy = -ry; dy <= ry; dy++) {
            for (int dx = -rx; dx <= rx; dx++) {
                int2 id = cell + int2(dx, dy);
                int2 w = int2(((id.x % gx) + gx) % gx, ((id.y % gy) + gy) % gy);
                int idx = w.y * gx + w.x;
                if (layout == 0 && (idx * stride) % total >= count) { continue; }
                int3 key = int3(w, 0);
                float3 h1 = hash3(key, seed);
                float3 h2 = hash3(key, seed + 101u);
                float2 center = (float2(id) + 0.5 + (h1.xy - 0.5) * posJitter) / cells;
                result = max(result, genSplatInstance(c.xy, center, h2, scaleUsed, scaleJitter, rotJitter,
                                                      valueJitter, rotation, kind, pattern, in1));
            }
        }
    }
    nodeWrite(out0, gid, nodeValueOut(clamp(result, 0.0, 1.0)));
}

// MARK: - UV mapping

/// Slots (spec order): f[0].xy scale, f[1].xy offset, f[2].x rotation (degrees), f[4..7].x legacy crop
/// left/right/top/bottom, f[3].xy polar center; i: 0 edge (none, repeat, clamp, mirror), 1 polar,
/// 2 polar repeat. Mirrors NodeMath.uvMap. Reads the raw Coords (texel units stay texels).
kernel void node_uvMapping(NODE_ARGS) {
    NODE_GUARD
    bool texel = nodeTexelCoords(p);
    float2 c = nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)).xy;
    // Crop and polar work on UV fractions: texel input is divided by the texture size first.
    float2 cn = texel ? c / float2(max(nodeSize(p), uint2(1))) : c;
    bool inside = cn.x >= p.f[4].x && cn.x <= 1.0 - p.f[5].x && cn.y >= p.f[6].x && cn.y <= 1.0 - p.f[7].x;
    if (nodeInt(p, 1) != 0) {
        c = cn;
        texel = false;
        float2 d = c - p.f[3].xy;
        d.x *= float(p.info.x) / float(max(p.info.y, 1u));
        float t = (atan2(d.y, d.x) / (2.0 * M_PI_F) + 0.5) * float(max(nodeInt(p, 2), 1));
        c = float2(t - floor(t), length(d));
    }
    float pivot = texel ? 0.0 : 0.5;
    c = genRotate(c - pivot, p.f[2].x * (M_PI_F / 180.0)) * p.f[0].xy + pivot + p.f[1].xy;
    if (!texel) {
        int edge = nodeInt(p, 0);
        if (edge == 1) {
            c = c - floor(c);
        } else if (edge == 2) {
            c = clamp(c, 0.0, 1.0);
        } else if (edge == 3) {
            c = 1.0 - fabs(fmod(fmod(c, 2.0) + 2.0, 2.0) - 1.0);
        }
    }
    nodeWrite(out0, gid, float4(c, 0.0, 1.0));
    nodeWrite(out1, gid, nodeValueOut(inside ? 1.0 : 0.0));
}

// Two staggered lattices form a periodic hex grid. Wrap cell IDs as well as geometry.
kernel void node_hexTiles(NODE_ARGS) {
    NODE_GUARD
    int2 count = max(int2(1), int2(nodeInt(p, 0), nodeInt(p, 1)));
    float2 uv = fract(genCoords(in0, p, gid).xy) * float2(count);
    float2 period = float2(1.0, 1.732050808);
    float2 a = (uv - floor(uv + 0.5)) * period;
    float2 b = (fract(uv) - 0.5) * period;
    bool odd = dot(b,b) < dot(a,a);
    float2 d = abs(odd ? b : a);
    float dist = max(2.0 * d.x, d.x + 1.732050808 * d.y);
    float margin = 1.0 - clamp(p.f[0].x, 0.0, 1.0) - dist;
    float bevel = clamp(p.f[1].x, 0.0, 1.0);
    float value = bevel > 0.0 ? saturate(margin / bevel) : (margin > 0.0 ? 1.0 : 0.0);
    int2 cell = int2(floor(uv + (odd ? 0.0 : 0.5))) % count;
    nodeWrite(out0, gid, nodeValueOut(value));
    nodeWrite(out1, gid, nodeValueOut(hash1(int3(cell, odd ? 1 : 0), p.info.w)));
}
