"""Speech sets as folders of 16 kHz mono 16-bit WAV files with a manifest.jsonl beside them.

    python -m eval.speech FOLDER SET ...

  calibration    fleurs-ko-train, fleurs-en-train (the first clips of each), lecture-train
  choosing       fleurs-ko-dev, fleurs-en-dev, mixed-dev, lecture-dev
  final testing  fleurs-ko-test, fleurs-en-test, hike, lecture-test, talk-test
  other languages  fleurs-ar-test and so on for the model's fourteen, the first clips of each

The lecture sets are Korean programming lectures on YouTube with captions typed by people. talk-test is a school class
and two KAIST panels, without a reference because their captions look automatic. All are cut where Cohere cuts long
audio. mixed-dev is read Korean with English words; its sentences are translations of FLEURS test sentences.

One manifest line per clip: file (name inside the folder), language, reference (what was said, or null), seconds, and
for hike what its own scorer needs.
"""

import argparse
import csv
import html
import io
import json
import tarfile
import urllib.request
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np
import pyarrow.parquet
import soundfile
import soxr
import torch
from transformers.models.cohere_asr.feature_extraction_cohere_asr import CohereAsrFeatureExtractor

SAMPLE_RATE = 16000
HUB = "https://huggingface.co/datasets"
FLEURS_CODES = {
    "ar": "ar_eg",
    "de": "de_de",
    "el": "el_gr",
    "en": "en_us",
    "es": "es_419",
    "fr": "fr_fr",
    "it": "it_it",
    "ja": "ja_jp",
    "ko": "ko_kr",
    "nl": "nl_nl",
    "pl": "pl_pl",
    "pt": "pt_br",
    "vi": "vi_vn",
    "zh": "cmn_hans_cn",
}
FLEURS_TRAIN = {"ko": 240, "en": 120}  # clips
FLEURS_OTHERS = 50  # clips of any split of a language that is neither Korean nor English
LECTURES = {  # YODAS shard and YouTube video; CC BY
    "lecture-train": [(196, "Yaw8PreCr9A")],
    "lecture-dev": [(232, "bKpZjJciv7u")],
    "lecture-test": [
        (144, "HRFa7fEPb9Y"),
        (126, "BQNSzN7c4Sk"),
        (67, "lGo-sq4_1SU"),
        (26, "7FsjYorYZuY"),
        (243, "f8m5iV96fsk"),
        (1, "YDHLq_Atqrg"),
        (294, "viC63-gef54"),
    ],
}
TALKS = [(54, "gmIY82D3Le0"), (170, "QsxaUD39Obo"), (42, "d8jyO5qq6G8")]


@dataclass
class Mixed:
    normalized: str
    points: str  # the normalized text with its switching points written as <tag word>
    loanwords: list[tuple[str, str]]  # Hangul and Latin spellings that count as the same word


@dataclass
class Clip:
    file: str
    language: str
    reference: str | None
    seconds: float
    mixed: Mixed | None = None


def read_manifest(folder: Path) -> list[Clip]:
    clips = []
    for line in (folder / "manifest.jsonl").read_text().splitlines():
        entry = json.loads(line)
        mixed = entry.pop("mixed", None)
        clips.append(Clip(**entry, mixed=Mixed(**mixed) if mixed else None))
    return clips


def write_manifest(folder: Path, clips: list[Clip]) -> None:
    lines = [json.dumps(asdict(clip), ensure_ascii=False) + "\n" for clip in clips]
    (folder / "manifest.jsonl").write_text("".join(lines))


def read_pcm(path: Path) -> np.ndarray:
    pcm, rate = soundfile.read(path, dtype="float32")
    if rate != SAMPLE_RATE or pcm.ndim != 1:
        raise ValueError(f"{path} is not {SAMPLE_RATE} Hz mono")
    return pcm


def download(url: str) -> bytes:
    with urllib.request.urlopen(f"{HUB}/{url}") as response:
        return response.read()


class Resuming(io.RawIOBase):
    """A remote file that picks up where it was when the server drops the connection, as it does past about 1 GB."""

    def __init__(self, url: str):
        self.url, self.position = url, 0
        self.response = urllib.request.urlopen(url)

    def readable(self) -> bool:
        return True

    def readinto(self, buffer) -> int:
        try:
            count = self.response.readinto(buffer)
        except ConnectionError:
            request = urllib.request.Request(self.url, headers={"Range": f"bytes={self.position}-"})
            self.response = urllib.request.urlopen(request)
            count = self.response.readinto(buffer)
        self.position += count
        return count


def packed_audio(url: str) -> Iterator[tuple[str, np.ndarray, int]]:
    """The recordings of a remote archive, read only as far as the caller goes."""
    with (
        io.BufferedReader(Resuming(f"{HUB}/{url}"), 1 << 20) as remote,
        tarfile.open(fileobj=remote, mode="r|gz") as archive,
    ):
        for member in archive:
            content = archive.extractfile(member)
            if content is not None and member.name.endswith(".wav"):
                yield Path(member.name).name, *soundfile.read(io.BytesIO(content.read()), dtype="float32")


def fetch_fleurs(folder: Path, language: str, split: str) -> list[Clip]:
    base = f"google/fleurs/resolve/main/data/{FLEURS_CODES[language]}"
    table = io.StringIO(download(f"{base}/{split}.tsv").decode())
    references = {row[1]: row[2] for row in csv.reader(table, delimiter="\t", quoting=csv.QUOTE_NONE)}
    if language not in FLEURS_TRAIN:
        most = FLEURS_OTHERS
    else:
        most = FLEURS_TRAIN[language] if split == "train" else len(references)
    clips = []
    for name, pcm, rate in packed_audio(f"{base}/audio/{split}.tar.gz"):
        if name in references:
            soundfile.write(folder / name, pcm, rate, subtype="PCM_16")
            clips.append(Clip(name, language, references[name], round(len(pcm) / rate, 3)))
        if len(clips) == most:
            break
    return clips


def fetch_recordings(folder: Path, videos: list[tuple[int, str]], captioned: bool) -> list[Clip]:
    base = "espnet/yodas2.1/resolve/main/data/ko000"
    split = CohereAsrFeatureExtractor()._split_audio_chunks_energy

    def fetch(place: tuple[int, str]) -> list[Clip]:
        shard, video = place
        archive = packed_audio(f"{base}/audio/{shard:08}.tar.gz")
        pcm, rate = next((pcm, rate) for name, pcm, rate in archive if name == f"{video}.wav")
        captions = {entry["audio_id"]: entry["text"] for entry in json.loads(download(f"{base}/text/{shard:08}.json"))}
        clips, start = [], 0.0
        for i, chunk in enumerate(split(torch.from_numpy(soxr.resample(pcm, rate, SAMPLE_RATE)))):
            end = start + len(chunk) / SAMPLE_RATE
            name = f"{video}-{i:03}.wav"
            soundfile.write(folder / name, chunk.numpy(), SAMPLE_RATE, subtype="PCM_16")
            reference = captions_between(captions[video], start, end) if captioned else None
            clips.append(Clip(name, "ko", reference, round(end - start, 3)))
            start = end
        return clips

    with ThreadPoolExecutor(4) as pool:  # each archive holds up to 1.5 GB before its video
        return [clip for clips in pool.map(fetch, videos) for clip in clips if clip.reference != ""]


def captions_between(captions: dict[str, str], start: float, end: float) -> str:
    """The captions whose middle lies between two times; a key ends in its first and last centisecond."""
    spoken = []
    for key, text in captions.items():
        first, last = (int(centiseconds) / 100 for centiseconds in key.rsplit("-", 2)[1:])
        if start <= (first + last) / 2 < end:
            spoken.append(html.unescape(text))
    return " ".join(spoken)


def fetch_mixed(folder: Path) -> list[Clip]:
    base = "byan/cs-fleurs/resolve/main/read/test"
    clips = []
    for line in download(f"{base}/metadata.jsonl").splitlines():
        row = json.loads(line)
        if row["language"] == "kor-eng" and row["fluency"] != "0":
            name = Path(row["file_name"]).name
            pcm, rate = soundfile.read(io.BytesIO(download(f"{base}/{row['file_name']}")), dtype="float32")
            if rate != SAMPLE_RATE:
                raise ValueError(f"{name} has {rate} Hz")
            soundfile.write(folder / name, pcm, rate, subtype="PCM_16")
            clips.append(Clip(name, "ko", row["text"], round(len(pcm) / rate, 3)))
    return clips


def fetch_hike(folder: Path) -> list[Clip]:
    table = download("thetaone-ai/HiKE/resolve/main/data/test-00000-of-00001.parquet")
    rows = pyarrow.parquet.read_table(io.BytesIO(table)).to_pylist()
    clips = []
    for row in rows:
        name = row["sample_id"] + ".wav"
        (folder / name).write_bytes(row["audio"]["bytes"])
        loanwords = [(word["Korean"], word["English"]) for word in json.loads(row["loanwords"])]
        mixed = Mixed(row["text_normalized"], row["text_pier_labeled"], loanwords)
        clips.append(Clip(name, "ko", row["text"].strip(), len(read_pcm(folder / name)) / SAMPLE_RATE, mixed))
    return clips


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder", type=Path)
    parser.add_argument("sets", nargs="+")
    args = parser.parse_args()
    for name in args.sets:
        folder = args.folder / name
        folder.mkdir(parents=True, exist_ok=True)
        if name == "hike":
            clips = fetch_hike(folder)
        elif name == "mixed-dev":
            clips = fetch_mixed(folder)
        elif name in LECTURES:
            clips = fetch_recordings(folder, LECTURES[name], captioned=True)
        elif name == "talk-test":
            clips = fetch_recordings(folder, TALKS, captioned=False)
        else:
            _, language, split = name.split("-")
            clips = fetch_fleurs(folder, language, split)
        clips.sort(key=lambda clip: clip.file)
        write_manifest(folder, clips)
        print(f"{name}: {len(clips)} clips, {sum(clip.seconds for clip in clips) / 60:.1f} min")


if __name__ == "__main__":
    main()
