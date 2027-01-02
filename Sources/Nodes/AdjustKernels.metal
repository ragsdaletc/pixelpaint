// Adjust node kernels (Task 8): levels, colorRamp, invert, hsvAdjust, threshold, transform,
// warp, blur, edgeDetect, posterize, snapToPalette, dither, image. One kernel per kind, named
// "node_" + rawValue, taking NODE_ARGS. Conventions: NodeCommon.h.
#include "NodeCommon.h"
#include "../Render/BlendCommon.h"
#include "Projection.h"

// MARK: - Color adjusts

/// f[0..4].x = inLow, inHigh, gamma, outLow, outHigh. Alpha unchanged.
kernel void node_levels(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    float inLow = p.f[0].x, inHigh = p.f[1].x, gamma = max(p.f[2].x, 0.01);
    float outLow = p.f[3].x, outHigh = p.f[4].x;
    float3 t = clamp((c.rgb - inLow) / max(inHigh - inLow, 1e-5), 0.0, 1.0);
    t = pow(t, float3(1.0 / gamma));
    nodeWrite(out0, gid, float4(outLow + t * (outHigh - outLow), c.a));
}

/// Stops in extra as pairs (color, position in .x), element count in i[1].w (2 per stop), sorted.
kernel void node_colorRamp(NODE_ARGS) {
    NODE_GUARD
    float v = nodeInValue(in0, gid);
    int n = NODE_EXTRA_COUNT(p) / 2;   // two float4 per stop
    if (n <= 0) { nodeWrite(out0, gid, float4(v, v, v, 1.0)); return; }
    float4 result = extra[0];
    if (v >= extra[2 * (n - 1) + 1].x) {
        result = extra[2 * (n - 1)];
    } else if (v > extra[1].x) {
        for (int k = 0; k + 1 < n; k++) {
            float p0 = extra[2 * k + 1].x, p1 = extra[2 * (k + 1) + 1].x;
            if (v <= p1) {
                float t = (p1 - p0) > 1e-6 ? (v - p0) / (p1 - p0) : 1.0;
                result = mix(extra[2 * k], extra[2 * (k + 1)], clamp(t, 0.0, 1.0));
                break;
            }
        }
    }
    nodeWrite(out0, gid, result);
}

kernel void node_invert(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    nodeWrite(out0, gid, float4(1.0 - c.rgb, c.a));
}

/// f[0].x hue shift (turns), f[1].x saturation multiplier, f[2].x value multiplier.
kernel void node_hsvAdjust(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    float3 hsv = rgb2hsvB(clamp(c.rgb, 0.0, 1.0));
    hsv.x = fract(hsv.x + p.f[0].x);
    hsv.y = clamp(hsv.y * p.f[1].x, 0.0, 1.0);
    hsv.z = clamp(hsv.z * p.f[2].x, 0.0, 1.0);
    nodeWrite(out0, gid, float4(hsv2rgbB(hsv), c.a));
}

kernel void node_threshold(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(nodeInValue(in0, gid) >= p.f[0].x ? 1.0 : 0.0));
}

/// Steps levels: round(c * (n - 1)) / (n - 1). i[0].x = steps.
kernel void node_posterize(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    float m = float(max(nodeInt(p, 0), 2) - 1);
    nodeWrite(out0, gid, float4(floor(clamp(c.rgb, 0.0, 1.0) * m + 0.5) / m, c.a));
}

/// Palette colors in extra (count i[1].w). Nearest by RGB distance; no palette passes through.
kernel void node_snapToPalette(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    int n = NODE_EXTRA_COUNT(p);
    if (n <= 0) { nodeWrite(out0, gid, c); return; }
    float best = 1e30;
    float3 pick = extra[0].rgb;
    for (int k = 0; k < n; k++) {
        float3 d = extra[k].rgb - c.rgb;
        float dist = dot(d, d);
        if (dist < best) { best = dist; pick = extra[k].rgb; }
    }
    nodeWrite(out0, gid, float4(pick, c.a));
}

/// One color per block of i[0].x texels, counted from the top left corner. i[0].y: 0 the block's middle
/// texel, 1 the average of up to 8 x 8 texels spread over the block (weighted by alpha).
kernel void node_pixelate(NODE_ARGS) {
    NODE_GUARD
    int n = max(nodeInt(p, 0), 1);
    int2 size = int2(nodeSize(p));
    int2 start = (int2(gid) / n) * n;
    int2 end = min(start + n, size);
    if (nodeInt(p, 1) == 0) {
        nodeWrite(out0, gid, nodeInAt(in0, min(start + n / 2, end - 1)));
        return;
    }
    int stride = max(1, (n + 7) / 8);
    float4 sum = float4(0.0);
    float3 plain = float3(0.0);
    float count = 0.0;
    for (int y = start.y + stride / 2; y < end.y; y += stride) {
        for (int x = start.x + stride / 2; x < end.x; x += stride) {
            float4 c = nodeInAt(in0, int2(x, y));
            sum += float4(c.rgb * c.a, c.a);
            plain += c.rgb;
            count += 1.0;
        }
    }
    if (count == 0.0) { nodeWrite(out0, gid, nodeInAt(in0, start)); return; }
    float3 rgb = sum.a > 0.0 ? sum.rgb / sum.a : plain / count;
    nodeWrite(out0, gid, float4(rgb, sum.a / count));
}

/// Passes one of its four inputs on. i[0].x = which.
kernel void node_switcher(NODE_ARGS) {
    NODE_GUARD
    int k = nodeInt(p, 0);
    nodeWrite(out0, gid, k == 0 ? nodeIn(in0, gid) : k == 1 ? nodeIn(in1, gid) : k == 2 ? nodeIn(in2, gid) : nodeIn(in3, gid));
}

/// in0 = the part's mask, made on the CPU (PartMask.swift); zero when the part isn't there.
kernel void node_partMask(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(nodeInValue(in0, gid)));
}

// MARK: - Dither

/// DitherPattern.covers(x, y, amount:) for the patterns a node offers (raw values:
/// 1 checker, 2 quarter, 3 threeQuarter, 4 rows, 5 columns, 6 diagonal).
static bool ditherCovers(int pattern, int x, int y) {
    switch (pattern) {
        case 2: return (x & 1) == 0 && (y & 1) == 0;
        case 3: return !((x & 1) == 1 && (y & 1) == 1);
        case 4: return (y & 1) == 0;
        case 5: return (x & 1) == 0;
        case 6: return (((x + y) % 4) + 4) % 4 == 0;
        default: return ((x + y) & 1) == 0;
    }
}

/// Fraction of texels the pattern covers over its tile.
static float ditherCoverage(int pattern) {
    switch (pattern) {
        case 2: return 0.25;
        case 3: return 0.75;
        case 6: return 0.25;
        default: return 0.5;   // checker, rows, columns
    }
}

/// Ordered dither from value to density. The chosen pattern is the slice at its own
/// coverage c: covered texels turn on at v >= c * bq, uncovered ones at v > c + (1 - c) * bq,
/// bq being the 4x4 Bayer threshold. v = c reproduces the pattern, v <= 0 is empty, v >= 1
/// is full, and density rises monotonically. i[0].x = DitherPattern raw value.
kernel void node_dither(NODE_ARGS) {
    NODE_GUARD
    const float bayer[16] = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5};
    float v = nodeInValue(in0, gid);
    int pattern = nodeInt(p, 0);
    float c = ditherCoverage(pattern);
    float bq = (bayer[(gid.y & 3u) * 4u + (gid.x & 3u)] + 0.5) / 16.0;
    bool covered = ditherCovers(pattern, int(gid.x), int(gid.y));
    bool on = covered ? (v >= c * bq) : (v > c + (1.0 - c) * bq);
    if (v <= 0.0) { on = false; }
    if (v >= 1.0) { on = true; }
    nodeWrite(out0, gid, nodeValueOut(on ? 1.0 : 0.0));
}

// MARK: - Spatial

/// Wraps (tile) or clamps a texel coordinate to the grid.
static int2 adjustWrap(int2 q, uint2 size, bool tile) {
    int2 s = int2(size);
    if (!tile) { return clamp(q, int2(0), s - 1); }
    int2 m = q % s;
    return select(m, m + s, m < 0);
}

/// How far wired coordinates get from one texel to the next. Of both sides the shorter step counts, because the
/// other one can cross a seam.
static float2 adjustSpread(texture2d<float, access::read> coords, uint2 gid, constant NodeParams& p) {
    int2 at = int2(gid), last = int2(nodeSize(p)) - 1;
    float2 here = nodeInAt(coords, at).xy, most = float2(0.0);
    for (int k = 0; k < 2; k++) {
        int2 step = k == 0 ? int2(1, 0) : int2(0, 1);
        float2 after = nodeInAt(coords, at + step).xy - here, before = here - nodeInAt(coords, at - step).xy;
        if (at[k] == 0) { before = after; }
        if (at[k] >= last[k]) { after = before; }
        most = max(most, abs(dot(after, after) < dot(before, before) ? after : before));
    }
    return most;
}

/// A picture between its texels, for Smooth materials. `density`: how many of them lie behind one texel.
static float4 adjustBlend(texture2d<float, access::read> color, float2 at, constant NodeParams& p, bool tile, float density) {
    return projectionBlend(color, at / float2(nodeSize(p)), tile ? 0 : 2, clamp(density, 1.0, 4096.0));
}

/// f[0].xy offset (texels), f[1].x rotation (degrees), f[2].x scale X, f[3].x scale Y, i[0].x tile.
/// Inverse-maps each texel about the grid center, then reads the nearest source texel.
/// A connected Coords says which place of the picture each texel shows, instead of its own.
kernel void node_transform(NODE_ARGS) {
    NODE_GUARD
    float2 size = float2(p.info.x, p.info.y);
    float a = p.f[1].x * (M_PI_F / 180.0);
    float2 s = float2(max(p.f[2].x, 1e-3), max(p.f[3].x, 1e-3));
    float ca = cos(a), sa = sin(a);
    float2 at = float2(gid) + 0.5;
    if (nodeConnected(p, 1)) {
        at = nodeInVector(in1, gid).xy;
        if (!nodeTexelCoords(p)) { at *= size; }
    }
    float2 d = at - size * 0.5;
    float2 r = float2(ca * d.x + sa * d.y, -sa * d.x + ca * d.y) / s;
    float2 src = r + size * 0.5 - p.f[0].xy;
    if (nodeSmooth(p)) {
        bool tile = nodeInt(p, 0) != 0;
        float2 spread = float2(1.0);
        if (nodeConnected(p, 1)) { spread = adjustSpread(in1, gid, p) * (nodeTexelCoords(p) ? float2(1.0) : size); }
        float4 c = adjustBlend(in0, src, p, tile, max(spread.x, spread.y) / min(s.x, s.y));
        float2 place = tile ? src - floor(src / size) * size : clamp(src, float2(0.5), size - 0.5);
        float4 crop = float4(p.f[4].x, p.f[6].x, p.f[5].x, p.f[7].x);
        float4 left = select(float4(1.0), saturate(float4(place, size - place) - crop * size.xyxy + 0.5), crop > 0.0);
        nodeWrite(out0, gid, mix(float4(0, 0, 0, 1), c, left.x * left.y * left.z * left.w));
        return;
    }
    int2 q = adjustWrap(int2(floor(src)), nodeSize(p), nodeInt(p, 0) != 0);
    float2 uv = (float2(q) + 0.5) / size;
    bool inside = uv.x >= p.f[4].x && uv.x < 1.0 - p.f[5].x &&
                  uv.y >= p.f[6].x && uv.y < 1.0 - p.f[7].x;
    nodeWrite(out0, gid, inside ? nodeInAt(in0, q) : float4(0,0,0,1));
}

/// The value that pushes: Direction's, or the picture's own brightness when nothing is connected there.
static float warpHeight(texture2d<float, access::read> color, texture2d<float, access::read> direction,
                        constant NodeParams& p, int2 q) {
    q = adjustWrap(q, nodeSize(p), nodeInt(p, 1) != 0);
    return nodeConnected(p, 1) ? nodeInAt(direction, q).x : dot(nodeInAt(color, q).rgb, float3(0.2126, 0.7152, 0.0722));
}

/// Shifts each texel, on Pixel materials by whole texels. f[0].x = amount, f[1].x = angle (degrees); i: 0 push (angle, slope), 1 tile,
/// 2 whether a single value pushes (set by the evaluator; NodeGraph.warpsByValue).
/// A color or vector shifts by (Direction - 0.5) * 2 * amount, so 0.5 stays in place.
/// Angle: a connected value does the same along (cos angle, sin angle). The picture's own brightness pushes one way only.
/// Slope: the value is a height, and the picture moves downhill, away from white. A slope that would go from black to
/// white over an eighth of the texture moves it by the whole amount, which is also the most.
kernel void node_warp(NODE_ARGS) {
    NODE_GUARD
    int2 at = int2(gid);
    float amount = p.f[0].x;
    float2 shift;
    if (nodeInt(p, 2) == 0) {
        shift = (nodeInVector(in1, gid).xy - 0.5) * 2.0 * amount;
    } else if (nodeInt(p, 0) == 1) {
        uint2 size = nodeSize(p);
        int side = int(min(size.x, size.y));
        int reach = max(side / 128, 1);
        float2 slope = float2(warpHeight(in0, in1, p, at + int2(reach, 0)) - warpHeight(in0, in1, p, at - int2(reach, 0)),
                              warpHeight(in0, in1, p, at + int2(0, reach)) - warpHeight(in0, in1, p, at - int2(0, reach)));
        slope *= float(side) / float(16 * reach);
        shift = slope * (amount / max(length(slope), 1.0));
    } else {
        float a = p.f[1].x * (M_PI_F / 180.0);
        float push = warpHeight(in0, in1, p, at);
        if (nodeConnected(p, 1)) { push = (push - 0.5) * 2.0; }
        shift = float2(cos(a), sin(a)) * push * amount;
    }
    if (nodeSmooth(p)) {
        nodeWrite(out0, gid, adjustBlend(in0, float2(at) + 0.5 + shift, p, nodeInt(p, 1) != 0, 1.0));
        return;
    }
    int2 q = adjustWrap(at + int2(floor(shift + 0.5)), nodeSize(p), nodeInt(p, 1) != 0);
    nodeWrite(out0, gid, nodeInAt(in0, q));
}

/// Box blur (alpha-weighted), radius f[0].x rounded to 1...64, i[0].x tile. A square average is
/// an average of rows followed by one of columns, so the cost grows with the radius, not its square.
static int blurRadius(constant NodeParams& p) { return clamp(int(p.f[0].x + 0.5), 1, 64); }

/// A place beside a texel, for Blur and Edge detect: past the edge it's the edge, or the other side with tile.
static int2 besideTexel(uint2 gid, int2 away, constant NodeParams& p) {
    return adjustWrap(int2(gid) + away, nodeSize(p), nodeInt(p, 0) != 0);
}

/// First pass: averages along x, color multiplied by alpha.
kernel void node_blurRows(NODE_ARGS) {
    NODE_GUARD
    int r = blurRadius(p);
    float4 sum = float4(0.0);
    for (int dx = -r; dx <= r; dx++) {
        float4 c = nodeInAt(in0, besideTexel(gid, int2(dx, 0), p));
        sum += float4(c.rgb * c.a, c.a);
    }
    nodeWrite(out0, gid, sum / float(2 * r + 1));
}

/// Second pass: in0 is the first pass's output.
kernel void node_blur(NODE_ARGS) {
    NODE_GUARD
    int r = blurRadius(p);
    float4 sum = float4(0.0);
    for (int dy = -r; dy <= r; dy++) { sum += nodeInAt(in0, besideTexel(gid, int2(0, dy), p)); }
    float3 rgb = sum.a > 1e-6 ? sum.rgb / sum.a : float3(0.0);
    nodeWrite(out0, gid, float4(rgb, sum.a / float(2 * r + 1)));
}

static bool adjustIsEdge(texture2d<float, access::read> t, uint2 gid, constant NodeParams& p) {
    float c = nodeIn(t, gid).x;
    float m = max(max(abs(c - nodeInAt(t, besideTexel(gid, int2(1, 0), p)).x), abs(c - nodeInAt(t, besideTexel(gid, int2(-1, 0), p)).x)),
                  max(abs(c - nodeInAt(t, besideTexel(gid, int2(0, 1), p)).x), abs(c - nodeInAt(t, besideTexel(gid, int2(0, -1), p)).x)));
    return m >= (1.0 / 255.0) - 1e-4;
}

/// 1 where a value differs from a 4-neighbor by at least 1/255; i[0].x tile; f[0].x = width (1...64), the
/// number of texels (width - 1 dilation steps) the edge grows outward, first along x, then y.
static int edgeSteps(constant NodeParams& p) { return clamp(int(p.f[0].x + 0.5), 1, 64) - 1; }

/// First pass: edges.
kernel void node_edgeMask(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(adjustIsEdge(in0, gid, p) ? 1.0 : 0.0));
}

/// Second pass: in0 = edges.
kernel void node_edgeRows(NODE_ARGS) {
    NODE_GUARD
    int steps = edgeSteps(p);
    float result = 0.0;
    for (int dx = -steps; dx <= steps && result == 0.0; dx++) { result = nodeInAt(in0, besideTexel(gid, int2(dx, 0), p)).x; }
    nodeWrite(out0, gid, nodeValueOut(result));
}

/// Last pass: in0 = edges grown along x.
kernel void node_edgeDetect(NODE_ARGS) {
    NODE_GUARD
    int steps = edgeSteps(p);
    float result = 0.0;
    for (int dy = -steps; dy <= steps && result == 0.0; dy++) { result = nodeInAt(in0, besideTexel(gid, int2(0, dy), p)).x; }
    nodeWrite(out0, gid, nodeValueOut(result));
}

// MARK: - Image

/// Slots follow the Image node's settings; packAdjust turns position (6), size (8) and the rotation (9)
/// into the model's own axes. f[15] is the model's center and largest dimension, in texels.
/// Which way the texture runs along the model at a texel, from the ones around it. PositionMap.frame does the same.
static float2x3 imageFrame(texture2d<float, access::read> position, texture2d<float, access::read> normal,
                           texture2d<float, access::read> scalar, uint2 gid, float3 n) {
    int2 end = int2(position.get_width(), position.get_height());
    float3 here = nodeIn(position, gid).xyz;
    float island = nodeIn(scalar, gid).b;
    float3 way[2] = { float3(0.0), float3(0.0) };
    for (int k = 0; k < 4; ++k) {
        int axis = k >> 1, side = (k & 1) == 0 ? 1 : -1;
        if (any(way[axis] != 0.0)) { continue; }
        int2 q = int2(gid) + (axis == 0 ? int2(side, 0) : int2(0, side));
        if (any(q < 0) || any(q >= end)) { continue; }
        float4 s = nodeInAt(scalar, q);
        if (s.a < 0.5 || s.b != island) { continue; }
        float3 v = (nodeInAt(position, q).xyz - here) * float(side);
        v -= n * dot(n, v);
        if (dot(v, v) > 1e-8) { way[axis] = normalize(v); }
    }
    if (all(way[0] == 0.0)) { way[0] = all(way[1] == 0.0) ? normalize(cross(n, abs(n.x) < 0.9 ? float3(1, 0, 0) : float3(0, 1, 0))) : cross(way[1], n); }
    float3 down = cross(n, way[0]);
    return float2x3(way[0], dot(down, way[1]) < 0.0 ? -down : down);
}

kernel void node_image(NODE_ARGS) {
    NODE_GUARD
    float4 c = float4(0.0);
    if (nodeConnected(p, 1)) {
        float angle = p.f[2].x * M_PI_F / 180.0;
        ImageProjection projection;
        projection.tile = float4(p.f[0].x, p.f[1].x, p.f[3].x, p.f[4].x);
        projection.spin = float4(cos(angle), sin(angle), p.f[5].x, float(nodeInt(p, 1)));
        projection.place = float4(p.f[6].xyz, float(nodeInt(p, 0)));
        projection.size = p.f[8];
        projection.turn = p.f[9];
        if (nodeInt(p, 0) == 0) {
            float2 uv = nodeCoords(in0, nodeConnected(p, 0), gid, nodeSize(p)).xy;
            float2 one = nodeTexelCoords(p) ? 1.0 / float2(max(nodeSize(p), uint2(1))) : float2(1.0);
            uv *= one;
            if (nodeConnected(p, 0) && projection.size.w > 0.0) {
                float2 many = adjustSpread(in0, gid, p) * one * abs(projection.tile.xy) * float2(in1.get_width(), in1.get_height());
                projection.size.w = clamp(max(many.x, many.y), 1.0, 4096.0);
            }
            c = projectionRead(in1, uv - 0.5, projection);
            if (nodeInt(p, 2) != 0 && c.a > 0.0) {
                float3 t = projectionNormal(c, nodeInt(p, 2) == 1);
                float2 k = projection.spin.xy;
                c = projectionPacked(float3(k.x * t.x - k.y * t.y, k.y * t.x + k.x * t.y, t.z), c.a);
            }
        } else {
            float3 q = (nodeIn(position, gid).xyz - p.f[15].xyz) / max(p.f[15].w, 1e-6);
            float3 n = nodeIn(normal, gid).xyz;
            if (nodeInt(p, 2) != 0 && dot(n, n) > 0.0) {
                n = normalize(n);
                float2x3 frame = imageFrame(position, normal, scalar, gid, n);
                c = projectionNormals(in1, q, n, frame[0], frame[1], nodeInt(p, 2) == 1, projection);
            } else {
                c = projectionSample(in1, q, n, projection);
            }
        }
    }
    nodeWrite(out0, gid, c);
    nodeWrite(out1, gid, nodeValueOut(c.a));
}

/// A layer's picture as it's being mapped (MappingPreview.pictures). `points` has w = 1 on the model.
kernel void map_picture(texture2d<float, access::read> picture [[texture(0)]],
                        texture2d<float, access::write> target [[texture(1)]],
                        texture2d<float, access::read> points [[texture(2)]],
                        texture2d<float, access::read> normals [[texture(3)]],
                        constant ImageProjection& u [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= target.get_width() || gid.y >= target.get_height()) { return; }
    ImageProjection projection = u;
    float4 c = float4(0.0);
    if (projection.place.w < 0.5) {
        c = projectionRead(picture, (float2(gid) + 0.5) / float2(target.get_width(), target.get_height()) - 0.5, projection);
    } else {
        float4 point = points.read(gid);
        if (point.w > 0.5) { c = projectionSample(picture, point.xyz, normals.read(gid).xyz, projection); }
    }
    target.write(c, gid);
}

static float4 fillChannel(int slot, constant NodeParams& p) {
    if (slot == 7) { return float4(128.0 / 255.0, 128.0 / 255.0, 1.0, 1.0); }
    return slot == 0 || slot == 5 ? p.f[slot] : nodeValueOut(p.f[slot].x);
}

kernel void node_materialFill(NODE_ARGS) {
    NODE_GUARD
    int base = NODE_PAIR_BASE(p);
    nodeWrite(out0, gid, fillChannel(base, p));
    nodeWrite(out1, gid, fillChannel(base + 1, p));
}

// Alpha-weighted samples prevent transparent colors bleeding into opaque edges.
kernel void node_directionalBlur(NODE_ARGS) {
    NODE_GUARD
    int r = clamp(nodeInt(p, 0), 0, 128);
    float angle = p.f[0].x * (M_PI_F / 180.0);
    float2 axis = float2(cos(angle), sin(angle));
    float4 sum = float4(0.0);
    // Sample behind the destination so a bright point trails along the chosen angle.
    int end = nodeInt(p, 2) != 0 ? 0 : r;
    for (int i = -r; i <= end; ++i) {
        int2 q = int2(gid) + int2(round(axis * float(i)));
        float4 c = nodeInAt(in0, adjustWrap(q, nodeSize(p), nodeInt(p, 1) != 0));
        sum += float4(c.rgb * c.a, c.a);
    }
    float3 rgb = sum.a > 1e-6 ? sum.rgb / sum.a : float3(0.0);
    nodeWrite(out0, gid, float4(rgb, sum.a / float(end + r + 1)));
}

// Grayscale dilation (positive) or erosion (negative) with a disk footprint, radius up to 64.
// First pass: the largest (smallest) value of the 2, 4, 8, 16 (out0) and 32, 64, 128 (out1)
// texels starting here and going right. Any row of the disk is then covered by two of those runs.
kernel void node_growRows(NODE_ARGS) {
    NODE_GUARD
    int radius = clamp(nodeInt(p, 0), -64, 64);
    float s = radius < 0 ? -1.0 : 1.0;
    int length = 1 << (31 - int(clz(uint(2 * abs(radius) + 1))));
    float best = -INFINITY;
    float runs[8] = {0, 0, 0, 0, 0, 0, 0, 0};
    int level = 0;
    for (int x = 0; x < length; ++x) {
        best = max(best, s * nodeInAt(in0, adjustWrap(int2(gid) + int2(x, 0), nodeSize(p), nodeInt(p, 1) != 0)).x);
        if (x + 1 == (2 << level)) { runs[level] = best; level++; }
    }
    nodeWrite(out0, gid, float4(runs[0], runs[1], runs[2], runs[3]));
    nodeWrite(out1, gid, float4(runs[4], runs[5], runs[6], 0.0));
}

// Last pass: in0 = the value, in1 and in2 = the runs.
kernel void node_growShrink(NODE_ARGS) {
    NODE_GUARD
    int radius = clamp(nodeInt(p, 0), -64, 64);
    int r = abs(radius);
    float s = radius < 0 ? -1.0 : 1.0;
    bool tile = nodeInt(p, 1) != 0;
    int2 size = int2(nodeSize(p));
    float result = s * nodeIn(in0, gid).x;
    for (int y = -r; y <= r; ++y) {
        int w = int(floor(sqrt(float(r * r - y * y)) + 1e-4));
        int lo = int(gid.x) - w, hi = int(gid.x) + w, row = int(gid.y) + y;
        if (!tile) { lo = max(lo, 0); hi = min(hi, size.x - 1); }
        int level = 31 - int(clz(uint(hi - lo + 1)));
        int2 a = adjustWrap(int2(lo, row), uint2(size), tile);
        int2 b = adjustWrap(int2(hi + 1 - (1 << level), row), uint2(size), tile);
        if (level == 0) {
            result = max(result, s * nodeInAt(in0, a).x);
        } else if (level <= 4) {
            result = max(result, max(nodeInAt(in1, a)[level - 1], nodeInAt(in1, b)[level - 1]));
        } else {
            result = max(result, max(nodeInAt(in2, a)[level - 5], nodeInAt(in2, b)[level - 5]));
        }
    }
    nodeWrite(out0, gid, nodeValueOut(s * result));
}
