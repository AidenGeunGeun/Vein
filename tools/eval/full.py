"""The long check, before a release only: python -m eval.full SPEECH [--keep]

The first hundred clips of four sets in SPEECH, which eval.speech fetches, go through build/vein with both units. Their
error rates, and the speed on the model's clip, stand beside those of the release before: the last line of
bench/releases.jsonl, to which --keep adds this version.
"""

import argparse
import json
import plistlib
import subprocess
from pathlib import Path
from statistics import median

from eval.score import measure
from eval.speech import read_manifest

SETS = {"fleurs-ko-test": "ko", "fleurs-en-test": "en", "hike": "auto", "lecture-test": "ko"}
CLIPS = 100
SUPPORT = Path.home() / "Library/Application Support/Vein"
RELEASES = Path("bench/releases.jsonl")


def hear(files: list[Path], language: str) -> list[dict]:
    command = [
        "build/vein",
        "transcribe",
        *files,
        "--language",
        language,
        "--mode",
        "verbatim",
        "--timing",
        "--layers",
        "36",
    ]
    heard = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout
    return [json.loads(line) for line in heard.splitlines()]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("speech", type=Path)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()

    now = {"version": plistlib.loads(Path("app/Info.plist").read_bytes())["CFBundleShortVersionString"]}
    for name, language in SETS.items():
        clips = read_manifest(args.speech / name)[:CLIPS]
        heard = hear([args.speech / name / clip.file for clip in clips], language)
        for metric, score in measure(clips, [said["text"] for said in heard]).items():
            now[f"{name}, {metric} %"] = round(100 * score[:, 0].sum() / score[:, 1].sum(), 2)
    # The first time is slower.
    turns = hear([SUPPORT / "model/clip.flac"] * 6, "auto")[1:]
    now["times real time"] = round(median(1000 * said["seconds"] / said["wall_ms"] for said in turns))

    lines = RELEASES.read_text().splitlines() if RELEASES.exists() else []
    before = json.loads(lines[-1]) if lines else {}
    for name, value in now.items():
        print(f"{name:26}{before.get(name, '-'):>10}{value:>10}")
    if args.keep:
        RELEASES.write_text("\n".join([*lines, json.dumps(now)]) + "\n")


if __name__ == "__main__":
    main()
