#!/usr/bin/env python3
"""You are a person who sits in front of a Mac on which Vein is installed."""

from __future__ import annotations

import argparse
import contextlib
import filecmp
import json
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import time
import wave
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
BUILD = TOOLS.parents[1] / "build"
MODEL = Path.home() / "Library/Application Support/Vein"
# Several Macs can be there at once, each with a number instead of a name: for every new path from which a program opens the encoder,
# macOS compiles it again and keeps 1.6 GB that only macOS can delete.
NUMBER = os.environ.get("PERSON") or "1"
if NUMBER not in tuple("123456789"):
    sys.exit("PERSON has to be a number from 1 to 9.")
NAME = "person" if NUMBER == "1" else f"person-{NUMBER}"
# The whole Mac: Vein, the person's home and what is remembered. Short enough for a socket, and no place that Vein takes for passing.
MAC = Path("/Users/Shared") / NAME
SUPPORT = MAC / "Library/Application Support/Vein"
IDENTITY = f"io.github.aidengeungeun.vein.{NAME}"
CACHES = [
    Path(subprocess.check_output(["/usr/bin/getconf", f"DARWIN_USER_{kind}_DIR"], text=True).strip()).resolve()
    for kind in ("CACHE", "TEMP")
]
VEIN = MAC / "Vein.app/Contents/MacOS/Vein"
COMMAND = MAC / "Vein.app/Contents/Helpers/vein"

# Releases what was copied on it, under the names that mac.m gives the pasteboards of macOS.
BOARDS = f"""ObjC.import("AppKit");
for (const name of ["General", "Find", "Font", "Ruler", "Drag"])
    $.NSPasteboard.pasteboardWithName("{NAME} " + ObjC.unwrap($["NSPasteboardName" + name])).releaseGlobally;"""

# An agent that forgets `stop` leaves the Mac alone for so long before it ends by itself.
FORGOTTEN_SECONDS = 20 * 60
# What macOS took on an M4 Pro to compile each of the four parts of the encoder for the Neural Engine.
COMPILE_SECONDS = 12.5

HELP = """
Every answer has the path of a picture: open it, that is what you see. Large in it is the screen as it is at the end. Small below
that are moments before the end that looked different, or only the part of them that did. A place is given as in the large part, in
pixels from the left and from the top. The menu bar and the questions of macOS are clicked like all else. What you would hear or see
in another app, the answer says in words. To learn what a thing is, rest the pointer on it. Time passes as it does, also while you
think.

  person start --new --network 100   a Mac that has never seen Vein, with 100 Mbit/s
  person look
  person click 412 380
  person press cmd+c
  person watch 10                    the next ten seconds, with what moved in them
  person wait 60
  person stop                        nothing of this Mac is left

A Mac has its own microphone. "twin" has the name of "usb", "broken" does not open, and "dead" opens and brings nothing. macOS
prefers the one that was connected last.

Several can be there at once, each with a number that stays set for all commands:

  export PERSON=2
  person start --without-model       its library is /Users/Shared/person-2/Vein: put transcripts there, then quit Vein and open it
"""

COMMANDS: dict[str, tuple[str, int | str | None, str]] = {
    "look": ("see the screen", None, ""),
    "click": ("click", 2, "X Y"),
    "double-click": ("click twice", 2, "X Y"),
    "right-click": ("click with the right button", 2, "X Y"),
    "hover": ("rest the pointer on something", 2, "X Y"),
    "drag": ("press the button at one place and let go at another", 4, "X Y X Y"),
    "scroll": (
        "scroll down so many points with the pointer at a place, or up if there are fewer than none",
        3,
        "X Y POINTS",
    ),
    "type": ("type text, or the name in the panel that saves a file", 1, "TEXT"),
    "press": ("press a key, such as return, escape, space, left or cmd+f", 1, "KEY"),
    "drop": ("drag files from the Finder onto the window", "+", "FILE"),
    "choose": ("choose files in the panel that asks for them", "+", "FILE"),
    "play": ("play a sound or video in another app of this Mac", 1, "FILE"),
    "say": ("let somebody beside the Mac say what is in a file", 1, "FILE"),
    "plug": ("connect a microphone", 1, "own|earbuds|usb|twin|iphone|broken|dead"),
    "unplug": ("take a microphone away", 1, "own|earbuds|usb|twin|iphone|broken|dead"),
    "lid": ("shut the lid, or open it, with another screen connected", 1, "shut|open"),
    "deafen": ("let macOS hand out only silence of what the Mac plays, until Vein begins to hear it anew", None, ""),
    "watch": ("look on for so many seconds", 1, "SECONDS"),
    "wait": ("do something else for so many seconds", 1, "SECONDS"),
    "resize": ("give the window another size", 2, "WIDTH HEIGHT"),
    "release": ("simulate a release with a higher version number", 1, "VERSION"),
    "open": ("open Vein, as with a click on its icon", None, ""),
    "clipboard": ("read what was copied last", None, ""),
    "voiceover": ("hear what VoiceOver says of the windows, for whoever cannot see them", None, ""),
}


def ask(*words: str) -> str:
    with socket.socket(socket.AF_UNIX) as line:
        line.connect(str(MAC / "person"))
        line.sendall(json.dumps(words).encode())
        line.shutdown(socket.SHUT_WR)
        return b"".join(iter(lambda: line.recv(65536), b"")).decode()


def is_open() -> bool:
    with socket.socket(socket.AF_UNIX) as line, contextlib.suppress(OSError):
        line.connect(str(MAC / "person"))
        return True
    return False


def clear() -> None:
    """Leaves nothing of the pretended Mac. What macOS keeps of a program lies in the real home, under its name."""
    services = (
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    )
    for command in (
        [services, "-u", str(MAC / "Vein.app")],
        ["/usr/bin/defaults", "delete", IDENTITY],
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", BOARDS],
    ):
        subprocess.run(command, capture_output=True, check=False)
    for folder in [
        *CACHES,
        *(Path.home() / "Library" / f for f in ("Caches", "HTTPStorages", "Saved Application State", "Preferences")),
    ]:
        # Not those of a Mac whose name goes on.
        for left in (*folder.glob(IDENTITY), *folder.glob(f"{IDENTITY}.*")):
            shutil.rmtree(left) if left.is_dir() else left.unlink()
    shutil.rmtree(MAC, ignore_errors=True)


def give(file: str) -> str:
    """Puts a file into the person's Downloads, where the Finder has it."""
    name, number = Path(file), 1
    there = MAC / "Downloads" / name.name
    while there.exists() and not filecmp.cmp(file, there):
        number += 1
        there = there.with_name(f"{name.stem} {number}{name.suffix}")
    if not there.exists():
        subprocess.run(["/bin/cp", "-c", file, there], check=True)
    return str(there)


def sound(file: str) -> str:
    out = MAC / f"{time.time_ns()}.wav"
    subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@48000", "-c", "1", file, out], check=True)
    return str(out)


def record_before() -> None:
    """Lets Vein transcribe three recordings of the last days. They are thirds of the clip that lies in its model."""
    with wave.open(sound(str(MODEL / "model/clip.flac"))) as clip:
        third = clip.getnframes() // 3
        for days, name in enumerate(("Seminar", "Interview", "Reading group"), 1):
            file = MAC / "Downloads" / f"{name}.wav"
            with wave.open(str(file), "wb") as piece:
                piece.setparams(clip.getparams())
                piece.writeframes(clip.readframes(third))
            then = time.time() - days * 90000
            os.utime(file, times=(then, then))
    files = sorted((MAC / "Downloads").iterdir())
    subprocess.run([COMMAND, "transcribe", *files], check=True, stdout=subprocess.DEVNULL)


def start(a: argparse.Namespace) -> None:
    app, eyes = BUILD / "Vein.app", BUILD / "person.dylib"
    if not (app.exists() and eyes.exists()):
        sys.exit("Build Vein for this first: make person")
    if not (a.new or a.without_model) and not (MODEL / "tuning.json").exists():
        sys.exit(
            "The installed Vein has not finished its first start. Leave it open until it shows a speed, or use --new."
        )
    try:
        MAC.mkdir()
    except FileExistsError:
        sys.exit(f"Somebody sits at {MAC}. Take another number with PERSON, or end this one with stop if it is yours.")
    # From here on `stop` knows that this folder is its own.
    (MAC / "keeper").touch()
    for folder in (MAC / "Downloads", MAC / ".Trash", MAC / "pictures", SUPPORT):
        folder.mkdir(parents=True)
    subprocess.run(["/bin/cp", "-cR", app, MAC / "Vein.app"], check=True)
    about = MAC / "Vein.app/Contents/Info.plist"
    plist = plistlib.loads(about.read_bytes())
    about.write_bytes(
        plistlib.dumps(plist | {"CFBundleIdentifier": IDENTITY, "LSBackgroundOnly": True, "SUFeedURL": "pretended"})
    )
    # Whoever runs the command from a shell of their own has to reach this Vein, never the installed one. And a command that finds Vein closed
    # opens it by itself, which would be a Vein with the real screen and microphone.
    COMMAND.unlink()
    COMMAND.write_text(f"""#!/bin/bash
export HOME={MAC} CFFIXED_USER_HOME={MAC}
PERSON={os.environ.get("PERSON", "")} {sys.executable} {Path(__file__).resolve()} wake || exit 1
exec -a "$0" {VEIN} "$@"
""")
    COMMAND.chmod(0o755)
    # Without the hardened runtime, which would not let the library in.
    for code in (COMMAND, MAC / "Vein.app"):
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", code], check=True, capture_output=True)
    pictures = Path(a.pictures).resolve() if a.pictures else MAC / "pictures"
    pictures.mkdir(parents=True, exist_ok=True)
    if not a.new:
        if not a.without_model:
            # A link would count pages wired by another Vein against this one too.
            subprocess.run(["/bin/cp", "-cR", MODEL / "model", SUPPORT], check=True)
            (SUPPORT / "encoder").symlink_to(MODEL / "encoder")
            shutil.copy(MODEL / "tuning.json", SUPPORT)
        (MAC / "mac.plist").write_bytes(
            plistlib.dumps({"mac": True, "microphone": True} | {f"compiled model{i}": True for i in range(5)})
        )
        subprocess.run(["/usr/bin/defaults", "write", IDENTITY, "SpeedShown", "-bool", "true"], check=True)
    environment = {k: v for k, v in os.environ.items() if k in ("PATH", "USER", "LOGNAME", "TMPDIR", "LANG")} | {
        "HOME": str(MAC),
        "CFFIXED_USER_HOME": str(MAC),
        "DYLD_INSERT_LIBRARIES": str(eyes),
        "PERSON_HOME": str(MAC),
        "PERSON_REAL_HOME": str(Path.home()),
        "PERSON_REAL_CACHES": str(CACHES[0].parent),
        "PERSON_PICTURES": str(pictures),
        "PERSON_MODEL": str(MODEL),
        "PERSON_NETWORK": "0" if a.without_model else str(a.network),
        "PERSON_NETWORK_PROGRAM": str(TOOLS / "network.py"),
        "PERSON_CHIP": a.chip,
        "PERSON_MICROPHONES": a.microphones,
        "PERSON_COMPILE_SECONDS": str(COMPILE_SECONDS),
    }
    (MAC / "keeper").write_text(json.dumps(environment))
    (MAC / "open").touch()
    keeper = [sys.executable, str(Path(__file__).resolve()), "keep"]
    with (MAC / "errors").open("w") as errors:
        subprocess.Popen(keeper, stdin=subprocess.DEVNULL, stdout=errors, stderr=errors, start_new_session=True)
    wait_for_vein(90)


def wait_for_vein(seconds: float) -> None:
    end = time.monotonic() + seconds
    while not ((MAC / "since").exists() and is_open()):
        if time.monotonic() > end:
            sys.exit("Vein has not opened yet, because this Mac is busy. Try look in a minute.")
        time.sleep(0.2)


def wake() -> None:
    """Opens Vein for its command, as that would do by itself."""
    if is_open():
        return
    if not (MAC / "since").exists():
        sys.exit("This Mac is not there yet. Try again in a minute.")
    (MAC / "open").write_text("--background")
    wait_for_vein(30)


def keep() -> None:
    """Runs beside the person: opens Vein when they ask for it, and clears up after the last command."""
    signal.signal(signal.SIGTERM, lambda *_: sys.exit())
    environment = json.loads((MAC / "keeper").read_text())
    vein: subprocess.Popen[bytes] | None = None
    try:
        while (MAC / "keeper").exists() and time.time() - (MAC / "keeper").stat().st_mtime < FORGOTTEN_SECONDS:
            if (MAC / "open").exists() and (vein is None or vein.poll() is not None):
                how = (MAC / "open").read_text().split()
                (MAC / "open").unlink()
                vein = subprocess.Popen([VEIN, *how], env=environment, cwd="/", stdin=subprocess.DEVNULL)
            if vein and not (MAC / "since").exists() and is_open():
                if (SUPPORT / "tuning.json").exists():
                    record_before()
                (MAC / "since").touch()
            time.sleep(0.2)
    finally:
        if vein and vein.poll() is None:
            vein.kill()
            vein.wait()
        clear()


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="person", description=__doc__, epilog=HELP, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")
    begin = commands.add_parser("start", help="sit down at a Mac and open Vein")
    begin.add_argument(
        "--new", action="store_true", help="it has never seen Vein; without this Vein has been used on it"
    )
    begin.add_argument(
        "--network", type=float, default=100, metavar="MBIT", help="speed of the network, 0 for none (100)"
    )
    begin.add_argument(
        "--chip",
        default="",
        metavar="NAME",
        help='what the Mac says it has, such as "Apple M5"; Vein is as fast as here',
    )
    begin.add_argument(
        "--without-model",
        action="store_true",
        help="it has neither the model nor a network, so Vein opens sooner but cannot transcribe",
    )
    begin.add_argument(
        "--microphones",
        default="own",
        metavar="NAMES",
        help='those connected at the start, such as "own,usb", or "" for none',
    )
    begin.add_argument("--pictures", metavar="FOLDER", help="where the pictures go; without this they go with the Mac")
    for name, (help_text, count, takes) in COMMANDS.items():
        one = commands.add_parser(name, help=help_text, usage=f"person {name} {takes}")
        if count:
            one.add_argument("words", nargs=count, help=argparse.SUPPRESS)
    commands.add_parser("stop", help="end it, and leave nothing")
    if sys.argv[1:] == ["keep"]:
        return keep()
    if sys.argv[1:] == ["wake"]:
        return wake()
    a = parser.parse_args()
    if a.command == "start":
        start(a)
        a.command, a.words = "watch", ["3"]
    if not (MAC / "keeper").exists():
        sys.exit("There is no Mac here. Begin with start.")
    if a.command == "stop":
        (MAC / "keeper").unlink()
        end = time.monotonic() + 10
        while MAC.exists() and time.monotonic() < end:
            time.sleep(0.1)
        # Nobody keeps it if it never opened.
        return clear() if MAC.exists() else None
    os.utime(MAC / "keeper")
    words: list[str] = getattr(a, "words", [])
    if a.command in ("drop", "choose"):
        words = [give(w) for w in words]
    if a.command in ("play", "say"):
        words = [sound(words[0])]
    if a.command == "release":
        (MAC / "release").write_text(words[0])
        a.command, words = "watch", ["5"]
    if a.command == "open" and not is_open():
        (MAC / "open").touch()
        wait_for_vein(30)
        a.command, words = "watch", ["3"]
    if not is_open():
        sys.exit("Vein is not open.")
    wait_for_vein(30)
    said = ask(a.command, *words) or "Vein has quit."
    os.utime(MAC / "keeper")
    sitting = int(time.time() - (MAC / "since").stat().st_mtime)
    print(f"{said}\nYou have been sitting here for {sitting // 60} min {sitting % 60} s.")


main()
