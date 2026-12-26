"""Makes a bundle from Cohere's weights.

    python -m convert.quantize OUT

The encoder's matrices become 8-bit rows and the decoder's 4-bit groups. `vein-pack OUT FOLDER` makes the model
folder from it, which Vein opens.
"""

import argparse
import re
from collections.abc import Iterator
from pathlib import Path

import numpy as np
import torch
from torch import Tensor

from convert.bundle import GROUP, Groups4, Plain, Rows8, Stored, write
from convert.layout import from_model
from eval.reference import MODEL, REVISION, Reference

ENCODER_MATRIX = re.compile(r"enc\.\d+\.(ff[12]\.(gu|down)|attn\.(qkv|o)|conv\.pw[12])\.w")
DECODER_MATRIX = re.compile(r"dec\.(\d+\.(self\.(qkv|o)|cross\.(q|o)|mlp\.(gu|down))|head)\.w")
IN_FP16 = re.compile(r"sub\.(pw[12]|out)\.w|dec\.embed|dec\.\d+\.cross\.kv\.w")
LANGUAGES = ("ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh")
SMALLEST = 2.0**-24  # above zero in fp16: the scale of a group whose weights are all the same


def rows8(weight: Tensor) -> Rows8:
    scale = weight.abs().amax(1) / 127
    return Rows8(torch.round(weight / scale[:, None]).clamp(-127, 127).to(torch.int8), scale)


def groups4(weight: Tensor) -> Groups4:
    groups = weight.unflatten(1, (-1, GROUP))
    lowest, highest = groups.amin(-1), groups.amax(-1)
    pairs = torch.stack([((highest - lowest) / 15).half().clamp(SMALLEST), lowest.half()], -1)
    scale, offset = pairs.float()[..., None].unbind(-2)
    low, high = torch.round((groups - offset) / scale).clamp(0, 15).to(torch.uint8).chunk(2, -1)
    return Groups4(low | high << 4, pairs)


def stored(name: str, weight: Tensor) -> Stored:
    if ENCODER_MATRIX.fullmatch(name):
        return rows8(weight)
    if DECODER_MATRIX.fullmatch(name):
        return groups4(weight)
    return Plain(weight.half() if IN_FP16.fullmatch(name) else weight)


def describe(reference: Reference) -> dict:
    """The `config` of index.json: what an engine needs beside the weights."""
    config, features = reference.model.config, reference.processor.feature_extractor
    encoder, decoder = config.encoder_config, config.decoder_config
    return {
        "model": MODEL,
        "revision": REVISION,
        "mel": {
            "n_fft": features.n_fft,
            "hop": features.hop_length,
            "win": features.win_length,
            "bins": features.feature_size,
            "preemphasis": features.preemphasis,
            "log_guard": 2.0**-24,
            "norm_eps": 1e-5,
            "max_clip_s": features.max_audio_clip_s,
            "overlap_s": features.overlap_chunk_second,
            "min_energy_window": features.min_energy_window_samples,
        },
        "encoder": {
            "layers": encoder.num_hidden_layers,
            "dim": encoder.hidden_size,
            "heads": encoder.num_attention_heads,
            "ffn": encoder.intermediate_size,
            "conv_kernel": encoder.conv_kernel_size,
            "eps": encoder.rms_norm_eps,
            "rope_theta": encoder.rope_parameters["rope_theta"],
        },
        "decoder": {
            "layers": decoder.num_hidden_layers,
            "dim": decoder.hidden_size,
            "heads": decoder.num_attention_heads,
            "kv_heads": decoder.num_key_value_heads,
            "head_dim": decoder.head_dim,
            "ffn": decoder.intermediate_size,
            "vocab": decoder.vocab_size,
            "eps": decoder.rms_norm_eps,
            "rope_theta": decoder.rope_parameters["rope_theta"],
            "max_positions": decoder.max_position_embeddings,
        },
        "eos": config.eos_token_id,
        "max_length": reference.model.generation_config.max_length,
        "prompts": {
            language: {mode: prompt(reference, language, mode) for mode in ("verbatim", "clean")}
            for language in (*LANGUAGES, "auto")
        },
    }


def prompt(reference: Reference, language: str, mode: str) -> list[int]:
    silence = np.zeros(16000, np.float32)
    chunk = reference.chunks(silence, None if language == "auto" else language, mode)[0]
    return chunk["decoder_input_ids"][0].tolist()


def vocabulary(reference: Reference) -> dict:
    tokenizer = reference.processor.tokenizer
    pieces = tokenizer.convert_ids_to_tokens(list(range(reference.model.config.vocab_size)))
    return {"pieces": pieces, "special": sorted({*tokenizer.all_special_ids, *tokenizer.added_tokens_decoder})}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    reference = Reference()

    def tensors() -> Iterator[tuple[str, Stored]]:
        features = reference.processor.feature_extractor
        yield "mel.filters", Plain(features.mel_filters)
        yield "mel.window", Plain(torch.hann_window(features.win_length, periodic=False))
        for name, weight in from_model(reference.model):
            yield name, stored(name, weight.values())

    write(args.out, describe(reference), vocabulary(reference), tensors())


if __name__ == "__main__":
    main()
