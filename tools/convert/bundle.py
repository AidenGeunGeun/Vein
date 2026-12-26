"""A bundle: index.json, weights.bin and vocab.json with the weights unpacked, in cohere-metal's layout (MIT).

Vein does not open it. `vein-pack` makes the model folder from it, with the same numbers in the order the kernels read them.
Nothing in Python reads the model folder, although its files have the same names.

Tensor storage, by the `dtype` in the index:
  f32, f16   plain little-endian values
  i8         [rows, columns] int8 and, as `<name>.s`, one f32 scale per row
  q4         [rows, columns] in groups of 32 columns, 16 bytes a group (byte i holds column i in its low half and column
             i + 16 in its high half) and, as `<name>.s`, one f16 (scale, offset) pair per group
"""

import json
import math
from collections.abc import Callable, Iterable
from dataclasses import dataclass, fields, replace
from pathlib import Path
from typing import Self

import torch
from torch import Tensor

GROUP = 32
ALIGN = 256
PAGE = 16384


@dataclass
class Stored:
    """A tensor in the form a file holds it. Every field has the tensor's rows first."""

    def values(self) -> Tensor:
        """What an engine multiplies by, in fp32."""
        raise NotImplementedError

    def each(self, change: Callable[[Tensor], Tensor]) -> Self:
        return replace(self, **{field.name: change(getattr(self, field.name)) for field in fields(self)})

    @classmethod
    def stack(cls, parts: list[Self]) -> Self:
        return cls(*(torch.cat([getattr(part, field.name) for part in parts]) for field in fields(cls)))


@dataclass
class Plain(Stored):
    array: Tensor  # any float

    def values(self) -> Tensor:
        return self.array.float()


@dataclass
class Rows8(Stored):
    codes: Tensor  # i8 [rows, columns]
    scales: Tensor  # f32 [rows]

    def values(self) -> Tensor:
        return self.codes.float() * self.scales[:, None]


@dataclass
class Groups4(Stored):
    packed: Tensor  # u8 [rows, groups, 16]: codes 0 to 15, two in a byte as in the file
    pairs: Tensor  # f16 [rows, groups, 2]: scale, offset

    def values(self) -> Tensor:
        codes = torch.cat([self.packed & 15, self.packed >> 4], -1).float()
        pairs = self.pairs.float()
        return (codes * pairs[..., :1] + pairs[..., 1:]).flatten(1)


def read(folder: Path) -> dict[str, Stored]:
    """Every tensor of a bundle, still on disk: pages are read when they are used."""
    entries = json.loads((folder / "index.json").read_text())["tensors"]
    weights = folder / "weights.bin"
    raw = torch.from_file(str(weights), shared=False, size=weights.stat().st_size, dtype=torch.uint8)

    def tensor(name: str, dtype: torch.dtype, shape: list[int]) -> Tensor:
        start = entries[name]["offset"]
        return raw[start : start + math.prod(shape) * dtype.itemsize].view(dtype).view(shape)

    tensors: dict[str, Stored] = {}
    for name, entry in entries.items():
        if name.endswith(".s"):
            continue
        shape = entry["shape"]
        match entry["dtype"]:
            case "f32":
                tensors[name] = Plain(tensor(name, torch.float32, shape))
            case "f16":
                tensors[name] = Plain(tensor(name, torch.float16, shape))
            case "i8":
                tensors[name] = Rows8(tensor(name, torch.int8, shape), tensor(name + ".s", torch.float32, shape[:1]))
            case "q4":
                rows, groups = shape[0], shape[1] // GROUP
                packed = tensor(name, torch.uint8, [rows, groups, GROUP // 2])
                tensors[name] = Groups4(packed, tensor(name + ".s", torch.float16, [rows, groups, 2]))
            case other:
                raise ValueError(f"{name} has unknown storage {other}")
    return tensors


def write(folder: Path, config: dict, vocabulary: dict, tensors: Iterable[tuple[str, Stored]]) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    entries = {}
    with (folder / "weights.bin").open("wb") as out:

        def put(name: str, tensor: Tensor, dtype: str, shape: tuple[int, ...]) -> None:
            if not tensor.isfinite().all():
                raise ValueError(f"{name} overflows {tensor.dtype}")
            out.write(b"\0" * (-out.tell() % ALIGN))
            entries[name] = {"offset": out.tell(), "shape": list(shape), "dtype": dtype}
            out.write(tensor.contiguous().numpy().tobytes())

        for name, stored in tensors:
            match stored:
                case Plain(array):
                    put(name, array, {torch.float32: "f32", torch.float16: "f16"}[array.dtype], array.shape)
                case Rows8(codes, scales):
                    put(name, codes, "i8", codes.shape)
                    put(name + ".s", scales, "f32", scales.shape)
                case Groups4(packed, pairs):
                    put(name, packed, "q4", (packed.shape[0], packed.shape[1] * GROUP))
                    put(name + ".s", pairs, "f16", pairs.shape)
        out.write(b"\0" * (-out.tell() % PAGE))
    (folder / "index.json").write_text(json.dumps({"config": config, "tensors": entries}, indent=1))
    (folder / "vocab.json").write_text(json.dumps(vocabulary, ensure_ascii=False))
