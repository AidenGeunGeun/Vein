"""Scores transcripts of a speech set, from any engine, against what was said and against a reference engine.

    python -m eval.score SET REFERENCE.jsonl [OTHER.jsonl ...] [--changes CHANGES.tsv]

Each JSON line needs `file` (a path; its name identifies the clip) and `text`. For every engine: its error rates; for
the others also the share of clips whose text equals the reference's exactly, and the paired difference in each rate
with a 95% bootstrap interval. Clips with the same sentence are resampled together, because their errors are related.

CHANGES.tsv lists every place where the words differ from the reference's text by more than case, spaces and punctuation.
`term` marks English and loanwords, and `truth` says whether the change moves the text away from what was said (lost),
towards it (gained), or neither (unclear).
"""

import argparse
import csv
import json
import re
from collections import Counter
from dataclasses import astuple, dataclass, fields
from itertools import groupby
from pathlib import Path

import numpy as np
from rapidfuzz.distance import Levenshtein

from eval.metrics import cer, letters, metrics
from eval.speech import Clip, read_manifest

RESAMPLES = 10_000


@dataclass
class Change:
    engine: str
    file: str
    term: bool
    truth: str
    before: str
    after: str


def read_texts(path: Path, clips: list[Clip]) -> list[str]:
    texts = {}
    for line in path.read_text().splitlines():
        entry = json.loads(line)
        texts[Path(entry["file"]).name] = entry["text"].strip()
    missing = [clip.file for clip in clips if clip.file not in texts]
    if missing:
        raise SystemExit(f"{path}: no transcript for {len(missing)} of {len(clips)} clips, first {missing[0]}")
    return [texts[clip.file] for clip in clips]


def measure(clips: list[Clip], texts: list[str]) -> dict[str, np.ndarray]:
    """Per metric, [clips, 2]: errors and size."""
    scores: dict[str, list] = {}
    for clip, text in zip(clips, texts, strict=True):
        for name, metric in metrics(clip).items():
            scores.setdefault(name, []).append(metric(text))
    return {name: np.array(values, dtype=float) for name, values in scores.items()}


def interval(difference: np.ndarray, sizes: np.ndarray, sentences: list[str]) -> tuple[float, float]:
    _, groups = np.unique(sentences, return_inverse=True)
    errors, size = np.bincount(groups, difference), np.bincount(groups, sizes)
    draws = np.random.default_rng(0).integers(len(size), size=(RESAMPLES, len(size)))
    low, high = np.percentile(100 * errors[draws].sum(1) / size[draws].sum(1), [2.5, 97.5])
    return low, high


def changes(engine: str, clip: Clip, before: str, after: str) -> list[Change]:
    old, new = before.split(), after.split()
    loanwords = [hangul for hangul, _ in clip.mixed.loanwords] if clip.mixed else []
    found = []
    edits = Levenshtein.opcodes([letters(word) for word in old], [letters(word) for word in new])
    for same, group in groupby(edits, key=lambda edit: edit.tag == "equal"):
        first, *_, last = [*group] * 2
        was = " ".join(old[first.src_start : last.src_end])
        now = " ".join(new[first.dest_start : last.dest_end])
        if same or letters(was) == letters(now):
            continue
        verdict = "unclear"
        if clip.reference is not None:
            changed = " ".join([*old[: first.src_start], now, *old[last.src_end :]])
            nearer = cer(clip.reference, before)[0] - cer(clip.reference, changed)[0]
            verdict = "gained" if nearer > 0 else "lost" if nearer < 0 else "unclear"
        term = bool(re.search("[A-Za-z]", was + now)) or any(word in was + now for word in loanwords)
        found.append(Change(engine, clip.file, term, verdict, was, now))
    return found


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("set", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("others", type=Path, nargs="*")
    parser.add_argument("--changes", type=Path)
    args = parser.parse_args()

    clips = read_manifest(args.set)
    sentences = [clip.reference or clip.file for clip in clips]
    expected = read_texts(args.reference, clips)
    base = measure(clips, expected)
    print(f"{args.set.name}: {len(clips)} clips, {sum(clip.seconds for clip in clips) / 60:.1f} min")
    print(args.reference.stem, *(f"{name} {100 * s[:, 0].sum() / s[:, 1].sum():.2f}" for name, s in base.items()))

    found: list[Change] = []
    for path in args.others:
        texts = read_texts(path, clips)
        same = sum(a == b for a, b in zip(expected, texts, strict=True))
        words = sum(letters(a) == letters(b) for a, b in zip(expected, texts, strict=True))
        line = [f"{path.stem} identical {same}/{len(clips)} ({100 * same / len(clips):.1f}%), same words {words}"]
        for name, score in measure(clips, texts).items():
            errors, sizes = score.T
            low, high = interval(errors - base[name][:, 0], sizes, sentences)
            rate, change = 100 * errors.sum() / sizes.sum(), 100 * (errors - base[name][:, 0]).sum() / sizes.sum()
            line.append(f"{name} {rate:.2f} ({change:+.3f}, 95% {low:+.3f} to {high:+.3f})")
        mine = [x for row in zip(clips, expected, texts, strict=True) for x in changes(path.stem, *row)]
        for label, group in (("changes", mine), ("in terms", [x for x in mine if x.term])):
            line.append(f"{label} {len(group)} {dict(Counter(x.truth for x in group))}")
        print("\n  ".join(line))
        found += mine
    if args.changes:
        with args.changes.open("w", newline="") as out:
            writer = csv.writer(out, delimiter="\t")
            writer.writerow([field.name for field in fields(Change)])
            writer.writerows(astuple(change) for change in found)


if __name__ == "__main__":
    main()
