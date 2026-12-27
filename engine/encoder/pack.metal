// Rearranges a matrix W for vein-pack into the order multiply.metal reads it:
//   [tile][inputs / 8][lane][blocks of 8 rows][2 values]
// A tile is 4 blocks of outputs, or for a paired matrix 4 of them, then their 4 partners.
#include "encoder/layout.h"

constant bool INT8 [[function_constant(0)]];  // or else fp16

struct PackParams {
    int K;       // inputs
    int halves;  // 2 for a paired matrix
    int run;     // of a paired matrix (layout.h)
};

kernel void encoder_pack(device const uchar2 *W [[buffer(0)]],
                         device uchar2 *out [[buffer(1)]],
                         constant PackParams &p [[buffer(2)]],
                         uint2 at [[threadgroup_position_in_grid]],   // (inputs / 8, tile)
                         uint lane [[thread_index_in_simdgroup]])
{
    const int k = at.x * 8 + block_column(lane), blocks = 4 * p.halves;
    const size_t place = ((size_t(at.y) * (p.K / 8) + at.x) * 32 + lane) * blocks;
    for (int b = 0; b < blocks; ++b) {
        const size_t from = size_t(paired_row((at.y * 4 + b % 4) * 8 + block_row(lane), b / 4, p.run)) * p.K + k;
        if (INT8) out[place + b] = W[from / 2];
        else ((device uint *)out)[place + b] = ((device const uint *)W)[from / 2];
    }
}

// Puts it into plain rows for matmul2d, in the order of the tiles: a paired tile is 32 rows and then their 32 partners.
kernel void encoder_unpack(device const uchar2 *W [[buffer(0)]],
                           device uchar2 *out [[buffer(1)]],
                           constant int &K [[buffer(2)]],
                           constant int &halves [[buffer(3)]],
                           uint2 at [[threadgroup_position_in_grid]],   // (inputs / 8, tile)
                           uint lane [[thread_index_in_simdgroup]])
{
    const int k = at.x * 8 + block_column(lane), blocks = 4 * halves;
    const size_t place = ((size_t(at.y) * (K / 8) + at.x) * 32 + lane) * blocks;
    for (int b = 0; b < blocks; ++b) out[(size_t((at.y * blocks + b) * 8 + block_row(lane)) * K + k) / 2] = W[place + b];
}

kernel void encoder_copy(device const uint *from [[buffer(0)]], device uint *to [[buffer(1)]],
                         constant uint &words [[buffer(2)]], uint i [[thread_position_in_grid]])
{
    if (i < words) to[i] = from[i];
}
