# Why Vein is fast

The M4 Pro's 16-core GPU tops out at **6.4 trillion floating-point operations per second** on matrix products.
Halving the precision doesn't raise that ceiling. Neither does mixing precisions.

Vein computes **seven block products instead of eight**. On a long recording it also puts a second unit to work.
While the GPU finishes one part, the Neural Engine starts the next. That's why [the speed difference](benchmarks.md)
is so much larger on a class than on a voice memo.

## What 35 seconds of speech cost

[Cohere Transcribe 2](https://huggingface.co/CohereLabs/cohere-transcribe-2.0/raw/main/config.json) has two jobs. The **encoder**
turns sound into a sequence of frames, one every 80 ms. The **decoder** reads those frames and writes one token, a piece of text, at a time.

The encoder does most of the arithmetic. Each of its 48 layers has two feed-forward blocks. Each block projects 1,280 inputs into
3,840 values and as many gates, which control how much of each value gets through. A third matrix projects the result back to 1,280.
For 35 seconds that's `438 frames × 48 layers × 2 blocks × 3 matrices × 1,280 × 3,840`, or 620 billion multiply-adds.

| Billions of multiply-adds, calculated from the model | 35 s, 438 frames | 5 s, 63 frames |
|---|---:|---:|
| Reducing the input frame rate by a factor of eight | 4.9 | 0.7 |
| Feed-forward blocks | 620 | 89.2 |
| Attention projections | 137.8 | 19.8 |
| Attention scores and weighted sums | 23.6 | 0.5 |
| Convolutions | 103.5 | 14.9 |
| Preparing keys and values for the decoder | 9.2 | 1.3 |
| **Before the first token** | **899** | **126** |
| Decoder, per token | 0.14 | 0.14 |

### The GPU ceiling

Count a multiply and an add as two operations. At the top clock, `16 cores × 128 lanes × 1.578 GHz × 2` gives 6.46 trillion
operations per second (TFLOPS). We timed Metal's 8 × 8 matrix instruction with GPU timestamps on a warmed-up M4 Pro. It reached
6.39 TFLOPS in 32-bit floating point (fp32), 6.42 to 6.44 in 16-bit (fp16) and 6.40 to 6.41 with both at once.

At 6.4 TFLOPS, ordinary multiplication in the encoder alone would need about **278 ms** for 35 s of speech and **39 ms** for 5 s,
excluding the decoder's keys and values. Reading all the encoder's 8-bit weights once would take just 7 ms at 273 GB/s.
Reusing the same few weights or inputs to keep them in cache sped up the multiply by at most 0.5%.

## Seven block products instead of eight

The [Metal kernel](../engine/encoder/multiply.metal) computes a tile of 16 frames by 64 outputs, or 32 gate-value pairs sharing
one input read. Two SIMD groups (threads executing together) each take half the input channels. They combine partial sums in
threadgroup memory and finish the tile, including the activation or the addition back into the running output of the layer.

Split each matrix into a two-by-two grid of blocks. Ordinarily each output block needs two products. Winograd's version of
Strassen's algorithm takes sums and differences first, then recombines **seven** products to get the four blocks. This pairs
two groups of eight frames. A final group of eight on its own uses ordinary multiplication.

- **Unpack in registers.** The file stores weights in the order the threads read them. `unpack_snorm4x8_to_half` converts four
  signed bytes to four fp16 values. Storing the sums of weights in advance would take 3.5 times the space in fp16.
- **Scale last.** Each row of weights has its own scale. Adding rows after rescaling one to match the other cost up to 33% error
  in individual channels. Instead, Vein forms the sums in fp16, accumulates products in fp32, reconstructs each row and only then
  applies its scale.

On Korean clips of 5 to 35 s, median rounding error per output frame was 0.13 to 0.51% with seven products and 0.05 to 0.27%
with eight. Rounding weights to 8 bits moved the output by 1.4 to 2.4%. Against the same weights in PyTorch fp32, seven products
changed words in 2 of 1,680 Korean, mixed-language and lecture clips, eight products in one. Error rates moved by less than
0.01 percentage points. That test allowed [frame pairs across clips](#accuracy-traps).

### Where the remaining milliseconds go

With seven products the arithmetic comes to **245 ms** for a 35 s part and **35 ms** for 5 s. For a 35 s part in a batch of four
on the M4 Pro, the fastest individual kernels add up to 268 ms. The best time for the encoder running as a whole was 281 ms.

| Milliseconds per 35 s part | Products at 6.42 TFLOPS, calculated | Best kernel times added up |
|---|---:|---:|
| Feed-forward gates and values | 113.5 | 122.2 |
| Feed-forward projection back to 1,280 | 56.7 | 61.3 |
| Attention queries, keys and values | 28.4 | 31.0 |
| Attention scores and weighted sums | 7.4 | 9.1 |
| Attention output | 9.5 | 10.5 |
| Convolutions | 28.4 | 31.3 |
| Reducing the frame rate | 1.3 | 2.7 |
| **Encoder** | **245** | **268** |

About two thirds of the 23 ms gap went to the extra sums and unpacking, another quarter to work after the products.
That's an estimate from removing each operation in turn from three kernels with an earlier tile size.

Indexing blocks in a plain `for` loop left the array in memory and made one kernel about 15 times slower.
[`each`](../engine/encoder/layout.h) keeps it in registers. Time bursts of 1 to 5 ms, one layer per command buffer. The fastest fit
between screen refreshes and repeated within 0.1% here. For [whole recordings](../CONTRIBUTING.md#is-it-faster), alternate builds.

## The decoder waits for memory

Writing one token takes little arithmetic, but the [decoder](../engine/decoder) must read about 80 MiB of 4-bit weights.
Repeated GPU reads of 84 MiB reached [219 GB/s](../bench/memory-bandwidth.jsonl) on the M4 Pro. A single token also needs
67 successive kernel launches, each waiting for the previous one.

Vein decodes up to **16 parts side by side**. One read of a weight serves eight rows, each writing a token for a different part.
The GPU picks the next token and feeds it back in. Between rounds the CPU gives finished rows to waiting parts.
Here is one step after 100 tokens, with 438 frames per part:

| Parts | 1 | 4 | 8 | 12 | 16 |
|---|---:|---:|---:|---:|---:|
| ms per step | 0.64 | 0.94 | 1.12 | 1.73 | 1.88 |
| ms per token | 0.64 | 0.24 | 0.14 | 0.14 | 0.12 |

Attention looks up **keys** to decide which positions matter, then combines their **values**. At eight rows, reading keys
and values cost more bandwidth than reading the weights. [Storing both as bytes](../engine/decoder/attention.metal) with one scale
per vector cut storage per part from 23 to 12 MB and an eight-row step from 1.35 to 1.11 ms. Character errors stayed at 31.77%
on 341 Korean clips with English words. Skipping values whose weight is below e⁻¹⁸ times the largest saves up to half the reads.

## Two units on one recording

Vein splits a long recording into parts of up to 35 s. While the Neural Engine runs the first layers of one part, the GPU finishes
encoding a previous part and decodes the parts already in its queue. The [scheduler](../engine/schedule/schedule.blood) hands
each part across once. Splitting a layer between the units would make them wait for each other inside the layer.

Apple's Core ML framework runs whole sections of nine layers. A setting of **37 layers** is an average: out of nine full parts,
eight go through 36 layers on the Neural Engine and one through 45. That's why the [tuner](../engine/tuning.blood) uses nine parts per turn.

1. Time the GPU alone. Start the split at the [setting for this chip](macs.md#what-vein-begins-with).
2. Time the split twice. From the time per layer on each unit, calculate where the two would finish together. Try the new split.
   Stop at a split already tried or after four different splits.
3. Give the contenders within twice the best time another turn. The shortest elapsed time wins, including the GPU alone.
   Reject settings if any part differs from the reference by more than half its letters.

**A GPU waiting for work can look busy.** When the Neural Engine falls behind, the decoder runs many small rounds. Counting that
extra work picked 33 layers where 27 were best. Vein then uses the GPU-only time minus the layers handed off. Other apps can shift
the balance, so Vein tunes again on the next launch and keeps the faster result.

## The Neural Engine

[Vein builds the sections](../tools/coreml/graph.py) as Core ML models with channels first. It expresses each linear projection
as a 1 × 1 convolution. [The runtime](../engine/neural/encoder.blood) passes fp16 arrays shaped `[1, 1280, 1, frames]` between
sections in shared buffers. The first section also supplies the features for word times. Vein stops at five sections:
in layer 46 a channel grows from about 7,000 toward 32,768, leaving little room for further sums in fp16.

**Keep the program path and signing identifier fixed.** For each new program path, macOS keeps a hidden compiled copy including
the weights, **1.6 GB for 36 layers**. Changing the name in `blood build -o` changed the identifier and triggered four compilations
even after copying the binary back to the same path. To clear a copy, quit the program and remove its cache directory:
`~/Library/Caches/<program>/com.apple.e5rt.e5bundlecache`.

### Keeping the work off the CPU

- **Check where each section ran.** Core ML can silently fall back to the CPU. Nine layers took about 2 ms of CPU time on
  the Neural Engine and 150 ms on the CPU. Vein opens the sections first, tests each on silence and retries when other threads
  are busy reading audio. It stops before the first section that fails the check.
- **Avoid comparisons.** Core ML can send a comparison and everything up to the next one to the CPU. To mask out frames past
  the end of the clip, subtract each frame's start from the end and clamp to `[0, 1]`. That saved 3 of 10 ms in the input stage.
  On macOS 27.4, `select` between two constants gave wrong attention masks from the second layer on.
- **Watch what the compiler combines.** Built-in `sigmoid` and `silu` cost almost nothing beside a matrix, but use coarse tables.
  In the input stage, where values are small, `silu` gave 3.5% error. Writing `x * sigmoid(x)` compiles back to `silu`.
  Placing the mask inside the product, `x * (sigmoid(x) * mask)`, brought the error down to 1%.

### Which inputs can be bytes

On the M4 Pro, eight layers took 20% less time with 8-bit integer (int8) inputs to the first matrix in each block.
Vein uses each channel's peak over 25 minutes of speech to bring the channels closer in range. It folds the adjustment into
the preceding normalization and the inverse into the matrix weights. The last matrix of a feed-forward block keeps fp16 inputs:
one channel reaches 1,000 times a typical one. Extending int8 to those final projections after layer 9, with 25% headroom,
saved just 2% on a 53-minute class and raised the lecture character error rate from 20.59% to 21.18%.

The [app](../app/readiness.blood) selects `encoder-fp16` on M1 through M3. The weights are identical, but those Neural Engines
[get no speedup from int8 inputs](https://www.hoxtonmacs.co.uk/blogs/news/your-mac-has-a-hidden-ai-chip-developers-are-finally-unlocking-it).
On the M4 Pro, changing input precision or extending the split from 36 to 45 layers moved none of the
[four test error rates](../tools/pack/model-page.md#what-was-changed) by more than 0.11 percentage points.

### When the GPU should work alone

Short clips cost as much as 35 s on the Neural Engine, but less on the GPU. The tuner estimates the shortest clip worth sharing.
Opening the models costs extra. In fresh processes on Korean M4A files with 36 layers, the GPU alone won at 65 s (1.00 vs 1.03 s),
both units at 95 s (1.07 vs 1.23 s). The standalone engine skips opening the installed encoder for a single file under 70 s.

## The second kernel for M5 and M6

Metal's `matmul2d` reaches dedicated matrix hardware on these GPUs. Vein's `tensor32` and `tensor64` variants multiply
32 or 64 frames by 64 rows of int8 weights using two SIMD groups and fp16 inputs. They share the first kernel's finishing code.
For these inputs [Precisit](https://github.com/precisit/apple-matrix-capabilities) measured 11.0 TFLOPS on an M5 and 12.9 on an M6
with the 64 × 64 tile.

The [8-core M5 result](macs.md) is for the whole engine. In Vein 0.2.0, as now, the [chip table](../engine/chips.blood) lists
`tensor64` for that Mac. Before tuning, the app uses `simdgroups`, also the default for `build/vein transcribe`. Tuning tries
`simdgroups`, `tensor32` and `tensor64` on the GPU alone and uses the fastest that passes the text check to find the split.
The [reported row][m5] names neither the winner nor the individual times. [Time all three](../CONTRIBUTING.md#making-it-faster).

### Matrix rates on M5 and M6

[Precisit's measurements](https://precisit.com/en/blog/apple-matrix-formats) compare short bursts of one `matmul2d` operation
with fp16 on the same GPU. Both operands must be int8 for the first row. FP8 means 8-bit floating point.

| Operands | M5 | M5 Max | M6 |
|---|---:|---:|---:|
| int8 × int8 | 2.03× | 1.87× | 1.98× |
| FP8 × FP8 | 1.08× | 1.01× | 2.08× to 2.17× |

[Independent M5 measurements](https://arxiv.org/pdf/2611.00486) put int8 at 1.91× to 1.97× and FP8 at 0.97× to 1.00×.
Neither row measures Vein's mixed inputs or a full model. On M6, Vein uses [only the GPU](macs.md#why-no-neural-engine-on-an-m6).

## The model file

[The packer](../tools/pack) runs Vein's own kernels ahead of time to put the weights in read order. The GPU reads a shared file
mapping (`MAP_SHARED`), so macOS can discard clean pages. Packing at load was just as fast but left 2,287 MB of modified memory
after a 35 s clip instead of 321 MB. The tensor kernels need plain rows, so they unpack into a private copy at load.

Metal locks a whole buffer in memory even if a command reads one matrix. With `simdgroups`, each section always assigned to the
Neural Engine gets its own view of the file. The GPU normally needs only the two ends. If a section fails to open, the GPU takes
back that section and those after it. Below 16 GiB and in the standalone engine, short tails and retries keep the split to avoid
bringing back all the weights. The tensor kernels already have them all.

macOS unlocked buffers about a second after their last command. Bringing the model back from cache took 45 to 52 ms.
With at least 16 GiB the app asks Metal every 500 ms to keep the weights in memory for up to five minutes between recordings.
Below that it releases the weights and lets macOS discard scratch buffers that the next recording overwrites.
[Memory measurements](benchmarks.md#memory).

## Accuracy traps

- **Keep pairs inside a clip.** Frames that share a product share its rounding and any overflow. A clip must give the same text
  whatever runs beside it. At the handoff from Core ML, supply whole groups of eight frames. Zero padding beside a real row
  can overflow the seven-product kernel.
- **Check intermediate sums.** The largest sum of four inputs in 335 Korean and English clips was 32,417 in layer 45.
  A single channel reached 32,400. The projection that follows must accumulate in fp32. The largest finite fp16 value is 65,504.
- **Scale before squaring.** Values near 7,000 appear by layer 8. Squaring them in fp16 to normalize by the root mean square
  overflows. The word timing head's raw scores reach about 77,000 and need fp32.
- **Add the residual only once.** Metal can assign one output element of a cooperative tensor to two SIMD groups. Vein puts
  `matmul2d` sums in threadgroup memory first. This also avoids [an M5 indexing bug](https://github.com/ml-explore/mlx/pull/3622)
  in code targeting macOS before 26.2.
- **Change the packed matrix name when changing its layout.** Repack the model. The loader must reject older files rather than
  silently read the wrong weights.

## What didn't help on the M4 Pro

- A second level of Strassen takes 49 products instead of 64. On a 35 s part it saved 28 ms of products on paper and nothing
  in the best implementation. At 5 s it was 12% slower.
- Expanding weights to fp16, storing them that way, accumulating in fp16 and using `matmul2d` all lost to the first kernel.
  Taking 128 output rows instead of 64 was 15% slower.
- Decoding 24 or 32 parts at once didn't beat 16 in two or three turns each. Prefetching inputs was up to 25% slower.

[m5]: https://github.com/AidenGeunGeun/Vein/discussions/9
