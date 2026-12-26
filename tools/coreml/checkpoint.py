"""The encoder's weights from Cohere's checkpoint, as fp32 arrays named the way the graph uses them."""

import json
import struct
from pathlib import Path

import numpy as np

BATCH_NORM_EPS = 1e-5


class SafeTensors:
    def __init__(self, path: Path):
        with path.open("rb") as f:
            (size,) = struct.unpack("<Q", f.read(8))
            self.index = json.loads(f.read(size))
        self.bytes = np.memmap(path, np.uint8, "r", offset=8 + size)

    def __getitem__(self, name: str) -> np.ndarray:
        entry = self.index[name]
        raw = self.bytes[slice(*entry["data_offsets"])]
        if entry["dtype"] == "BF16":
            wide = raw.view("<u2").astype(np.uint32) << 16
            return wide.view(np.float32).reshape(entry["shape"])
        assert entry["dtype"] == "F32", entry["dtype"]
        return raw.view("<f4").reshape(entry["shape"])


class Checkpoint:
    def __init__(self, folder: Path):
        self.weights = SafeTensors(folder / "model.safetensors")

    def stem(self, name: str) -> np.ndarray:
        return self.weights[f"encoder.pre_encode.{name}"]

    def layer(self, index: int, name: str) -> np.ndarray:
        return self.weights[f"encoder.layers.{index}.{name}"]

    def depthwise(self, index: int) -> tuple[np.ndarray, np.ndarray]:
        """The convolution module's depthwise filter with the batch norm after it folded in."""

        def norm(name: str) -> np.ndarray:
            return self.layer(index, f"conv.batch_norm.{name}")

        gain = norm("weight") / np.sqrt(norm("running_var") + BATCH_NORM_EPS)
        weight = self.layer(index, "conv.depthwise_conv.weight") * gain[:, None, None]
        bias = (self.layer(index, "conv.depthwise_conv.bias") - norm("running_mean")) * gain + norm("bias")
        return weight, bias
