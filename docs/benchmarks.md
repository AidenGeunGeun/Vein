# Vein benchmarks

**A 55-minute Korean class took 10.3 seconds on an M4 Pro.** That's from audio already in memory to text, with the model loaded.
Vein took just over 31 seconds on the GPU alone. [How the Neural Engine helps](engine.md).

[Other Macs](macs.md) · [Memory](#memory) · [Accuracy](#accuracy) · [What Vein gets wrong](#what-vein-gets-wrong) · [Run it again](#run-it-again)

## Speed

Every engine ran Cohere Transcribe 2. Bits per weight are shown for the encoder (sound) and decoder (text).
Error rates count insertions, omissions and substitutions per reference character on the class (CER) and per reference word on the call (WER).

| Engine | Bits | Korean 5 s | Korean 35 s | Korean class, 55 min | English call, 55 min | CER | WER |
|---|---|---:|---:|---:|---:|---:|---:|
| Vein, both units | 8 / 4 | 63 ms | 291 ms | 10.3 s, 10.3 s | 9.7 s, 9.8 s | 12.88% | 5.84% |
| transcribe2kr.cpp | 8 / 8 | 106 ms | 440 ms | 26.0 s, 25.9 s | 25.0 s, 24.8 s | 12.69% | 5.89% |
| Vein, GPU alone | 8 / 4 | 62 ms | 418 ms | 31.1 s, 31.2 s | 30.6 s, 30.6 s | 12.99% | 5.87% |
| cohere-metal, tuned tiles | 8 / 4 | 75 ms | 493 ms | 46.5 s, 46.5 s | 43.9 s, 44.2 s | 12.80% | 5.90% |

On the class, Vein with both units was 2.5 times as fast as transcribe2kr.cpp and 4.5 times as fast as cohere-metal, with similar error rates.
It also used about a third of the energy of Vein on the GPU alone: 205 joules on the GPU and 60 on the Neural Engine, against 764 on the GPU.
**On a 5-second clip the lead is small:** 62 or 63 ms against 75 for cohere-metal. Vein leaves such a clip to the GPU, also in the first row.

- **Mac:** M4 Pro, 16 GPU cores, 48 GB, macOS 27.4, Xcode 27. Other programs used 9 to 18% of GPU time and about 7 to 10 of the 12 CPU cores.
- **Audio:** a [YODAS2 class](https://huggingface.co/datasets/espnet/yodas2.1) with manual captions and an
  [Earnings-21 call](https://huggingface.co/datasets/Revai/earnings21) with a verbatim transcript.
  [The short clips](../bench/clips.py) are continuous excerpts from the class, cut at pauses.
- **Timing:** one command warmed up each engine in both languages and kept all four loaded. For each recording they took turns in order,
  then in reverse. The table gives the median of ten runs per short clip and both times for each full recording.
- **Settings:** the Vein of 24 December 2026 ran 36 encoder layers on the Neural Engine in the first row, except at 5 s.
  transcribe2kr.cpp used the Neural Engine then the GPU. We [tuned cohere-metal's tile sizes](../bench/patches/cohere-metal-2b-tiles.patch)
  for this model, changing how much of a matrix the GPU processes at once.
- **Text:** we gave every engine the language and asked for `verbatim` (keep every word). In a separate run with automatic language
  detection and the app's `clean` mode (drop fillers and false starts), Vein took 10.6 s for the class.
- [Revisions](../bench/setup.sh) · [Protocol](../bench/run.py) · [Samples](../bench/results.jsonl) under `12-24 12:56:34`

### Eight more engines on the same class

One or two runs per engine, fastest settings tried. The first six took turns with Vein on 23 and 24 December 2026.
We timed the last two outside the script on 26 December. Small differences across runs mean little on a busy Mac.

| Engine | Encoder / decoder bits | Time |
|---|---|---:|
| cohere-transcribe-mlx | 8 / 8 | 44.7 s |
| MLX Turbo | 4 / 8 | 58.2 s |
| CrispASR | 4 / 4 | 63.9 s |
| mlx-audio | 4 / 4 | 65.7 s |
| transcribe.cpp | 4 / 4 | 75.2 s |
| cohere-asr.c | 16-bit floating point | 115.4 s |
| [utawaku-asr-cohere-fast](https://github.com/gcnwm/utawaku-asr-cohere-fast) `797ee42` | bfloat16 / 8 | 41.6 s |
| [tsplash](https://github.com/pycxxx/tsplash) `6ee66a7` | 8 / 8 | 44.4 s |

### What the comparison leaves out

We didn't time the 8-bit weights of mlx-audio, MLX Turbo, transcribe.cpp or CrispASR, or transcribe2kr.cpp with its encoder on the GPU.
The [benchmark](../bench/engines.py) capped CPU work at six threads. transcribe2kr.cpp, transcribe.cpp and CrispASR normally use eight
to extract features from the sound. We also limited mlx-audio's cache of freed buffers to 4 GB.

We haven't timed [TranscribeKit](https://github.com/zlichtman/TranscribeKit),
[cohere-transcribe-rs](https://github.com/tyrchen/cohere-transcribe-rs), FlashASR, TypeWhisper's Metal engine, Glade or Argmax's CohereKit Pro.
In rough trials ane-dictate and cohere-ane took about two minutes for the class. We left out about twenty other apps and ports
that use an engine above or report no faster times.

## Memory

**On an 8 GB M1, Vein 0.2.2 peaked at 3.41 GB.** It held 0.20 GB 25 seconds after the transcript appeared.
[JTCorrin][m1] ran each version once on 1:02:39 of audio from one device with everyday apps open, seven GPU cores and macOS 27.3.1.

| 8 GB M1 | Neural Engine layers | Time including loading | Peak memory pressure | Swap added during transcription |
|---|---:|---:|---|---:|
| 0.1.5 | 40 | 38.7 s | Critical | 1.3 GB |
| 0.2.2 | 45 | 31.1 s | Warning | None |

**Tuning is the exception.** Loading all the weights to time the GPU alone took 4.96 GB and briefly caused critical pressure. Since 0.2.3
a Mac with less than 16 GB tunes itself when Vein is installed and when macOS changes, but no longer after each update of Vein.

On the 48 GB M4 Pro we forced each memory policy in turn with 36 layers on the Neural Engine and 1:02:39 of sound per device.
With two devices, Vein transcribed the microphone and the Mac separately. The second reading is 23 seconds after transcription.

| Memory policy | Devices | 0.2.1 peak | 23 s later | 0.2.2 peak | 23 s later |
|---|---|---:|---:|---:|---:|
| Below 16 GiB | One | 5.48 GB | 0.94 GB | 3.37 GB | 0.11 GB |
| Below 16 GiB | Two | 6.41 GB | 0.99 GB | 3.79 GB | 0.17 GB |
| 16 GiB or more | One | 5.47 GB | 2.92 GB | 4.82 GB | 2.65 GB |
| 16 GiB or more | Two | 6.40 GB | 3.12 GB | 5.08 GB | 2.72 GB |

[The memory sampler](../bench/memory.sh) counts modified memory, file pages locked in RAM and Neural Engine memory, excluding what
macOS can reclaim. Use a separate copy of the model when measuring: pages another process has locked count too.

## Accuracy

**Cohere's original weights.** On the [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard)
on 23 December 2026 (v1.21.0), Cohere Transcribe 2 averaged 4.97% word errors across nine English sets. That's seventh of 91 and
first among open models that aren't several models combined. On whole recordings it placed third of 19 at 9.00%, behind Otter (8.19%)
and ElevenLabs (8.45%). In Korean it placed second of 40 at 3.79% character errors, behind Microsoft (3.75%).

On 3,000 clips of spontaneous Korean from KsponSpeech, [Baryon Labs](https://huggingface.co/spaces/baryonlabs/open-ko-s2s-leaderboard)
reports 8.9% character errors for Cohere Transcribe 2, 9.6% for Qwen3-ASR-1.7B, 11.1% for Cohere Nano and 11.7% for Whisper large-v3-turbo.

**[Vein's smaller weights](../tools/pack/model-page.md#what-was-changed)** changed individual words but barely moved error rates
on four test sets, with a small increase in English word errors.

### Automatic language detection

**The mean error rate was 3.7% with or without the language supplied.** We used the first 50 test clips per language from
[FLEURS](https://huggingface.co/datasets/google/fleurs) on the GPU alone in `verbatim` mode on 24 December 2026. Rates are percentages,
by character for Japanese, Korean and Chinese and by word elsewhere. [Scoring](../tools/eval/metrics.py) keeps bracketed text that
speakers read aloud, except in English, where it follows the leaderboard.

| Language | ar | de | el | en | es | fr | it | ja | ko | nl | pl | pt | vi | zh | Mean |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Given | 8.8 | 2.7 | 4.4 | 4.5 | 1.8 | 2.9 | 1.3 | 2.8 | 2.0 | 5.0 | 2.8 | 2.5 | 3.0 | 7.3 | 3.7 |
| `auto` | 8.8 | 2.7 | 4.5 | 4.3 | 1.8 | 2.9 | 1.3 | 2.8 | 2.0 | 4.9 | 2.9 | 2.5 | 3.0 | 7.4 | 3.7 |

On 1,121 [HiKE](https://huggingface.co/datasets/thetaone-ai/HiKE) clips that mix Korean and English, `auto` instead of a set language
changed the error rate from 13.86% to 14.18% (95% interval for the difference: −0.27 to +0.87 percentage points).
It fell from 15.16% to 14.25% on the 533 clips with more Korean than English words and rose from 12.69% to 14.11% on the other 588.
This `verbatim` test counted Korean syllables and English words and used [cohere-metal's published weights][bundle].

## What Vein gets wrong

- **[Words twice or missing at a cut](https://github.com/AidenGeunGeun/Vein/issues/6).** Parts of up to 35 s overlap by 2 s.
  Once or twice an hour in testing, two spellings survived the join: “on the 21 twenty-first”. At one or two of 57 Japanese joins,
  the model dropped a sentence or made up its ending.
- **[Words nobody said](https://github.com/AidenGeunGeun/Vein/issues/8).** Half a second of quiet noise became a Japanese sentence.
  Vein checks isolated sentences again with less sound around them. It removed 42 of 48 inventions from different starting points in
  that recording. It can still invent the end of an unfinished sentence. The check removed no real words in 7 hours of recordings
  and 11 hours of speech over noise and music, but a voice less than 10 decibels above a quiet room might be lost.
- **Under a second.** Room noise alone produced words in 18 of 27 quarter-second clips and 5 of 27 half-second clips in PyTorch
  with the [published weights][bundle]. Even Cohere's original model in full precision answered 320 zero samples with “Mm-hmm.”
- **A word on repeat.** The model can repeat a word for half a minute, losing the speech underneath. Vein tries shorter pieces.
  None of about 90 loops from one lecture recurred in the pieces. Deliberate repetitions survived in 62 of 64 synthesized examples.

### Unsupported languages

**Vein can still write nonsense without a warning.** It warns when the model is unsure of most of its words, or when at least one in ten
parts reaches the decoder's text limit on the first pass. We cut FLEURS test clips, joined with 0.8 s of silence, into recordings and gave them to
Vein 0.2.3 with `auto`:

| Language | Warned, of 20 recordings of 12 s | Warned, of 3 of 2 min |
|---|---:|---:|
| Swedish | 16 | 3 |
| Romanian | 15 | 3 |
| Czech | 11 | 3 |
| Russian | 10 | 3 |
| Hindi | 8 | 1 |

In languages that it knows it gave one false warning in 315 recordings, on a sentence that mixes Korean and English. Recordings with less than
3 s of words only have the text limit to go by, and on ten parts or fewer, hitting that once can also trigger a false warning.

### Both sides of a call

**Use headphones to keep the two sides apart.** When the microphone picks up the [loudspeakers](https://github.com/AidenGeunGeun/Vein/issues/7),
Vein mixes the sides. It chose correctly on 9 of 10 recordings from the [echo cancellation challenge](https://github.com/microsoft/AEC-Challenge)
after two adjustments to the rule on that material.

We built eleven three-minute conversations from recorded and synthesized speech. When both sides talked the whole time, a mix lost
38.8% of the Mac's text and 40.7% of the microphone's. With separate tracks the error rates were 5.5% and 9.2%, even counting
substitutions and insertions as well as omissions.

### Word times

Without long pauses, word starts fell within 80 ms of Cohere's own estimates for all but 2 of 6,575 words with both units and
all but 2 of 6,977 on the GPU alone, across 14 languages. With pauses added to FLEURS and both units running, 9 of 289 first words
were over 0.2 s late and 5 over 0.5 s early relative to when the sound got loud. Another 80 were missing.
**Next to an omitted sentence a word can be 15 s off.**

## Files from other programs

In three-minute tests on the GPU alone, the app read M4A, MP4, MP3, Ogg, FLAC, WAV, AIFF, AU and W64, mixing tracks at their playback times.
It refused WebM, MKV, FLV, WMA and AVI. Vein can mark missing audio or an interrupted file, but damage inside a headerless MP3 or an Ogg
can silently shift everything that follows. It also missed cuts in a transport stream, between MP3 frames and in a WAV with no length.

## Run it again

Use an M1 to M5 Mac with Xcode, CMake, ffmpeg, uv and [Blood on your PATH](../CONTRIBUTING.md#building). Open Vein and wait for all
downloads, including the Neural Engine models. From the repository root:

```sh
make
bench/setup.sh ../rivals audio
bench/setup.sh ../rivals 'Vein both units'
bench/setup.sh ../rivals 'cohere-metal tuned'
bench/setup.sh ../rivals transcribe2kr.cpp
export VEIN_BENCH=../rivals
$VEIN_BENCH/venv/bin/python bench/run.py compare $VEIN_BENCH/results/compare.jsonl \
  'Vein both units' 'cohere-metal tuned' transcribe2kr.cpp
PYTHONPATH=tools uv run --project tools python bench/table.py $VEIN_BENCH $VEIN_BENCH/speech
```

This runs **your checkout** against fixed revisions of the other engines. `run.py` adds Vein on the GPU alone.
The last command updates `bench/results.jsonl` in your checkout and prints tables with a row for each run.

[m1]: https://github.com/AidenGeunGeun/Vein/issues/3#issuecomment-8218709326
[bundle]: https://huggingface.co/Muesli-HQ/cohere-transcribe-2.0-metal-q8q4
