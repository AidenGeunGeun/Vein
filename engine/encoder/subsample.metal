// The strided 3x3 convolutions in front of the encoder, over (frame, mel bin) with 256 channels. The pointwise steps
// between them are multiply.metal's: a (group of 8 frames, bin) here is a group of 8 rows there.
// Maps are kept as [frames / 8][bin][channel][8 frames]. Anything outside a clip or the mel range counts as zero.
#include "encoder/layout.h"

constant int CHANNELS = 256, MEL = 128;

struct Weights3x3 { float w[9]; };  // [time][frequency]

// The first two convolutions at once, so that the large map between them never reaches memory: 1 channel to 256 with
// stride 2, SiLU, then depthwise with stride 2. mel: [T][128]. y: [T2 / 8][32][256][8].
kernel void encoder_subsample_mel(device const float *mel [[buffer(0)]],
                                  device half *y [[buffer(1)]],
                                  device const Weights3x3 *w0 [[buffer(2)]],
                                  device const float *b0 [[buffer(3)]],
                                  device const Weights3x3 *w1 [[buffer(4)]],
                                  device const float *b1 [[buffer(5)]],
                                  constant int &T [[buffer(6)]],
                                  uint3 at [[threadgroup_position_in_grid]],   // (4 output bins, 32 channels, output frame)
                                  uint lane [[thread_index_in_simdgroup]])
{
    const int f0 = at.x * 4, c = at.y * 32 + lane, t = at.z, T1 = (T - 1) / 2 + 1;
    const Weights3x3 a = w0[c], d = w1[c];
    float out[4] = { b1[c], b1[c], b1[c], b1[c] };
    // row u of the first map, bins 2 * f0 - 1 to 2 * f0 + 7, reads mel rows 2u - 1 to 2u + 1
    _Pragma("unroll") for (int du = 0; du < 3; ++du) {
        const int u = 2 * t + du - 1;
        if (u < 0 || u >= T1) continue;
        float first[9];
        _Pragma("unroll") for (int i = 0; i < 9; ++i) first[i] = b0[c];
        _Pragma("unroll") for (int dt = 0; dt < 3; ++dt) {
            const int row = 2 * u + dt - 1;
            if (row < 0 || row >= T) continue;
            float m[19];
            _Pragma("unroll") for (int i = 0; i < 19; ++i) {
                const int bin = 4 * f0 - 3 + i;
                m[i] = bin >= 0 && bin < MEL ? mel[row * MEL + bin] : 0.0f;
            }
            _Pragma("unroll") for (int i = 0; i < 9; ++i)
                first[i] += a.w[dt * 3] * m[2 * i] + a.w[dt * 3 + 1] * m[2 * i + 1] + a.w[dt * 3 + 2] * m[2 * i + 2];
        }
        _Pragma("unroll") for (int i = 0; i < 9; ++i) {
            const int bin = 2 * f0 - 1 + i;
            first[i] = bin >= 0 && bin < MEL / 2 ? silu(first[i]) : 0.0f;
        }
        _Pragma("unroll") for (int i = 0; i < 4; ++i)
            out[i] += d.w[du * 3] * first[2 * i] + d.w[du * 3 + 1] * first[2 * i + 1] + d.w[du * 3 + 2] * first[2 * i + 2];
    }
    _Pragma("unroll") for (int i = 0; i < 4; ++i)
        y[((size_t(t / 8) * (MEL / 4) + f0 + i) * CHANNELS + c) * 8 + t % 8] = half(out[i]);
}

// The last depthwise convolution, stride 2. x: [T2 / 8][32][256][8]. y: [T3 / 8][16][256][8].
kernel void encoder_subsample(device const half *x [[buffer(0)]],
                              device half *y [[buffer(1)]],
                              device const Weights3x3 *w [[buffer(2)]],
                              device const float *b [[buffer(3)]],
                              constant int &T2 [[buffer(4)]],
                              uint3 at [[threadgroup_position_in_grid]],   // (4 output bins, 32 channels, output frame)
                              uint lane [[thread_index_in_simdgroup]])
{
    constexpr int BINS = MEL / 4;
    const int f0 = at.x * 4, c = at.y * 32 + lane, t = at.z;
    const Weights3x3 d = w[c];
    float out[4] = { b[c], b[c], b[c], b[c] };
    _Pragma("unroll") for (int dt = 0; dt < 3; ++dt) {
        const int row = 2 * t + dt - 1;
        if (row < 0 || row >= T2) continue;
        float m[9];
        _Pragma("unroll") for (int i = 0; i < 9; ++i) {
            const int bin = 2 * f0 - 1 + i;
            m[i] = bin >= 0 && bin < BINS ? float(x[((size_t(row / 8) * BINS + bin) * CHANNELS + c) * 8 + row % 8]) : 0.0f;
        }
        _Pragma("unroll") for (int i = 0; i < 4; ++i)
            out[i] += d.w[dt * 3] * m[2 * i] + d.w[dt * 3 + 1] * m[2 * i + 1] + d.w[dt * 3 + 2] * m[2 * i + 2];
    }
    _Pragma("unroll") for (int i = 0; i < 4; ++i)
        y[((size_t(t / 8) * (BINS / 2) + f0 + i) * CHANNELS + c) * 8 + t % 8] = half(out[i]);
}
