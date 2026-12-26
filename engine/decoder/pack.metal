// Rearranges a 4-bit matrix W for vein-pack into the order the multiply for eight rows reads it:
//   codes [tile][inputs / 8][lane][BLOCKS][2 values], the first half of the 8 in the low bits of a byte, the second in the high
//   scales [tile][inputs / 32][8][BLOCKS], scale and offset of 32 inputs, both fp16
// The blocks of a tile are neighbouring rows, or for a gated matrix half of them from its first half and then their partners.
#include "decoder/layout.h"

struct Pack {
    int rows, inputs;  // of W
    int halves;        // 2 for a gated matrix
};

inline int source_row(constant Pack &p, int tile, int block, int line)
{
    const int per = BLOCKS / p.halves;
    return block / per * (p.rows / p.halves) + (tile * per + block % per) * 8 + line;
}

kernel void decoder_pack(device const uchar *W [[buffer(0)]],
                         device uchar *out [[buffer(1)]],
                         constant Pack &p [[buffer(2)]],
                         uint2 at [[threadgroup_position_in_grid]],  // inputs / 8, tile
                         uint lane [[thread_index_in_simdgroup]])
{
    const int k = at.x * 8 + block_column(lane), i = k % 32;
    uchar v[BLOCKS * 2];
    for (int b = 0; b < BLOCKS; ++b) {
        const int row = source_row(p, at.y, b, block_row(lane));
        for (int u = 0; u < 2; ++u) v[b * 2 + u] = (W[(row * (p.inputs / 32) + k / 32) * 16 + (i + u) % 16] >> (i / 16 * 4)) & 15;
    }
    out += ((at.y * (p.inputs / 8) + at.x) * 32 + lane) * BLOCKS;
    for (int b = 0; b < BLOCKS; ++b) out[b] = v[b] | (v[b + BLOCKS] << 4);
}

kernel void decoder_pack_scales(device const uint *S [[buffer(0)]],
                                device uint *out [[buffer(1)]],
                                constant Pack &p [[buffer(2)]],
                                uint3 at [[thread_position_in_grid]])  // block + BLOCKS * line, group of inputs, tile
{
    const int groups = p.inputs / 32;
    out[(at.z * groups + at.y) * (BLOCKS * 8) + at.x] = S[source_row(p, at.z, at.x % BLOCKS, at.x / BLOCKS) * groups + at.y];
}
