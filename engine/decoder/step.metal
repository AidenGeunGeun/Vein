// What surrounds the layers of a pass: which slots run, the token fed in and the token picked.
#include "decoder/layout.h"

/// Puts new clips into slots: `clips` is a slot and its number of encoder rows, one thread each.
kernel void decoder_admit(device Slot *slots [[buffer(8)]],
                          device int *tokens [[buffer(10)]],  // [slot][PLACES]
                          constant int2 *clips [[buffer(0)]],
                          constant int *prompt [[buffer(1)]],
                          constant int &length [[buffer(2)]],
                          uint i [[thread_position_in_grid]])
{
    const int slot = clips[i].x;
    slots[slot] = { length - 1, 0, clips[i].y, 0 };
    for (int p = 0; p < length; ++p) tokens[slot * PLACES + p] = prompt[p];
}

/// Sizes the dispatches of the passes that follow, or empties them if every slot they run is done.
kernel void decoder_arm(device const Slot *slots [[buffer(8)]],
                        constant Row *rows [[buffer(9)]],
                        device int *live [[buffer(11)]],
                        device uint *sizes [[buffer(12)]],
                        constant int2 &counts [[buffer(0)]],  // rows, sizes
                        constant uint *full [[buffer(1)]])
{
    int running = 0;
    for (int r = 0; r < counts.x; ++r) running += slots[rows[r].slot].done == 0;
    *live = running;
    for (int i = 0; i < counts.y; ++i) sizes[i] = running ? full[i] : 0;
}

/// Starts the residual stream with the last tokens, and the input of the first multiply (multiply.metal).
kernel void decoder_embed(device const half4 *embedding [[buffer(1)]],
                          device float *x [[buffer(3)]],
                          device half *next [[buffer(5)]],
                          device const float4 *gain [[buffer(6)]],
                          device float *squares [[buffer(7)]],
                          device const Slot *slots [[buffer(8)]],
                          constant Row *rows [[buffer(9)]],
                          device const int *tokens [[buffer(10)]],
                          uint2 at [[threadgroup_position_in_grid]],
                          uint i [[thread_index_in_threadgroup]],
                          uint lane [[thread_index_in_simdgroup]])
{
    const Row row = rows[at.y];
    const int token = tokens[row.slot * PLACES + slots[row.slot].place - row.back];
    const float4 v = float4(embedding[token * (WIDTH / 4) + i]);
    _Pragma("unroll") for (int u = 0; u < 4; ++u) x[element(at.y, WIDTH, i * 4 + u)] = v[u];
    store4(next, at.y, WIDTH, i * 4, half4(v * gain[i]));
    if (TILE == 1) {
        *(device float2 *)(squares + i * 2) = float2(dot(v.xy, v.xy), dot(v.zw, v.zw));
    } else {
        const float sum = simd_sum(lane / 8 == 0 ? dot(v, v) : 0), sum1 = simd_sum(lane / 8 == 1 ? dot(v, v) : 0),
                    sum2 = simd_sum(lane / 8 == 2 ? dot(v, v) : 0), sum3 = simd_sum(lane / 8 == 3 ? dot(v, v) : 0);
        if (lane == 0) *(device float4 *)(squares + at.y * (WIDTH / 32) + i / 8) = float4(sum, sum1, sum2, sum3);
    }
}

/// Picks the likeliest token of each row, the lowest on a tie. `round` marks when a slot was done; the last one to be done
/// empties the dispatches still queued.
kernel void decoder_pick(device const float *logits [[buffer(0)]],
                         device Slot *slots [[buffer(8)]],
                         constant Row *rows [[buffer(9)]],
                         device int *tokens [[buffer(10)]],
                         device atomic_int *live [[buffer(11)]],
                         device uint *sizes [[buffer(12)]],
                         constant packed_int3 &limits [[buffer(13)]],  // round, end token, number of sizes
                         uint2 at [[threadgroup_position_in_grid]],
                         uint i [[thread_index_in_threadgroup]],
                         uint lane [[thread_index_in_simdgroup]],
                         uint sg [[simdgroup_index_in_threadgroup]],
                         uint sgs [[simdgroups_per_threadgroup]])
{
    device Slot &slot = slots[rows[at.y].slot];
    if (slot.done) return;
    const int n = sgs * 32;
    float best = logits[element(at.y, VOCABULARY, i)];
    int token = i;
    // The softmax over what this thread has read, as a multiple of its best.
    float rest = 1;
    for (int t = i + n; t < VOCABULARY; t += n) {
        const float score = logits[element(at.y, VOCABULARY, t)];
        rest = score > best ? rest * exp(best - score) + 1 : rest + exp(score - best);
        if (score > best) { best = score; token = t; }
    }
    threadgroup float bests[32];
    threadgroup float rests[32];
    threadgroup int picks[32];
    const float top = simd_max(best);
    const int pick = simd_min(best == top ? token : VOCABULARY);
    const float all = simd_sum(rest * exp(best - top));
    if (lane == 0) { bests[sg] = top; picks[sg] = pick; rests[sg] = all; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (sg != 0) return;
    const uint g = min(lane, sgs - 1);
    const float highest = simd_max(bests[g]);
    const int chosen = simd_min(bests[g] == highest ? picks[g] : VOCABULARY);
    const float sum = simd_sum(lane < sgs ? rests[g] * exp(bests[g] - highest) : 0);
    if (lane != 0) return;
    slot.sure -= log(sum);
    tokens[rows[at.y].slot * PLACES + slot.place + 1] = chosen;
    if (chosen != limits.y && slot.place + 2 < PLACES) {
        slot.place += 1;
        return;
    }
    slot.done = limits.x;
    if (atomic_fetch_sub_explicit(live, 1, memory_order_relaxed) == 1) {
        for (int s = 0; s < limits.z; ++s) sizes[s] = 0;
    }
}
