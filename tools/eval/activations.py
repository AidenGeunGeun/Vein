"""The largest absolute input of every encoder matrix, channel by channel, over speech sets.

    python -m eval.activations OUT.npz SET ...

OUT holds one [channels] array per matrix, such as 45.feed_forward2.down_proj; self_attn.qkv_proj stands for all three.
"""

import argparse
from pathlib import Path

import numpy as np
import torch
from torch import Tensor, nn

from convert.layout import places
from eval.reference import Reference
from eval.speech import read_manifest, read_pcm


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out", type=Path)
    parser.add_argument("sets", type=Path, nargs="+")
    args = parser.parse_args()
    model = (reference := Reference(device="mps")).model
    peaks: dict[str, Tensor] = {}

    def watch(name: str, source: str) -> None:
        def hook(module: nn.Module, inputs: tuple) -> None:
            channels = 1 if isinstance(module, nn.Conv1d) else -1
            peak = inputs[0].abs().movedim(channels, -1).flatten(0, -2).amax(0)
            peaks[name] = torch.maximum(peaks[name], peak) if name in peaks else peak

        model.get_submodule(source).register_forward_pre_hook(hook)

    for name, sources in places(model).items():
        if name.startswith("enc.") and name.endswith(".w"):
            source = sources[0].removesuffix(".weight")
            watch(source.removeprefix("model.encoder.layers.").replace(".q_proj", ".qkv_proj"), source)
    with torch.inference_mode():
        for folder in args.sets:
            for clip in read_manifest(folder):
                for chunk in reference.chunks(read_pcm(folder / clip.file), clip.language, "verbatim"):
                    model.model.encoder(chunk["input_features"], chunk["attention_mask"])
    np.savez(args.out, allow_pickle=False, **{name: peak.cpu().numpy() for name, peak in peaks.items()})


if __name__ == "__main__":
    main()
