<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/banner-dark.png">
  <img src="docs/pictures/banner-light.png" alt="Vein, a stupidly fast transcriber for your Mac. A 55-minute class in 11 seconds. Nothing leaves your Mac. Written in Blood.">
</picture>

Vein turns hours of recordings into text you can read, search and listen along to. Give it a lecture, a call or a voice memo, or record one.
Each transcript is a Markdown file in `~/Vein` with a timestamp on every paragraph.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/window-dark.webp">
  <img src="docs/pictures/window-light.webp" alt="Vein's window: a list of recordings, and the transcript of a lecture that is playing">
</picture>

## Install

Download `Vein.dmg` from the [latest release](https://github.com/AidenGeunGeun/Vein/releases/latest) and drag Vein to Applications. On first
launch it downloads the model, 3.8 to 4.2 GB. Then it measures how fast your Mac can be. You can record and add files all that time.

Requires Apple Silicon, macOS 26 or newer and 7 GB of free disk. 8 GB Macs have not been tested yet.

## What it does

- **Transcribes** any audio or video macOS plays. Drop files onto the window.
- **Records** system audio and the microphone, each switchable while recording, and transcribes when you stop. What you record
  before the model is there is kept until you ask for its transcript.
- **Understands** Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish and
  Vietnamese, and detects the language automatically.
- **Tells your microphone from the Mac's sound** in the transcript, if you use headphones.
- **Plays** from any timestamp you click, and **searches** across all your recordings.

No live transcription, no speaker labels and no summaries.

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
- **Your transcripts are in `~/Vein`.** The model is in `~/Library/Application Support/Vein`, in the folders `model` and `encoder`
  (`encoder-fp16` on an M1 to M3). Leave `recordings` beside them alone: it holds recordings that have no transcript yet.

## How fast

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/bars-dark.png">
  <img src="docs/pictures/bars-light.png" alt="Vein 10.3 s, transcribe2kr.cpp 26.0 s, cohere-metal 46.5 s">
</picture>

A 55-minute Korean class takes Vein 10.3 s, [transcribe2kr.cpp](https://github.com/jayl930/transcribe2kr.cpp) 26.0 s and
[cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) 46.5 s. Character error rate is 12.7 to 12.9% for all three. They run the
same model, [Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0), in alternating turns on one Mac (M4 Pro, 16 GPU
cores, 48 GB), model loaded and language given, from audio in memory to text. With the app's settings, where the model detects the
language and tidies the text, Vein took 10.6 s.

Vein and transcribe2kr.cpp use the Neural Engine and the GPU; cohere-metal uses only the GPU, where Vein takes 31 s.
[docs/evidence.md](docs/evidence.md) has the settings and six more engines, all slower than Vein, and
[docs/metal-kernels.md](docs/metal-kernels.md#running-the-comparison-again) how to run it again.

**How fast is it on your Mac?** [Run one command and add a line.](CONTRIBUTING.md#everybody-how-fast-is-your-mac)

## For agents

Open Vein's settings (⌘,) and press **Copy prompt**: that is all your agent needs. Everything the app does except playback is available
through `vein`, which explains itself on one page. It can also show you a place in a recording, and read what you have selected. To use it
yourself:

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
