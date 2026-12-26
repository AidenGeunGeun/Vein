"""Checks the reference against the transcripts Cohere published for its 28 test clips, in both modes, with its dither.

python -m eval.official
"""

import json

from eval.reference import Reference, checkpoint
from eval.speech import read_pcm


def main() -> None:
    folder = checkpoint() / "tests"
    published = json.loads((folder / "samples.json").read_text())
    reference = Reference(dither=published["decoding"]["dither"])
    same = {"verbatim": 0, "clean": 0}
    for sample in published["samples"]:
        pcm = read_pcm(folder / sample["audio"])
        for mode, expected in sample["outputs"].items():
            text = reference.transcribe(pcm, sample["language"], mode).text
            same[mode] += text == expected["transcript"]
            if text != expected["transcript"]:
                print(f"{sample['sample_id']} {mode}\n  published {expected['transcript']}\n  ours      {text}")
    print(f"identical, of {len(published['samples'])}: {same}")


if __name__ == "__main__":
    main()
