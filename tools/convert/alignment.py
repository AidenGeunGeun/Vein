"""Writes the part of Cohere's model that knows when each word is said: alignment.bin and alignment.json.

    python -m convert.alignment FOLDER

Both belong into the model's folder. alignment.bin holds the matrix of the head as Cohere stores it, in bf16: a row of 1280 for each
label, then the biases of the labels. It reads the residual stream after the encoder's ninth layer. alignment.json tells how a word
is written in labels, which have nothing to do with the decoder's tokens: `letters` has the labels of one letter, and `merges`, the
best first, two labels each and the one that they become. A letter without a label is written as its bytes, labels 1 to 256, and the
last label is the blank.
"""

import argparse
import json
from pathlib import Path

import torch
from safetensors import safe_open

from eval.reference import checkpoint

HEAD = "aux_ctc.heads.8.net.1"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder", type=Path)
    folder = parser.parse_args().folder
    source = checkpoint()
    with safe_open(source / "model.safetensors", "pt") as weights:
        matrix, bias = (weights.get_tensor(f"{HEAD}.{kind}") for kind in ("weight", "bias"))
    head = torch.cat([matrix.flatten(), bias])
    if head.dtype != torch.bfloat16:
        raise SystemExit(f"{HEAD} is {head.dtype}, not bf16")
    (folder / "alignment.bin").write_bytes(head.view(torch.int16).numpy().tobytes())

    model = json.loads((source / "alignment_tokenizer/tokenizer.json").read_text())["model"]
    numbers = model["vocab"]
    letters = {piece: number for piece, number in numbers.items() if len(piece) == 1}
    merges = [number for a, b in model["merges"] for number in (numbers[a], numbers[b], numbers[a + b])]
    text = json.dumps({"letters": letters, "merges": merges}, ensure_ascii=False, separators=(",", ":"))
    (folder / "alignment.json").write_text(text + "\n")


if __name__ == "__main__":
    main()
