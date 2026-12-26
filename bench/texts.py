"""Writes the transcripts of a speech set by an engine, for tools/eval/score.py: OUT/SET/ENGINE.jsonl.

    VEIN_BENCH=WORK python bench/texts.py SET OUT ENGINE

SET is a folder from tools/eval/speech.py. Vein is built first, and its file name says which build and weights it was.
Nothing here is timed.
"""

import json
import sys
from pathlib import Path

from engines import Loaded, label

speech, out, name = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
path, engine, lines = out / speech.name / f"{label(name)}.jsonl", Loaded(name), []
for clip in map(json.loads, (speech / "manifest.jsonl").read_text().splitlines()):
    text = engine.transcribe(clip["language"], str(speech / clip["file"]))["text"]
    lines.append(json.dumps({"file": clip["file"], "text": text}, ensure_ascii=False) + "\n")
path.parent.mkdir(exist_ok=True)
path.write_text("".join(lines))
print(speech.name, name, len(lines))
