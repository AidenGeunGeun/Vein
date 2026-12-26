// The decoder's attention. A head remembers keys and values as bytes, because reading them limits a step of many rows:
// [place][key | value][32 lanes of four neighbouring dimensions], then the scale of every key and value.
#include "decoder/layout.h"

constant bool REMEMBER [[function_constant(0)]];  // write this row's key and value
constant bool ATTEND [[function_constant(1)]];

inline float4 normalized(float4 x, float4 gain) { return x * (rsqrt(simd_sum(dot(x, x)) / HEAD + EPSILON) * gain); }

/// Rotary position: dimension d turns with dimension d + 64, which lies 16 lanes away.
inline float4 rotated(float4 x, device const float4 *turn, uint lane)
{
    const float4 other = simd_shuffle_xor(x, 16), cosine = turn[lane & 15], sine = turn[16 + (lane & 15)];
    return x * cosine + (lane < 16 ? -other : other) * sine;
}

/// What one head remembers of its places.
struct Memory {
    device char4 *codes;
    int places;

    Memory(device char4 *all, int head, int places) : codes(all + head * places * 65), places(places) {}
    /// Of the key (`kind` 0) or value (1) at `place`.
    device char4 &code(int place, int kind, uint lane) const { return codes[(place * 2 + kind) * 32 + lane]; }
    device half &scale(int place, int kind) const { return ((device half *)(codes + places * 64))[place * 2 + kind]; }

    /// The simdgroup writes the vector whose parts its lanes hold.
    void write(int place, int kind, uint lane, float4 v) const
    {
        const float4 size = abs(v);
        const half unit = half(max(simd_max(max(max(size.x, size.y), max(size.z, size.w))) / 127, 1e-4f));
        code(place, kind, lane) = char4(rint(clamp(v / float(unit), -127.0f, 127.0f)));
        if (lane == 0) scale(place, kind) = unit;
    }
};

// Skips reading the values whose logits lie more than 18 below the largest. That approximates the softmax: each has less than
// e^-18 of the largest weight. It saves up to half of the memory traffic.
constant float NEGLIGIBLE = -18.0f;

constant int MOST = 16;  // simdgroups in a threadgroup, of which there are fewer where the chip allows fewer
constant int GROUPS [[function_constant(2)]];

/// QUERIES heads attending over the same `count` keys. The GROUPS simdgroups take turns at blocks of four keys, whose reads
/// overlap. Simdgroup 0 gets the result.
template <int QUERIES>
inline void attend(thread const float4 (&query)[QUERIES], thread float4 (&result)[QUERIES], Memory memory, int count,
                   uint lane, uint sg, threadgroup float4 (&scores)[QUERIES][PLACES / 4],
                   threadgroup float (&merge)[2][QUERIES][MOST], threadgroup float4 (&parts)[QUERIES][MOST][32])
{
    const int blocks = (count + 3) / 4;
    float top[QUERIES];
    _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) top[q] = -FLT_MAX;
    for (int b = sg; b < blocks; b += GROUPS) {
        char4 key[4];
        float4 unit;
        _Pragma("unroll") for (int u = 0; u < 4; ++u) {
            const int place = min(b * 4 + u, count - 1);
            key[u] = memory.code(place, 0, lane);
            unit[u] = memory.scale(place, 0);
        }
        _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) {
            float4 score;
            _Pragma("unroll") for (int u = 0; u < 4; ++u) score[u] = dot(float4(key[u]), query[q]);
            score = simd_sum(score) * unit;
            top[q] = max(top[q], max(max(score.x, score.y), max(score.z, score.w)));
            if (lane == 0) scores[q][b] = select(score, float4(-1e30f), b * 4 + int4(0, 1, 2, 3) >= count);
        }
    }
    if (lane == 0) { _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) merge[0][q][sg] = top[q]; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) top[q] = simd_max(int(lane) < GROUPS ? merge[0][q][lane] : -FLT_MAX);

    float total[QUERIES];
    float4 sum[QUERIES];
    _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) { total[q] = 0; sum[q] = 0; }
    for (int b = sg; b < blocks; b += GROUPS) {
        float4 weight[QUERIES];
        bool heard = false;
        _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) {
            const float4 score = scores[q][b] - top[q];
            weight[q] = select(float4(0), exp(score), score > NEGLIGIBLE);
            heard = heard || any(score > NEGLIGIBLE);
        }
        if (!heard) continue;
        char4 value[4];
        float4 unit;
        _Pragma("unroll") for (int u = 0; u < 4; ++u) {
            const int place = min(b * 4 + u, count - 1);
            value[u] = memory.code(place, 1, lane);
            unit[u] = memory.scale(place, 1);
        }
        _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) {
            total[q] += dot(weight[q], float4(1));
            const float4 w = weight[q] * unit;
            _Pragma("unroll") for (int u = 0; u < 4; ++u) sum[q] += w[u] * float4(value[u]);
        }
    }
    _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) {
        parts[q][sg][lane] = sum[q];
        if (lane == 0) merge[1][q][sg] = total[q];
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (sg != 0) return;
    _Pragma("unroll") for (int q = 0; q < QUERIES; ++q) {
        float4 whole = 0;
        _Pragma("unroll") for (int g = 0; g < GROUPS; ++g) whole += parts[q][g][lane];
        result[q] = whole / simd_sum(int(lane) < GROUPS ? merge[1][q][lane] : 0.0f);
    }
}

constant float SCALE = 0.08838834764831845f;  // 1 / sqrt(HEAD)

/// One threadgroup per row and key head, which serves two query heads.
kernel void decoder_self_attention(device const half *qkv [[buffer(0)]],  // [8 q | 4 k | 4 v][128] for each row
                                   device const float4 *query_gain [[buffer(1)]],
                                   device const float4 *key_gain [[buffer(2)]],
                                   device const float4 *turns [[buffer(3)]],  // [place][cosine | sine][16]
                                   device half *out [[buffer(4)]],
                                   device char4 *memories [[buffer(5)]],  // of [slot][key head]
                                   device const Slot *slots [[buffer(8)]],
                                   constant Row *rows [[buffer(9)]],
                                   uint2 at [[threadgroup_position_in_grid]],
                                   uint lane [[thread_index_in_simdgroup]],
                                   uint sg [[simdgroup_index_in_threadgroup]])
{
    const int head = at.x, slot = rows[at.y].slot, place = slots[slot].place - rows[at.y].back;
    device const float4 *turn = turns + place * 32;
    const Memory memory(memories, slot * KEY_HEADS + head, PLACES);
    if (REMEMBER && sg == 0) {
        memory.write(place, 0, lane, rotated(normalized(float4(load4(qkv, at.y, 2 * WIDTH, (HEADS + head) * HEAD + lane * 4)), key_gain[lane]), turn, lane));
        memory.write(place, 1, lane, float4(load4(qkv, at.y, 2 * WIDTH, (HEADS + KEY_HEADS + head) * HEAD + lane * 4)));
    }
    if (!ATTEND) return;
    if (REMEMBER) threadgroup_barrier(mem_flags::mem_device);

    threadgroup float4 scores[2][PLACES / 4];
    threadgroup float merge[2][2][MOST];
    threadgroup float4 parts[2][MOST][32];
    float4 query[2], result[2];
    _Pragma("unroll") for (int q = 0; q < 2; ++q)
        query[q] = rotated(normalized(float4(load4(qkv, at.y, 2 * WIDTH, (2 * head + q) * HEAD + lane * 4)), query_gain[lane]), turn, lane) * SCALE;
    attend<2>(query, result, memory, place + 1, lane, sg, scores, merge, parts);
    if (sg != 0) return;
    _Pragma("unroll") for (int q = 0; q < 2; ++q) store4(out, at.y, WIDTH, (2 * head + q) * HEAD + lane * 4, half4(result[q]));
}

/// One threadgroup per row and head, over the clip's encoder rows.
kernel void decoder_cross_attention(device const half *in [[buffer(0)]],
                                    device const float4 *query_gain [[buffer(1)]],
                                    device half *out [[buffer(4)]],
                                    device char4 *memories [[buffer(5)]],  // of [slot][head]
                                    device const Slot *slots [[buffer(8)]],
                                    constant Row *rows [[buffer(9)]],
                                    uint2 at [[threadgroup_position_in_grid]],
                                    uint lane [[thread_index_in_simdgroup]],
                                    uint sg [[simdgroup_index_in_threadgroup]])
{
    const int head = at.x, slot = rows[at.y].slot, first = head * HEAD + lane * 4;
    threadgroup float4 scores[1][PLACES / 4];
    threadgroup float merge[2][1][MOST];
    threadgroup float4 parts[1][MOST][32];
    float4 query[1] = { normalized(float4(load4(in, at.y, WIDTH, first)), query_gain[lane]) * SCALE }, result[1];
    attend<1>(query, result, Memory(memories, slot * HEADS + head, FRAMES), slots[slot].frames, lane, sg, scores, merge, parts);
    if (sg == 0) store4(out, at.y, WIDTH, first, half4(result[0]));
}

/// The encoder's rows as fp16 with zeros up to a multiple of SPAN rows, which the multiply below reads whole.
kernel void decoder_frames(device const float4 *frames [[buffer(0)]],
                           device half4 *out [[buffer(4)]],
                           constant int &count [[buffer(6)]],
                           uint2 at [[thread_position_in_grid]])
{
    const int i = at.y * 320 + at.x;
    out[i] = int(at.y) < count ? half4(frames[i]) : 0;
}

/// Keys and values of one layer's cross-attention: SPAN frames of one head's 128 keys or values per threadgroup, 32 by each
/// simdgroup.
constant int SPAN = 32;
kernel void decoder_cross_memory(device const half *frames [[buffer(0)]],  // [frame][1280]
                                 device const half *W [[buffer(1)]],       // [keys 1024 | values 1024][1280]
                                 device const float4 *key_gain [[buffer(2)]],
                                 device char4 *memories [[buffer(5)]],     // of [head]
                                 uint2 at [[threadgroup_position_in_grid]],
                                 uint lane [[thread_index_in_simdgroup]],
                                 uint sg [[simdgroup_index_in_threadgroup]])
{
    constexpr int DEPTH = 1280, M = SPAN / 8;
    const int frame0 = at.x * SPAN, head = at.y / 2;
    const Memory memory(memories, head, FRAMES);
    const bool value = at.y & 1;
    device const half *x = frames + frame0 * DEPTH;
    device const half *w = W + ((value ? HEADS : 0) + head) * HEAD * DEPTH + sg * 32 * DEPTH;
    Block<float> sum[M][4];
    _Pragma("unroll") for (int m = 0; m < M; ++m)
        _Pragma("unroll") for (int n = 0; n < 4; ++n) sum[m][n] = make_filled_simdgroup_matrix<float, 8, 8>(0.0f);
    for (int k = 0; k < DEPTH; k += 8) {
        Block<half> a[M], b[4];
        _Pragma("unroll") for (int m = 0; m < M; ++m) simdgroup_load(a[m], x + m * 8 * DEPTH + k, DEPTH);
        _Pragma("unroll") for (int n = 0; n < 4; ++n) simdgroup_load(b[n], w + n * 8 * DEPTH + k, DEPTH, ulong2(0), true);
        _Pragma("unroll") for (int m = 0; m < M; ++m)
            _Pragma("unroll") for (int n = 0; n < 4; ++n) simdgroup_multiply_accumulate(sum[m][n], a[m], b[n], sum[m][n]);
    }
    threadgroup float4 y[SPAN][32];
    _Pragma("unroll") for (int m = 0; m < M; ++m)
        _Pragma("unroll") for (int n = 0; n < 4; ++n)
            simdgroup_store(sum[m][n], (threadgroup float *)y[m * 8] + sg * 32 + n * 8, HEAD);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    _Pragma("unroll") for (int m = sg * M * 2; m < int(sg + 1) * M * 2; ++m) {
        const float4 v = value ? y[m][lane] : normalized(y[m][lane], key_gain[lane]);
        if (frame0 + m < FRAMES) memory.write(frame0 + m, value, lane, v);
    }
}
