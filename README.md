<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/banner-dark.png">
  <img src="docs/pictures/banner-light.png" alt="Vein, a stupidly fast transcriber for your Mac. A 55-minute class in 10 seconds. Nothing leaves your Mac. Written in Blood.">
</picture>

Vein turns hours of recordings into text you can read, search and listen along to. Give it a lecture, a call or a voice memo, or record one.
Each transcript is a Markdown file in `~/Vein` with a timestamp on every paragraph.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/window-dark.webp">
  <img src="docs/pictures/window-light.webp" alt="Vein's window: a list of recordings, and the transcript of a lecture that is playing">
</picture>

## Install

Download `Vein.dmg` from the [latest release](https://github.com/AidenGeunGeun/Vein/releases/latest) and drag Vein to Applications, or:

```sh
brew install --cask aidengeungeun/tap/vein
```

On first launch it downloads the model, 3.8 to 4.2 GB. Then it measures how fast your Mac can be. You can record and add files all that time.

Requires Apple Silicon, macOS 26 or newer and 7 GB of free disk. On 8 GB it works, but other apps can get slow meanwhile.

## What it does

- **Transcribes** any audio or video macOS plays. Drop files onto the window.
- **Records** system audio and the microphone, each switchable while recording, and transcribes when you stop. What you record
  before the model is there is kept until you ask for its transcript.
- **Understands** Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and
  Vietnamese, and detects the language automatically.
- **Tells your microphone from the Mac's sound** in the transcript, if you use headphones.
- **Exports** subtitles for a video (`.srt`, `.vtt`), or every word with its time (`.json`): File › Export.
- **Plays** from any timestamp you click, and **searches** across all your recordings.

No live transcription, no speaker labels and no summaries.

## How fast

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/speed-dark.png">
  <img src="docs/pictures/speed-light.png" alt="Vein 10.3 s, transcribe2kr.cpp 26.0 s, nine other engines 41 to 115 s">
</picture>

A 55-minute class on an M4 Pro. Every engine runs the same model, [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0).
See [how it was measured](docs/evidence.md#speed-against-the-closest-opponents-2026-12-24) or [run it again](docs/metal-kernels.md#running-the-comparison-again).

**How fast is it on your Mac?** [Run one command and add a line.](CONTRIBUTING.md#everybody-how-fast-is-your-mac)

## How accurate

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/accuracy-dark.png">
  <img src="docs/pictures/accuracy-light.png" alt="Vein's model 4.97%, Microsoft 5.50%, ElevenLabs 5.93%, Google 6.59%, OpenAI 6.80%, Parakeet 7.04%, Whisper 8.24%">
</picture>

Word errors in percent, all 91 models of the [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard) on 23 December 2026.
Vein's model is the most accurate single open one there, and [second of 40 in Korean](docs/evidence.md#accuracy-of-the-model-itself).

## Good to know

- **Vein records this Mac's sound and your microphone** until you turn one of them off, with the two buttons beside the record button.
  It asks for both permissions first, and its window waits until you have allowed them.
- **Vein hears your Mac's own microphone,** also when earbuds are connected. The small arrow beside the microphone button has the others.
- **Muting yourself in Zoom does not mute Vein.** While Vein's microphone is on, it records you. Turn it off there too.
- **If you refused a permission,** click it in Vein's window. System Settings opens at the right list. Allow Vein there, then quit and
  reopen it.
- **Vein updates itself.** Once a day it looks on GitHub for a newer version and says nothing about you. It changes while its window is closed or
  when you press **Update**, and never during a recording. The settings (⌘,) have a switch that turns this off.
- **An interrupted download goes on by itself,** also after you quit Vein and open it again.
- **Your transcripts are in `~/Vein`.** Correct one in any editor, or let your agent do it: the open window follows. Leave the lines between
  the two `---`, the times and `Mic:` as they are. Renaming the file renames the recording.
- **What you remove from a transcript stays in its original.** `~/Vein/Originals` has a JSON file for each, with every word as Vein first heard
  it and its time. Before you share your library, [read what that means](docs/agent-interface.md#the-original).
- **Subtitles have the words from before your corrections,** also those you removed. Vein asks before it exports them, so correct the subtitle
  file as well. Transcripts from before Vein 0.2.0 have no word times to export.
- **Delete a recording in Vein, not in the Finder.** Vein moves the transcript, its original and the sound it recorded to the Trash together,
  and ⌘Z brings them back. In the Finder only the file you delete goes.
- **Transcribing again replaces the text,** with your corrections. The one from before goes to the Trash.
- **Vein's own data is elsewhere.** The model is in `~/Library/Application Support/Vein`, in the folders `model` and `encoder`
  (`encoder-fp16` on an M1 to M3). Leave `recordings` beside them alone: it holds recordings that have no transcript yet.

## For agents

Open Vein's settings (⌘,) and press **Copy prompt**: that is all your agent needs. Everything the app does except playback is available
through `vein`, which explains itself on one page. It can also show you a place in a recording, and read what you have selected. To use it
yourself, unless Homebrew has already put it on your PATH:

```sh
sudo mkdir -p /usr/local/bin
sudo ln -s /Applications/Vein.app/Contents/Helpers/vein /usr/local/bin/vein
vein transcribe lecture.mp4
```

## Build it

The app and engine are written in [Blood](https://github.com/anomalyco/blood), the GPU kernels in Metal. Python converts and measures
models, and is not part of the app.

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh && sh install.sh
xcodebuild -downloadComponent MetalToolchain
git clone https://github.com/AidenGeunGeun/Vein vein-code
cd vein-code
make app && open build/Vein.app
```

Requires Xcode 26 or newer, not only the command line tools. Don't clone into `~/Vein`, where the transcripts are.
[CONTRIBUTING.md](CONTRIBUTING.md) covers how to change and measure Vein.

Questions and bugs go to [Issues](https://github.com/AidenGeunGeun/Vein/issues): see [what to write](CONTRIBUTING.md#reporting-a-fault). Vein is under the [MIT licence](LICENSE);
[NOTICES.md](NOTICES.md) lists what it is built from.
