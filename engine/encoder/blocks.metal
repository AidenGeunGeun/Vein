// What an encoder layer does between its matrix multiplies. K is the number of values per frame in the layout.
#include "encoder/layout.h"

constant bool PLAIN [[function_constant(0)]];  // how the next multiply reads what the kernel writes (write_input)

// What a multiply that adds to the residual stream leaves for the next block (layout.h), when something else wrote it.
kernel void encoder_norm(device const float *x [[buffer(0)]],
                         device const float *gain [[buffer(1)]],
                         device half *y [[buffer(2)]],
                         device float4 *squares [[buffer(3)]],
                         uint2 at [[threadgroup_position_in_grid]],   // (8 frames, 32 channels)
                         uint lane [[thread_index_in_simdgroup]])
{
    const int g = at.x, c = at.y * 32 + lane;
    const size_t place = (size_t(g) * WIDTH + c) * 2;
    _Pragma("unroll") for (int i = 0; i < 2; ++i) {
        const float4 v = ((device const float4 *)x)[place + i], sum = simd_sum(v * v);
        write_input(PLAIN, y, WIDTH, g, c, i * 4, half4(clamp(v * gain[c], -65504.0f, 65504.0f)));
        if (lane < 4) squares[(size_t(g) * (WIDTH / 8) + at.y * 4 + lane) * 2 + i] = lane == 0 ? sum : 0;
    }
}

// Self-attention within one clip. One simdgroup per (8 queries, head).
//
// The multiplies leave queries and keys turned, but not yet divided by the root mean square of their head: that factor is
// the same for a whole query or key, so the scores take it.
//
// The softmax needs no maximum subtracted: queries and keys are normalized, so |score| <= sqrt(HEAD) * the largest weights
// of the two norms, at most 72 powers of two in this model, and fp32 holds the sums.
// The scores are computed transposed, [keys][queries], so that values and results stay dense blocks of the layout.
kernel void encoder_attention(device const half *queries [[buffer(0)]],
                              device const half *keys [[buffer(1)]],
                              device const half *values [[buffer(2)]],
                              device const float *querySquares [[buffer(3)]],  // [frames / 8][WIDTH / 16][8 frames]
                              device const float *keySquares [[buffer(4)]],
                              device half *out [[buffer(5)]],
                              constant int &frames [[buffer(6)]],
                              uint2 at [[threadgroup_position_in_grid]],  // (8 queries, head)
                              uint lane [[thread_index_in_simdgroup]])
{
    constexpr int BLOCKS = HEAD / 8;
    const int group = at.x, head = at.y;
    const size_t place = head * HEAD * 8 + block_place(lane);
    device const half *q = queries + size_t(group) * WIDTH * 8 + place, *k = keys + place, *v = values + place;
    // Lanes of a row of a block add up the same frames of different blocks.
    constexpr int SUMS = HEAD / 16;
    device const float *qs = querySquares + (size_t(group) * (WIDTH / 16) + head * SUMS) * 8 + block_column(lane);
    device const float *ks = keySquares + head * SUMS * 8 + block_row(lane);
    float2 square = 0;
    for (int i = block_row(lane); i < SUMS; i += 8) square += *(device const float2 *)(qs + i * 8);
    const float2 norm = rsqrt(sum_rows(square) / HEAD + EPS);
    Block<half> Q[BLOCKS];
    Block<float> O[BLOCKS];
    each<BLOCKS>([&](int d) {
        set_pair(Q[d], half2(float2(*(device const half2 *)(q + d * 64)) * norm));
        O[d] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    });
    const float scale = rsqrt(float(HEAD)) * M_LOG2E_F;
    float2 total = 0;
    for (int j = 0; j * 8 < frames; ++j) {
        float keySquare = 0;
        for (int i = block_column(lane) / 2; i < SUMS; i += 4) keySquare += ks[i * 8];
        keySquare += simd_shuffle_xor(keySquare, 1); keySquare += simd_shuffle_xor(keySquare, 8);
        const float keyNorm = rsqrt(keySquare / HEAD + EPS);
        Block<float> S = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
        each<BLOCKS>([&](int d) {
            Block<half> kb;
            set_pair(kb, *(device const half2 *)(k + d * 64));
            simdgroup_multiply_accumulate(S, kb, Q[d], S);
        });
        const float2 weight = j * 8 + block_row(lane) < frames ? exp2(pair(S) * (keyNorm * scale)) : float2(0);
        total += weight;
        Block<float> P;
        set_pair(P, weight);
        each<BLOCKS>([&](int d) {
            Block<half> vb;
            set_pair(vb, *(device const half2 *)(v + d * 64));
            simdgroup_multiply_accumulate(O[d], vb, P, O[d]);
        });
        k += WIDTH * 8;
        v += WIDTH * 8;
        ks += WIDTH / 16 * 8;
    }
    total = 1 / sum_rows(total);
    each<BLOCKS>([&](int d) {
        write_input(PLAIN, out, WIDTH, group, head * HEAD + d * 8 + block_row(lane), block_column(lane), half2(pair(O[d]) * total));
    });
}

// Depthwise convolution over 9 frames of one clip (batch norm folded into it), then SiLU.
kernel void encoder_depthwise(device const half *x [[buffer(0)]],
                              device half *y [[buffer(1)]],
                              device const packed_float3 *w [[buffer(2)]],   // [WIDTH][9]
                              device const float *bias [[buffer(3)]],
                              constant int &frames [[buffer(4)]],
                              uint2 at [[threadgroup_position_in_grid]],     // (8 frames, 32 channels)
                              uint lane [[thread_index_in_simdgroup]])
{
    const int g = at.x, c = at.y * 32 + lane, T = frames;
    device const half4 *in = (device const half4 *)x + (size_t(g) * WIDTH + c) * 2;
    const int t = g * 8;
    const int4 step = int4(0, 1, 2, 3);
    float v[16];  // frames t - 4 to t + 11, zero outside the clip
    const float4 before = g > 0 ? float4(in[1 - 2 * WIDTH]) : 0.0f;
    const float4 a = select(float4(0), float4(in[0]), t + step < T), b = select(float4(0), float4(in[1]), t + 4 + step < T);
    const float4 after = t + 8 < T ? select(float4(0), float4(in[2 * WIDTH]), t + 8 + step < T) : 0.0f;
    _Pragma("unroll") for (int i = 0; i < 4; ++i) { v[i] = before[i]; v[4 + i] = a[i]; v[8 + i] = b[i]; v[12 + i] = after[i]; }
    float weight[9];
    _Pragma("unroll") for (int i = 0; i < 3; ++i) {
        const float3 r = w[c * 3 + i];
        weight[i * 3] = r.x; weight[i * 3 + 1] = r.y; weight[i * 3 + 2] = r.z;
    }
    float4 lo = bias[c], hi = bias[c];
    _Pragma("unroll") for (int i = 0; i < 9; ++i) {
        lo += weight[i] * float4(v[i], v[i + 1], v[i + 2], v[i + 3]);
        hi += weight[i] * float4(v[i + 4], v[i + 5], v[i + 6], v[i + 7]);
    }
    write_input(PLAIN, y, WIDTH, g, c, 0, half4(silu(lo)));
    write_input(PLAIN, y, WIDTH, g, c, 4, half4(silu(hi)));
}

// The final RMSNorm, into plain rows of one clip: frame t at t * WIDTH.
kernel void encoder_finish(device const float *x [[buffer(0)]],
                           device const float *w [[buffer(1)]],
                           device float *y [[buffer(2)]],
                           uint t [[threadgroup_position_in_grid]],
                           uint lane [[thread_index_in_simdgroup]])
{
    constexpr int PER = WIDTH / 32;
    device const float *in = x + size_t(t / 8) * WIDTH * 8 + t % 8;
    device float *out = y + size_t(t) * WIDTH;
    float v[PER], sum = 0;
    _Pragma("unroll") for (int i = 0; i < PER; ++i) { v[i] = in[(lane + 32 * i) * 8]; sum += v[i] * v[i]; }
    const float r = rsqrt(simd_sum(sum) / WIDTH + EPS);
    _Pragma("unroll") for (int i = 0; i < PER; ++i) out[lane + 32 * i] = v[i] * r * w[lane + 32 * i];
}
