#include "NodeCommon.h"
#include "SurfaceGradient.h"
// Generator node kernels (Task 7): noise (all types), gradient,
// shape, bricks, checker, stripes, splatter. One kernel per kind, named "node_" + rawValue,
// taking NODE_ARGS. Conventions: NodeCommon.h.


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

/// The cell a random number belongs to. With a period above 0 the pattern repeats after that many cells in x and y.
static inline int3 genCell(int3 c, int period) {
    if (period <= 0) { return c; }
    int2 m = c.xy % period;
    return int3(select(m, m + period, m < 0), c.z);
}

static inline float valueNoise3(float3 q, uint seed, int period) {
    float3 fl = floor(q);
    int3 c = int3(fl);
    float3 f = q - fl;
    float3 w = float3(genSmooth(f.x), genSmooth(f.y), genSmooth(f.z));
    float v[8];
    for (int k = 0; k < 8; k++) {
        v[k] = hash1(genCell(c + int3(k & 1, (k >> 1) & 1, (k >> 2) & 1), period), seed);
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
static inline float perlin3(float3 q, uint seed, int period) {
    float3 fl = floor(q);
    int3 c = int3(fl);
    float3 f = q - fl;
    float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float v[8];
    for (int k = 0; k < 8; k++) {
        int3 o = int3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
        v[k] = dot(genGrad(genCell(c + o, period), seed), f - float3(o));
    }
    float x00 = mix(v[0], v[1], w.x);
    float x10 = mix(v[2], v[3], w.x);
    float x01 = mix(v[4], v[5], w.x);
    float x11 = mix(v[6], v[7], w.x);
    return clamp(mix(mix(x00, x10, w.y), mix(x01, x11, w.y), w.z) * 1.2, -1.0, 1.0);
}

/// Signed 3D simplex noise, about -1...1. Its corners lie on a slanted grid, which only repeats along x and y after
/// being turned half way round its diagonal. So with a period the place is turned first, and each corner is turned back
/// to find its cell, counted in halves.
static inline float simplex3(float3 v, uint seed, int period) {
    if (period > 0) {
        v.z += 0.25;    // Between two layers of corners, where the noise would be 0.
        v = (v.x + v.y + v.z) * (2.0 / 3.0) - v;
    }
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
            int3 corner = i + offs[k];
            if (period > 0) { corner = genCell(corner.x + corner.y + corner.z - 2 * corner, 2 * period); }
            n += t * t * dot(genGrad(corner, seed), xs[k]);
        }
    }
    return clamp(45.0 * n, -1.0, 1.0);
}

/// One octave of a fractal type, 0...1. Types: 0 perlin, 1 simplex, 2 value, 5 ridged, 6 billow.
static inline float genOctave(int type, float3 q, uint seed, int period) {
    if (type == 1) { return simplex3(q, seed, period) * 0.5 + 0.5; }
    if (type == 2) { return valueNoise3(q, seed, period); }
    float n = perlin3(q, seed, period);
    if (type == 5) { return 1.0 - fabs(n); }
    if (type == 6) { return fabs(n); }
    return n * 0.5 + 0.5;
}

/// Slots (spec order): f[0].x scale, f[1].xyz offset, f[2].x roughness, f[3].x lacunarity,
/// f[4].x jitter; i: 0 type (perlin, simplex, value, cells, white, ridged, billow), 1 octaves,
/// 2 cellOutput (distance, second, edge, random), 3 tile. With tile, scale and lacunarity count as whole numbers and
/// every octave repeats once across the texture. The evaluator switches it off for places on the model.
kernel void node_noise(NODE_ARGS) {
    NODE_GUARD
    int type = nodeInt(p, 0);
    if (type == 4) {
        nodeWrite(out0, gid, nodeValueOut(hash3(gid, p.info.w).x));
        return;
    }
    bool texel = nodeTexelCoords(p);
    float3 c = nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)) + p.f[1].xyz;
    int period = !texel && nodeInt(p, 3) != 0 ? int(clamp(floor(p.f[0].x + 0.5), 1.0, 4096.0)) : 0;
    float3 q = genScaled(c, period > 0 ? float(period) : p.f[0].x, texel);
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
                    float3 h = hash3(genCell(cell, period), p.info.w);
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
        else if (co == 3) { r = hash1(genCell(bestCell, period), p.info.w + 1u); }
        nodeWrite(out0, gid, nodeValueOut(clamp(r, 0.0, 1.0)));
        return;
    }
    if (!texel) { q.z += 0.5; }
    int octaves = clamp(nodeInt(p, 1), 1, 12);
    float gain = clamp(p.f[2].x, 0.0, 1.0);
    float lac = clamp(p.f[3].x, 1.0, 16.0);
    if (period > 0) { lac = floor(lac + 0.5); }
    float sum = 0.0;
    float norm = 0.0;
    float amp = 1.0;
    for (int o = 0; o < octaves; o++) {
        sum += amp * genOctave(type, q, p.info.w + uint(o) * 101u, period);
        norm += amp;
        amp *= gain;
        q *= lac;
        // Past four million cells no texture shows where it repeats.
        if (period < 4000000) { period *= int(lac); }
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
    float r = surfaceGradient(c,nodeInt(p,0),nodeInt(p,1),nodeInt(p,2),p.f[0].x,p.f[1].xy);
    nodeWrite(out0, gid, nodeValueOut(r));
}

// MARK: - Shape

/// Signed distance-like value in local space: >= 0 inside, in UV units. Hard edge, no filtering.
/// kind: 0 square, 1 circle, 2 polygon, 3 star, 4 ring. `size` is the full width/height,
/// `corner` rounds square, polygon and star corners (0...0.5 of the shape's size), and is the
/// hole of a ring (0...1 of its width).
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
        d = min(0.5 - len, len - 0.5 * corner);
    } else {
        float n = float(clamp(sides, 3, 128));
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

/// Height of a shape at q, 0...1. `kind` follows NodeCatalog.shapes; a, b and n are the shape's own
/// settings (NodeParams.packShapes). An outline above 0 keeps only a band that wide inside the edge.
static inline float genShapeValue(float2 q, int kind, int n, float a, float b, float2 size, float outline) {
    size = max(size, float2(1e-4));
    float m = min(size.x, size.y);
    float2 u = q / size * 2.0;      // -1...1 across the shape
    float r = length(u);
    float edge = max(fabs(u.x), fabs(u.y));
    float bell = r < 1.0 ? pow(0.5 + 0.5 * cos(M_PI_F * r), 1.0 / max(a, 0.05)) : 0.0;
    switch (kind) {
        case 2: return r < 1.0 ? pow(1.0 - r * r, mix(1.0, 0.5, saturate(a))) : 0.0;
        case 3: return bell;
        case 4: return pow(saturate((1.0 - r) / max(1.0 - b, 0.01)), max(a, 0.1));
        case 5: return saturate((1.0 - edge) / max(1.0 - b, 0.01));
        case 6: return edge <= 1.0 ? pow(saturate((u.x + 1.0) * 0.5), log(0.5) / log(clamp(a, 0.01, 0.99))) : 0.0;
        case 7: return edge <= 1.0 ? 0.5 - 0.5 * cos((u.x + 1.0) * M_PI_F * float(max(n, 1))) : 0.0;
        case 8: return u.x >= 0.0 ? bell : 0.0;
        case 9: return bell * (0.65 + 0.35 * cos(r * 2.0 * M_PI_F * float(max(n, 1))));
        default: break;
    }
    float d;
    float fade = 0.0;               // distance from the edge to full height
    if (kind == 0) {
        d = genShapeSDF(q, 0, 0, size, a);
        fade = b * 0.5 * m;
    } else if (kind == 1) {
        d = (1.0 - r) * 0.5 * m;
        fade = a * 0.5 * m;
    } else if (kind == 10) {
        d = min(1.0 - r, length(u - float2(1.2 * a, 0.0)) - 0.92) * 0.5 * m;
    } else if (kind == 11) {
        float2 h = size * float2(0.5, 0.25);
        float rad = min(h.x, h.y);
        d = rad - length(max(fabs(q) - (h - rad), 0.0));
        fade = a * rad;
    } else {
        d = genShapeSDF(q, kind - 10, n, size, a);
    }
    if (d < 0.0) { return 0.0; }
    if (outline > 0.0) { return d < outline ? 1.0 : 0.0; }
    return fade > 1e-6 ? saturate(d / fade) : 1.0;
}

/// Slots: f[0] width, height and the shape's a, b; f[1].x rotation (degrees), y outline width;
/// i: 0 shape, 1 the shape's n, 2 outline, 3 tiling.
kernel void node_shape(NODE_ARGS) {
    NODE_GUARD
    float2 c = genCoords(in0, p, gid).xy;
    int tiling = nodeInt(p, 3);
    if (tiling > 1) { c = fract(c * float(tiling)); }
    float2 q = genRotate(c - 0.5, -p.f[1].x * (M_PI_F / 180.0));
    float outline = nodeInt(p, 2) != 0 ? max(p.f[1].y, 1e-4) : 0.0;
    nodeWrite(out0, gid, nodeValueOut(genShapeValue(q, nodeInt(p, 0), nodeInt(p, 1), p.f[0].z, p.f[0].w,
                                                    p.f[0].xy, outline)));
}

// MARK: - Bricks

/// Slots: f[0].x mortar, f[1].x row offset, f[2].x size jitter; i: 0 columns, 1 rows, 2 whether they lie on the texture (set by the
/// evaluator); seed in info.w.
/// Cell is one random 0-1 value per brick (constant across it). Size jitter shrinks each
/// brick's body by a random amount, never past the mortar-free middle. A brick the texture's edge cuts goes on at the
/// other side.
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
    if (nodeInt(p, 2) != 0) {
        int2 count = int2(int(cols), int(rows));
        int2 m = cell.xy % count;
        cell.xy = select(m, m + count, m < 0);
    }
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

/// Slots: f[0].x angle, f[1].x width; i: 0 type (sharp, sine, zigzag), 1 count. The waves start halfway and rise first.
kernel void node_stripes(NODE_ARGS) {
    NODE_GUARD
    float3 c = genCoords(in0, p, gid);
    float a = p.f[0].x * (M_PI_F / 180.0);
    float t = dot(c.xy, float2(cos(a), sin(a))) * float(max(nodeInt(p, 1), 1));
    float r = fract(t);
    if (nodeInt(p, 0) == 1) { r = 0.5 + 0.5 * sin(2.0 * M_PI_F * r); }
    else if (nodeInt(p, 0) == 2) { r = 1.0 - fabs(fract(t + 0.25) * 2.0 - 1.0); }
    else { r = (t - floor(t)) < clamp(p.f[1].x, 0.01, 1.0) ? 1.0 : 0.0; }
    nodeWrite(out0, gid, nodeValueOut(r));
}

// MARK: - Splatter

static inline int genGcd(int a, int b) {
    while (b != 0) { int t = a % b; a = b; b = t; }
    return a;
}

struct SplatSettings {
    float2 size;        // width and height in UV units, before randomness
    float2 sizeRandom;
    float scaleRandom;
    float valueRandom;
    float rotationRandom;
    int kind;
    int n;
    float2 own;         // the shape's a and b
    bool pattern;
    uint seed;
};

/// One instance's contribution at `uv` (UV units): shape (or pattern) times its random brightness.
static inline float genSplatInstance(float2 uv, float2 center, int3 key, float rotation, SplatSettings s,
                                     texture2d<float, access::read> pat) {
    float3 h2 = hash3(key, s.seed + 101u);
    float3 h3 = hash3(key, s.seed + 202u);
    float2 size = s.size * (1.0 - s.scaleRandom * h2.z) * (1.0 - s.sizeRandom * h3.xy);
    if (min(size.x, size.y) < 1e-6) { return 0.0; }
    float2 local = genRotate(uv - center, -(rotation + h2.x * 2.0 * M_PI_F * s.rotationRandom)) / size;
    if (fabs(local.x) > 0.5 || fabs(local.y) > 0.5) { return 0.0; }
    float shape;
    if (s.pattern) {
        float2 patSize = float2(float(pat.get_width()), float(pat.get_height()));
        shape = nodeInAt(pat, int2(floor((local + 0.5) * patSize))).x;
    } else {
        shape = genShapeValue(local, s.kind, s.n, s.own.x, s.own.y, float2(1.0), 0.0);
    }
    return shape * (1.0 - s.valueRandom * h2.y);
}

/// Slots: f[0].xy center, z radius, w offset; f[1] size x, y and their randomness; f[2] scale, scale
/// random, position random, brightness random; f[3] rotation (degrees), rotation random and the
/// shape's a, b; i: 0 layout (random, grid, circle), 1 count, 2 columns, 3 rows, 4 align to circle,
/// 5 shape, 6 the shape's n, 7 offset type.
/// Sizes are fractions of a cell (of an arc step in a circle). Base positions mirror
/// NodeMath.splatterCenter; position random 1 moves an instance by up to half a cell either way.
kernel void node_splatter(NODE_ARGS) {
    NODE_GUARD
    float2 c = genCoords(in0, p, gid).xy;
    int layout = nodeInt(p, 0);
    int count = clamp(nodeInt(p, 1), 1, 1024);
    float posRandom = clamp(p.f[2].z, 0.0, 10.0);
    float rotation = p.f[3].x * (M_PI_F / 180.0);
    uint seed = p.info.w;
    SplatSettings s;
    s.size = max(p.f[1].xy, 0.0) * max(p.f[2].x, 0.0);
    s.sizeRandom = saturate(p.f[1].zw);
    s.scaleRandom = saturate(p.f[2].y);
    s.valueRandom = saturate(p.f[2].w);
    s.rotationRandom = saturate(p.f[3].y);
    s.kind = nodeInt(p, 5);
    s.n = nodeInt(p, 6);
    s.own = p.f[3].zw;
    s.pattern = nodeConnected(p, 1);
    s.seed = seed;
    float result = 0.0;
    if (layout == 2) {
        float radius = p.f[0].z;
        float arcStep = 2.0 * M_PI_F * radius / float(count);
        s.size *= min(arcStep, 1.0);
        for (int i = 0; i < count; i++) {
            float theta = 2.0 * M_PI_F * float(i) / float(count);
            int3 key = int3(i, 0, 0);
            float2 center = p.f[0].xy + radius * float2(cos(theta), sin(theta))
                + (hash3(key, seed).xy - 0.5) * arcStep * posRandom;
            float turn = rotation + (nodeInt(p, 4) != 0 ? theta : 0.0);
            result = max(result, genSplatInstance(c, center, key, turn, s, in1));
        }
    } else {
        int gx = clamp(nodeInt(p, 2), 1, 256);
        int gy = clamp(nodeInt(p, 3), 1, 256);
        if (layout == 0) {
            gx = int(ceil(sqrt(float(count))));
            gy = gx;
            posRandom = min(posRandom + 1.0, 10.0); // Never lines up as a grid.
        }
        int total = gx * gy;
        // Random layout: spread the used cells over the grid with cell index * stride (coprime to total).
        int stride = 1;
        if (layout == 0) {
            stride = max(int(float(total) * 0.618), 1);
            while (genGcd(stride, total) != 1) { stride++; }
        }
        float2 cells = float2(float(gx), float(gy));
        s.size /= cells;
        // Half the space an instance can take up, in cells. The search covers at most +-8 cells
        // (17 x 17 = 289 iterations), so very large instances are shrunk to fit it instead of
        // being cut off at cell boundaries.
        bool turned = rotation != 0.0 || s.rotationRandom > 0.0;
        float2 extent = turned ? float2(0.5 * length(s.size)) * cells : 0.5 * s.size * cells;
        float room = 7.5 - 0.5 * posRandom;
        float fit = min(1.0, room / max(max(extent.x, extent.y), 1e-6));
        s.size *= fit;
        int2 reach = int2(min(ceil(extent * fit + 0.5 + 0.5 * posRandom), 8.0));
        float offset = p.f[0].w;
        int type = nodeInt(p, 7);
        // Rows slide sideways, or columns slide down. Working along the sliding axis (u) row by
        // row (v) keeps the search centred on the shifted cells.
        bool columns = layout == 1 && (type == 1 || type == 3);
        int2 grid = columns ? int2(gy, gx) : int2(gx, gy);
        int2 span = columns ? reach.yx : reach;
        float2 at = columns ? (c * cells).yx : c * cells;
        int line = int(floor(at.y));
        for (int dv = -span.y; dv <= span.y; dv++) {
            int v = line + dv;
            int wv = ((v % grid.y) + grid.y) % grid.y;
            float shift = layout == 1 ? offset * (type >= 2 ? float(wv) : float(wv & 1)) : 0.0;
            int first = int(floor(at.x - shift));
            for (int du = -span.x; du <= span.x; du++) {
                int u = first + du;
                int wu = ((u % grid.x) + grid.x) % grid.x;
                int3 key = columns ? int3(wv, wu, 0) : int3(wu, wv, 0);
                if (layout == 0 && ((key.y * gx + key.x) * stride) % total >= count) { continue; }
                float2 cell = float2(float(u) + shift, float(v)) + 0.5;
                float2 center = ((columns ? cell.yx : cell) + (hash3(key, seed).xy - 0.5) * posRandom) / cells;
                result = max(result, genSplatInstance(c, center, key, rotation, s, in1));
            }
        }
    }
    nodeWrite(out0, gid, nodeValueOut(saturate(result)));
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
    nodeWrite(out0, gid, nodeInt(p, 3) != 0 ? nodeValueOut(inside ? 1.0 : 0.0) : float4(c, 0.0, 1.0));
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
