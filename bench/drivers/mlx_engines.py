"""mlx_engines.py mlx-audio|mlx-turbo|cohere-transcribe-mlx MODEL_DIR: answers "language<TAB>mode<TAB>path" lines, like driver.h."""

import json
import sys
import time
from pathlib import Path
from typing import Any

engine, model_dir = sys.argv[1:]


def mlx_audio():
    import mlx.core as mx

    if engine == "mlx-turbo":  # replaces mlx-audio's model code
        import cohere_transcribe_turbo_mlx

        cohere_transcribe_turbo_mlx.enable()
    else:  # MLX keeps every freed buffer, and the chunks differ in size, so they pile up over a long recording
        mx.set_cache_limit(4 << 30)
    from mlx_audio.stt import load
    from mlx_audio.stt.utils import load_audio

    model: Any = load(model_dir)

    def transcribe(language, mode, path):
        samples = load_audio(path, sr=16000)
        mx.eval(samples)
        start = time.perf_counter()
        out = model.generate(samples, language=language, transcript_mode=mode)
        return time.perf_counter() - start, out.generation_tokens, out.text

    return transcribe


def cohere_transcribe_mlx():
    """What its main() sets up, with the audio decoded before the clock starts."""
    import cohere_transcribe_mlx as m
    import mlx.core
    import mlx.nn
    import numpy
    from tokenizers import Tokenizer

    m.mx, m.nn, m.np = mlx.core, mlx.nn, numpy
    config = json.loads(Path(model_dir, "config.json").read_text())
    m.EPS = config["encoder_config"]["rms_norm_eps"]
    m.THETA = config["encoder_config"]["rope_parameters"]["rope_theta"]
    m.EOS = config["eos_token_id"]
    m.DITHER = json.loads(Path(model_dir, "processor_config.json").read_text())["feature_extractor"]["dither"]
    m.WIN, m.FB = m.frontend_constants()
    m.TOK = Tokenizer.from_file(f"{model_dir}/tokenizer.json")
    weights = m.Weights(model_dir)

    def transcribe(language, mode, path):
        audio = m.Audio(path)
        audio.start(None)
        audio.wait(float("inf"))
        tag = f"<|startofcontext|><|startoftranscript|><|pnc|><|{mode}|><|{language}|>"
        prompt = [config["decoder_start_token_id"]] + m.TOK.encode(tag, add_special_tokens=False).ids
        budget = min(
            1024,
            config["decoder_config"].get("max_position_embeddings", 4096) - len(prompt),
        )
        done = []

        def emit(i, text, words, warning, error):
            done.append((time.perf_counter(), text, error))

        start = time.perf_counter()
        m.transcribe(weights, [path], {0: audio}, prompt, budget, language, None, emit)
        finished, text, error = done[0]
        if error:
            sys.exit(error)
        return finished - start, 0, text  # it keeps its token count to itself

    return transcribe


transcribe = {
    "mlx-audio": mlx_audio,
    "mlx-turbo": mlx_audio,
    "cohere-transcribe-mlx": cohere_transcribe_mlx,
}[engine]()
for line in sys.stdin:
    seconds, tokens, text = transcribe(*line.rstrip("\n").split("\t"))
    print(
        json.dumps(
            {"wall_ms": seconds * 1000, "tokens": tokens, "text": text},
            ensure_ascii=False,
        ),
        flush=True,
    )
