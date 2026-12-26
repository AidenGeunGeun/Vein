// Between Core ML's layout and the encoder's. Core ML's is fp16 channel after channel, frame t of channel c at c * stride + t.
#include "encoder/layout.h"

kernel void encoder_from_channels(device const half *in [[buffer(0)]],
                                  device float *x [[buffer(1)]],
                                  constant int &stride [[buffer(2)]],
                                  uint2 at [[threadgroup_position_in_grid]],
                                  uint lane [[thread_index_in_simdgroup]])
{
    const int c = at.y * 32 + lane;
    const size_t to = (size_t(at.x) * WIDTH + c) * 8;
    for (int i = 0; i < 8; ++i) x[to + i] = in[c * stride + at.x * 8 + i];
}

kernel void encoder_to_channels(device const float *x [[buffer(0)]],
                                device half *out [[buffer(1)]],
                                constant int &stride [[buffer(2)]],
                                uint2 at [[threadgroup_position_in_grid]],
                                uint lane [[thread_index_in_simdgroup]])
{
    const int c = at.y * 32 + lane;
    const size_t from = (size_t(at.x) * WIDTH + c) * 8;
    for (int i = 0; i < 8; ++i) out[c * stride + at.x * 8 + i] = half(x[from + i]);
}
