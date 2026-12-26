#!/usr/bin/env python3
"""The network of the pretended Mac, in the place of curl: network.py FROM URL

It has the model of the installed Vein, sends zeros in the place of its bytes, and PERSON_NETWORK megabits of them in a second.
"""

import json
import os
import re
import sys
import time
from pathlib import Path
from urllib.parse import urlparse

model = Path(os.environ["PERSON_MODEL"])
speed = float(os.environ["PERSON_NETWORK"]) * 1e6 / 8
start, path = int(sys.argv[1]), urlparse(sys.argv[2]).path
if not speed:
    sys.exit("curl: (6) Could not resolve host")
if "/tree/" in path:
    files = (f for f in (model / path.split("/")[-1]).rglob("*") if f.is_file() and f.name != ".DS_Store")
    print(json.dumps([{"type": "file", "path": str(f.relative_to(model)), "size": f.stat().st_size} for f in files]))
    sys.exit()
left = (model / re.split("/resolve/[^/]+/", path)[1]).stat().st_size - start
due = time.monotonic()
while left > 0:
    piece = min(left, int(speed / 10) + 1)
    due += piece / speed
    time.sleep(max(0, due - time.monotonic()))
    sys.stdout.buffer.write(bytes(piece))
    left -= piece
