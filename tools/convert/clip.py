"""Makes the clip on which Vein checks its text and finds its fastest setting: clip.flac, and clip.json with what is said in
each part. Both belong into the model's folder.

    python -m convert.clip SPEECH FOLDER

SPEECH holds fleurs-ko-dev and fleurs-en-dev from eval.speech (CC BY 4.0). Every part is a few sentences in Korean or English,
no sentence comes twice, and the engine's cuts fall between the parts. The sentences are the ones read fastest, because
people who talk say more in 35 s than people who read aloud.
"""

import argparse
import json
import math
import random
import re
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import soundfile

from eval.metrics import letters
from eval.speech import SAMPLE_RATE, read_manifest, read_pcm

PARTS = 17  # whole ones, in turns Korean and English
# What can be written in one way only: no digits, no names in brackets.
PLAIN = {"ko": r"[가-힣 .,?!]+", "en": r"[A-Za-z ,.?!'-]+"}
TENTH = SAMPLE_RATE // 10
# The engine starts the next part at the first silent tenth of a second from 31 s on, before 33 s.
EARLIEST, LATEST = 310 * TENTH, 329 * TENTH


@dataclass
class Sentence:
    text: str
    pcm: np.ndarray


def fastest(folder: Path, language: str, count: int) -> list[Sentence]:
    """The sentences with the most letters in a second, each from its fastest reader."""
    clips = [clip for clip in read_manifest(folder) if clip.reference and re.fullmatch(PLAIN[language], clip.reference)]
    clips.sort(key=lambda clip: len(letters(clip.reference or "")) / clip.seconds, reverse=True)
    first = {clip.reference: clip for clip in reversed(clips)}
    chosen = [clip for clip in clips if first[clip.reference] is clip][:count]
    return [Sentence(clip.reference or "", read_pcm(folder / clip.file)) for clip in chosen]


def part(sentences: list[Sentence], latest: int) -> list[Sentence]:
    """Takes the next sentences as long as they end before `latest`."""
    taken, end = [], TENTH
    while sentences and end + len(sentences[-1].pcm) <= latest:
        taken.append(sentences.pop())
        end += len(taken[-1].pcm)
    return taken


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("speech", type=Path)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    left = {language: fastest(args.speech / f"fleurs-{language}-dev", language, 36) for language in PLAIN}
    for sentences in left.values():
        random.Random(0).shuffle(sentences)

    pieces, texts = [], []
    for i in range(PARTS + 1):
        taken = part(left["en" if i % 2 else "ko"], LATEST if i < PARTS else 150 * TENTH)
        sound = np.concatenate([np.zeros(TENTH, np.float32), *(sentence.pcm for sentence in taken)])
        end = max(EARLIEST, math.ceil(len(sound) / TENTH) * TENTH) if i < PARTS else len(sound)
        pieces.append(np.pad(sound, (0, end - len(sound))))
        texts.append(" ".join(sentence.text for sentence in taken))
    pcm = np.concatenate(pieces)
    if any(not piece[at : at + TENTH].any() for piece in pieces for at in range(EARLIEST, len(piece), TENTH)):
        raise SystemExit("a cut falls into a part")
    soundfile.write(args.folder / "clip.flac", pcm, SAMPLE_RATE, subtype="PCM_16")
    (args.folder / "clip.json").write_text(json.dumps(texts, ensure_ascii=False, indent=1) + "\n")


if __name__ == "__main__":
    main()
