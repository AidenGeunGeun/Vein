#!/usr/bin/env python3
"""Compares two builds of Vein: bench/compare.py BEFORE AFTER

Both are folders that `make` wrote, such as a copy of build/ from before a change. The two take turns with the check clip of the
installed model, nine minutes of Korean and English, on the GPU alone. Whatever else the Mac does slows both, so what counts is the
change within a turn. The encoder and the decoder partly run at once, so a slower one also lengthens the other. The clip shows
whether the words are still right, not whether they got a little worse: score that on a speech set, see CONTRIBUTING.md.
"""

import json
import re
import subprocess
import sys
from pathlib import Path
from statistics import median

TURNS = 8
MODEL = Path.home() / "Library/Application Support/Vein/model"
TIMES = {"total": "wall_ms", "encoder": "encoder_ms", "decoder": "decoder_ms"}


class Build:
    def __init__(self, folder: str):
        command = [f"{folder}/vein", "transcribe", "--timing", "--model", str(MODEL)]
        self.engine = subprocess.Popen(
            command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8"
        )
        self.hear()  # the first run is slower
        self.heard = []

    def hear(self) -> dict:
        assert self.engine.stdin and self.engine.stdout
        self.engine.stdin.write(f"auto\tverbatim\t{MODEL}/clip.flac\n")
        self.engine.stdin.flush()
        return json.loads(self.engine.stdout.readline() or sys.exit("the engine stopped"))


def words(text: str) -> list:
    return re.findall(r"\w+", text.lower())


def errors(said: list, heard: list) -> int:
    """Words to change, add or leave out to get from one to the other."""
    row = list(range(len(heard) + 1))
    for i, word in enumerate(said, 1):
        above, row[0] = row[0], i
        for j, other in enumerate(heard, 1):
            above, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, above + (word != other))
    return row[-1]


if len(sys.argv) != 3:
    sys.exit(__doc__)
builds = before, after = [Build(folder) for folder in sys.argv[1:]]
print(f"{'':8}{'before':>10}{'after':>10}{'change':>9}")
for turn in range(TURNS):
    for build in builds if turn % 2 == 0 else builds[::-1]:
        build.heard.append(build.hear())
    a, b = before.heard[-1]["wall_ms"], after.heard[-1]["wall_ms"]
    print(f"{'turn ' + str(turn + 1):8}{a:7.0f} ms{b:7.0f} ms{100 * (b / a - 1):+8.1f}%", flush=True)

print("\nmedian                          (least to most)")
for name, column in TIMES.items():
    a, b = ([heard[column] for heard in build.heard] for build in builds)
    change = sorted(100 * (y / x - 1) for x, y in zip(a, b))
    print(
        f"{name:8}{median(a):7.0f} ms{median(b):7.0f} ms{median(change):+8.1f}%   ({change[0]:+.1f} to {change[-1]:+.1f})"
    )

said = words(" ".join(json.loads((MODEL / "clip.json").read_text(encoding="utf-8"))))
wrong = [100 * errors(said, words(build.heard[0]["text"])) / len(said) for build in builds]
print(f"{'errors':8}{wrong[0]:8.1f} %{wrong[1]:8.1f} %   of {len(said)} words")
for build, folder in zip(builds, sys.argv[1:]):
    if texts := len({heard["text"] for heard in build.heard}) - 1:
        print(f"{folder}: the same sound gave {texts + 1} different texts. That is a bug, not rounding.")
