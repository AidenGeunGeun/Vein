// The decoder's multiplies by a 4-bit matrix W of N outputs and K inputs, for one row of x or for a tile of 8.
//
// The RMSNorm in front of a multiply costs no pass of its own. The multiply that updates the residual stream also writes
// the next one's input, scaled by the norm's weights, and partial sums of the stream's squares; the next one divides its
// results by their root.
#include "decoder/layout.h"

constant int FINISH [[function_constant(0)]];
constant int FINISH_HALF [[maybe_unused]] = 0,  // half   y
             FINISH_GATED = 1,   // half   silu(y[n]) * y[n + N], from a W of 2N rows
             FINISH_FLOAT = 2,   // float  y
             FINISH_ADD = 3;     // float  += y, and the input of the next multiply
constant int N [[function_constant(1)]];
constant int K [[function_constant(2)]];
constant bool FEEDS = FINISH == FINISH_ADD;
constant bool NORMED = !FEEDS;
constant int HALVES = FINISH == FINISH_GATED ? 2 : 1;

inline float silu(float x) { return x / (1.0f + exp(clamp(-x, -80.0f, 80.0f))); }

// Small integers without a conversion instruction: bits at the bottom of a half make a denormal, so four bits there are
// code * 2^-24, and the four bits above them code * 2^-20.

/// 32 columns of a row of W.
struct Q4 {
    uint4 codes;  // byte i holds column i in its low half and column i + 16 in its high half
    float scale, offset;
    Q4() = default;
    Q4(device const uchar *W, device const uchar *S, int row, int group) {
        codes = ((device const uint4 *)W)[row * (K / 32) + group];
        const float2 s = float2(((device const half2 *)S)[row * (K / 32) + group]);
        scale = s.x;
        offset = s.y;
    }
    float times(thread const half4 (&x)[8], float total) const thread {
        float low = 0, high = 0;
        _Pragma("unroll") for (int i = 0; i < 4; ++i) {
            const uint even = codes[i], odd = codes[i] >> 8;
            low = added(low, even & 0x000F000Fu, x[i].xz);
            low = added(low, odd & 0x000F000Fu, x[i].yw);
            high = added(high, even & 0x00F000F0u, x[i + 4].xz);
            high = added(high, odd & 0x00F000F0u, x[i + 4].yw);
        }
        return scale * (0x1p24f * low + 0x1p20f * high) + offset * total;
    }
    static float added(float sum, uint w, half2 x) {
        const half2 v = as_type<half2>(w);
        return fma(float(v.y), float(x.y), fma(float(v.x), float(x.x), sum));
    }
};

/// One row, which memory limits: each simdgroup reads OUTPUTS rows of W, its lanes 32 columns each.
template <int OUTPUTS>
kernel void multiply_one(device const half4 *x [[buffer(0)]],
                         device const uchar *W [[buffer(1)]],
                         device const uchar *S [[buffer(2)]],
                         device uchar *out [[buffer(3)]],
                         device const float4 *squares [[buffer(4), function_constant(NORMED)]],
                         device half *next [[buffer(5), function_constant(FEEDS)]],
                         device const float *gain [[buffer(6), function_constant(FEEDS)]],
                         device float *next_squares [[buffer(7), function_constant(FEEDS)]],
                         uint at [[threadgroup_position_in_grid]],
                         uint lane [[thread_index_in_simdgroup]],
                         uint sg [[simdgroup_index_in_threadgroup]],
                         uint sgs [[simdgroups_per_threadgroup]])
{
    const int n0 = (at * sgs + sg) * OUTPUTS;
    float y[2 * OUTPUTS];
    _Pragma("unroll") for (int n = 0; n < HALVES * OUTPUTS; ++n) y[n] = 0;
    for (int g = lane; g < K / 32; g += 32) {
        half4 v[8];
        float total = 0;
        _Pragma("unroll") for (int i = 0; i < 8; ++i) { v[i] = x[g * 8 + i]; total += dot(float4(v[i]), float4(1)); }
        Q4 w[2 * OUTPUTS];
        _Pragma("unroll") for (int n = 0; n < HALVES * OUTPUTS; ++n) w[n] = Q4(W, S, n0 + n % OUTPUTS + n / OUTPUTS * N, g);
        _Pragma("unroll") for (int n = 0; n < HALVES * OUTPUTS; ++n) y[n] += w[n].times(v, total);
    }
    float norm = 1;
    if (NORMED) {
        float sum = 0;
        _Pragma("unroll") for (int i = lane; i < WIDTH / SQUARES / 4; i += 32) sum += dot(squares[i], float4(1));
        norm = rsqrt(simd_sum(sum) / WIDTH + EPSILON);
    }
    float square = 0;
    _Pragma("unroll") for (int n = 0; n < OUTPUTS; ++n) {
        float v = simd_sum(y[n]) * norm;
        const float u = HALVES == 2 ? simd_sum(y[n + OUTPUTS]) * norm : 0.0f;
        if (lane != 0) continue;
        const int o = n0 + n;
        if (FEEDS) {
            v += ((device float *)out)[o];
            next[o] = half(clamp(v * gain[o], -65504.0f, 65504.0f));
            square = n % SQUARES == 0 ? v * v : square + v * v;
            if (n % SQUARES == SQUARES - 1) next_squares[o / SQUARES] = square;
        }
        if (FEEDS || FINISH == FINISH_FLOAT) ((device float *)out)[o] = v;
        else ((device half *)out)[o] = half(FINISH == FINISH_GATED ? silu(v) * u : v);
    }
}

#define ONE(OUTPUTS, NAME) \
    template [[host_name(NAME)]] kernel void multiply_one<OUTPUTS>(device const half4 *, device const uchar *, \
        device const uchar *, device uchar *, device const float4 *, device half *, device const float *, device float *, \
        uint, uint, uint, uint);
ONE(2, "decoder_multiply_one_2") ONE(4, "decoder_multiply_one_4")

/// Eight rows, which arithmetic limits: a threadgroup computes BLOCKS blocks of 8 outputs from W packed in the order it is
/// read (pack.metal). Its simdgroups share out the inputs, so that enough of them wait for memory at the same time.
kernel void decoder_multiply_eight(device const half *X [[buffer(0)]],
                           device const uchar *W [[buffer(1)]],
                           device const uchar *S [[buffer(2)]],
                           device uchar *out [[buffer(3)]],
                           device const float4 *squares [[buffer(4), function_constant(NORMED)]],  // [row][WIDTH / 32]
                           device half *next [[buffer(5), function_constant(FEEDS)]],
                           device const float *gain [[buffer(6), function_constant(FEEDS)]],
                           device float *next_squares [[buffer(7), function_constant(FEEDS)]],
                           uint2 at [[threadgroup_position_in_grid]],
                           uint lane [[thread_index_in_simdgroup]],
                           uint sg [[simdgroup_index_in_threadgroup]],
                           uint sgs [[simdgroups_per_threadgroup]])
{
    const int PER = BLOCKS / HALVES, tile = at.x, line = block_row(lane), column = block_column(lane);
    const int groups = K / 32 / sgs, first = sg * groups;
    device const half *x = X + (at.y * K + first * 32) * 8;
    device const uchar *w = W + ((tile * (K / 8) + first * 4) * 32 + lane) * BLOCKS;
    device const half2 *group = (device const half2 *)S + ((tile * (K / 32) + first) * 8 + line) * BLOCKS;
    Block<float> sum[BLOCKS];
    _Pragma("unroll") for (int b = 0; b < BLOCKS; ++b) sum[b] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    for (int g = 0; g < groups; ++g) {
        const uint4 scales = *(device const uint4 *)(group + g * 8 * BLOCKS);
        const half4 scale[2] = {as_type<half4>(scales.xy), as_type<half4>(scales.zw)};  // and offset, of two blocks each
        uint2 codes[4];
        Block<half> v[4];
        _Pragma("unroll") for (int i = 0; i < 4; ++i) {
            const uint c = *(device const uint *)(w + (g * 4 + i) * 32 * BLOCKS);
            codes[i] = uint2(c & 0x0F0F0F0Fu, (c >> 4) & 0x0F0F0F0Fu);
            simdgroup_load(v[i], x + (g * 4 + i) * 64, 8);
        }
        _Pragma("unroll") for (int i = 0; i < 4; ++i) {
            const half4 near = half4(as_type<char4>(codes[i].x)) * scale[0].xxzz + scale[0].yyww;
            const half4 far = half4(as_type<char4>(codes[i].y)) * scale[1].xxzz + scale[1].yyww;
            Block<half> a[BLOCKS];
            set_pair(a[0], near.xy);
            set_pair(a[1], near.zw);
            set_pair(a[2], far.xy);
            set_pair(a[3], far.zw);
            _Pragma("unroll") for (int b = 0; b < BLOCKS; ++b) simdgroup_multiply_accumulate(sum[b], a[b], v[i], sum[b]);
        }
    }
    float2 y[BLOCKS];
    threadgroup float2 parts[8][BLOCKS][32];
    _Pragma("unroll") for (int b = 0; b < BLOCKS; ++b) parts[sg][b][lane] = y[b] = pair(sum[b]);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (sg != 0) return;
    for (uint p = 1; p < sgs; ++p) { _Pragma("unroll") for (int b = 0; b < BLOCKS; ++b) y[b] += parts[p][b][lane]; }
    if (NORMED) {
        float part = 0;
        if (lane < 8) {
            squares += (at.y * 8 + lane) * (WIDTH / 128);
            float4 whole = 0;
            _Pragma("unroll") for (int i = 0; i < WIDTH / 128; ++i) whole += squares[i];
            part = rsqrt(dot(whole, float4(1)) / WIDTH + EPSILON);
        }
        const float2 norm = float2(simd_shuffle(part, ushort(column)), simd_shuffle(part, ushort(column + 1)));
        _Pragma("unroll") for (int b = 0; b < BLOCKS; ++b) y[b] *= norm;
    }
    float2 square = 0;
    _Pragma("unroll") for (int b = 0; b < PER; ++b) {
        const int n = (tile * PER + b) * 8, o = (at.y * N + n) * 8;
        Block<float> f;
        Block<half> h;
        if (FEEDS) {
            simdgroup_load(f, (device float *)out + o, 8);
            y[b] += pair(f);
            square += y[b] * y[b];
            set_pair(h, half2(clamp(y[b] * gain[n + line], -65504.0f, 65504.0f)));
            simdgroup_store(h, next + o, 8);
        }
        if (FEEDS || FINISH == FINISH_FLOAT) {
            set_pair(f, y[b]);
            simdgroup_store(f, (device float *)out + o, 8);
        } else {
            if (FINISH == FINISH_GATED) y[b] = float2(silu(y[b].x), silu(y[b].y)) * y[b + PER];
            set_pair(h, half2(y[b]));
            simdgroup_store(h, (device half *)out + o, 8);
        }
    }
    if (FEEDS) {
        square = sum_rows(square);
        if (line == 0) {
            device float *p = next_squares + (at.y * 8 + column) * (WIDTH / 32) + tile;
            p[0] = square.x;
            p[WIDTH / 32] = square.y;
        }
    }
}
