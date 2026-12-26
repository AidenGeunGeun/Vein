// The 8x8 matrices that the encoder's and the decoder's kernels compute with.
#pragma once
#include <metal_stdlib>
using namespace metal;

template <typename T> using Block = simdgroup_matrix<T, 8, 8>;

// A lane holds two neighbouring elements of one row of a block: this row, and these columns.
inline int block_row(uint lane) { return ((lane >> 1) & 3) | ((lane >> 2) & 4); }
inline int block_column(uint lane) { return ((lane & 1) | ((lane >> 2) & 2)) * 2; }

template <typename T> inline vec<T, 2> pair(thread const Block<T> &b) { return vec<T, 2>(b.thread_elements()[0], b.thread_elements()[1]); }
template <typename T> inline void set_pair(thread Block<T> &b, vec<T, 2> v) { b.thread_elements()[0] = v.x; b.thread_elements()[1] = v.y; }

// The sum over the rows of a block, on every lane for its own two columns.
inline float2 sum_rows(float2 v)
{
    v += simd_shuffle_xor(v, 2); v += simd_shuffle_xor(v, 4);
    return v + simd_shuffle_xor(v, 16);
}
