"""The encoder as a Core ML program shaped for the Neural Engine: channels first, `[1, channels, 1, rows]`, fp16.

Two rules come from ane-dictate's measurements on an M4 (Apache 2.0, docs/ane-hardware.md): a convolution with int8
weights overflows once an input reaches 4096, so the gated product is taken 16 times smaller; and a norm must square
values that are already small.
"""

from collections.abc import Mapping, Sequence
from typing import Any

import numpy as np
from coremltools.converters.mil import Builder

from checkpoint import Checkpoint

# coremltools registers the operations at run time, out of a type checker's sight.
mb: Any = Builder

WIDTH, HEADS, HEAD, KERNEL = 1280, 8, 160, 9
MEL_BINS, SUBSAMPLING = 128, 8
GATED_GAIN = 16.0
# Queries and keys stay below 1.3; this large, their squares neither overflow nor vanish.
HEAD_GAIN = 16.0

# The blocks of a layer in order: the norm each applies to the residual, and the matrix after it, which takes int8 inputs.
# A norm's output can have its channels rescaled for free. The inputs of a feed-forward's last matrix cannot stay below
# int8's limit: one channel reaches 1,000 times the typical one, and a fifth of the encoder's frames was lost even with every
# channel scaled apart.
BLOCKS = {
    "ff1": ("norm_feed_forward1.weight", "feed_forward1.gate_proj"),
    "attention": ("norm_self_att.weight", "self_attn.qkv_proj"),
    "convolution": ("norm_conv.weight", "conv.pointwise_conv1"),
    "ff2": ("norm_feed_forward2.weight", "feed_forward2.gate_proj"),
}


def fp16(x: np.ndarray | float) -> np.ndarray:
    y = np.asarray(x, np.float32).astype(np.float16)
    assert np.isfinite(y).all(), "a constant does not fit fp16"
    return y


def int8(weight: np.ndarray):
    """A matrix as a program constant, with a scale for each row."""
    scale = fp16(np.abs(weight).max(axis=1, keepdims=True) / 127)
    data = np.clip(np.rint(weight / scale), -127, 127).astype(np.int8)
    return mb.constexpr_blockwise_shift_scale(data=data[:, :, None, None], scale=scale[:, :, None, None])


class Graph:
    """Emits operations for a window of `rows` encoder frames, inside an `mb.program`. `peaks` holds, per matrix, the largest
    magnitude each input channel reached on real speech."""

    def __init__(self, checkpoint: Checkpoint, peaks: Mapping[str, np.ndarray], rows: int, int8_inputs: bool):
        self.checkpoint, self.peaks, self.rows, self.int8_inputs = checkpoint, peaks, rows, int8_inputs
        turns = np.arange(rows)[:, None] / 10000.0 ** (np.arange(0, HEAD, 2) / HEAD)
        self.cos, self.sin = np.cos(turns).T, np.sin(turns).T

    def end(self, valid_m):
        """Where the clip ends, in mel frames from the middle of the window: fp16 holds whole numbers up to 2,048 only."""
        return mb.cast(x=mb.sub(x=valid_m, y=np.int32(self.rows * SUBSAMPLING // 2)), dtype="fp16")

    def heard(self, end, step: int = SUBSAMPLING):
        """1 for rows of `step` mel frames that start before the clip's end, 0 for the rest. By arithmetic, because the
        Neural Engine has no comparison: Core ML would run it on the CPU, and with it all that lies between two of them."""
        starts = np.arange(0, self.rows * SUBSAMPLING, step) - self.rows * SUBSAMPLING // 2
        return mb.clip(x=mb.sub(x=end, y=fp16(starts)[None, None, None, :]), alpha=np.float16(0), beta=np.float16(1))

    def balance(self, layer: int, block: str) -> tuple[np.ndarray, float]:
        """For the inputs of a block's first matrix: a factor for each channel that brings outliers closer to the rest, as in
        SmoothQuant, and the int8 step after it. Three quarters of the way lost fewer frames than half or all of it."""
        peaks = self.peaks[f"{layer}.{BLOCKS[block][1]}"]
        factors = (peaks.max() / np.maximum(peaks, peaks.max() / 4096)) ** 0.75
        return factors, float((peaks * factors).max() / 127)

    def matrix(self, x, weight: np.ndarray, bias: np.ndarray | None):
        """`weight @ x + bias` as a 1x1 convolution."""
        kernel = int8(weight.reshape(len(weight), -1))
        return mb.conv(x=x, weight=kernel) if bias is None else mb.conv(x=x, weight=kernel, bias=fp16(bias))

    def first(self, x, layer: int, block: str, weights: Sequence[np.ndarray], bias: np.ndarray | None = None):
        """The matrices a block begins with, as one, on its normalized input."""
        factors, step = self.balance(layer, block)
        if self.int8_inputs:
            x = mb.dequantize(input=mb.quantize(input=x, scale=fp16(step), output_dtype="int8"), scale=fp16(step))
        return self.matrix(x, np.concatenate(weights).reshape(-1, WIDTH) / factors, bias)

    def norm(self, x, weight: np.ndarray):
        """RMS norm. With the row's peak scaled to 4, the sum of squares stays under 32,768 and the
        mean over 0.012."""
        peak = mb.maximum(x=mb.reduce_max(x=mb.abs(x=x), axes=[1], keep_dims=True), y=np.float16(2**-10))
        small = mb.mul(x=x, y=mb.real_div(x=np.float16(4), y=peak))
        mean = mb.reduce_mean(x=mb.mul(x=small, y=small), axes=[1], keep_dims=True)
        size = mb.sqrt(x=mb.maximum(x=mean, y=np.float16(2**-10)))
        return mb.mul(x=mb.real_div(x=small, y=size), y=fp16(weight)[None, :, None, None])

    def feed_forward(self, x, layer: int, block: str):
        def of(field: str) -> np.ndarray:
            return self.checkpoint.layer(layer, f"feed_forward{block[-1]}.{field}")

        weights = [of("gate_proj.weight"), of("up_proj.weight") / GATED_GAIN]
        bias = np.concatenate([of("gate_proj.bias"), of("up_proj.bias") / GATED_GAIN])
        gate, up = mb.split(x=self.first(x, layer, block, weights, bias), num_splits=2, axis=1)
        gated = mb.mul(x=mb.silu(x=gate), y=up)
        return self.matrix(gated, of("down_proj.weight") * (0.5 * GATED_GAIN), of("down_proj.bias") * 0.5)

    def turned(self, x, weight: np.ndarray):
        """One head's queries or keys after their RMS norm, turned by their position. A layer has 16 of these, so each
        operation counts: the norm's weight is part of the cosines and sines, and `HEAD_GAIN` of the matrix before it."""
        x = mb.real_div(x=x, y=mb.reduce_l2_norm(x=x, axes=[1], keep_dims=True))
        first, second = np.split(weight * np.sqrt(HEAD), 2)
        a, b = mb.split(x=x, num_splits=2, axis=1)

        def times(half, weight: np.ndarray, turn: np.ndarray):
            return mb.mul(x=half, y=fp16(weight[:, None] * turn)[None, :, None])

        return mb.concat(
            values=[
                mb.sub(x=times(a, first, self.cos), y=times(b, second, self.sin)),
                mb.add(x=times(b, second, self.cos), y=times(a, first, self.sin)),
            ],
            axis=1,
        )

    def attention(self, x, layer: int, heard):
        def of(field: str) -> np.ndarray:
            return self.checkpoint.layer(layer, f"self_attn.{field}")

        weights = [of("linear_q.weight") * HEAD_GAIN, of("linear_k.weight") * HEAD_GAIN, of("linear_v.weight")]
        parts = mb.split(x=self.first(x, layer, "attention", weights), num_splits=3 * HEADS, axis=1)
        # Not a `select` of two numbers: from the second layer on, the Neural Engine of macOS 27.4 gets that wrong.
        key_mask = mb.mul(
            x=mb.sub(x=mb.reshape(x=heard, shape=[1, self.rows, 1, 1]), y=np.float16(1)), y=np.float16(1e4)
        )
        mixed = []
        for q, k, v in zip(parts[:HEADS], parts[HEADS : 2 * HEADS], parts[2 * HEADS :], strict=True):
            q = self.turned(q, of("q_norm.weight") / np.sqrt(HEAD))
            k = mb.transpose(x=self.turned(k, of("k_norm.weight")), perm=[0, 3, 2, 1])
            scores = mb.add(x=mb.einsum(values=(k, q), equation="nkhc,nchq->nkhq"), y=key_mask)
            mixed.append(mb.einsum(values=(v, mb.softmax(x=scores, axis=1)), equation="nchk,nkhq->nchq"))
        return self.matrix(mb.concat(values=mixed, axis=1), of("linear_out.weight"), of("linear_out.bias"))

    def convolution(self, x, layer: int, heard):
        def of(field: str) -> np.ndarray:
            return self.checkpoint.layer(layer, f"conv.{field}")

        joined = self.first(x, layer, "convolution", [of("pointwise_conv1.weight")], of("pointwise_conv1.bias"))
        value, gate = mb.split(x=joined, num_splits=2, axis=1)
        x = mb.mul(x=mb.mul(x=value, y=mb.sigmoid(x=gate)), y=heard)
        kernel, shift = self.checkpoint.depthwise(layer)
        x = mb.conv(
            x=x,
            weight=fp16(kernel)[:, :, None, :],
            bias=fp16(shift),
            groups=WIDTH,
            pad_type="custom",
            pad=[0, 0, KERNEL // 2, KERNEL // 2],
        )
        return self.matrix(mb.silu(x=x), of("pointwise_conv2.weight"), of("pointwise_conv2.bias"))

    def step(self, x, layer: int, block: str, heard):
        """What a block adds to the residual, from the residual."""
        x = self.norm(x, self.checkpoint.layer(layer, BLOCKS[block][0]) * self.balance(layer, block)[0])
        if block == "attention":
            return self.attention(x, layer, heard)
        if block == "convolution":
            return self.convolution(x, layer, heard)
        return self.feed_forward(x, layer, block)

    def layers(self, x, first: int, last: int, heard):
        for layer in range(first, last):
            for block in BLOCKS:
                x = mb.add(x=x, y=self.step(x, layer, block, heard))
        return x

    def stem(self, mel, end):
        """8x subsampling. The axes are `[1, channels, mel bins, frames]`; the checkpoint's filters have them swapped."""

        def convolve(x, name: str, stride: int, groups: int = 1):
            weight = self.checkpoint.stem(f"{name}.weight").transpose(0, 1, 3, 2)
            return mb.conv(
                x=x,
                weight=fp16(weight),
                bias=fp16(self.checkpoint.stem(f"{name}.bias")),
                strides=[stride] * 2,
                groups=groups,
                pad_type="custom",
                pad=[weight.shape[-1] // 2] * 4,
            )

        def silu(x, step: int):
            """With the clip's end marked between the two products. Otherwise the Neural Engine makes its own `silu` of them,
            which is 3% off on the small numbers here and lost twice as many of the encoder's frames."""
            return mb.mul(x=x, y=mb.mul(x=mb.sigmoid(x=x), y=self.heard(end, step)))

        x = mb.cast(x=mb.expand_dims(x=mb.transpose(x=mel, perm=[0, 2, 1]), axes=[1]), dtype="fp16")
        x = silu(convolve(mb.mul(x=x, y=self.heard(end, 1)), "conv.0", 2), 2)
        for depthwise, pointwise, step in (("conv.2", "conv.3", 4), ("conv.5", "conv.6", 8)):
            x = silu(convolve(convolve(x, depthwise, 2, groups=256), pointwise, 1), step)
        x = mb.reshape(x=x, shape=[1, -1, 1, self.rows])
        return self.matrix(x, self.checkpoint.stem("out.weight"), self.checkpoint.stem("out.bias"))
