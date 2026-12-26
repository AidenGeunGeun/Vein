// The encoder's data layout.
//
// Frames are kept in groups of 8: value k of frame m is at ((m / 8) * K + k) * 8 + m % 8. Eight values of eight frames
// are then one dense 8x8 block, so every kernel reads and writes whole blocks. Each clip starts on a group; the unused
// frames of its last group hold finite numbers that change nothing but the rounding of that clip's other frames.
#pragma once
#include "block.h"

constant int WIDTH = 1280, HEADS = 8, HEAD = WIDTH / HEADS;

// Where a lane's two elements of a block stored row after row are. Loading them directly takes a third of the instructions
// of simdgroup_load.
inline int block_place(uint lane) { return block_row(lane) * 8 + block_column(lane); }

// Leaves what a multiply will read, K values per frame: value k of some frames of a group, from frame m on. `plain`: matmul2d will
// read it, so value k of frame m goes to m * K + k.
template <int N>
inline void write_input(bool plain, device half *x, int K, int group, int k, int m, vec<half, N> v)
{
    if (plain) { device half *to = x + (size_t(group) * 8 + m) * K + k; _Pragma("unroll") for (int i = 0; i < N; ++i) to[size_t(i) * K] = v[i]; }
    else *(device vec<half, N> *)(x + (size_t(group) * K + k) * 8 + m) = v;
}

// Runs f(0) to f(N - 1). Use it for loops over arrays of blocks: with `for`, even unrolled, the compiler can leave the
// arrays in memory, and the kernel then runs about 15 times slower.
template <int N, int I = 0, typename F> [[gnu::always_inline]] inline void each(thread const F &f)
{
    if constexpr (I < N) { f(I); each<N, I + 1>(f); }
}

// A layer's RMSNorms run inside the multiplies on both sides of them. Whatever writes the residual stream also writes the
// next block's input, `residual * gain` in fp16, and the squares of the residual summed over each 8 channels, in groups
// of frames as well: [frames / 8][WIDTH / 8][8 frames]. The multiply reading that input divides its result by the root mean
// square, which is the same.
constant float EPS = 2.44140625e-10f;

// A paired multiply computes outputs in twos that only make sense together: row n of W and its partner, which follow in
// runs. W is all first rows, then all partners, except for queries and keys, whose rotation takes values HEAD / 2 apart.
inline int paired_row(int n, int partner, int run) { return n / run * 2 * run + n % run + partner * run; }

// A number for each of 8 frames.
struct Frames {
    float4 low, high;
    float2 at(int first) const thread { const float4 v = first < 4 ? low : high; return first % 4 == 0 ? v.xy : v.zw; }  // of two
};

inline Frames inverse_rms(device const float4 *squares, int group, uint lane)
{
    device const float4 *s = squares + size_t(group) * (WIDTH / 4) + lane;
    float4 low = 0, high = 0;
    each<WIDTH / 128>([&](int i) { if (lane % 2 == 0) low += s[i * 32]; else high += s[i * 32]; });
    return { rsqrt(simd_sum(low) / WIDTH + EPS), rsqrt(simd_sum(high) / WIDTH + EPS) };
}

// Fast maths assumes no infinities, so the exponent stays where exp() is finite.
template <typename T> inline T sigmoid(T x) { return 1.0f / (1.0f + exp(clamp(-x, -80.0f, 80.0f))); }
template <typename T> inline T silu(T x) { return x * sigmoid(x); }
