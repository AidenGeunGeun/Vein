# How fast is Vein on other Macs?

Each line comes from `vein tune` on that Mac. [Add yours](../CONTRIBUTING.md#everybody-how-fast-is-your-mac). "107x" means that 107
seconds of sound become text in a second, with the model loaded.

| Chip | GPU | Memory | macOS | Vein | GPU alone | With the Neural Engine |
|---|---|---|---|---|---|---|
| Apple M1 | 7 GPU cores | 8 GB | macOS 27.3.1 | Vein 0.1.5 | 30x on the GPU alone | 92x with 40 layers on the Neural Engine |
| Apple M1 Pro | 14 GPU cores | 16 GB | macOS 27.3.1 | Vein 0.1.5 | 64x on the GPU alone | 147x with 36 layers on the Neural Engine |
| Apple M4 Pro | 16 GPU cores | 48 GB | macOS 27.4 | Vein 0.1.0 | 107x on the GPU alone | 293x with 36 layers on the Neural Engine |
| Apple M4 Pro | 16 GPU cores | 48 GB | macOS 27.4 | Vein 0.2.0 | 100x on the GPU alone | 270x with 36 layers on the Neural Engine |
| Apple M5 | 8 GPU cores | 16 GB | macOS 27.3 | Vein 0.2.0 | 134x on the GPU alone | 257x with 37 layers on the Neural Engine |

- **On 8 GB:** the M1 took 38.7 s for 1:02:39 of sound, with loading. Vein grew to 2.8 GB, macOS reported critical memory pressure and swapped
  1.3 GB more, with everyday apps open ([issue 3](https://github.com/AidenGeunGeun/Vein/issues/3)).
- The M1 Pro and M5 results come from [discussion 9](https://github.com/AidenGeunGeun/Vein/discussions/9). Both M1 results used the longer benchmark.
- **Don't compare speeds across 0.2.0.** `vein tune` now uses just under five minutes of audio instead of nine. The same engine
  [scored lower on the shorter clip](evidence.md#the-search-for-the-fastest-settings-2026-12-25) on the M4 Pro.
- Vein's kernels were tuned on the M4 Pro. Other chips may have more room for improvement.
- `vein tune` also compares the text with what is said in its clip. "Wrong text" in a line is a fault: Vein then leaves the Neural Engine
  alone, or, where the GPU's text is wrong too, says so over every transcript.

## What Vein begins with

`engine/chips.blood` has settings for every chip from M1 to M6 and number of GPU cores. They are where `vein tune` begins, not where it ends. A row
with `measured` comes from somebody's Mac. The others are arithmetic from an M4 Pro, where a part of 35 s takes 6.0 ms for each layer on the
GPU, 30 ms for its text, and 2.6 ms for each layer on the Neural Engine:

- a layer on the GPU by the chip's arithmetic rate, cores times clock. From the M5 on by 70% of the best published rate of fp16 by int8 on its
  matrix hardware, because Vein's [second kernel](metal-kernels.md#the-second-kernel-for-m5-and-m6) uses that;
- the text by the memory bandwidth that the GPU reached in published tests, or the stated one;
- a layer on the Neural Engine by its published speed in fp16 or int8, whichever its form of the model uses.

The prepared cut is the one where both units would take equally long. Nobody has checked how far off that is, least of all for the Ultras, which
have two Neural Engines, and for M5 and M6. How to better a row is in [CONTRIBUTING.md](../CONTRIBUTING.md#better-settings-for-your-chip).

## Why "no Neural Engine" on an M6

Vein uses the Neural Engine of M1 to M5 and of the A18 Pro only. On an M6 Apple's compiler for it wrote 44 GB to the disk while it prepared the encoder of
Whisper, and went on after the program had ended ([coremltools 2913](https://github.com/apple/coremltools/issues/2913)). Whether it
does so with Vein's encoder, nobody has tried. A chip that Vein does not know is treated in the same way. The list is
`is_known` in `engine/neural/encoder.blood`.
