"""Prints the benchmark's tables from results.jsonl, after adding what lies in the work folder to it.

    PYTHONPATH=tools uv run --project tools python bench/table.py [WORK SPEECH]

A row of a table is an engine in one run of run.py, because the Mac was not equally busy in two: never compare times of
different runs. Only the peak of the memory is of all runs, as results.jsonl does not keep it for each.

results.jsonl keeps every sample of an (engine, mode, clip) in one line, in the order measured, null where the engine did
not tell a time, with its turn and the load of the machine (see run.py; `gpu_before`, in lines of 2026-12-23, is the
GPU's use in percent before the command began); and in mode `texts` the errors of an engine over a whole speech set. The
transcripts stay out of the repository. Every build of Vein has lines of its own. Turns that are already in results.jsonl
are not added again, so WORK may lose its raw files once this has run, but let run.py finish first.

`encoder_ms` and `decoder_ms` are the engine's own division of its time, where it makes one, and mean different things.
Vein: its pieces of work on either unit, added up. On a long clip they overlap, so both together can exceed `wall_ms`; the
decoder includes its keys and values for the encoder's output, features and text are in neither.
cohere-metal: the encoder is how long the GPU ran the features, the encoder and the decoder's keys and values for it; the
decoder is all the rest until the last step. transcribe2kr.cpp: its own clock around each, those keys and values in the
encoder, features in neither. cohere-asr.c and transcribe.cpp: their own clocks too, the latter's features counted with
the encoder.
`tokens` and `steps` are what the engine says its decoder wrote and how often it ran, where it says so. `text_tokens`
is the length of its text in the model's tokens, counted here in the same way for every engine. `peak_gb` is the most
memory the engine had held when the clip was done; the first engines were measured without it.

WORK holds clips/clips.json from clips.py, results/*.jsonl from run.py and texts/SET/ENGINE.jsonl from texts.py. SPEECH
holds the sets of tools/eval/speech.py.
"""

import json
import sys
from collections.abc import Callable
from pathlib import Path
from statistics import median, quantiles
from typing import Any

from eval.metrics import metrics
from eval.reference import checkpoint
from eval.score import measure, read_texts
from eval.speech import Clip, read_manifest
from tokenizers import Tokenizer

RESULTS = Path(__file__).with_name("results.jsonl")
MODES = {  # of run.py
    "compare": "The closest opponents, loaded and warm, audio in memory to text",
    "screen": "Screening",
    "warm": "Loaded and warm, audio in memory to text",
    "hour": "Recordings of 55 minutes, loaded",
    "folder": "100 FLEURS files one after another, loaded",
    "idle": "After 20 s without work, loaded",
    "file": "The program, with loading",
    "batch": "The program given 100 FLEURS files at once, with loading",
}

SAMPLES = ("turn", "others", "others_gpu", "wall_ms", "encoder_ms", "decoder_ms")  # columns with one value each

Key = tuple[str, str, str]  # engine, mode, clip
Row = dict[str, Any]


def collect(raw: list[Path], clips: dict[str, Row], rows: dict[Key, Row]) -> None:
    """Adds the samples of the turns that `rows` does not have yet."""
    tokenizer = Tokenizer.from_file(str(checkpoint() / "tokenizer.json"))
    known = {(key, turn) for key, row in rows.items() for turn in row.get("turn", [])}
    for sample in (json.loads(line) for path in raw for line in path.read_text().splitlines()):
        name = sample["clip"]
        key = sample["engine"], sample["mode"], name
        if (key, sample["turn"]) in known:
            continue
        about = {column: sample[column] for column in ("engine", "weights", "unit", "note", "mode", "clip", "seconds")}
        row = rows.setdefault(key, about)
        for column in ("turn", "others", "others_gpu"):
            row.setdefault(column, []).append(sample[column])
        for column in ("wall_ms", "encoder_ms", "decoder_ms"):
            ms = sample.get(column)  # 0 where an engine does not say
            row.setdefault(column, []).append(round(ms, 1) if ms else None)
        for count in ("transcript", "tokens", "steps", "neural_layers"):
            if sample.get(count):
                row[count] = sample[count]
        if "peak_gb" in sample:
            row["peak_gb"] = max(sample["peak_gb"], row.get("peak_gb", 0))
        if "text" not in sample:
            continue
        row["text_tokens"] = len(tokenizer.encode(sample["text"], add_special_tokens=False).ids)
        about = clips[name]
        if "hour" in name:
            clip = Clip(name, about["language"], about["reference"], about["seconds"])
            ((metric, score),) = metrics(clip).items()
            wrong, size = score(sample["text"])
            row[metric] = round(100 * wrong / size, 2)


def score_sets(texts: Path, speech: Path) -> dict[Key, Row]:
    """One row per engine and speech set."""
    rows: dict[Key, Row] = {}
    for folder in sorted(texts.iterdir()):
        clips = read_manifest(speech / folder.name)
        for path in sorted(folder.iterdir()):
            row: Row = {"engine": path.stem, "mode": "texts", "clip": folder.name}
            for metric, scores in measure(clips, read_texts(path, clips)).items():
                row[metric] = round(100 * scores[:, 0].sum() / scores[:, 1].sum(), 2)
            rows[path.stem, "texts", folder.name] = row
    return rows


def read(path: Path) -> dict[Key, Row]:
    rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
    return {(row["engine"], row["mode"], row["clip"]): row for row in rows}


def runs(row: Row) -> dict[str, Row]:
    """The row taken apart by the run of run.py that each sample is from, which is what a turn's name begins with."""
    of = [turn.rsplit(" ", 2)[0] for turn in row["turn"]]
    return {
        run: row | {c: [value for value, r in zip(row[c], of, strict=True) if r == run] for c in SAMPLES if c in row}
        for run in dict.fromkeys(of)
    }


def times(row: Row, column: str) -> str:
    """The median, the middle half, the fastest sample and how many there are."""
    ms = [value for value in row[column] if value]
    if not ms:
        return ""
    seconds = min(ms) >= 10_000
    ms = [value / 1000 for value in ms] if seconds else ms
    low, middle, high = quantiles(ms, n=4, method="inclusive") if len(ms) > 1 else ms * 3
    digits, unit = (1, "s") if seconds else (0 if middle >= 100 else 1, "ms")
    return f"{middle:.{digits}f} {unit} ({low:.{digits}f} to {high:.{digits}f}), {min(ms):.{digits}f}, {len(ms)}"


def turns(row: Row) -> dict[str, float]:
    """The median time of each turn."""
    samples: dict[str, list[float]] = {}
    for turn, ms in zip(row["turn"], row["wall_ms"], strict=True):
        if ms:
            samples.setdefault(turn, []).append(ms)
    return {turn: median(ms) for turn, ms in samples.items()}


def difference(row: Row, reference: dict[str, float]) -> str:
    """How much longer it took than the reference in the neighbouring turn: the median turn, the least and the most."""
    ratios = sorted(100 * (ms / reference[turn] - 1) for turn, ms in turns(row).items() if turn in reference)
    return f"{median(ratios):+.1f}% ({ratios[0]:+.1f} to {ratios[-1]:+.1f}, {len(ratios)})" if ratios else ""


def load(row: Row) -> str:
    """What other programs used of the GPU and the CPU: the median sample, the least and the most."""
    gpu, cores = row.get("others_gpu"), row["others"]
    return f"{median(gpu):.0f}% ({min(gpu)} to {max(gpu)}), {median(cores):.1f} cores" if gpu else ""


def show(title: str, columns: list[str], lines: dict[str, list[str]]) -> None:
    if any(map(any, lines.values())):
        print(f"\n{title}\n\n| Engine | {' | '.join(columns)} |\n|---|{'---:|' * len(columns)}")
    for engine, line in lines.items():
        if any(line):
            print(f"| {engine} | {' | '.join(line)} |")


def runs_on(row: Row) -> str:
    """The units, and for Vein how many of the encoder's 48 layers the Neural Engine ran."""
    layers = row.get("neural_layers")
    return f"{row['unit']}, {layers} layers on the NE" if layers else row["unit"]


def show_mode(mode: str, rows: dict[Key, Row]) -> None:
    whole = [row for row in rows.values() if row["mode"] == mode]
    mine = {(row["engine"], run, row["clip"]): part for row in whole for run, part in runs(row).items()}
    names, clips = dict.fromkeys((engine, run) for engine, run, _ in mine), dict.fromkeys(row["clip"] for row in whole)
    peak = {name: max(row.get("peak_gb", 0) for row in whole if row["engine"] == name) for name, _ in names}
    about = {
        (engine, run): f"{engine} | {run} | {row['weights']} | {runs_on(row)} | {peak[engine] or ''}"
        for (engine, run, _), row in mine.items()
    }

    def lines(cell: Callable[[Row], str]) -> dict[str, list[str]]:
        return {about[name]: [cell(mine[*name, c]) if (*name, c) in mine else "" for c in clips] for name in names}

    columns = ["Run", "Weights", "Runs on", "Peak GB", *clips]
    show(
        f"{MODES[mode]}: GPU time and CPU cores that other programs used, median (least to most)", columns, lines(load)
    )
    parts = {"wall_ms": "", "encoder_ms": ", encoder, added up", "decoder_ms": ", decoder, added up"}
    for column, part in parts.items():
        title = f"{MODES[mode]}{part}: median (middle half), fastest, samples"
        show(title, columns, lines(lambda row, c=column: times(row, c)))
    for vein in dict.fromkeys(engine for engine, _ in names if engine.startswith("Vein ")):
        ran = [row for row in whole if row["engine"] == vein]
        reference = {turn: ms for row in ran for turn, ms in turns(row).items()}
        against = lines(lambda row, r=reference: difference(row, r))
        for name in names:
            if name[0] == vein:
                del against[about[name]]
        show(f"{MODES[mode]}: longer than {vein}, median turn (least to most, turns)", columns, against)


results = read(RESULTS)
if len(sys.argv) == 3:
    work, speech = Path(sys.argv[1]), Path(sys.argv[2])
    collect(sorted(work.glob("results/*.jsonl")), json.loads((work / "clips/clips.json").read_text()), results)
    results |= score_sets(work / "texts", speech)
    RESULTS.write_text("".join(json.dumps(row) + "\n" for row in results.values()))

for mode in MODES:
    if any(row["mode"] == mode for row in results.values()):
        show_mode(mode, results)

print()
for engine, note in dict.fromkeys((row["engine"], row.get("note")) for row in results.values()):
    if note:
        print(f"- {engine}: {note}")

errors = {
    "FLEURS ko CER": ("fleurs-ko-test", "CER"),
    "FLEURS en WER": ("fleurs-en-test", "WER"),
    "HiKE mixed MER": ("hike", "MER"),
    "at the switches PIER": ("hike", "PIER"),
    "lectures ko CER": ("lecture-test", "CER"),
    "ko 55 min CER": ("ko-hour", "CER"),
    "en 55 min WER": ("en-hour", "WER"),
}
scored = {(row["engine"], row["clip"], name): value for row in results.values() for name, value in row.items()}
show(
    "Errors in %",
    list(errors),
    {
        engine: [str(scored.get((engine, *column), "")) for column in errors.values()]
        for engine in dict.fromkeys(row["engine"] for row in results.values())
    },
)
