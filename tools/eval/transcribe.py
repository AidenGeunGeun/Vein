"""Transcribes a speech set with the fp32 reference.

    python -m eval.transcribe SET OUT.jsonl [--bundle FOLDER] [--parts encoder|decoder] [--device cpu] [--minutes N]

FOLDER is what convert.quantize wrote, not the model folder that Vein opens.
Writes one line per clip: file, text, tokens (generated), weights. Continues an unfinished OUT if it holds the same
weights. With --minutes it stops after the clip that reaches that time, with exit code 75 if clips are left.
"""

import argparse
import json
import math
import os
import time
from pathlib import Path

from eval.reference import Reference
from eval.speech import read_manifest, read_pcm

PROMPT = 6


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("set", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--bundle", type=Path)
    parser.add_argument("--parts", choices=("all", "encoder", "decoder"), default="all")
    parser.add_argument("--device", choices=("cpu", "mps"), default="mps")
    parser.add_argument("--minutes", type=float, default=math.inf)
    args = parser.parse_args()
    end = time.monotonic() + 60 * args.minutes

    weights = f"{args.parts} {args.bundle.resolve()}" if args.bundle else "original"
    lines = [json.loads(line) for line in args.out.open()] if args.out.exists() else []
    if any(line["weights"] != weights for line in lines):
        parser.error(f"{args.out} holds texts of other weights than {weights}")
    done = {line["file"] for line in lines}
    clips = [clip for clip in read_manifest(args.set) if clip.file not in done]
    if not clips:
        return
    reference = Reference(args.bundle, args.parts, device=args.device)
    with args.out.open("a") as out:
        for clip in clips:
            if time.monotonic() > end:
                raise SystemExit(os.EX_TEMPFAIL)
            transcript = reference.transcribe(read_pcm(args.set / clip.file), clip.language)
            tokens = sum(len(chunk) - PROMPT for chunk in transcript.tokens)
            line = {"file": clip.file, "text": transcript.text, "tokens": tokens, "weights": weights}
            out.write(json.dumps(line, ensure_ascii=False) + "\n")
            out.flush()


if __name__ == "__main__":
    main()
