"""Times engines against Vein over the audio clips.py wrote, and appends every sample to a JSON lines file.

    VEIN_BENCH=WORK WORK/venv/bin/python bench/run.py MODE WORK/results/NAME.jsonl ENGINE...

  screen  a short look at an engine: audio in memory to text, model loaded, for one Korean clip, right after an
          unrecorded run of it, and for the Korean hour
  compare the same for the closest opponents, with a shorter clip, the English hour and more turns
  folder  the same for the first 100 utterances of each FLEURS test set, one after another
  idle    one clip after the machine has been left alone for `gap` seconds
  file    the program the author ships, from its start to its end: audio file to text, model loading included. Where
          engines.py names none it is the benchmark's driver, so that only one program loads a Core ML model: macOS seems
          to keep a compiled copy of it for each
  batch   the same program given the 100 utterances at once

The Mac is in use while this runs, so a time alone says little. The engines take turns with REFERENCE, clip by clip:
reference, engine, engine, reference and so on (PLANS has the counts). All stay loaded, after an unrecorded run in each
language. Neighbouring turns share a `turn`, so what counts is their ratio; table.py takes it. No sample is thrown
away: each says how busy the rest of the Mac was, `others` in CPU cores and `others_gpu` in percent of the time that
other programs held the GPU, during it or during the last LOAD_WINDOW seconds if it was shorter, because macOS updates
its counters slowly. Vein is built here if its source changed: build it first, or the build takes part of the time.
"""

import json
import os
import re
import subprocess
import sys
import time
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

import psutil

from engines import ENGINES, TRANSCRIPT, WORK, Loaded, label

REFERENCE = "Vein GPU"
LOAD_WINDOW = 5
LANGUAGES = ("ko", "en")


@dataclass(frozen=True)
class Plan:
    """What each engine does with a clip."""

    clip: str
    turns: int
    samples: int = 1  # in a turn
    warmups: int = 0  # before them, unrecorded
    gap: float = 0  # seconds of rest before each sample


FLEURS = [f"{language}-fleurs" for language in LANGUAGES]
PLANS = {
    "screen": [Plan("ko-35", turns=2, samples=3, warmups=1), Plan("ko-hour", turns=1)],
    "compare": [Plan(clip, turns=2, samples=5, warmups=1) for clip in ("ko-5", "ko-35")]
    + [Plan(f"{language}-hour", turns=2) for language in LANGUAGES],
    "folder": [Plan(clip, turns=2) for clip in FLEURS],
    "idle": [Plan(clip, turns=2, gap=20) for clip in ("ko-5", "ko-35")],
    "file": [Plan("ko-35", turns=2, samples=2, warmups=1)],
    "batch": [Plan(clip, turns=2) for clip in FLEURS],
}
CLIPS = json.loads((WORK / "clips/clips.json").read_text())

Run = Callable[[str], dict[str, Any]]


def files(clip: str) -> list[dict[str, Any]]:
    return [about for name, about in CLIPS.items() if name == clip or name.startswith(f"{clip}-")]


def gpu_time() -> Counter[int]:
    """Nanoseconds each running process has used the GPU, by process ID, from the driver's own accounting."""
    used: Counter[int] = Counter()
    report = subprocess.run(["ioreg", "-w0", "-rc", "AGXDeviceUserClient"], capture_output=True, text=True, check=True)
    for client in report.stdout.split("+-o ")[1:]:
        if owner := re.search(r'"IOUserClientCreator" = "pid (\d+),', client):
            used[int(owner[1])] += sum(map(int, re.findall(r'"accumulatedGPUTime"=(\d+)', client)))
    return used


class Others:
    """What neither this program nor its engines used of the CPU and the GPU."""

    def __init__(self) -> None:
        self.readings = [self.read()]

    @staticmethod
    def read() -> tuple[float, float, Counter[int]]:
        engines = psutil.Process().children()
        everyone, me, gpu = psutil.cpu_times(), os.times(), gpu_time()
        ours = me.user + me.system + me.children_user + me.children_system
        ours += sum(used.user + used.system for used in (engine.cpu_times() for engine in engines))
        for engine in engines:
            del gpu[engine.pid]
        return time.time(), everyone.user + everyone.nice + everyone.system - ours, gpu

    def load(self) -> dict[str, float]:
        """Since the latest reading that is at least LOAD_WINDOW old. A process that ended since is not in the GPU's."""
        now, cpu, gpu = self.read()
        while len(self.readings) > 1 and self.readings[1][0] <= now - LOAD_WINDOW:
            self.readings.pop(0)
        self.readings.append((now, cpu, gpu))
        then, cpu_then, gpu_then = self.readings[0]
        busy = (gpu - gpu_then).total() / 1e9
        return {"others": round((cpu - cpu_then) / (now - then), 2), "others_gpu": round(100 * busy / (now - then))}


def loaded(name: str) -> Run:
    engine = Loaded(name)
    resident.append(engine)

    def run(clip: str) -> dict[str, Any]:
        answers = [engine.transcribe(about["language"], about["path"]) for about in files(clip)]
        memory = {"peak_gb": engine.peak_gb()}
        if len(answers) == 1:
            return answers[0] | memory
        return memory | {
            key: sum(a.get(key, 0) for a in answers)
            for key in ("wall_ms", "encoder_ms", "decoder_ms", "tokens", "steps")
        }

    for language in LANGUAGES:
        run(f"{language}-35")
    return run


def program(name: str) -> Run:
    """The program the author ships, over a clip or a folder. Its output holds the text in its own format."""
    engine = ENGINES[name]

    def run(clip: str) -> dict[str, Any]:
        audio = files(clip)
        paths, language, requests = [about["path"] for about in audio], audio[0]["language"], ""
        if engine.program:
            command = engine.program(paths, language)
        else:
            command, requests = engine.driver, "".join(f"{language}\t{TRANSCRIPT}\t{path}\n" for path in paths)
        env = {**os.environ, **engine.env}
        start = time.perf_counter()
        done = subprocess.run(
            command, input=requests, env=env, check=False, capture_output=True, text=True, encoding="utf-8"
        )
        wall_ms = (time.perf_counter() - start) * 1000
        if done.returncode:
            raise SystemExit(f"{name} failed: {done.stderr[-2000:]}")
        return {"wall_ms": wall_ms, "output": done.stdout}

    run("ko-35")
    return run


def turn(run: Run, plan: Plan, about: dict[str, Any]) -> None:
    for _ in range(plan.warmups):
        run(plan.clip)
    times: list[str] = []
    for _ in range(plan.samples):
        time.sleep(plan.gap)
        others.load()
        at = time.time()
        sample = run(plan.clip)
        seconds = sum(clip["seconds"] for clip in files(plan.clip))
        sample |= {"clip": plan.clip, "seconds": seconds, "at": at} | others.load() | about
        times.append(f"{sample['wall_ms']:.1f}")
        with open(out_path, "a") as out:
            out.write(json.dumps(sample, ensure_ascii=False) + "\n")
    print(f"{mode} {plan.clip} {about['engine']}: {' '.join(times)} ms, {others.load()}", flush=True)


mode, out_path, *names = sys.argv[1:]
labels = {name: label(name) for name in (REFERENCE, *names)}  # builds Vein, so before the load is measured
others, began = Others(), time.strftime("%m-%d %H:%M:%S")
resident: list[Loaded] = []
start = program if mode in ("file", "batch") else loaded
runs = [(ENGINES[engine], recorded, start(engine)) for engine, recorded in labels.items()]
for plan in PLANS[mode]:
    for i in range(plan.turns):
        for engine, recorded, run in runs if i % 2 == 0 else runs[::-1]:
            about = {"mode": mode, "transcript": TRANSCRIPT, "engine": recorded, "turn": f"{began} {plan.clip} {i}"}
            turn(run, plan, about | {"weights": engine.weights, "unit": engine.unit, "note": engine.note})
for process in resident:  # so that their memory is free before another command loads the next
    process.close()
