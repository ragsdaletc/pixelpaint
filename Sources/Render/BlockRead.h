// Reads an image straight from its blocks. BlockStore.swift says how they lie in memory.
#pragma once
#include <metal_stdlib>
using namespace metal;

struct BlockInfo {
    uint across; // blocks side by side
    uint depth;  // bytes per pixel: 4, or 2 for one value and its alpha
    uint blank;  // the color of blocks that aren't there
    uint size;   // width, and height << 16
};

static float4 blockRead(device const uint* table, device const uchar* data, BlockInfo info, uint2 p) {
    p = min(p, uint2(info.size & 0xFFFF, info.size >> 16) - 1);
    uint place = table[(p.y >> 6) * info.across + (p.x >> 6)];
    if (place == 0) { return unpack_unorm4x8_to_float(info.blank); }
    uint i = ((place - 1) << 12) | ((p.y & 63) << 6) | (p.x & 63);
    if (info.depth == 2) {
        float2 c = unpack_unorm2x8_to_float(((device const ushort*)data)[i]);
        return float4(c.xxx, c.y);
    }
    return unpack_unorm4x8_to_float(((device const uint*)data)[i]);
}
