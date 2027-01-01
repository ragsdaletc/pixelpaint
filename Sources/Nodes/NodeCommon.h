// Shared declarations for node kernels (NodeKernels.metal, GeneratorKernels.metal,
// AdjustKernels.metal). Swift side: NodeGPU.swift / NodeEvaluator.swift.
//
// KERNEL CONVENTION
// -----------------
// One kernel per node kind, named "node_" + NodeKind.rawValue. A kind with no kernel in the
// library is skipped by the evaluator: its outputs read as unconnected (logged once).
// Every node kernel takes exactly NODE_ARGS (below):
//   in0..in3   texture(0..3)  input sockets, in spec order. Each input already arrives in the
//                             socket's own type (the evaluator inserts node_convert when wire
//                             types differ). An unconnected input is a 1x1 texture holding the
//                             socket-type default (value/vector 0, color (0,0,0,1)); bit k of
//                             p.info.z is set when input k is connected. Always read inputs
//                             with nodeIn()/nodeInAt(), which clamp, so 1x1 defaults just work.
//   out0,out1  texture(4,5)   output sockets 0 and 1. Write with nodeWrite(), which ignores
//                             texels outside the target: outputs nobody reads are bound to a
//                             1x1 dummy. Vector outputs are rgba32Float, others rgba16Float.
//   position   texture(6)     model position in texels (xyz), rgba32Float
//   normal     texture(7)     model normal (xyz)
//   scalar     texture(8)     r curvature (0.5 flat), g AO, b island value, a covered (0/1)
//                             (without model maps these are 1x1: position 0, normal 0,
//                             scalar (0.5, 1, 0, 1))
//   p          buffer(0)      NodeParams (below)
//   extra      buffer(1)      per-kind float4 data (ramp stops, palette colors), count in
//                             NODE_EXTRA_COUNT(p); always bound (one zero element when empty)
//   gid                       thread position; start every kernel with NODE_GUARD.
//
// VALUES ON WIRES
// All socket types travel as float4: value in .x (kernels write float4(v, v, v, 1) so
// thumbnails show grey), vector in .xyz, color as straight-alpha rgba.
//
// PARAMS (NodeParams, identical layout to Swift NodeParams.bytes, 336 bytes)
//   f[0..15] one float4 per float/vector/color param, in spec order (float in .x)
//   i[..]    one int per int/bool/option param, in spec order, flattened (slot n is
//            i[n / 4][n % 4]); options are indices into ParamSpec.options. Slots 0..11 only.
//   i[3].xy  dispatch origin for pointwise stroke updates (zero for full frames).
//            The "seed" param goes to info.w, not to i.
//   i[3].z   reserved (int slot 14): output pair base for kinds with more than two outputs
//            (see below). Read it with NODE_PAIR_BASE(p).
//   i[3].w   reserved (int slot 15): element count of the extra buffer. NODE_EXTRA_COUNT(p).
//   info     x width, y height, z flag bits, w seed. z bits 0-3: input k connected; bit 8: the
//            node's Coords input carries texel units (set by NodeEvaluator.coordsAreTexels:
//            the link traces back to Position or Texel, directly or through Transform, Warp or
//            Vector math). Read it with nodeTexelCoords(). Bit 9: the material's texture style is Smooth,
//            so pictures move by parts of a texel (nodeSmooth()).
//   Ramp, layer, palette and image params are not packed into NodeParams (extra data /
//   evaluator bindings carry them).
//
// MORE THAN TWO OUTPUTS (splitColor, splitVector, layerInput, everythingBelow)
//   The kernel is dispatched once per pair of used outputs. NODE_PAIR_BASE(p) holds the index of the
//   first output in the pair (0, 2, 4, ...): out0 = socket base, out1 = socket base + 1.
//   Layer channels arrive per pair as in0 (socket base) and in1 (socket base + 1). The
//   layers' Coverage socket is computed by the evaluator (node_layer_coverage), not by the
//   layer kernels.
//
// IMAGE NODE
//   in0 = Coords (as usual), in1 = the image texture (rgba8, its own size); bit 1 of
//   p.info.z is set when the image resolved. Missing image: bit 1 clear, output transparent.

#pragma once
#include <metal_stdlib>
using namespace metal;

struct NodeParams {
    float4 f[16];
    int4 i[4];
    uint4 info;
};

#define NODE_ARGS \
    texture2d<float, access::read> in0 [[texture(0)]], \
    texture2d<float, access::read> in1 [[texture(1)]], \
    texture2d<float, access::read> in2 [[texture(2)]], \
    texture2d<float, access::read> in3 [[texture(3)]], \
    texture2d<float, access::write> out0 [[texture(4)]], \
    texture2d<float, access::write> out1 [[texture(5)]], \
    texture2d<float, access::read> position [[texture(6)]], \
    texture2d<float, access::read> normal [[texture(7)]], \
    texture2d<float, access::read> scalar [[texture(8)]], \
    constant NodeParams& p [[buffer(0)]], \
    constant float4* extra [[buffer(1)]], \
    uint2 gid [[thread_position_in_grid]]

/// Reserved int slots (see PARAMS above); keep in step with NodeParams.pairBaseSlot / extraCountSlot.
#define NODE_PAIR_BASE(p) ((p).i[3].z)
#define NODE_EXTRA_COUNT(p) ((p).i[3].w)

#define NODE_GUARD gid += uint2(p.i[3].xy); if (gid.x >= p.info.x || gid.y >= p.info.y) { return; }

/// Grid size of this evaluation.
static inline uint2 nodeSize(constant NodeParams& p) { return uint2(p.info.x, p.info.y); }

/// True when input socket k has a wire.
static inline bool nodeConnected(constant NodeParams& p, uint k) { return ((p.info.z >> k) & 1u) != 0u; }

/// True when the Coords input is measured in texels (Position-derived) rather than UV 0...1.
static inline bool nodeTexelCoords(constant NodeParams& p) { return ((p.info.z >> 8u) & 1u) != 0u; }

static inline bool nodeSmooth(constant NodeParams& p) { return ((p.info.z >> 9u) & 1u) != 0u; }

/// Int param slot n (0...11), spec order.
static inline int nodeInt(constant NodeParams& p, uint n) { return p.i[n / 4][n % 4]; }

/// Reads a texture at q, clamped to its size (1x1 defaults return their value everywhere).
static inline float4 nodeInAt(texture2d<float, access::read> t, int2 q) {
    int2 hi = int2(int(t.get_width()) - 1, int(t.get_height()) - 1);
    return t.read(uint2(clamp(q, int2(0), hi)));
}

static inline float4 nodeIn(texture2d<float, access::read> t, uint2 gid) {
    return nodeInAt(t, int2(gid));
}

static inline float nodeValue(float4 v) { return v.x; }
static inline float3 nodeVector(float4 v) { return v.xyz; }
static inline float4 nodeColor(float4 v) { return v; }

/// Reads typed inputs at gid.
static inline float nodeInValue(texture2d<float, access::read> t, uint2 gid) { return nodeIn(t, gid).x; }
static inline float3 nodeInVector(texture2d<float, access::read> t, uint2 gid) { return nodeIn(t, gid).xyz; }
static inline float4 nodeInColor(texture2d<float, access::read> t, uint2 gid) { return nodeIn(t, gid); }

/// A value as written on a wire.
static inline float4 nodeValueOut(float v) { return float4(v, v, v, 1.0); }

/// Writes v at gid unless gid is outside t (unused outputs are 1x1 dummies).
static inline void nodeWrite(texture2d<float, access::write> t, uint2 gid, float4 v) {
    if (gid.x < t.get_width() && gid.y < t.get_height()) { t.write(v, gid); }
}

/// UV at the texel center (0...1, z = 0).
static inline float3 nodeUV(uint2 gid, uint2 size) {
    return float3((float2(gid) + 0.5) / float2(max(size, uint2(1))), 0.0);
}

/// Coordinates for a generator: the connected Coords input, or UV when unconnected.
static inline float3 nodeCoords(texture2d<float, access::read> in, bool connected, uint2 gid, uint2 size) {
    return connected ? nodeIn(in, gid).xyz : nodeUV(gid, size);
}

/// True when the texel is covered by the model (always true without model maps).
static inline bool nodeCovered(texture2d<float, access::read> scalar, uint2 gid) {
    return nodeIn(scalar, gid).a > 0.5;
}

// MARK: - Hashing (PCG3D, Jarzynski & Olano 2020)

static inline uint3 pcg3d(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    return v;
}

/// Three random floats in 0...1 for an integer cell and seed.
static inline float3 hash3(int3 cell, uint seed) {
    uint3 h = pcg3d(uint3(cell) ^ uint3(seed * 747796405u, seed * 2891336453u, seed * 277803737u));
    return float3(h) * (1.0 / 4294967295.0);
}

static inline float hash1(int3 cell, uint seed) { return hash3(cell, seed).x; }

/// Random floats for a texel (z = 0).
static inline float3 hash3(uint2 gid, uint seed) { return hash3(int3(int2(gid), 0), seed); }
