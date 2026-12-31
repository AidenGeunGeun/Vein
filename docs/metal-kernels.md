# How do we beat the fastest engine on an M4 Pro?

Surveyed 2026-12-23. "Arithmetic" follows from published specifications. "Measured" was run that day on an M4 Pro
with 16 GPU cores and nothing else timed, GPU timestamps and warm clocks. Published speeds and accuracy, and what
the short hashes mean, are in [evidence.md](evidence.md).

## The model's work

- Encoder: 48 layers, width 1280, 8 heads, two SwiGLU feed-forwards of 3840 per layer, convolution kernel 9, 8x
  subsampling. Decoder: 8 layers, width 1024, 8 heads with 4 key-value heads of size 128, feed-forward 3072,
  vocabulary 16,384 tied to the output ([config](https://huggingface.co/CohereLabs/cohere-transcribe-2.0/raw/main/config.json)).

Arithmetic, in billions of multiply-accumulates per chunk:

| Component | 35 s (438 frames) | 5 s (63 frames) |
|---|---|---|
| Subsampling | 4.9 | 0.7 |
| Encoder feed-forward | 620 | 89.2 |
| Attention projections | 137.8 | 19.8 |
| Attention scores and values | 23.6 | 0.5 |
| Convolution | 103.5 | 14.9 |
| Cross-attention keys and values | 9.2 | 1.3 |
| **Before decoding** | **899** | **126** |
| Decoder, per token | 0.14 | 0.14 |

## The ceiling

- **6.4 TFLOPS is the roof for matrix products.** Nominal: 6.46 (16 cores, 128 lanes, 1.578 GHz). Measured with the 8x8
  matrix instruction: 6.39 in fp32, 6.42 to 6.44 in fp16, 6.40 to 6.41 with both at once. The clock hardly lowers it: by the
  driver's counters the GPU spent 60 to 100% of a run at 1.578 GHz and the rest at 1.470, and neither heat nor power held it back.
- So neither fp16 nor mixing precisions makes a product faster. Only computing fewer products does.
- At that roof ordinary multiplication needs 278 ms for a 35 s chunk and 39 ms for 5 s (arithmetic). This is not a lower
  limit: Winograd's form of Strassen's algorithm takes seven block products for eight, which leaves 245 and 35 ms as the
  encoder issues them.
- **The encoder is limited by arithmetic, not memory**: reading all its 8-bit weights once takes 7 ms at 273 GB/s
  (arithmetic), and a multiply that reads the same few weights or inputs again and again is at most 0.5% faster.
- The decoder is limited by memory: at least 0.36 ms per token at 4-bit and 0.55 ms at 8-bit.

## What cohere-metal does on this chip

- It gives int8 weights to Metal 4's `matmul2d`, then scales each output row. On Nano this was no faster than fp16 on
  an M4 Pro: 28.80 ms against 27.94 ms ([PR 11](https://github.com/BradleyFarquharson/cohere-metal/pull/11)).
- The 2B model falls to the default 16x32 tile on two simdgroups, because the tuned table covers only Nano's shapes.
- Gated layers read the same input twice, once for the gate and once for the value.
- Long recordings run one chunk after another; the decoder does not batch chunks.
- It already fuses bias, activation and residual into the multiply, queues decoder steps ahead and picks the next token on the GPU.

## The encoder's multiply

`engine/encoder/multiply.metal` computes all matrix products of the encoder.

- Two simdgroups share a tile of 16 frames by 64 outputs, or 32 gated pairs that read the input once. Each takes half
  of the inputs; they add up in threadgroup memory and finish the outputs, activation and residual included.
- Weights lie in the order the simdgroups read them ([the model file](#the-model-file)) and are unpacked in registers, by the
  instructions that turn four bytes into four halves.
- 16 frames take seven block products for eight. The extra sums run in fp16. Rows keep their own scale until the end:
  rescaling them first cost up to 33% error in single channels.
- Frames that share a product share its rounding, and an overflow. So pairs of groups stay inside a clip, and a clip comes
  out the same whatever it is batched with.
- Sums of four inputs, two frames of two channels, must fit in fp16, which ends at 65,504. The largest was 32,417, in the
  second multiply of layer 45's first feed-forward; the largest single input there was 32,400, and all other multiplies stay
  below 8,000 (335 Korean and English clips, at 62a7b85).
- Rounding is larger than with eight products: the median frame of the encoder's output is off by 0.13 to 0.51%, against
  0.05 to 0.27%, where quantizing to 8-bit moves it by 1.4 to 2.4% (Korean fixtures, 5 to 35 s). Over 1,680 Korean, mixed
  and lecture test clips it changes words in 2, eight products in 1, against the same weights in PyTorch fp32, and error
  rates move by less than 0.01 points. Measured at 75074df, which added the same sums but paired frames across clips.

**A second level of the same idea gains nothing here.** 32 frames then take 49 block products for 64, which saves 28 ms of
products for 35 s (arithmetic). Seven simdgroups with one outer product each were level with one level at 35 s and 12%
slower at 5 s. Four simdgroups that go through the seven in turn were 6% slower at 35 s. So the added fp16 sums and the
traffic through threadgroup memory cost what the products save; which of them weighs more is not measured. Reading 128 rows
of weights at once instead of 64 was 15% slower.

These were slower on the encoder's shapes: `matmul2d` with int8 or with fp16 weights, fp16 weights in memory, expanding
weights to fp16 for each layer, partial sums in fp16, and 32 frames in a tile with one level. So nothing is worth 4 GB of
fp16 weights.

Check a kernel's registers before timing it, in a small program of your own: `MTLPipelineOption` bit 18 makes the driver fill
the pipeline reflection's `performanceStatistics` without running anything. An array of blocks indexed in a plain `for` loop stays in memory and
makes a kernel about 15 times slower; `each` in `layout.h` keeps it in registers.

### What is left above the products

Milliseconds of a 35 s part in a batch of four. Vein's are the best times of single kernels, added up, so they are what the
encoder would take if nothing else used the GPU. In use it took 281 at best.

| | Products at 6.42 TFLOPS (arithmetic) | Vein, added up |
|---|---|---|
| Feed-forwards, gate and value | 113.5 | 122.2 |
| Feed-forwards, back to 1280 | 56.7 | 61.3 |
| Queries, keys and values | 28.4 | 31.0 |
| Attention's scores and values | 7.4 | 9.1 |
| Attention's output | 9.5 | 10.5 |
| Convolution | 28.4 | 31.3 |
| Subsampling | 1.3 | 2.7 |
| **Encoder** | **245** | **268** |

- About two thirds of the 23 ms are the fp16 sums that save the eighth product and the unpacking of the weights, and a quarter
  is the work after the products. This is an estimate from leaving each out of three kernels, before the tile had 64 outputs.
- The sums of the weights cannot be stored ahead: they do not fit into 8 bits, and in fp16 they take 3.5 times the room.
- **Time a kernel in bursts of 1 to 5 ms**, one layer to a command buffer, and take the fastest: it fits between two refreshes
  of the screen and repeats within 0.1%. A whole encoder does not, because windows, browsers and games use the GPU
  meanwhile.

### The second kernel, for M5 and M6

The matrix hardware in those GPUs answers only to `matmul2d`. So `multiply.metal` can also let that add up the products of a
layer's int8 matrices with fp16 inputs; what comes after them is the same code. `--multiply tensor32` or `tensor64` picks it, with 32 or
64 frames by 64 rows of W on two simdgroups. **We have no such GPU: right text is checked on an M4 Pro, and the speed on an M5 is not
measured.**

- **Why these tiles.** For fp16 by int8, 64 by 64 on two simdgroups was the fastest published shape on an M5 (11.0 TFLOPS) and an M6 (12.9).
  On an M5 Pro and Max four simdgroups were 6% faster on a large grid, but 29 and 36% slower with 1024 outputs, in fp16
  ([Precisit](https://github.com/precisit/apple-matrix-capabilities)). Apple advises 32 by 32 per simdgroup to start with, which is
  32 by 64 here.
- **The sums go to threadgroup memory, not into a cooperative tensor.** Which simdgroup holds which element of one is up to the driver, and
  a tile that gives an element to two adds to the residual twice. Here both would only write the same sum. The accessors of cooperative
  tensors are also wrong on an M5 in code built for macOS before 26.2 ([MLX 3622](https://github.com/ml-explore/mlx/pull/3622)), and Vein is
  built for 26.0. What the detour costs on an M5 is unknown.
- **It reads plain rows,** the documented form of `matmul2d`. So the kernels before it write its inputs frame after frame, and the
  weights are unpacked once while loading. That copy takes the place of the file, so the model is still in memory once. But macOS can no longer
  drop it: 2,457 MB belong to the process after a 35 s clip instead of 326.
- A tile may reach past the end of its clip. It reads what lies there and leaves those results out, so no tile needs a check of its bounds.
- On an M4 Pro it is slower, as expected: 349 and 394 ms for a 35 s part against 292 (medians of three, one command, other
  programs running). It rounds less, since it has no fp16 sums before the products: against the same 8-bit weights
  run in fp32, the relative error of the encoder's output is 0.017, and 0.031 with the usual kernel. The error rates do not move: with `tensor32` FLEURS Korean
  CER 3.98, English WER 4.48 and HiKE MER 13.85, against 3.98, 4.48 and 13.84. `tensor64` gives the same Korean texts to the letter (2026-12-25).

## The decoder's step

`engine/decoder` takes 16 parts of a recording side by side, one row each, because a step is limited by reading the weights
and one read serves eight rows. Measured on one step with 438 encoder rows after 100 tokens:

| Rows | 1 | 4 | 8 | 12 | 16 |
|---|---|---|---|---|---|
| ms per step | 0.64 | 0.94 | 1.12 | 1.73 | 1.88 |
| ms per token | 0.64 | 0.24 | 0.14 | 0.14 | 0.12 |

- **One row takes almost twice its reading limit because of the waits.** A step is 67 dispatches, each waiting for the one
  before; a multiply costs about 4 µs on top of its bytes at 200 GB/s, a dispatch that does nothing 1 µs. So at one part Vein is
  level with cohere-metal.
- Threadgroups that wait for each other inside one dispatch instead would save at most 17% of a 35 s clip, 10% of a 5 s clip and
  3% of a class (arithmetic, as if their waits cost nothing). They are left out because Vein is made for long recordings, and
  because the Mac froze twice on 2026-12-23 on a kernel of this kind.
- For eight rows, eight simdgroups share the inputs of a multiply. Eight clips took 198 ms with two, 158 with four, 144 with
  eight and 146 with sixteen.
- **Keys and values are kept as bytes** with one scale per vector. With eight rows attention read more than the weights did;
  as bytes a step takes 1.11 ms instead of 1.35 and a part needs 12 MB instead of 23. The error rate does not move:
  character errors 31.77% both ways on 341 Korean clips with English words, difference within 0.17 points.
- A value whose weight is under e^-18 of the largest is not read. That saves up to half of what attention reads.
- Sixteen parts at once instead of eight take 3% off a class of 55 minutes on the GPU alone, 30.1 s against 31.0, the better of
  two turns each. 24 and 32 gain nothing (two or three turns each). Allocating 16 slots instead of 24 saves 93 MB of keys and values.
- **Attention asks each chip how many threads it may have.** It uses 512, and before the M3 a kernel gets fewer the more registers it takes, 384 at
  least. An M1's kernels compile without spilling, with 116 of its 128 registers at most (Apple's offline compiler).
- No gain: loading the next inputs ahead (up to 25% slower), other threadgroup sizes, more rows of W per simdgroup, a kernel for 16 rows (3%).

## The model file

`tools/pack` puts the matrices into the order that the kernels read, with the engine's own kernels, and the engine maps the
file. So Vein opens only folders made by it. Whoever changes the order of a matrix also changes the ending `packed` of its name,
which makes Vein refuse older folders instead of writing garbage, and makes the folder again.

- Packing at load was as fast but left 2,287 MB dirty after a 35 s clip instead of 321. `MAP_SHARED` lets macOS drop the file.
- `requestResidency` ran beside setup in 69–78 ms, 214–216 with `MAP_PRIVATE`. A private mapping also waited 170 ms if another process had wired the file,
  even one that had just quit. With one shared mapping, repeated 5 s clips took 0.18 s instead of 0.38, even beside an open Vein.
- **Metal wires a whole buffer, not just the tensors a command reads.** The GPU gets one view per section left to the Neural Engine,
  three at a cut of 31 and four at 36. If one fails to open, only that section and those after it come back. The decoder needs both ends of the file.
  Views can share an edge page but no tensor crosses a cut. The tensor kernels still copy the whole file.

## After a pause

- macOS lets go of a buffer about a second after its last command, even while the GPU uses others. Getting the whole model back took 45–52 ms from cache.
- From 16 GiB on, `keep_ready` renews residency every 500 ms for five minutes between recordings: the next may need the GPU alone.
  With 2.5 GB wired a 5 s clip took 72 ms after 20 s of rest, 59 right after another. The difference was in the encoder.
  Below that the app lets go of the file and makes scratch buffers purgeable. Only buffers that the next recording overwrites qualify.
- **The Neural Engine takes about 0.1 s to wake.** At 30 s, 36 layers took 225 ms warm and 331–356 after 20 s of rest, against 312
  and 325–335 on the GPU alone (three turns, M4 Pro, 2026-12-27). The decoder still took 67–70 ms with both units. Another turn after
  20 s at 15, 20, 25 and 30 s took 269/218, 306/302, 360/328 and 363/378 ms (both/GPU). No clear cutoff after a pause.

## Long recordings

The Neural Engine runs the first layers of every part, and the GPU the others and the decoder. Neither waits for the other
if the cut lies right. The Neural Engine stops only after whole sections of nine layers, so an average between two of them means that
some parts go further than others.

**`engine/tuning.blood` finds the cut on every Mac.** It begins with the settings that `engine/chips.blood` has for the chip
([how they came about](macs.md#what-vein-begins-with)) and works out the next cut from what a layer takes on each unit, until that is one it
has tried. Each cut that comes near the best takes three turns, and the time from start to end decides. A turn is nine parts, as many as a section has
layers, so that every cut has exactly the layers it says. How well it works: [evidence.md](evidence.md#the-search-for-the-fastest-settings-2026-12-25).

- **A GPU that waits looks busy.** When the Neural Engine is the slower one, the decoder writes in 270 small rounds instead of 30. So the busy time
  of the GPU counts only where it is the longer one; a first version that always believed it chose 33 layers where 27 were best.
- A program that uses the GPU meanwhile moves the best cut towards the Neural Engine. So the next start tunes once more, and the faster stays.

## The Neural Engine

It is reached only through Core ML and computes in fp16. `tools/coreml` builds its models, `engine/neural` runs them.

- **Core ML can silently fall back to the CPU.** Nine layers use about 2 ms of CPU time on the Neural Engine, 150 on the CPU.
  Check after opening all sections: other threads reading AAC added 208–251 ms of waiting inside the first checks. Stop before a fallback.
- **Compare nothing in the model.** The Neural Engine has no comparison, so Core ML runs it on the CPU, and with it all that
  lies between two of them. We mark the clip's end by subtracting and clipping, which took 3 of 10 ms off the subsampling.
- **Every step over all channels costs time.** An `exp` or `tanh` gate took a sixth of a feed-forward. Use built-in `sigmoid`
  and `silu` (free beside a matrix), one operation for a query or key norm, and fold constant factors into the weights.
- **The built-in ones come from a coarse table.** `sigmoid` is off by up to 0.0007 and `silu` by 0.005, which the layers do
  not notice. The subsampling, whose numbers are small, came out 3.5% wrong with `silu` and lost twice as many of the encoder's
  frames. `x * (sigmoid(x) * mask)` is 1% off there; `x * sigmoid(x)` is turned into `silu`.
- `select` between two constants gives wrong attention masks from the second layer on (macOS 27.4).
- **It multiplies int8 by int8 faster:** eight layers took 0.80 of the time with 8-bit inputs to the first matrix of each
  block. Before that the norm's weight brings the channels closer together, by the largest input each had in 25 minutes of
  speech. The last matrix of a feed-forward keeps fp16: one of its channels reaches 1,000 times the typical one.
  **M1 to M3 do not** ([evidence.md](evidence.md)): `Form.of` in `app/readiness.blood` picks `encoder-fp16`, same weights.
- Int8 inputs to `down_proj` (except the loudest 32 channels), `linear_out` and `pointwise_conv2` saved 4% on a 53 min class
  but raised lecture CER from 20.59% to 21.43%. Just `down_proj` after layer 9 with 25% headroom saved 2% but still gave 21.18%.
- **No more than five sections:** in layer 46 one channel grows from about 7,000 towards 32,768, near the limit of fp16.
- The GPU takes short recordings alone (two 5 s sides: 176 to 102 ms). Below 16 GiB and in the standalone engine, a split recording stays split
  through a short tail and second hearings to avoid wiring all layers. This does not apply to tensor kernels.
- Opening 36 layers pays later: in fresh processes the GPU won at 65 s (1.00 vs 1.03 s), both units at 95 s (1.07 vs 1.23, Korean m4a, M4 Pro, 2026-12-27).
- A second length of 15 s cut warm 12 s clips from 124 to 93 ms for 1.57 GB more of cache: `Measure a 15 s encoder` in Git.
- **Keep the program path and signing identifier fixed.** macOS keeps a hidden compiled copy with weights (1.6 GB for 36 layers).
  Changing even the name passed to `blood build -o` changed the identifier and triggered four compilations despite copying the result to the same path.
  Remove `~/Library/Caches/<program>/com.apple.e5rt.e5bundlecache` for cleanup while idle. Keeping the display on delayed it three days; then 119 GB went in three minutes (2026-12-26).
- Where the GPU takes over after some layers, no row it reads may be zero beside a real one: seven block products for
  eight then overflow fp16. A model's length is therefore whole groups of 8 encoder frames.

### Why no layer is cut between the two units

Both units can work on one layer, each on some channels of the feed-forward, the results added up. That shortened a layer
that ran by itself: one feed-forward took 1.0 ms against the 1.3 that the Neural Engine alone needed
then, and needs 0.8 now ([evidence.md](evidence.md)). A long recording does not gain from it. There, each unit already works
on a part of its own all the time, so cutting a layer frees neither of them and adds two hand-overs. Arithmetic for the 55
minute class, from times measured per block, if no unit ever waits for the other:

| After the layers that the Neural Engine takes whole | Class |
|---|---|
| Whole layers on the GPU | 10.7 s |
| Feed-forwards on the Neural Engine, attention and convolution on the GPU | 10.1 s |
| Rows cut, 3 of 4 on the Neural Engine | 10.4 s |
| Channels of both feed-forwards cut in half | 10.9 s |

The finished encoder took the 10.7 s of the first line. The second line would save 0.6 s with about 30 hand-overs for each
35 s, and every wait between the units would reduce that.

## Other techniques

| Technique | What is known | Risk or cost |
|---|---|---|
| CPU matrix units (M4 Pro) | 15.4 ms per fp16 layer alone; 57 layers/s beside Vein, slowing it by 2.9% | At most 6% off an hour for a third encoder and 1 GB. Ruled out. |
| Speculative decoding with a CTC draft | Free decoding would gain at most 1.2 to 1.3 times | No Korean draft head |
| Guessing a token from the one to three before it | Right for 15% of the tokens in lecture captions, 26% if it learns from them as it goes | Needs a pass that checks several tokens |
| Skip silence | Gain follows the silence removed | Trimming by volume hurt accuracy elsewhere |
| fp16 or bfloat accumulation | No speed gain on this GPU (measured in fp16) | Overflows; do not use |

## Accuracy traps

- A SwiGLU channel in encoder layer 45 reaches 32,400. fp16 holds it, but the projection after it must accumulate in fp32.
- Activations near 7,000 appear from layer 8, so squaring them in RMSNorm overflows fp16. CTC logits reach about 77,000 and need fp32.
- The 4-bit decoder needs no extra bits: plain groups of 32 leave the error rate level with the original's ([evidence.md](evidence.md)).

## Running the comparison again

This runs the Vein of your checkout against the two engines that come closest. You need a Mac with an M1 to M5, Xcode, cmake, ffmpeg, uv and
[`blood` on your PATH](../CONTRIBUTING.md#building). Open Vein once and leave it open until it has loaded everything: its
models for the Neural Engine come after the model itself, and `setup.sh` says so if they are missing.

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

`setup.sh` fetches and builds every engine and its weights at a fixed revision. `run.py` holds the protocol and always
adds Vein on the GPU alone. `table.py` adds the new samples to `bench/results.jsonl` and prints every table, with a row for
each run. Any other name in `bench/engines.py` works in the same way.

## Baselines on this Mac

`bench/` timed cohere-metal, cohere-asr.c, cohere-transcribe-mlx, mlx-audio, MLX Turbo, transcribe.cpp, CrispASR and transcribe2kr.cpp over the
same audio, in turns with Vein; [evidence.md](evidence.md) has their precisions and times. Not measured are the 8-bit weights of mlx-audio, MLX Turbo,
transcribe.cpp and CrispASR, and transcribe2kr.cpp with its encoder on the GPU, so a better row than theirs may exist. utawaku-asr-cohere-fast and
tsplash were timed outside `bench/`.

These engines start at most 6 CPU threads, a limit set for the whole comparison, and their rows say so. transcribe2kr.cpp,
transcribe.cpp and CrispASR would take 8, but only for their mel features.

Not covered, though they may be fast:

- [TranscribeKit](https://github.com/zlichtman/TranscribeKit), which publishes 91 to 125 times real time on an M5 Pro, and
  [cohere-transcribe-rs](https://github.com/tyrchen/cohere-transcribe-rs), 41 times with the small Nano model on 5 s there. We have not timed them yet.
  Both have the MITNC-1.0 licence. It gives Anthropic no rights, Claude included as far as it works for Anthropic's benefit, but says that others may
  use the work "with their own chosen tools or services for their own non-Anthropic purposes". What is derived from it, "benchmarks" too, has to
  keep that section, so their code cannot go into Vein under MIT alone.
- FlashASR: only its weights are public, not its program. transcribe2kr.cpp divides the work in the same way.
- TypeWhisper's Metal engine, Glade and Argmax's CohereKit Pro: no program that can be had without an account.

Left out as too slow, about two minutes for the class in rough trials: ane-dictate and cohere-ane. Left out because by their own figures
they are no faster, or because they run an engine above: some twenty apps and ports.
