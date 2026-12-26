"""Reference transcripts in fp32: Cohere's transformers code, batch one, greedy, no dither.

Two sets of weights go through that one implementation:
  original   Cohere's checkpoint: what the model says, the measure of quality
  a bundle   what convert.quantize writes: what Vein must say with the model folder made from it

The encoder's matrices, 14 of every 15 weights, stay in memory as their file stores them, and each becomes fp32 only
while it multiplies. That is the same arithmetic as a model expanded to 8.6 GB.
"""

from dataclasses import dataclass
from pathlib import Path

import numpy as np
import torch
from huggingface_hub import snapshot_download
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

from convert.bundle import read
from convert.layout import DECODER, ENCODER, Held, hold, into_model
from eval.speech import SAMPLE_RATE

MODEL = "CohereLabs/cohere-transcribe-2.0"
REVISION = "e7a14c47621a0b2f905fe22e42f601ac0e218201"


def checkpoint() -> Path:
    return Path(snapshot_download(MODEL, revision=REVISION, local_files_only=True))


@dataclass
class Transcript:
    text: str
    tokens: list[list[int]]  # per chunk: prompt, text, end token


class Reference:
    """`parts` is "all", or "encoder" or "decoder" to leave the other half at Cohere's weights."""

    def __init__(self, bundle: Path | None = None, parts: str = "all", device: str = "cpu", dither: float = 0.0):
        source = checkpoint()
        self.processor = AutoProcessor.from_pretrained(source)
        self.processor.feature_extractor.dither = dither
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(source, dtype=torch.bfloat16).eval()
        hold(self.model.model.encoder.layers)
        if bundle is not None:
            halves = {"all": ENCODER + DECODER, "encoder": ENCODER, "decoder": DECODER}[parts]
            into_model(self.model, {name: stored for name, stored in read(bundle).items() if name.startswith(halves)})
        for module in self.model.modules():
            if isinstance(module, Held):
                module.stored = module.stored.each(lambda tensor: tensor.to(device))
        self.model.to(device, torch.float32)

    def chunks(self, pcm: np.ndarray, language: str | None, mode: str) -> list[dict]:
        """The model's inputs for each chunk of at most 35 s, without padding."""
        batch = self.processor.apply_transcription_request(
            pcm, language=language, transcript_mode=mode, processor_kwargs={"sampling_rate": SAMPLE_RATE}
        ).to(self.model.device)
        rows = []
        for row in range(len(batch["audio_chunk_index"])):
            frames = int(batch["attention_mask"][row].sum())
            rows.append(
                {
                    "input_features": batch["input_features"][row : row + 1, :frames],
                    "attention_mask": batch["attention_mask"][row : row + 1, :frames],
                    "decoder_input_ids": batch["decoder_input_ids"][row : row + 1],
                }
            )
        return rows

    def text(self, tokens: list[list[int]]) -> str:
        """The transcript of a recording from the tokens of its chunks, joined as Cohere joins them."""
        index = [(0, chunk) for chunk in range(len(tokens))]
        return self.processor.decode(tokens, skip_special_tokens=True, audio_chunk_index=index)[0]

    @torch.inference_mode()
    def transcribe(self, pcm: np.ndarray, language: str | None, mode: str = "verbatim") -> Transcript:
        tokens = [
            self.model.generate(**chunk, do_sample=False)[0].tolist() for chunk in self.chunks(pcm, language, mode)
        ]
        if self.model.device.type == "mps":
            torch.mps.empty_cache()  # it otherwise keeps buffers for every clip length it has seen
        return Transcript(self.text(tokens), tokens)
