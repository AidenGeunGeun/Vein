# How fast is Vein on other Macs?

Each line comes from `vein tune` on that Mac. [Add yours](../CONTRIBUTING.md#everybody-how-fast-is-your-mac). "107x" means that 107
seconds of sound become text in a second, with the model loaded.

| Chip | GPU | Memory | macOS | Vein | GPU alone | With the Neural Engine |
|---|---|---|---|---|---|---|
| Apple M4 Pro | 16 GPU cores | 48 GB | macOS 27.4 | Vein 0.1.0 | 107x on the GPU alone | 293x with 36 layers on the Neural Engine |

- Up to 0.1.5 `vein tune` transcribed nine minutes, since then five. That gives lower numbers for the same speed, because the beginning
  and the end, where one unit waits for the other, count for more. Compare only lines from the same side of that.
- Vein's kernels were shaped on this one chip, so others may be further from what their hardware can do.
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
