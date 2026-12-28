"""Every engine the benchmark can run, and how to start it. setup.sh builds them under WORK (see run.py), at the
revisions it names; Vein is built from this checkout."""

import ctypes
import hashlib
import json
import os
import subprocess
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

Program = Callable[[list[str], str], list[str]]  # audio files and their language to a command line

WORK = Path(os.environ["VEIN_BENCH"])
E, M, B = WORK / "engines", WORK / "models", WORK / "bin"
PYTHON = str(WORK / "venv/bin/python")
DRIVERS = Path(__file__).parent / "drivers"
ROOT = Path(__file__).parents[1]
TRANSCRIPT = "verbatim"  # the mode asked of every engine
THREADS = "6"  # the share of the CPU this work has; setup.sh patches the engines that have no option for it
SIX = "Kept to 6 CPU threads; left alone it takes 8."
PILES_UP = "Its memory grows with the audio: 8.5 GB after 10 minutes."
CAPPED = "MLX's store of freed buffers was kept to 4 GB, which its documented use does not do."
UNCLEAR = "Its 8-bit weights were not measured here; rough runs did not tell which are faster."


@dataclass(frozen=True)
class Engine:
    weights: str  # encoder / decoder
    unit: str  # where the encoder and the decoder run
    driver: list[str]  # stays loaded and answers "language<TAB>mode<TAB>path" lines with JSON lines
    program: Program | None  # what its author ships, as a user would start it for verbatim text; None is the driver
    env: dict[str, str] = field(default_factory=dict)
    note: str = ""  # what a reader of its rows has to know
    model: str = ""  # Vein only: the folder it opens


def flagged(flag: str, files: list[str]) -> list[str]:
    return [arg for f in files for arg in (flag, f)]


def cohere_metal(build: str, bundle: str, weights: str, note: str = "") -> Engine:
    cli = [f"{E}/{build}/.build/release/cohere-metal", "transcribe", "--verbatim", "--language"]
    env = {"COHERE_METAL_DIR": bundle}
    return Engine(weights, "GPU", [f"{B}/{build}", bundle], lambda files, lang: [*cli, lang, *files], env, note)


def cohere_asr_c() -> Engine:
    cli = [f"{E}/cohere-asr.c/cohere_asr_metal", "-d", f"{M}/original", "--silent"]
    return Engine(
        "fp16 / fp16",
        "GPU",
        [*cli, "--batch", "--json"],
        lambda files, lang: [*cli, "--language", lang, *flagged("-i", files)],
        note="Turns the original bf16 weights into fp16. Loads them with 6 CPU threads; left alone it takes every core.",
    )


def mlx(name: str, model: str, weights: str, program: Program, note: str = "") -> Engine:
    return Engine(
        weights,
        "GPU",
        [PYTHON, str(DRIVERS / "mlx_engines.py"), name, f"{M}/{model}"],
        program,
        {"PYTHONPATH": f"{E}/cohere-transcribe-mlx:{E}/mlx-turbo", "HF_HUB_OFFLINE": "1"},
        note,
    )


def cohere_transcribe_mlx() -> Engine:
    cli = [PYTHON, f"{E}/cohere-transcribe-mlx/cohere_transcribe_mlx.py", "--model", f"{M}/mlx-8bit", "--language"]
    return mlx("cohere-transcribe-mlx", "mlx-8bit", "8 / 8", lambda files, lang: [*cli, lang, *files])


def mlx_audio(name: str, model: str, weights: str) -> Engine:
    """mlx-audio's documented use, which is a Python call; `mlx-turbo` replaces its model code first."""
    turbo = "import cohere_transcribe_turbo_mlx as turbo; turbo.enable(); " if name == "mlx-turbo" else ""
    code = (
        f"{turbo}import sys; from mlx_audio.stt import load; model = load(sys.argv[1]); "
        "[print(model.generate(f, language=sys.argv[2]).text) for f in sys.argv[3:]]"
    )
    note = f"{PILES_UP if turbo else CAPPED} {UNCLEAR}"
    return mlx(name, model, weights, lambda files, lang: [PYTHON, "-c", code, f"{M}/{model}", lang, *files], note)


def transcribe_cpp() -> Engine:
    model = f"{M}/cohere-transcribe-2.0-Q4_K_M.gguf"
    cli = [f"{E}/transcribe.cpp/build/bin/transcribe-cli", "-m", model, "--timestamps", "none", "-q", "-l"]

    def program(files: list[str], lang: str) -> list[str]:
        if len(files) == 1:
            return [*cli, lang, *files]
        listing = WORK / "transcribe-cpp.txt"
        listing.write_text("\n".join(files) + "\n")
        return [*cli, lang, "--batch", str(listing), "--batch-size", "8", "--batch-jsonl"]

    return Engine("4 / 4", "GPU", [f"{B}/transcribe_cpp", model], program, note=f"{SIX} {UNCLEAR}")


def crispasr() -> Engine:
    model = f"{M}/cohere-transcribe-2-q4_k.gguf"
    cli = [f"{E}/CrispASR/build/bin/crispasr", "-m", model, "-np", "-nt", "-l"]
    return Engine(
        "4 / 4",
        "GPU",
        [f"{B}/crispasr", model],
        lambda files, lang: [*cli, lang, *flagged("-f", files)],
        note=f"{SIX} {UNCLEAR}",
    )


def transcribe2kr() -> Engine:
    model, encoder = f"{M}/cohere-transcribe-2.0-q8_0-no-encoder.gguf", f"{M}/coreml-encoder"
    return Engine(
        "8 / 8",
        "NE, then GPU",
        [f"{B}/transcribe2kr", model, THREADS, encoder],
        None,
        note=f"{SIX} The benchmark's own driver also ran its files and batches, one file after another. "
        "With its encoder on the GPU it was not measured here.",
    )


def vein(unit: str, *options: str) -> Engine:
    model = f"{M}/vein"
    cli = [str(ROOT / "build/vein"), "transcribe", "--model", model, *options]
    return Engine(
        "8 / 4",
        unit,
        [*cli, "--timing"],
        lambda files, lang: [*cli, "--mode", "verbatim", "--language", lang, *files],
        model=model,
    )


ENGINES = {
    "Vein GPU": vein("GPU"),
    # The app's own encoder, made by tools/coreml: macOS keeps 1.6 GB of compiled copies for every other path.
    "Vein both units": vein("NE and GPU, then GPU", "--layers", "36"),
    "cohere-metal": cohere_metal("cohere-metal", f"{M}/metal-q8q4", "8 / 4"),
    "cohere-metal tuned": cohere_metal("cohere-metal-tuned", f"{M}/metal-q8q4", "8 / 4"),
    "cohere-metal fp16 tuned": cohere_metal(
        "cohere-metal-tuned",
        f"{M}/metal-fp16",
        "fp16 / 4",
        "With the shipped tiles it was not measured here; for the encoder alone neither set was faster at every length.",
    ),
    "cohere-asr.c": cohere_asr_c(),
    "cohere-transcribe-mlx": cohere_transcribe_mlx(),
    "mlx-audio 4-bit": mlx_audio("mlx-audio", "mlx-4bit", "4 / 4"),
    "MLX Turbo 4-bit": mlx_audio("mlx-turbo", "mlx-turbo-4bit", "4 / 8"),
    "transcribe.cpp Q4_K_M": transcribe_cpp(),
    "CrispASR Q4_K": crispasr(),
    "transcribe2kr.cpp": transcribe2kr(),
}


def label(name: str) -> str:
    """The name to record. For Vein it also says what ran, so that no two builds or models share a row: the last commit
    that changed the engine (-dirty if files differ from it) and a hash of the weights. Builds this checkout first."""
    model = ENGINES[name].model
    if not model:
        return name
    cores = os.environ.get("CORES", "2")
    subprocess.run(["make", f"-j{cores}", "-C", ROOT], stdout=subprocess.DEVNULL, check=True)
    sources = ["--", "engine", "Makefile", "package.blood", "workspace.blood"]

    def git(*args: str) -> str:
        return subprocess.run(["git", "-C", ROOT, *args, *sources], capture_output=True, text=True, check=True).stdout

    revision = git("log", "-1", "--format=%h").strip() + ("-dirty" if git("status", "--porcelain") else "")
    with open(f"{model}/weights.bin", "rb") as weights:
        return f"{name}, {revision}, weights {hashlib.file_digest(weights, 'sha256').hexdigest()[:8]}"


class Loaded:
    """An engine's driver process, with the model loaded."""

    def __init__(self, name: str):
        self.name, engine = name, ENGINES[name]
        self.log = WORK / f"{name.replace(' ', '-')}.log"
        with self.log.open("a") as log:
            self.process = subprocess.Popen(
                engine.driver,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=log,
                env={**os.environ, **engine.env},
                text=True,
                encoding="utf-8",
            )

    def transcribe(self, language: str, path: str) -> dict[str, Any]:
        assert self.process.stdin and self.process.stdout
        self.process.stdin.write(f"{language}\t{TRANSCRIPT}\t{path}\n")
        self.process.stdin.flush()
        for line in self.process.stdout:
            if '"wall_ms"' in line:  # some engines print other lines too
                return json.loads(line)
        raise SystemExit(f"{self.name} stopped; see {self.log}")

    def peak_gb(self) -> float:
        """The most memory it has held so far, GPU buffers included. Weights it only maps from a file don't count."""
        usage = (ctypes.c_uint64 * 37)()  # struct rusage_info_v4, where ri_lifetime_max_phys_footprint is the 31st
        if ctypes.CDLL(None).proc_pid_rusage(self.process.pid, 4, usage):
            raise SystemExit(f"{self.name}: its memory cannot be read")
        return round(usage[30] / 2**30, 1)

    def close(self) -> None:
        assert self.process.stdin
        self.process.stdin.close()
        self.process.wait()
