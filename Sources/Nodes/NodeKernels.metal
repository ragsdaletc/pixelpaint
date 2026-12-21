// Core node kernels: inputs, math, blend, type conversion, output pack and thumbnails.
// Conventions: NodeCommon.h. Generators live in GeneratorKernels.metal, adjust nodes in
// AdjustKernels.metal.
#include "NodeCommon.h"
#include "../Render/BlendCommon.h"

// MARK: - Coordinates and model inputs

kernel void node_uv(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, float4(nodeUV(gid, nodeSize(p)), 0.0));
}

kernel void node_position(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, float4(nodeIn(position, gid).xyz, 0.0));
}

/// Integer pixel coordinates.
kernel void node_texel(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, float4(float(gid.x), float(gid.y), 0.0, 0.0));
}

kernel void node_normal(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, float4(nodeIn(normal, gid).xyz, 0.0));
}

kernel void node_curvature(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(nodeIn(scalar, gid).r));
}

kernel void node_ambientOcclusion(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(nodeIn(scalar, gid).g));
}

kernel void node_islandID(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, nodeValueOut(nodeIn(scalar, gid).b));
}

// MARK: - Layers

/// Layer channel socket s from a straight-alpha rgba8 layer texture: socket 0 is the color,
/// the rest are scalar channels stored in r.
static float4 layerSocket(int s, float4 t) {
    if (s == 0 || s == 5) { return t; }
    return nodeValueOut(t.r);
}

#define LAYER_KERNEL_BODY \
    NODE_GUARD \
    int base = NODE_PAIR_BASE(p); \
    nodeWrite(out0, gid, layerSocket(base, nodeIn(in0, gid))); \
    nodeWrite(out1, gid, layerSocket(base + 1, nodeIn(in1, gid)));

kernel void node_layerInput(NODE_ARGS) { LAYER_KERNEL_BODY }

kernel void node_everythingBelow(NODE_ARGS) { LAYER_KERNEL_BODY }

/// Premultiplied composite (a group's result, everything below) to the straight alpha the
/// layer kernels expect. Used by the layer manager, not a node kind.
kernel void node_unpremultiply(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeIn(in0, gid);
    if (p.info.w != 0) {
        nodeWrite(out0, gid, float4(c.rgb + (1.0 - c.a) * p.f[0].rgb, 1.0));
        return;
    }
    float3 rgb = c.a > 0.0 ? c.rgb / c.a : float3(0.0);
    nodeWrite(out0, gid, float4(clamp(rgb, 0.0, 1.0), c.a));
}

/// Coverage of a layer = the largest alpha of its channels. Run in two passes: the second
/// pass binds the first pass's result as in3 (it stores coverage in every component).
kernel void node_layer_coverage(NODE_ARGS) {
    NODE_GUARD
    float c = max(max(nodeIn(in0, gid).a, nodeIn(in1, gid).a), max(nodeIn(in2, gid).a, nodeIn(in3, gid).a));
    nodeWrite(out0, gid, float4(c));
}

// MARK: - Constants

kernel void node_value(NODE_ARGS) {
    NODE_GUARD
    float x = p.f[0].x;
    nodeWrite(out0, gid, nodeValueOut(p.i[0].x != 0 ? round(x) : x));   // Integer option; mirrors NodeMath.valueOutput
}

kernel void node_color(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, p.f[0]);
}

// MARK: - Math

/// Ops in NodeCatalog.mathOps order.
static float mathOp(int op, float a, float b, float factor) {
    switch (op) {
        case 0: return a + b;
        case 1: return a - b;
        case 2: return a * b;
        case 3: return b == 0.0 ? 0.0 : a / b;
        case 4: return min(a, b);
        case 5: return max(a, b);
        case 6: return pow(max(a, 0.0), b);
        case 7: return abs(a);
        case 8: return floor(a);
        case 9: return b == 0.0 ? 0.0 : a - b * floor(a / b);    // modulo (result has b's sign)
        case 10: return a >= b ? 1.0 : 0.0;                      // step: 1 where A >= B
        case 11: {                                               // smoothstep: A from 0 to B
            if (b <= 0.0) { return a >= b ? 1.0 : 0.0; }
            float t = clamp(a / b, 0.0, 1.0);
            return t * t * (3.0 - 2.0 * t);
        }
        case 12: return sin(a);                                  // radians
        case 13: return cos(a);                                  // radians
        case 14: return a - floor(a);                            // fraction
        case 15: return mix(a, b, factor);                       // lerp
        case 16: return a > 0.0 ? 1.0 : (a < 0.0 ? -1.0 : 0.0); // sign
        case 17: return -a;                                      // negate
        default: return a;
    }
}

/// Unconnected inputs are bound to their typed-in constants, so B (in1) and Factor (in2) are
/// read always. Factor is used by lerp only.
kernel void node_math(NODE_ARGS) {
    NODE_GUARD
    float a = nodeInValue(in0, gid);
    float b = nodeInValue(in1, gid);
    float factor = nodeInValue(in2, gid);
    nodeWrite(out0, gid, nodeValueOut(mathOp(p.i[0].x, a, b, factor)));
}

/// Ops in NodeCatalog.vectorOps order: add, subtract, multiply, divide, dot, cross, length,
/// distance, normalize, scale, rotate. Out0 = vector, out1 = value (dot / length / distance,
/// otherwise the length of the vector result). Unconnected inputs are bound to their typed-in
/// constants, so B (default 1,1,1) and Amount (default 1) are read always.
/// Scale = A * Amount; rotate = A about Z by Amount degrees.
kernel void node_vectorMath(NODE_ARGS) {
    NODE_GUARD
    int op = p.i[0].x;
    float3 a = nodeInVector(in0, gid);
    float3 b = nodeInVector(in1, gid);
    float amount = nodeInValue(in2, gid);
    float3 v = a;
    float s = 0.0;
    switch (op) {
        case 0: v = a + b; s = length(v); break;
        case 1: v = a - b; s = length(v); break;
        case 2: v = a * b; s = length(v); break;
        case 3: v = float3(b.x == 0.0 ? 0.0 : a.x / b.x,
                           b.y == 0.0 ? 0.0 : a.y / b.y,
                           b.z == 0.0 ? 0.0 : a.z / b.z);
                s = length(v); break;
        case 4: s = dot(a, b); v = float3(s); break;
        case 5: v = cross(a, b); s = length(v); break;
        case 6: s = length(a); v = float3(s); break;
        case 7: s = distance(a, b); v = float3(s); break;
        case 8: {
            float len = length(a);
            v = len > 1e-8 ? a / len : float3(0.0);
            s = length(v);
            break;
        }
        case 9: v = a * amount; s = length(v); break;
        case 10: {
            float r = amount * (M_PI_F / 180.0);
            float sn = sin(r), cs = cos(r);
            v = float3(cs * a.x - sn * a.y, sn * a.x + cs * a.y, a.z);
            s = length(v);
            break;
        }
        default: break;
    }
    nodeWrite(out0, gid, float4(v, 0.0));
    nodeWrite(out1, gid, nodeValueOut(s));
}

kernel void node_colorLerp(NODE_ARGS) {
    NODE_GUARD
    float factor = nodeInValue(in2, gid);
    if (nodeInt(p, 0) != 0) factor = saturate(factor);
    if (nodeInt(p, 1) == 1) {
        nodeWrite(out0, gid, nodeValueOut(mix(nodeInValue(in0, gid), nodeInValue(in1, gid), factor)));
    } else if (nodeInt(p, 1) == 2) {
        float3 v = mix(nodeInVector(in0, gid), nodeInVector(in1, gid), factor);
        nodeWrite(out0, gid, float4(v,0.0));
    } else {
        nodeWrite(out0, gid, mix(nodeInColor(in0, gid), nodeInColor(in1, gid), factor));
    }
}

/// f[0..3].x = fromMin, fromMax, toMin, toMax. Not clamped.
kernel void node_mapRange(NODE_ARGS) {
    NODE_GUARD
    float v = nodeInValue(in0, gid);
    float fromMin = p.f[0].x, fromMax = p.f[1].x, toMin = p.f[2].x, toMax = p.f[3].x;
    float span = fromMax - fromMin;
    float t = abs(span) < 1e-8 ? 0.0 : (v - fromMin) / span;
    nodeWrite(out0, gid, nodeValueOut(toMin + t * (toMax - toMin)));
}

kernel void node_clamp(NODE_ARGS) {
    NODE_GUARD
    float v = nodeInValue(in0, gid);
    nodeWrite(out0, gid, nodeValueOut(min(max(v, p.f[0].x), p.f[1].x)));
}

/// Four outputs, dispatched in pairs (base = NODE_PAIR_BASE(p)).
kernel void node_splitColor(NODE_ARGS) {
    NODE_GUARD
    float4 c = nodeInColor(in0, gid);
    int base = NODE_PAIR_BASE(p);
    nodeWrite(out0, gid, nodeValueOut(c[base]));
    if (base + 1 < 4) { nodeWrite(out1, gid, nodeValueOut(c[base + 1])); }
}

/// Unconnected inputs are bound to their typed-in constants (R, G, B default 0; A defaults 1).
kernel void node_combineColor(NODE_ARGS) {
    NODE_GUARD
    float a = nodeInValue(in3, gid);
    float4 c = float4(nodeInValue(in0, gid), nodeInValue(in1, gid), nodeInValue(in2, gid), a);
    nodeWrite(out0, gid, c);
}

/// Three outputs (X, Y, Z), dispatched in pairs (base = NODE_PAIR_BASE(p)): base 0 writes X and Y,
/// base 2 writes Z only. Inserted by the evaluator for split vector outputs.
kernel void node_splitVector(NODE_ARGS) {
    NODE_GUARD
    float3 v = nodeInVector(in0, gid);
    int base = NODE_PAIR_BASE(p);
    nodeWrite(out0, gid, nodeValueOut(v[base]));
    if (base + 1 < 3) { nodeWrite(out1, gid, nodeValueOut(v[base + 1])); }
}

/// Inserted by the evaluator for split vector inputs. Unconnected inputs are bound to their
/// typed-in constants (default 0).
kernel void node_combineVector(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, float4(nodeInValue(in0, gid), nodeInValue(in1, gid), nodeInValue(in2, gid), 0.0));
}

/// A is the base, B is composited on top (straight alpha, like the layer compositor):
/// k = factor x B.alpha; where A is transparent B shows unblended. i[0].y = BlendMode raw
/// value, f[0].x = factor (multiplied by the Factor input, whose unwired default is 1).
kernel void node_blend(NODE_ARGS) {
    NODE_GUARD
    float4 a = nodeInColor(in0, gid);
    float4 b = nodeInColor(in1, gid);
    float f = p.f[0].x * nodeInValue(in2, gid);
    float k = clamp(f, 0.0, 1.0) * clamp(b.a, 0.0, 1.0);
    float aa = clamp(a.a, 0.0, 1.0);
    float3 blended = blendColor(p.i[0].y, clamp(a.rgb, 0.0, 1.0), clamp(b.rgb, 0.0, 1.0), true);
    float3 cs = mix(b.rgb, blended, aa);
    float alpha = k + aa * (1.0 - k);
    float3 rgb = alpha > 1e-5 ? (cs * k + a.rgb * aa * (1.0 - k)) / alpha : float3(0.0);
    nodeWrite(out0, gid, float4(rgb, alpha));
}

// MARK: - Socket type conversion

/// Mirrors SocketConvert.convert. Types: 0 value, 1 vector, 2 color. i[0].x from, i[0].y to.
static float4 convertSocket(float4 v, int from, int to) {
    if (from == to) { return v; }
    if (from == 0) { return float4(v.x, v.x, v.x, 1.0); }               // value -> vector / color
    if (to == 0) {
        if (from == 2) { return nodeValueOut(0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z); }
        return nodeValueOut((v.x + v.y + v.z) / 3.0);                     // vector -> value
    }
    if (from == 2) { return float4(v.xyz, 0.0); }                         // color -> vector
    return float4(v.xyz, 1.0);                                            // vector -> color
}

kernel void node_convert(NODE_ARGS) {
    NODE_GUARD
    nodeWrite(out0, gid, convertSocket(nodeIn(in0, gid), p.i[0].x, p.i[0].y));
}

// MARK: - Output pack

/// in0..in7 = Output sockets (Color, Roughness, Metal, Opacity, Height, Emissive, AO, Mask),
/// already converted to their socket types. p.info.z bit k = socket k connected.
/// Writes straight-alpha rgba8 for each connected channel socket 0..6 (unconnected channels
/// are left untouched) and coverage to cov. Alpha = Mask (or 1) x covered; Color and
/// Emissive also multiply by their input's alpha (a transparent color contributes nothing).
kernel void node_output_pack(texture2d<float, access::read> in0 [[texture(0)]],
                             texture2d<float, access::read> in1 [[texture(1)]],
                             texture2d<float, access::read> in2 [[texture(2)]],
                             texture2d<float, access::read> in3 [[texture(3)]],
                             texture2d<float, access::read> in4 [[texture(4)]],
                             texture2d<float, access::read> in5 [[texture(5)]],
                             texture2d<float, access::read> in6 [[texture(6)]],
                             texture2d<float, access::read> in7 [[texture(7)]],
                             texture2d<float, access::read> scalar [[texture(8)]],
                             texture2d<float, access::write> c0 [[texture(9)]],
                             texture2d<float, access::write> c1 [[texture(10)]],
                             texture2d<float, access::write> c2 [[texture(11)]],
                             texture2d<float, access::write> c3 [[texture(12)]],
                             texture2d<float, access::write> c4 [[texture(13)]],
                             texture2d<float, access::write> c5 [[texture(14)]],
                             texture2d<float, access::write> c6 [[texture(15)]],
                             texture2d<float, access::write> cov [[texture(16)]],
                             constant NodeParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    NODE_GUARD
    float covered = nodeCovered(scalar, gid) ? 1.0 : 0.0;
    float mask = nodeConnected(p, 7) ? clamp(nodeInValue(in7, gid), 0.0, 1.0) : 1.0;
    float alpha = mask * covered;
    nodeWrite(cov, gid, float4(alpha));
    // Paint graphs composite the mask separately, exactly once.
    if (p.info.w != 0) alpha = covered;
    if (nodeConnected(p, 0)) {
        float4 c = clamp(nodeIn(in0, gid), 0.0, 1.0);
        nodeWrite(c0, gid, float4(c.rgb, alpha * c.a));
    }
    if (nodeConnected(p, 1)) { nodeWrite(c1, gid, float4(float3(clamp(nodeInValue(in1, gid), 0.0, 1.0)), alpha)); }
    if (nodeConnected(p, 2)) { nodeWrite(c2, gid, float4(float3(clamp(nodeInValue(in2, gid), 0.0, 1.0)), alpha)); }
    if (nodeConnected(p, 3)) { nodeWrite(c3, gid, float4(float3(clamp(nodeInValue(in3, gid), 0.0, 1.0)), alpha)); }
    if (nodeConnected(p, 4)) { nodeWrite(c4, gid, float4(float3(clamp(nodeInValue(in4, gid), 0.0, 1.0)), alpha)); }
    if (nodeConnected(p, 5)) {
        float4 c = clamp(nodeIn(in5, gid), 0.0, 1.0);
        nodeWrite(c5, gid, float4(c.rgb, alpha * c.a));
    }
    if (nodeConnected(p, 6)) { nodeWrite(c6, gid, float4(float3(clamp(nodeInValue(in6, gid), 0.0, 1.0)), alpha)); }
}

// MARK: - Thumbnail

/// Nearest downsample of a node output to the target size (48x48), premultiplied rgba8.
/// i[0].x = socket type (0 value: grey from .x, 1 vector: xyz clamped, 2 color).
kernel void node_thumbnail(texture2d<float, access::read> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           constant NodeParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    NODE_GUARD
    float2 scale = float2(src.get_width(), src.get_height()) / float2(p.info.x, p.info.y);
    int2 q = int2((float2(gid) + 0.5) * scale);
    float4 v = nodeInAt(src, q);
    float4 c;
    int type = p.i[0].x;
    if (type == 0) { c = float4(float3(clamp(v.x, 0.0, 1.0)), 1.0); }
    else if (type == 1) { c = float4(clamp(v.xyz, 0.0, 1.0), 1.0); }
    else { c = clamp(v, 0.0, 1.0); }
    nodeWrite(dst, gid, float4(c.rgb * c.a, c.a));
}

kernel void node_paintMask(NODE_ARGS) {
    NODE_GUARD
    float base = nodeConnected(p, 0) ? saturate(nodeInValue(in0, gid)) : 1.0;
    float4 correction = nodeIn(in2, gid);
    float value = mix(base * nodeInValue(in1, gid), correction.r, correction.a);
    nodeWrite(out0, gid, nodeValueOut(nodeInt(p, 0) == 1 ? 1.0 - value : value));
}
