// Reads an image straight from its blocks. BlockStore.swift says how they lie in memory.
#pragma once
#include <metal_stdlib>
using namespace metal;

struct BlockInfo {
    uint across; // blocks side by side
    uint kind;   // bytes per pixel: 4, or 2 for one value and its alpha. With 16 bits it's 8 or 4, and 256 more
    uint blank;  // the color of blocks that aren't there
    uint blankRest; // blue and alpha of it with 16 bits
    uint size;   // width, and height << 16
};

static float4 blockRead(device const uint* table, device const uchar* data, BlockInfo info, uint2 p) {
    p = min(p, uint2(info.size & 0xFFFF, info.size >> 16) - 1);
    uint place = table[(p.y >> 6) * info.across + (p.x >> 6)];
    if (place == 0) {
        if (info.kind > 255) { return float4(unpack_unorm2x16_to_float(info.blank), unpack_unorm2x16_to_float(info.blankRest)); }
        return unpack_unorm4x8_to_float(info.blank);
    }
    uint i = ((place - 1) << 12) | ((p.y & 63) << 6) | (p.x & 63);
    if (info.kind == 2) {
        uint two = ((device const ushort*)data)[i];
        return float4(float3(two & 255), two >> 8) / 255.0;
    }
    if (info.kind == 264) {
        uint2 four = ((device const uint2*)data)[i];
        return float4(unpack_unorm2x16_to_float(four.x), unpack_unorm2x16_to_float(four.y));
    }
    uint word = ((device const uint*)data)[i];
    if (info.kind == 260) {
        float2 two = unpack_unorm2x16_to_float(word);
        return float4(two.xxx, two.y);
    }
    return unpack_unorm4x8_to_float(word);
}
