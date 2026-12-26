"""Inputs, intermediate tensors and tokens from the reference, for checking an engine stage by stage.

    python -m eval.fixtures SPEECH OUT original
    python -m eval.fixtures SPEECH OUT q8q4 --bundle FOLDER

FOLDER is what convert.quantize wrote, not the model folder that Vein opens. The engine's measuring programs look for
`q8q4`.
SPEECH holds fleurs-ko-dev and fleurs-en-dev from eval.speech. The README.md written to OUT
describes what it contains.
"""

import argparse
import json
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import soundfile
import torch

from eval.reference import Reference, checkpoint
from eval.speech import SAMPLE_RATE, read_manifest, read_pcm

DESCRIPTION = """\
# What is in a fixture, and how is it made?

Reference tensors for checking an engine stage by stage: Cohere's transformers code in fp32 on the CPU, one chunk at a
time, greedy, no dither, verbatim mode, language given.

```text
<clip>/audio.wav                     16 kHz mono, 16-bit; sample / 32768 is the PCM
<clip>/clip.json                     language, mode, samples; per chunk: start, samples, frames, rows
<clip>/<weights>.txt                 the transcript, chunks joined
<clip>/chunk<N>/mel.f32              [frames, 128] normalized log-mel, frames = samples / 160 rounded down
<clip>/chunk<N>/<weights>/
    sub.f32                          [rows, 1280] after subsampling, rows = frames / 8 rounded up
    enc0 enc8 enc24 enc45 enc47.f32  [rows, 1280] residual stream after that layer, unnormalized
    encoder.f32                      [rows, 1280] after the final norm: what the decoder reads
    tokens.i32                       [6 + steps] the 6 prompt tokens, the text, the end token 3
    logits.f32                       [steps, 16384] row i is computed from tokens[0 .. 5 + i] and picks tokens[6 + i]
```

- Files are raw little-endian arrays, rows contiguous, without a header or padding frames.
- `<weights>` is `original` (Cohere's checkpoint, for quality) or `q8q4` (the numbers of Vein's
  model, 8-bit in the encoder and 4-bit in the decoder). Compare an engine with the weights it runs: 8-bit alone changes a
  word in `en-35s` and in `ko-long`.
- Clips: `ko-5s`, `en-5s`, `ko-12s`, `en-12s`, `ko-35s` and `en-35s` (exactly 3,500 frames), `ko-pair-10s` with
  `ko-pair-26s` for a batch of unequal lengths, and `ko-long` (three chunks, the last 2 s). The 35 s and long clips are
  FLEURS dev sentences joined with 0.3 s of silence; the rest are single FLEURS recordings.
  `ko-pair-10s` was recorded very quietly (peak 0.02), and hundreds of its channels pass 100 by layer 24.

## Reading a difference

- Check `encoder.f32` and `logits.f32` first. In the residual stream one channel reaches 7,000 while the typical
  channel peaks between 1 and 80, so a relative error over all channels hides a broken layer; compare it per channel.
- cohere-metal's separate PyTorch code gave the same tokens on `ko-5s` and `en-35s`, when both ran the published 8-bit and
  4-bit weights for cohere-metal. The relative difference was at most 1.4e-6 after subsampling and 1.3e-5 in
  `encoder.f32`: what fp32 rounding alone does.
"""
LAYERS = (0, 8, 24, 45, 47)
GAP = np.zeros(SAMPLE_RATE * 3 // 10, dtype=np.float32)


@dataclass
class Clip:
    name: str
    language: str
    pcm: np.ndarray


def joined(folder: Path, first: int, seconds: float) -> np.ndarray:
    """Consecutive clips of a set with 0.3 s of silence between them, cut to a length."""
    parts, length, samples = [], 0, round(seconds * SAMPLE_RATE)
    for clip in read_manifest(folder)[first:]:
        parts += [read_pcm(folder / clip.file), GAP]
        length += len(parts[-2]) + len(GAP)
        if length >= samples:
            return np.concatenate(parts)[:samples]
    raise ValueError(f"{folder} has too little speech")


def ending_in_a_short_chunk(pcm: np.ndarray, reference: Reference) -> np.ndarray:
    """Cuts a recording where Cohere's splitter leaves the shortest last chunk of at least 2 s."""
    split = reference.processor.feature_extractor._split_audio_chunks_energy
    lengths = range(66 * SAMPLE_RATE, len(pcm), SAMPLE_RATE // 10)
    last = {length: len(split(torch.from_numpy(pcm[:length]))[-1]) for length in lengths}
    return pcm[: min((n for n in last if last[n] >= 2 * SAMPLE_RATE), key=last.__getitem__)]


def clips(speech: Path, reference: Reference) -> Iterator[Clip]:
    korean, english, official = speech / "fleurs-ko-dev", speech / "fleurs-en-dev", checkpoint() / "tests/audio"
    yield Clip("ko-5s", "ko", read_pcm(korean / "7431612498883928122.wav"))
    yield Clip("en-5s", "en", read_pcm(english / "15775338268458851412.wav"))
    yield Clip("ko-12s", "ko", read_pcm(korean / "3988998781452247698.wav"))
    yield Clip("en-12s", "en", read_pcm(english / "4528845994420437101.wav"))
    yield Clip("ko-35s", "ko", joined(korean, 0, 35))
    yield Clip("en-35s", "en", joined(english, 0, 35))
    yield Clip("ko-pair-10s", "ko", read_pcm(official / "ko_kr-1679__row_000071.wav"))
    yield Clip("ko-pair-26s", "ko", read_pcm(official / "ko_kr-1670__row_000138.wav"))
    yield Clip("ko-long", "ko", ending_in_a_short_chunk(joined(korean, 5, 80), reference))


def record_encoder(encoder, records: dict[str, torch.Tensor]) -> None:
    def keep(name: str):
        def hook(_module, _inputs, output: torch.Tensor) -> None:
            records[name] = output[0]

        return hook

    encoder.subsampler.register_forward_hook(keep("sub"))
    for layer in LAYERS:
        encoder.layers[layer].register_forward_hook(keep(f"enc{layer}"))
    encoder.out_norm.register_forward_hook(keep("encoder"))


def write(path: Path, value: torch.Tensor) -> None:
    value.cpu().numpy().tofile(path)


@torch.inference_mode()
def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("speech", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("name")
    parser.add_argument("--bundle", type=Path)
    args = parser.parse_args()

    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "README.md").write_text(DESCRIPTION)
    reference = Reference(args.bundle)
    records: dict[str, torch.Tensor] = {}
    record_encoder(reference.model.model.encoder, records)
    for clip in clips(args.speech, reference):
        folder = args.out / clip.name
        chunks, tokens = [], []
        folder.mkdir(parents=True, exist_ok=True)
        soundfile.write(folder / "audio.wav", clip.pcm, SAMPLE_RATE, subtype="PCM_16")
        waves = reference.processor.feature_extractor._split_audio_chunks_energy(torch.from_numpy(clip.pcm))
        for i, inputs in enumerate(reference.chunks(clip.pcm, clip.language, "verbatim")):
            out = reference.model.generate(**inputs, do_sample=False, output_logits=True, return_dict_in_generate=True)
            tensors = folder / f"chunk{i}" / args.name
            tensors.mkdir(parents=True, exist_ok=True)
            write(tensors.parent / "mel.f32", inputs["input_features"][0])
            write(tensors / "tokens.i32", out.sequences[0].int())
            write(tensors / "logits.f32", torch.cat(out.logits))
            for name, value in records.items():
                write(tensors / f"{name}.f32", value)
            tokens.append(out.sequences[0].tolist())
            start = sum(len(wave) for wave in waves[:i])
            chunks.append(
                {
                    "start": start,
                    "samples": len(waves[i]),
                    "frames": inputs["input_features"].shape[1],
                    "rows": len(records["encoder"]),
                }
            )
        (folder / f"{args.name}.txt").write_text(reference.text(tokens) + "\n")
        about = {"language": clip.language, "mode": "verbatim", "samples": len(clip.pcm), "chunks": chunks}
        (folder / "clip.json").write_text(json.dumps(about, indent=1) + "\n")
        print(clip.name, about, [len(t) for t in tokens], reference.text(tokens), flush=True)


if __name__ == "__main__":
    main()
