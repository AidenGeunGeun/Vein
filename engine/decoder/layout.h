// The decoder's shapes and shared state.
//
// A pass feeds a list of rows through the model, each row one token of one slot. A slot holds one clip being decoded.
// Fast maths is on, so no kernel here makes or compares an infinity: maxima start from a finite number and padding is
// left out of the loops instead of being masked.
#pragma once
#include "block.h"

constant int WIDTH = 1024, HEADS = 8, KEY_HEADS = 4, HEAD = 128, VOCABULARY = 16384;
constant int PLACES = 512;  // tokens a slot holds, prompt included
constant int FRAMES = 440;  // encoder rows a slot holds
constant float EPSILON = 2.44140625e-10f;

struct Slot {
    int place;   // of the last token fed in
    int done;    // 0 while decoding, then the round in which the text ended
    int frames;  // encoder rows to attend to
    float sure;  // sum of the log probabilities of the tokens picked
};

struct Row {
    int slot;
    int back;  // how many places before the slot's last token
};

// Blocks of 8 outputs that are read together in the weights for eight rows (pack.metal).
constant int BLOCKS = 4;

// Rows lie one after the other when a pass has one, and interleaved in tiles of eight otherwise: [tile][value][8 rows].
constant int TILE [[function_constant(10)]];
inline int element(int row, int values, int i) { return TILE == 1 ? row * values + i : (row / 8 * values + i) * 8 + row % 8; }
// The RMSNorm that opens each part of a layer needs the squares of the residual stream, which its writer sums over
// neighbouring channels: so many, by the size of the tile.
constant int SQUARES = TILE == 1 ? 2 : 32;

inline half4 load4(device const half *x, int row, int values, int i)
{
    if (TILE == 1) return *(device const half4 *)(x + row * values + i);
    return half4(x[element(row, values, i)], x[element(row, values, i + 1)], x[element(row, values, i + 2)], x[element(row, values, i + 3)]);
}
inline void store4(device half *x, int row, int values, int i, half4 v)
{
    if (TILE == 1) *(device half4 *)(x + row * values + i) = v;
    else _Pragma("unroll") for (int u = 0; u < 4; ++u) x[element(row, values, i + u)] = v[u];
}
