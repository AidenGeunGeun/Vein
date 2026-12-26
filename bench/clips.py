"""clips.py WORK SPEECH: writes the benchmark's audio, 16 kHz mono 16-bit WAV, and WORK/clips/clips.json, which lists it.

The two hour-long recordings are fetched and continuous; the 5, 12, 35 and 180 s clips are cut out of them at quiet
points, never joined. The 100 short utterances per language are the first of fleurs-ko-test and fleurs-en-test, which
`python -m eval.speech SPEECH fleurs-ko-test fleurs-en-test` (in tools/) fetches. Needs ffmpeg and numpy.
"""

import json
import subprocess
import sys
import tarfile
import urllib.request
import wave
from pathlib import Path

import numpy as np

RATE = 16000
HUB = "https://huggingface.co/datasets"
YODAS = f"{HUB}/espnet/yodas2.1/resolve/1b8ee741784192802c676d3a168eb5f6bbda5059/data/ko000"
EARNINGS = f"{HUB}/Revai/earnings21/resolve/33b26fbc8bb1e1ab1815d89867c65f13ffdb7422"

work, speech = map(Path, sys.argv[1:])
source, clips = work / "source", work / "clips"
source.mkdir(parents=True, exist_ok=True)
clips.mkdir(exist_ok=True)


def fetch(url, name):
    path = source / name
    if not path.exists():
        subprocess.run(["curl", "-sSfL", "-o", path, url], check=True)
    return path


def class_recording():
    """A 55-minute Korean school class with manual captions: video gmIY82D3Le0 of YODAS2, one file of a 1.4 GB archive."""
    path = source / "ko_class.wav"
    if not path.exists():
        with tarfile.open(
            fileobj=urllib.request.urlopen(f"{YODAS}/audio/00000054.tar.gz"),
            mode="r|gz",
        ) as archive:
            member = next(m for m in archive if "gmIY82D3Le0" in m.name)
            recording = archive.extractfile(member)
            assert recording
            path.write_bytes(recording.read())
    captions = json.loads(fetch(f"{YODAS}/text/00000054.json", "ko_class.json").read_text())
    video = next(v for v in captions if v["audio_id"] == "gmIY82D3Le0")
    return path, " ".join(text for _, text in sorted(video["text"].items()))


def earnings_call():
    """A 55-minute English earnings call with a verbatim transcript: file 4320211 of Earnings-21."""
    rows = fetch(f"{EARNINGS}/metadata.jsonl", "earnings21.jsonl").read_text().splitlines()
    row = next(r for r in map(json.loads, rows) if r["file_name"] == "wav/4320211.wav")
    return fetch(f"{EARNINGS}/wav/4320211.wav", "en_call.wav"), row["text"]


def samples(path):
    raw = subprocess.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            path,
            "-ac",
            "1",
            "-ar",
            str(RATE),
            "-f",
            "s16le",
            "-",
        ],
        check=True,
        capture_output=True,
    ).stdout
    return np.frombuffer(raw, np.int16)


def write(name, pcm, **about):
    path = clips / f"{name}.wav"
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(pcm.tobytes())
    listing[name] = {"path": str(path), "seconds": len(pcm) / RATE, **about}


def excerpt(pcm, seconds):
    """The first stretch after minute 10 that starts and ends in a pause and is speech for most of its length."""
    step = RATE // 10
    level = np.sqrt((pcm[: len(pcm) // step * step].reshape(-1, step).astype(np.float64) ** 2).mean(1))
    quiet, voiced, n = (
        level < np.percentile(level, 15),
        level > np.percentile(level, 25),
        seconds * 10,
    )
    start = next(
        i for i in range(6000, len(level) - n) if quiet[i] and quiet[i + n - 1] and voiced[i : i + n].mean() >= 0.75
    )
    return start * step, pcm[start * step : (start + n) * step]


listing = {}
for language, (path, text) in {"ko": class_recording(), "en": earnings_call()}.items():
    pcm = samples(path)
    write(
        f"{language}-hour",
        pcm,
        language=language,
        source=path.name,
        start=0,
        reference=text,
    )
    for seconds in (5, 12, 35, 180):
        start, piece = excerpt(pcm, seconds)
        write(
            f"{language}-{seconds}",
            piece,
            language=language,
            source=path.name,
            start=start / RATE,
        )

for language in ("ko", "en"):
    folder = speech / f"fleurs-{language}-test"
    for i, line in enumerate((folder / "manifest.jsonl").read_text().splitlines()[:100]):
        clip = json.loads(line)
        listing[f"{language}-fleurs-{i:03d}"] = {
            "path": str(folder / clip["file"]),
            "seconds": clip["seconds"],
            "language": language,
            "source": f"{folder.name}/{clip['file']}",
            "start": 0,
            "reference": clip["reference"],
        }
(clips / "clips.json").write_text(json.dumps(listing, ensure_ascii=False, indent=1))
for name, clip in listing.items():
    if "fleurs" not in name:
        print(name, clip["seconds"], clip["start"])
