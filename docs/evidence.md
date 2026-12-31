# What is true, and how do we know?

Surveyed 2026-12-23. Measurements here: M4 Pro, 16 GPU cores, 48 GB, macOS 27.4, Xcode 27. Other results come from the linked sources.
Check for newer engines before choosing a target. Some hashes such as 53bdf9c predate Vein's public history.

## Measured here

- Encoding one dispatch from Blood (four Objective-C calls) takes about 140 ns, so encoding cost is not a limit.
- Finding a word needs no index. In 300 invented transcripts of an hour the list follows a letter after 63 to 89 ms, in 600 after 122 to 188, or
  281 where it reads a second time for what a syllable can become. 300 Japanese ones take about 230. The window is busy for at most 19 ms.
- After a kill at 60 s, PCM16 CAF kept all 60 s, PCM WAV 0, AAC in 10 s M4A fragments 52. FLAC and plain M4A would not open.
- Repeated GPU reads: 707 GB/s for 14 MiB, 265 for 40, 219 for 84, 213 for 98, 212 for 2 GiB, below Apple's 273 outside cache (`bench/memory-bandwidth.swift`, four turns, medians, spread up to 17%).
  The decoder's 4-bit weights take 80 MiB, cross-attention keys and values another 7 per part.
- Codex's sandbox (0.170.0) blocks connecting to a Unix socket with `EPERM` and cannot find apps through `open`.

### Speed against the closest opponents, 2026-12-24

**With both units Vein needs 10.3 s for a class of 55 minutes**, 2.5 times as fast as transcribe2kr.cpp and 4.5 times as fast as cohere-metal.
One command alternated loaded engines, sound in memory to text. Clips are medians of 10. Others used 9–18% of GPU time and 7–10 of the 12 CPU cores.

| | Encoder / decoder | Korean 5 s | Korean 35 s | Korean class, 55 min | English call, 55 min |
|---|---|---|---|---|---|
| Vein, both units | 8 / 4 | 63 ms | 291 ms | 10.3 s, 10.3 s | 9.7 s, 9.8 s |
| transcribe2kr.cpp | 8 / 8 | 106 ms | 440 ms | 26.0 s, 25.9 s | 25.0 s, 24.8 s |
| Vein, GPU alone | 8 / 4 | 62 ms | 418 ms | 31.1 s, 31.2 s | 30.6 s, 30.6 s |
| cohere-metal, tuned tiles | 8 / 4 | 75 ms | 493 ms | 46.5 s, 46.5 s | 43.9 s, 44.2 s |

- Vein 53bdf9c used 36 layers on the Neural Engine except at 5 s. Revisions: `bench/setup.sh`. Samples: `bench/results.jsonl`, "12-24 12:56:34".
  The language was given, mode `verbatim`. In another command with the app's `auto` and `clean`, Vein took 10.6 s.
- Korean CER / English WER: Vein 12.99 / 5.87 on the GPU, 12.88 / 5.84 with both units; transcribe2kr.cpp 12.69 / 5.89; cohere-metal 12.80 / 5.90.
- Encoder and decoder at 35 s: Vein 162 and 125 ms with both units, 290 and 125 on the GPU; transcribe2kr.cpp 192 and 242; cohere-metal 367 and 125.
- **Both units also need a third of the energy:** for the class 205 J on the GPU and 60 on the Neural Engine, against 764 on the GPU alone.
- **Eight others are slower still.** One or two runs each on the class, with their fastest settings here: cohere-transcribe-mlx 44.7 s (8 / 8), MLX Turbo 58.2 (4 / 8),
  CrispASR 63.9, mlx-audio 65.7, transcribe.cpp 75.2 (all 4 / 4), cohere-asr.c 115.4 (fp16), and on 2026-12-26 [utawaku-asr-cohere-fast](https://github.com/gcnwm/utawaku-asr-cohere-fast)
  797ee42 41.6 (bf16 / 8) and [tsplash](https://github.com/pycxxx/tsplash) 6ee66a7 44.4 (8 / 8). The last two state speeds only for an M5 Pro.
- **Whole commands against Blood Hex** 4.0.0-beta.5 with this model at 8-bit, Vein 0.1.3, each in a new process, 2026-12-27, medians: 5 s 0.20
  against 0.29 s, 35 s 0.60 / 1.01, 180 s 1.29 / 4.10, class 10.8 / 67.0.

### Memory during transcription, 2026-12-29

**An hour from one device takes 3.4 GB at the peak on a Mac below 16 GiB, against 5.5 in 0.2.1.** The app in `person` on an M4 Pro, 36 layers, 62:39 of
sound per device, with that policy forced.

| GB held at the peak, and 23 s after the transcript | 0.2.1 | 0.2.2 |
|---|---|---|
| Below 16 GiB, one device | 5.48, 0.94 | 3.37, 0.11 |
| Below 16 GiB, two devices apart | 6.41, 0.99 | 3.79, 0.17 |
| From 16 GiB on, one device | 5.47, 2.92 | 4.82, 2.65 |
| From 16 GiB on, two devices apart | 6.40, 3.12 | 5.08, 2.72 |

**The same on a real 8 GB M1,** by [JTCorrin](https://github.com/AidenGeunGeun/Vein/issues/3#issuecomment-8218709326), an hour from one device beside everyday apps, one run each:

| | 0.1.5, 40 layers | 0.2.2, 45 layers |
|---|---|---|
| Time, with loading | 38.7 s | 31.1 s |
| GB held at the peak, and 25 s after the transcript | not measured | 3.41, 0.20 |
| Worst memory pressure | critical | warning |
| Swap added while it transcribed | 1.3 GB | none |

The tuning after an update is the exception: it loads all weights for the GPU alone, held 4.96 GB and reached critical pressure for a moment.

- `bench/memory.sh` adds dirty memory, wired files and the Neural Engine's memory, not what macOS can take back. Clone the model first: pages that another process has wired count too.
- On the M4 Pro, at the peak of the first row, 1.80 GB are the Neural Engine's, 0.76 weights for the GPU (2.23 before), 0.45 graphics, 0.25 the sound (0.87 before). From 16 GiB on
  the GPU keeps all weights for five minutes.
- **The sound was in memory several times:** its array grew by doubling, was copied to cut out silence, and `free` keeps large blocks, which macOS counts as ours. Now there is
  one array, and we map empty pages over it before we free it. `MADV_FREE` left the footprint as it was, and after `MADV_FREE_REUSABLE` macOS didn't count the block when it was used again.
- **The text is the same** in all 14,142 words, and the samples of our own recordings to the bit. Below 16 GiB the ends of eight words moved by 80 ms, in short
  stretches that the Neural Engine now hears again instead of the GPU. A part that repeats itself doesn't bring the weights back either.
- **Speed in alternating turns:** the hour took 11.70 s before and 11.30 now below 16 GiB, and 11.48 twice from there on. The first 5 s after a start took 193 and 228 ms from
  16 GiB on (six pairs). On the GPU alone the long clip was 0.16% slower (32 pairs, 95% interval −0.05 to +0.38).
- Closing one section of the Neural Engine gave back 0.4 GB by the next sample. Opening it again took 94 to 117 ms with the file in the cache.
- An m4a with two audible tracks came out 341 samples (one AAC packet) short in some runs of 0.2.1. We have not found out why.

### When a word is said, 2026-12-26

**Without long pauses a word begins within a frame of 80 ms of where Cohere's own code puts it,** for all but 2 of 6,977 words in 14 languages on
the GPU and all but 2 of 6,575 with both units, and 0.06 s after whisper-large-v3-turbo in the median (1,033 words of a Korean lecture and English
reading). Of the 145 words that Vein puts more than 0.3 s later than whisper, 129 follow silence, which whisper counts to them.

- In FLEURS with 0.4–4 s pauses added, first words began 0.03 s before the sound got loud (median). With both units 9/289 were over 0.2 s late, 5 over 0.5 s early (one by 3.3 s), 80 more absent.
  **Beside an omitted sentence, a word can be 15 s off.** Cohere puts about one in ten first words in the pause. Vein limits frames of silence up to a hundred times larger than others.

### Five sections, and the form for M1 to M3, 2026-12-25

**Layers 37 to 45 on the Neural Engine move no error rate by more than 0.11 points, and neither does leaving out the 8-bit inputs.** Every clip went
through the Neural Engine of the M4 Pro. Cohere's original in fp32 has 4.00, 4.39, 13.95 and 20.19 on the four sets.

| Error rate (%) | 8-bit inputs, 36 layers | 45 | fp16 inputs, 36 layers | 45 |
|---|---|---|---|---|
| FLEURS Korean, CER | 3.99 | 4.00 | 3.99 | 3.99 |
| FLEURS English, WER | 4.49 | 4.46 | 4.50 | 4.48 |
| HiKE, MER | 13.92 | 13.92 | 13.96 | 13.88 |
| Lecture parts, CER | 20.23 | 20.18 | 20.12 | 20.15 |
| Time for a part of 35 s | 90 ms | 112 ms | 118 ms | 146 ms |

- **On the M4 Pro more than 36 layers gain nothing.** Korean and English recordings of an hour took 10.7 and 10.2 s with 36, 10.6 and
  11.3 with 38, 12.8 and 12.8 with 45 (medians of three turns, busy Mac). On a [cool M1](https://github.com/AidenGeunGeun/Vein/issues/3) 43 beat 40 by 9.5% on average.
- Neural Engines before the M4's multiply int8 by int8 no faster than fp16: both 18.6 trillion operations a second on an M3, 35.2 and 18.6
  on an M4 ([Hoxton Macs](https://www.hoxtonmacs.co.uk/blogs/news/your-mac-has-a-hidden-ai-chip-developers-are-finally-unlocking-it)).

### The search for the fastest settings, 2026-12-25

**36 layers won on both 55-minute recordings.** With 36, 35, 34 and 32 the Korean class took 11.2, 11.5, 11.9 and 13.2 s, the English call
11.1, 11.2, 11.5 and 12.4 (medians of four, busy GPU). At half Neural Engine speed, 26 to 28 layers took 8.2 to 8.4 s for half an hour of the class.

- **Shorter tuning, 2026-12-28.** Nine parts find the same fastest split as 18: 36 layers, 27 at half Neural Engine speed, 22 at a third (simulated slowdowns). In the app
  `vein tune` took 12 s instead of 18 to 20. On the fanless 8 GB M1 `keep` took 37 s instead of 151 and no longer throttled.
- **Two equal settings:** one won all three turns in 1 of 8 races. So `keep` takes five turns on different sound; three races of equal settings kept nothing.
- The Neural Engine pays from 15 s: GPU alone / both, 139/155 ms at 12 s, 168/171 at 14, 202/187 at 17 (Korean, medians of five turns). Four tunings chose 15 s and two 10.
- **Wrong text:** over 50% of a part's letters wrong. Correct parts differed by at most 19%, parts swapped within a language by at least 74%.

### What 8-bit and 4-bit do to the words

| Clips whose text equals the original in fp32 | 8-bit encoder, original decoder | 8-bit encoder, 4-bit decoder |
|---|---|---|
| FLEURS Korean, 382 | 382 | 364 |
| HiKE, Korean with English, 1,121 | 1,098 | 938 |
| Online lectures, 177 chunks | 171 | 129 |
| FLEURS English, 647 | | 597 |

- Measured with the weights published for cohere-metal, below "the published bundle". **The 4-bit decoder changes the words, not the 8-bit encoder**: 82 English terms on HiKE
  against 9. About as many changes help as hurt, so error rates do not move: HiKE MER 13.95 and 13.87, FLEURS CER 4.00
  and 3.99, original and bundle. FLEURS English is the exception, with a small loss: WER 4.39 and 4.48, 95% interval of the
  difference 0.01 to 0.17.
- **Why the encoder is not 4-bit.** Plainly rounded it saves 0.8 GB, but it is slower on the GPU, 45.6 ms against 42.7 for 5 s and 327 against
  301 for 35 s (not alternated), and a little worse on HiKE: MER 14.16 against 13.86 (95% interval +0.03 to +0.60).
- Vein gives the text of the same weights in PyTorch fp32 on 1,679 of these 1,680 clips with the plain multiply.
- **Since 2026-12-24 Vein's model is made from Cohere's original by `tools/convert`,** the Neural Engine's encoder too. 0.03% of its numbers differ
  by one level from the published bundle's. On the GPU it scores FLEURS Korean CER 3.98, English WER 4.48, HiKE MER 13.84, lecture parts CER
  20.11. Made again in a clean home, weights, graph and clip are the same bytes.

### Fourteen languages

The first 50 clips of FLEURS test in each language, verbatim, on the GPU, 2026-12-24. The last row is
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp/blob/HEAD/docs/models/cohere-transcribe-2.0.md) at 8-bit on
the whole test set, so the two show whether something is broken and do not compare engines.

| Error rate, % | ar | de | el | en | es | fr | it | ja | ko | nl | pl | pt | vi | zh | Mean |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Vein, language given | 8.8 | 2.7 | 4.4 | 4.5 | 1.8 | 2.9 | 1.3 | 2.8 | 2.0 | 5.0 | 2.8 | 2.5 | 3.0 | 7.3 | 3.7 |
| Vein, `auto` | 8.8 | 2.7 | 4.5 | 4.3 | 1.8 | 2.9 | 1.3 | 2.8 | 2.0 | 4.9 | 2.9 | 2.5 | 3.0 | 7.4 | 3.7 |
| transcribe.cpp | 9.2 | 3.3 | 5.3 | 3.3 | 2.9 | 3.7 | 2.0 | 3.1 | 4.1 | 4.5 | 3.7 | 3.5 | 4.2 | 7.6 | 4.3 |

- Letters for ja, ko and zh, words for the others. Whisper's normalizer drops what stands in brackets, which the speakers read
  aloud. We keep it, except in English, where the leaderboards drop it.

### Silence, breaks and the end of a recording

The published bundle's weights in PyTorch, Korean unless it says otherwise. Room noise is stretches of lectures, a school
class and an English call in which nobody speaks, at least 15 dB under the speech, joined to the length needed.

- Room noise alone gave no word in any of 27 parts each of 1, 2, 5 and 34 s. Twenty seconds of it around speech added one letter in 84 texts.
- **But the model can make up a sentence where only the room is left, so Vein asks again there** (Vein, 2026-12-26). In a real recording a low sound
  of half a second became a Japanese sentence, and other ones when the recording began at 48 other moments. A whole sentence without a word in the second
  before and after it goes if nothing there stands out of a silent room, and one of three hearings, with 0.5, 0.75 and 1 s around it, gives no word. That
  took 42 of the 48. In the others the sentence before had no full stop, and pieces stay: words with a wrong time lie in a pause too. **No real words
  went in 7 h of recordings and 11 h of sentences and remarks over noise and music**, but a voice less than 10 dB over a silent room might. A sentence
  that breaks off can still get a made-up end.
- **A part shorter than 1 s is unreliable.** Room noise alone gave a word in 18 of 27 parts of 0.25 s and 5 of 27 of 0.5 s.
  Cohere's original does it too: in fp32 it says "네." to 320 zero samples, "Mm-hmm." in English.
- **So no recording should end in a short part.** Cohere's rule leaves less than 1 s at the end of 0.27% of recordings and less than 3 s at the end of
  2.7% (43,930 random stretches of 35 to 300 s). In 22 lecture stretches cut that way the last part's words were right in 10, and in 16 with 3 s or more.

### Files of other programs, 2026-12-24

Three minutes through the app, GPU alone. Changes are not errors: on the 55 min class CER was 12.92 (wave), 12.86 (m4a), 12.63 (VBR mp3).

| Kind of file | Read | Letters that differ |
|---|---|---|
| m4a and mp4 with AAC, HE-AAC, Opus, AC-3 or Apple lossless, also in fragments; mp3 of any rate; Ogg, FLAC; 5.1 | whole | 0.4 to 3.5% |
| wave of 8 to 48 kHz, PCM, µ-law, ADPCM, float, RF64; AIFF, AU, W64 | whole | 0.0 to 5.8%, the most at 8 kHz |
| a name that lies (mp3 as `.m4a`), no ending, emoji, 253 bytes, Korean as separate letters | whole | 0.0 to 2.2% |
| a movie with two sound tracks, one that starts late, one cut in an editor without encoding again | whole, tracks mixed, at the player's times | 36% where two people talk all the time at once |
| any of these cut at 60%; two files joined; a sample rate that changes inside | as far as it goes, the rest marked missing | up to the cut 0.1 to 1.7% |
| an mp3, AAC or Ogg stream without a length in it, cut | as far as it goes, with `ended: "Interrupted"` | up to the cut 1.0 to 2.9% |
| webm, mkv, flv, wma, avi, pdf, text, empty, random bytes | refused | |

- `ExtAudioFile` silently read just the first track, 40 of 120 s of an edited movie and 1 of 180 s of FLAC in Ogg. AVFoundation played it all
  (class m4a: 1.81 vs 1.39 s, five turns, no extra memory). It loses 3 dB at 6.4 kHz going to 16 kHz, so we filter from 48 kHz ourselves.
- Reading AAC in parallel pieces that share files and buffers took 0.24 instead of 1.43 s for 53 min (medians). No shift at 106 joins; error 58 dB down, AAC itself 33.
  On `lecture-test` as one m4a, Korean verbatim CER went from 16.44% to 16.30% (36 layers). In stereo on the GPU alone it stayed
  16.45%: same text, times varied even on the old reader. In AVFoundation `alwaysCopiesSampleData = NO` gained nothing.
- **Without a mark** remain damage in the middle of an mp3 without a header (177.3 of 180 s read) or of an Ogg (173.6 of 180 s), which
  moves what follows forward, a cut MPEG transport stream, an mp3 cut exactly between two frames, and a cut wave without a length in it.
- **A click on a time plays what the text says there,** within 0.1 ms near the end of 42 of these files and of an hour as m4a, wave, mp3 and
  mp4. Not in one that ffmpeg joined from 88 AAC files: each joint claims 93 ms more than it holds, so that a time plays 8 s early after 75 min.
- 8,700 files of 19 kinds, changed at random, never stopped the reader. A `.qta` with layers or spatial sound **has not been tried**.

### Where two parts meet, 2026-12-24

**A part now hears two seconds of the next one, and the two texts are laid over each other there. That takes away nearly every false
full stop and capital, for about half a second more on a class of 55 minutes.** Before, Vein cut side by side like Cohere.

| | Seams, before and now | False full stops | False capitals |
|---|---|---|---|
| English call, 55 min | 101, 102 | 40, now 1 | 51, now 2 |
| Korean class, 55 min | 99, 101 | 26, now 2 | none |
| Nine Korean lectures, 2.2 h | 237, 242 | 24, now 4 | 1, now 3 |
| Japanese, Chinese, German and Arabic from FLEURS test, 71 min, and a video with music, 4 min | 136, 137 | 33, now 4 | 14, now 0 |

- False means that most other runs, whose cuts lie at least 5 s away, write it otherwise. Only the lectures and Arabic were kept for the end.
- A number or English word written two ways still stands twice once or twice an hour ("on the 21 twenty-first").
  At one or two of 57 Japanese seams, before and now, the model drops a sentence cut off by the seam or makes up its end.

### Both sides apart, 2026-12-26

Eleven conversations of 3 min from FLEURS sentences and short remarks, by `say` and by people. All settings were chosen on others. In letters, or words of
English, the Mac's side / the microphone's. A mix has no sides, so only what its text lacks is counted; apart also counts wrong and invented ones:

| | one mix, as before: lost | apart: wrong, missing or invented |
|---|---|---|
| Korean call, short answers | 7.0 / 8.0% | 8.3 / 2.7% |
| both all the time | 38.8 / 40.7% | 5.5 / 9.2% |
| Korean lecture, 3 remarks | 7.0 / 47.6% | 7.0 / 0% |
| English lecture, 3 Korean remarks | 4.3 / 94.7% | 4.6 / 5.3% |
| English lecture, 1 Korean remark | 3.1 / 100% | 3.6 / 41.4% (4 remarks) |

- **Short remarks between long silences are heard only when they are joined.** A microphone's side heard whole lost all six in two lectures. Joined,
  with a second around each, they are there, in paragraphs that begin 0.2 to 0.5 s before them in the middle, 0.9 at most.
- **Joining loses quiet remarks between louder noises,** so a stretch without a word is heard again alone. Of 15 phrases 10 to 20 dB over their room,
  among noises of Hush-Bench, 14 had a text and 11 the right one. 20 min of such noises alone gave no word.
- **The language of a short remark can be mistaken.** A stretch of the microphone in letters that no language of the Mac has is heard again in each of
  these, and the likeliest text stays: the right language for 12 of 12 phrases by people, 7 of 8 in a real recording and 8 of 12 by `say`. Of 12 clips in
  languages that the Mac wasn't set to, 11 kept their text. In English letters a mistake goes unnoticed.
- **Real loudspeakers** (AEC Challenge, 28 devices; the rule was corrected twice after a first look at them): 9 of 10 recordings were decided right,
  with loudspeakers, without, changing in the middle, or leaking for 24 s. The tenth stayed apart, but no sentence stood there twice.
- **Play from Here** begins 1.5 s before the word in the middle, in 10 min each of a Korean and an English lecture. 14 and 6% of the words had begun
  already. It goes by the length of the text: in nine languages 25 words took 0.7 to 1.7 times as long as their letters count (`to_say`).

### Languages that the model does not know, 2026-12-24

**In a language it knows, the model hardly ever fills the decoder's room.** It did once in two classes of 2 h 22 min
([why](#when-the-model-repeats-itself-2026-12-29)), and not in the 4.7 hours above, cut in 3 to 13 ways, nor in 4.1
hours of LibriVox books in eleven more languages (Vietnamese was not tried) or in two old songs. In others it repeats itself in many
parts, here with `auto`: Russian on Zoom 125 of 174, Czech 10 of 16, Ukrainian 15 of 25, Romanian 4 of 10, Russian 7 of 18, Hindi 2 of 11;
Finnish 4 of 48, Danish 1 of 13, Swedish 1 of 32, Hebrew, Tamil and Latin none.

So when at least one in ten parts hits that limit when it is first heard, Vein says that it may not know the language, also if their pieces
fit. One loop in a recording of up to ten parts, about five minutes, says so too, although the text is right. It says nothing for the languages listed
after Hindi, although their text is wrong too, except the Latin, which is nearly right.

### When the model repeats itself, 2026-12-29

**The model can repeat a word until the decoder is full or for half a minute, and what is said meanwhile is lost. Where the sound is cut decides
whether it does, so Vein hears such a part again in two pieces, and these if need be.** A lecture of four hours had five loops that ended by themselves.

- **It is not our kernels:** PyTorch in fp32 with Vein's weights repeats the same word at the same cut. Its rounded weights do it more
  often: with the start of one noisy part moved in 61 steps of 20 ms, Vein did at 23 and the original at 5. That is one place, not a rate.
- **What somebody really repeats comes back in the pieces, a loop does not.** The pieces repeated none of about 90 loops (30 starts of eight
  sounds of that lecture), but what `say` spoke 4 to 30 times in 62 of 64 sounds. The other two had wrong counts before too.
- **A piece can be silent where the whole part had words,** so it keeps those, the repeated ones once, and the rest is marked as missing. Simulated
  on 104 noisy parts, that brought back 138 letters and added 100 wrong ones. If a piece only leaves out some words, they are lost.
- **Nothing else changes:** no word or time in 100 clips each of FLEURS Korean and English, HiKE and lectures, alone or joined, nor in the long clip.
- Languages that the model does not know take longer: 20 s for ten minutes of Russian (GPU alone), 7 if nothing is heard again.

### Automatic language

The published bundle, verbatim, `auto` instead of the language itself:

| Speech | Language given | `auto` | Difference, 95% interval |
|---|---|---|---|
| Online lectures, 177 chunks, CER | 20.09 | 20.09 | 0.00, −0.12 to +0.14 |
| HiKE, 1,121 clips, MER | 13.86 | 14.18 | +0.32, −0.27 to +0.87 |
| of these, 533 with more Korean than English words | 15.16 | 14.25 | −0.90, −1.40 to −0.45 |
| and the other 588 | 12.69 | 14.11 | +1.42, +0.36 to +2.37 |

## Accuracy of the model itself

- [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard) v1.21.0, 2026-12-23, Cohere's own weights: 4.97% WER on average
  over nine English sets, 7th of 91 and first of the open models that are not several in one. Over whole recordings 9.00, 3rd of 19 behind Otter
  (8.19) and ElevenLabs (8.45). Korean CER 3.79, 2nd of 40 behind Microsoft (3.75). What Vein's smaller weights change is
  [above](#what-8-bit-and-4-bit-do-to-the-words).
- Spontaneous Korean, 3,000 KsponSpeech clips: Cohere Transcribe 2 8.9% CER, Qwen3-ASR-1.7B 9.6%, Cohere Nano 11.1%,
  Whisper large-v3-turbo 11.7% ([Baryon Labs](https://huggingface.co/spaces/baryonlabs/open-ko-s2s-leaderboard)).

## Speed on other chips, measured by others

Seconds of sound in a second. Only rows of one source on one machine compare.

- M5 Pro: [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) 152 on LibriSpeech with an 8-bit encoder and a 4-bit decoder,
  [mlx-audio](https://github.com/pratikgx/local-ai-field-notes/blob/main/notes/2026-12-07-cohere-transcribe-2.md) 100 at 8-bit and 113 at 4-bit on an hour,
  utawaku-asr-cohere-fast 295 on ten minutes, tsplash 342 on eight clips of 31 s at once.
  M5 Max: [cohere-asr.c](https://github.com/antirez/cohere-asr.c) 74 at fp16.

## Matrix hardware in the GPUs of M5 and M6

An M4 Pro has none. Rate of one multiply through Metal's `matmul2d`, against fp16 on the same chip, read on 2026-12-24
([Precisit](https://precisit.com/en/blog/apple-matrix-formats), 2026-10-08):

| Operands | M5 | M5 Max | M6 |
|---|---|---|---|
| int8 × int8 | 2.03 | 1.87 | 1.98 |
| int8 × int4 | 1.76 | 1.53 | 1.73 |
| FP8 × FP8 | 1.08 | 1.01 | 2.08 to 2.17 |
| FP4 × FP4 | 0.93 | 0.89 | 1.08 |

- Short bursts of one operation, not a model. For M5 [arXiv 2611.00486](https://arxiv.org/pdf/2611.00486) agrees: FP8 0.97 to 1.00, FP4
  0.78 to 0.85, int8 × int8 1.91 to 1.97. So with inputs in int8 both chips are fast. fp16 with 8-bit weights alone gains nothing.
- On an M6 the first load of Whisper's encoder on the Neural Engine wrote 44 GB before it was stopped, an open fault of Apple's compiler
  ([coremltools 2913](https://github.com/apple/coremltools/issues/2913)). Nobody has tried Vein's encoder there.

## Agents and command lines

- On multi-step tasks, a command line learned from its help cost 1.6 to 2 times a curated MCP server. With a 1,100-token command
  sheet, the stronger model showed no detectable difference ([arXiv 2612.25155](https://arxiv.org/html/2612.25155v1)).
- Three agents that knew only what Vein is wrote what they would type for 16 tasks (2026-12-25). Vein's commands have the names that all of them used.
- One long output is cut after 30,000 characters in [Claude Code](https://code.claude.com/docs/en/tools-reference) and in the middle of 10,240
  bytes in Antigravity 1.6.4 (tried here), both with the rest in a file. Cursor loses what lies between 20,000 and 40,000 characters
  ([staff](https://forum.cursor.com/t/the-20k-40k-character-loss-zone-for-the-shell-tool/163017)). An hour of a Korean lecture is 70 to 110 KB.
- The same three with the command alone, 13 tasks over 20 recordings (2026-12-25): none of 323 commands was refused for a name or an option, and what was asked was done.
