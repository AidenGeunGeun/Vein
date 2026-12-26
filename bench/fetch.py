"""fetch.py REPOSITORY REVISION FOLDER [PATTERN]: files of a Hugging Face model repository, at 10 MB/s.

Goes on where an interrupted run stopped, and checks every large file against the repository's hash.
"""

import fnmatch
import hashlib
import json
import subprocess
import sys
import urllib.request
from pathlib import Path

repository, revision, folder = sys.argv[1:4]
pattern = sys.argv[4] if len(sys.argv) > 4 else "*"
HUB = "https://huggingface.co"
ATTEMPTS = 40  # downloads stall here now and then
CURL = ["curl", "-sSfL", "-C", "-", "--limit-rate", "10M", "--speed-limit", "200000", "--speed-time", "15", "-o"]

with urllib.request.urlopen(f"{HUB}/api/models/{repository}/revision/{revision}?blobs=true") as answer:
    files = json.load(answer)["siblings"]
for file in files:
    name, path = file["rfilename"], Path(folder, file["rfilename"])
    if name.startswith(".") or name.endswith(".md") or not fnmatch.fnmatch(name, pattern):
        continue
    path.parent.mkdir(parents=True, exist_ok=True)
    for _ in range(ATTEMPTS):
        if path.exists() and path.stat().st_size == file["size"]:
            break
        subprocess.run([*CURL, path, f"{HUB}/{repository}/resolve/{revision}/{name}"], check=False)
    with path.open("rb") as content:
        if file.get("lfs") and hashlib.file_digest(content, "sha256").hexdigest() != file["lfs"]["sha256"]:
            path.unlink()
            raise SystemExit(f"{path} differs from {repository}; deleted, run this again")
