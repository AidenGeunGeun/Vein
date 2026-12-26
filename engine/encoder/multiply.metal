// The encoder's matrix multiply: Y = X * transpose(W), with the activation or the residual sum at the end.
//
// A threadgroup takes 64 rows of W, which are 64 outputs, or 32 gated pairs that share one read of X, by 16 frames, or by the
// last 8. Its simdgroups divide the inputs, add up their sums in threadgroup memory, and divide the results to finish. Weights
// are packed by pack.metal in the order the simdgroups read them, so all frames of a tile of W find it in cache.
//
// This GPU adds 8x8 products no faster than 6.4 TFLOPS, so for 16 frames it computes fewer of them: Winograd's form of
// Strassen's algorithm takes 7 block products instead of 8.
//
// The GPUs of M5 and M6 have matrix hardware that only matmul2d reaches. For them it adds up the products of 32 or 64 frames, and
// the rest is the same. It wants X and W in plain rows: frame after frame, and W as encoder_unpack leaves it.
#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>
#include "encoder/layout.h"

constant bool INT8 [[function_constant(0)]];  // or else fp16
constant int FINISH [[function_constant(1)]];
constant int FINISH_KEEP = 0,     // half   y
             FINISH_SILU = 1,     // half   silu(y)
             FINISH_SWIGLU = 2,   // half   silu(gate) * up
             FINISH_GLU = 3,      // half   first * sigmoid(second)
             FINISH_FLOAT = 4,    // float  y
             FINISH_ADD = 5,      // float  += scale * y, and the next block's input
             FINISH_QUERIES = 6,  // half   the pair turned by its frame's angle, before the norm of its head
             FINISH_KEYS = 7;     // half   the same, with every block transposed
constant bool BIAS [[function_constant(2)]];
constant bool TURNS = FINISH == FINISH_QUERIES || FINISH == FINISH_KEYS;
constant bool PAIRED = FINISH == FINISH_SWIGLU || FINISH == FINISH_GLU || TURNS;
constant bool NORMED = PAIRED || FINISH == FINISH_KEEP;  // X still has to be divided by the root mean square (layout.h)
constant bool FEEDS = FINISH == FINISH_ADD;
constant bool SQUARES = FEEDS || TURNS;

struct MultiplyParams {
    int N, K;   // outputs and inputs per frame; a paired W has 2N rows
    int first;  // group of 8 frames
    int clip;   // first group of the clip it is in
    int end;    // first group after that clip
    float scale;
};

// Chosen by measuring on an M4 Pro.
constant int PARTS = 2;  // simdgroups of a threadgroup
constant int ROWS = 8;   // blocks of 8 rows of W that a threadgroup takes: of outputs, or of gates and then of what they gate

template <int HALVES, int GROUPS, bool TENSOR>
kernel void multiply(device const half *X [[buffer(0)]],
                     device const uchar *W [[buffer(1)]],
                     device const float *rowScale [[buffer(2), function_constant(INT8)]],
                     device const float *bias [[buffer(3)]],
                     device void *out [[buffer(4)]],
                     constant MultiplyParams &p [[buffer(5)]],
                     device const float4 *squares [[buffer(6), function_constant(NORMED)]],
                     device half *next [[buffer(7), function_constant(FEEDS)]],
                     device const float *gain [[buffer(8), function_constant(SQUARES)]],
                     device float *nextSquares [[buffer(9), function_constant(SQUARES)]],
                     device const float2 *turn [[buffer(10), function_constant(TURNS)]],  // [frames / 8][HEAD / 2][cos, sin][8 frames]
                     uint2 at [[threadgroup_position_in_grid]],
                     uint part [[simdgroup_index_in_threadgroup]],
                     uint lane [[thread_index_in_simdgroup]])
{
    constexpr int OUTPUTS = ROWS / HALVES, HALF = ROWS / 2, QUADS = ROWS / 4;
    constexpr int PACKED = 4 * HALVES, TILES = ROWS / PACKED;  // blocks of rows in a tile of pack.metal, and how many of those tiles
    const int group = p.first + at.x * GROUPS, tile = at.y * TILES;
    const int k0 = p.K / 32 * part / PARTS, k1 = p.K / 32 * (part + 1) / PARTS;  // in 32s
    const int bytes = (INT8 ? 2 : 4) * PACKED;  // a lane's, per 8 inputs of a tile
    device const half *x = X + (size_t(group) * p.K + k0 * 32) * 8 + block_place(lane);
    device const uchar *w = W + (size_t(tile) * (p.K / 8) + k0 * 4) * (32 * bytes) + lane * bytes;
    auto row = [&](int block) {
        const int n = (at.y * OUTPUTS + block % OUTPUTS) * 8 + block_row(lane), partner = block / OUTPUTS;
        return TURNS ? paired_row(n, partner, HEAD / 2) : n + partner * p.N;
    };

    // A lane's weights in two blocks of rows, `i` counting pairs of blocks, of the 8 inputs `step` ahead. Int8 ones are
    // fractions of 127, without their row's scale.
    auto weights = [&](int step, int i) {
        constexpr int A_TILE = PACKED / 2;
        device const uchar *at = w + (step + i / A_TILE * (p.K / 8)) * 32 * bytes;
        return INT8 ? unpack_snorm4x8_to_half(((device const uint *)at)[i % A_TILE]) : ((device const half4 *)at)[i % A_TILE];
    };
    // Its inputs, of the first or second group of frames.
    auto input = [&](int step, int m) { return *(device const half2 *)(x + (step * 8 + m * p.K) * 8); };
    auto multiply = [&](thread Block<float> *sum, half4 q, half2 v) {
        Block<half> a, b, xb;
        set_pair(a, q.xy); set_pair(b, q.zw); set_pair(xb, v);
        simdgroup_multiply_accumulate(sum[0], a, xb, sum[0]);
        simdgroup_multiply_accumulate(sum[1], b, xb, sum[1]);
    };

    threadgroup float2 sums[TENSOR ? 1 : PARTS][ROWS][GROUPS][32];
    threadgroup float *plain = (threadgroup float *)sums;  // what matmul2d leaves: [GROUPS * 8 frames][ROWS * 8]
    if constexpr (TENSOR) {
        // Into memory, not into a cooperative tensor. Some tiles give an element of one to two simdgroups, which here write the same,
        // and in code for macOS 26.0, as this is, an M5 misplaces the elements (ml-explore/mlx 3622).
        using namespace mpp::tensor_ops;
        constexpr int FRAMES = GROUPS * 8, COLUMNS = ROWS * 8;
        constexpr auto shape = matmul2d_descriptor(FRAMES, COLUMNS, int(dynamic_extent), false, true, false);
        using Inputs = extents<int, dynamic_extent, FRAMES>;
        using Rows = extents<int, dynamic_extent, COLUMNS>;
        using Tile = extents<int, COLUMNS, FRAMES>;
        tensor<device half, Inputs, tensor_inline> inputs((device half *)X + size_t(group) * 8 * p.K, Inputs(p.K));
        tensor<device int8_t, Rows, tensor_inline> rows((device int8_t *)W + size_t(at.y) * COLUMNS * p.K, Rows(p.K));
        tensor<threadgroup float, Tile, tensor_inline> products(plain, Tile());
        matmul2d<shape, execution_simdgroups<PARTS>>().run(inputs, rows, products);
    } else if constexpr (GROUPS == 1) {
        Block<float> sum[ROWS];
        each<ROWS>([&](int r) { sum[r] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f); });
        for (int k = k0; k < k1; ++k) {
            each<4>([&](int step) { each<HALF>([&](int i) { multiply(sum + i * 2, weights(step, i), input(step, 0)); }); });
            w += 128 * bytes;
            x += 256;
        }
        each<ROWS>([&](int r) { sums[part][r][0][lane] = pair(sum[r]); });
    } else {
        // W splits into its first and last rows and into even and odd blocks of 8 inputs, X into the same blocks and its two
        // groups of frames. Int8 rows keep their own scale until the end: rows of the two halves are added, and rescaling
        // one half first loses single channels.
        Block<float> product[7][HALF];
        each<7>([&](int i) { each<HALF>([&](int r) { product[i][r] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f); }); });
        for (int k = k0; k < k1; ++k) {
            each<2>([&](int step) {
                auto add = [&](int i, thread const half4 *q, half2 v) { each<QUADS>([&](int r) { multiply(product[i] + r * 2, q[r], v); }); };
                const half2 x11 = input(step * 2, 0), x12 = input(step * 2, 1), x21 = input(step * 2 + 1, 0), x22 = input(step * 2 + 1, 1);
                const half2 t1 = x12 - x11, t2 = x22 - t1;
                // Weights are read as late and dropped as early as the products allow: the sums take nearly all registers.
                half4 w11[QUADS], w12[QUADS], w21[QUADS], w22[QUADS], s[QUADS];
                each<QUADS>([&](int r) { w11[r] = weights(step * 2, r); w21[r] = weights(step * 2, QUADS + r); s[r] = w11[r] - w21[r]; });
                add(2, s, x22 - x12);
                each<QUADS>([&](int r) { w22[r] = weights(step * 2 + 1, QUADS + r); s[r] = w21[r] + w22[r]; });
                add(4, s, t1);
                add(3, w22, t2 - x21);
                each<QUADS>([&](int r) { s[r] -= w11[r]; });
                add(5, s, t2);
                add(0, w11, x11);
                each<QUADS>([&](int r) { w12[r] = weights(step * 2 + 1, r); s[r] = w12[r] - s[r]; });
                add(6, s, x22);
                add(1, w12, x21);
            });
            w += 128 * bytes;
            x += 256;
        }
        each<HALF>([&](int r) {
            const float2 a = pair(product[0][r]), b = a + pair(product[5][r]), c = b + pair(product[2][r]), d = pair(product[4][r]);
            sums[part][r][0][lane] = a + pair(product[1][r]);
            sums[part][r][1][lane] = b + d + pair(product[6][r]);
            sums[part][HALF + r][0][lane] = c - pair(product[3][r]);
            sums[part][HALF + r][1][lane] = c + d;
        });
    }
    threadgroup Frames norms[GROUPS];
    if (NORMED) for (int m = part; m < GROUPS && (!TENSOR || group + m < p.end); m += PARTS) {
        const Frames norm = inverse_rms(squares, group + m, lane);
        if (lane == 0) norms[m] = norm;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    auto finished = [&](int block, int m) {
        if constexpr (TENSOR) {
            threadgroup const float *y = plain + (m * 8 + block_column(lane)) * ROWS * 8 + block * 8 + block_row(lane);
            return float2(y[0], y[ROWS * 8]) * rowScale[row(block)];
        } else {
            float2 y = 0;
            each<PARTS>([&](int i) { y += sums[i][block][m][lane]; });
            return y * (INT8 ? rowScale[row(block)] * 127.0f : 1.0f);
        }
    };
    // The simdgroups divide the tile's blocks of outputs and frames.
    each<OUTPUTS * GROUPS / PARTS>([&](int i) {
        const int mine = part + i * PARTS, b = mine % OUTPUTS, m = mine / OUTPUTS;
        if (TENSOR && group + m >= p.end) return;
        const float2 norm = NORMED ? Frames(norms[m]).at(block_column(lane)) : float2(1);
        float2 y = finished(b, m) * norm + (BIAS ? bias[row(b)] : 0.0f);
        if (PAIRED) {
            const float2 z = finished(OUTPUTS + b, m) * norm + (BIAS ? bias[row(OUTPUTS + b)] : 0.0f);
            if (TURNS) {
                const int first = row(b), block = first / HEAD * (HEAD / 16) + first % HEAD / 8, d = first % HEAD;
                const float2 square = sum_rows(y * y + z * z);
                if (block_row(lane) == 0) *(device float2 *)(nextSquares + (size_t(group + m) * (WIDTH / 16) + block) * 8 + block_column(lane)) = square;
                device const float2 *t = turn + (((group + m - p.clip) * (HEAD / 2) + d) * 16 + block_column(lane)) / 2;
                const float2 a = y * gain[d], b = z * gain[d + HEAD / 2];
                const float2 turned[2] = { a * t[0] - b * t[4], b * t[0] + a * t[4] };
                each<2>([&](int i) {
                    device half *o = (device half *)out + (size_t(group + m) * WIDTH + (first + i * (HEAD / 2)) / 8 * 8) * 8;
                    if (FINISH == FINISH_QUERIES) *(device half2 *)(o + block_place(lane)) = half2(turned[i]);
                    else each<2>([&](int j) { o[(block_column(lane) + j) * 8 + block_row(lane)] = turned[i][j]; });
                });
                return;
            }
            y = FINISH == FINISH_SWIGLU ? silu(y) * z : y * sigmoid(z);
        }
        if (FINISH == FINISH_SILU) y = silu(y);
        const int n = row(b);
        const size_t place = (size_t(group + m) * p.N + n / 8 * 8) * 8 + block_place(lane);
        if (FINISH == FINISH_FLOAT) *(device float2 *)((device float *)out + place) = y;
        else if (FINISH == FINISH_ADD) {
            device float2 *o = (device float2 *)((device float *)out + place);
            y = *o + p.scale * y;
            *o = y;
            write_input(TENSOR, next, p.N, group + m, n, block_column(lane), half2(clamp(y * gain[n], -65504.0f, 65504.0f)));
            const float2 square = sum_rows(y * y);
            if (block_row(lane) == 0) *(device float2 *)(nextSquares + (size_t(group + m) * (WIDTH / 8) + n / 8) * 8 + block_column(lane)) = square;
        } else write_input(TENSOR && FINISH == FINISH_SWIGLU, (device half *)out, p.N, group + m, n, block_column(lane), half2(y));
    });
}

#define MULTIPLY(HALVES, GROUPS, TENSOR, NAME) \
    template [[host_name(NAME)]] kernel void multiply<HALVES, GROUPS, TENSOR>(device const half *, device const uchar *, \
        device const float *, device const float *, device void *, constant MultiplyParams &, device const float4 *, \
        device half *, device const float *, device float *, device const float2 *, uint2, uint, uint);
MULTIPLY(1, 1, false, "encoder_multiply_8") MULTIPLY(1, 2, false, "encoder_multiply_16")
MULTIPLY(2, 1, false, "encoder_multiply_paired_8") MULTIPLY(2, 2, false, "encoder_multiply_paired_16")
MULTIPLY(1, 4, true, "encoder_multiply_tensor_32") MULTIPLY(1, 8, true, "encoder_multiply_tensor_64")
MULTIPLY(2, 4, true, "encoder_multiply_paired_tensor_32") MULTIPLY(2, 8, true, "encoder_multiply_paired_tensor_64")
