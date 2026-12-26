// swiftc -O bench/memory-bandwidth.swift -o memory-bandwidth && ./memory-bandwidth
// How fast this GPU reads the same memory over and over, for working sets from inside its caches to far beyond them. Among
// them the decoder's: 14 MiB of cross-attention keys and values, 84 MiB for its 80 of 4-bit weights, 98 MiB for both. One JSON line per
// set, with the GB/s of every command buffer. The sets take turns, so that none is measured on warmer clocks.
import Foundation
import Metal

let source = """
#include <metal_stdlib>
using namespace metal;
// Different bits in every word, so that nothing can be stored or fetched in a shorter form.
kernel void fill(device uint4 *out [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    uint4 x = (uint4(id) * 4 + uint4(0, 1, 2, 3)) * 0x9E3779B9u;
    x = (x ^ (x >> 16)) * 0x85EBCA6Bu;
    x = (x ^ (x >> 13)) * 0xC2B2AE35u;
    out[id] = x ^ (x >> 16);
}
// A simdgroup reads one block of 128 KiB, 512 bytes in a row at a time, and the next simdgroup the next block, round and
// round the set. Every thread keeps the sum of what it read in a word of its own.
kernel void read(device uint *sums [[buffer(0)]], device const uint4 *in [[buffer(1)]], constant uint &blocks [[buffer(2)]],
                 uint id [[thread_position_in_grid]]) {
    device const uint4 *block = in + id / 32 % blocks * 8192 + id % 32;
    uint4 sum = 0;
    for (uint i = 0; i < 256; i++) sum ^= block[i * 32];
    sums[id] = sum.x ^ sum.y ^ sum.z ^ sum.w;
}
"""
let mebibytes = [1, 2, 4, 8, 14, 20, 28, 40, 56, 84, 98, 168, 512, 2048], samplesEach = 20
let blockBytes = 128 << 10, bytesPerThread = 4096, threads = 1 << 20  // 4 GiB read per command buffer
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let library = try device.makeLibrary(source: source, options: nil)
let memory = device.makeBuffer(length: mebibytes.max()! << 20, options: .storageModePrivate)!
let sums = device.makeBuffer(length: threads * 4)!

/// Runs a kernel once and returns the seconds it took on the GPU.
func run(_ name: String, _ buffers: [MTLBuffer], threads: Int, blocks: Int = 0) throws -> Double {
    let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: name)!)
    let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
    var blocks = UInt32(blocks)
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffers(buffers, offsets: buffers.map { _ in 0 }, range: 0..<buffers.count)
    encoder.setBytes(&blocks, length: 4, index: 2)
    encoder.dispatchThreads(MTLSize(width: threads, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
    encoder.endEncoding(); commands.commit(); commands.waitUntilCompleted()
    return commands.gpuEndTime - commands.gpuStartTime
}

_ = try run("fill", [memory], threads: memory.length / 16)
var rates = mebibytes.map { _ in [Double]() }
for sample in -1..<samplesEach {  // the first turn only warms the clocks
    for (i, size) in mebibytes.enumerated() {
        let seconds = try run("read", [sums, memory], threads: threads, blocks: (size << 20) / blockBytes)
        if sample >= 0 { rates[i].append(Double(threads * bytesPerThread) / seconds / 1e9) }
    }
}
for (size, samples) in zip(mebibytes, rates) {
    let sorted = samples.sorted(), median = (sorted[samplesEach / 2 - 1] + sorted[samplesEach / 2]) / 2
    let values = samples.map { String(format: "%.1f", $0) }.joined(separator: ", ")
    print("{\"set_mib\": \(size), \"median\": \(String(format: "%.1f", median)), \"gb_per_s\": [\(values)]}")
}
