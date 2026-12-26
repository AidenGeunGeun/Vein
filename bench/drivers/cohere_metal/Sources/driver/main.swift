// driver BUNDLE_DIR: answers "language<TAB>mode<TAB>path" lines with one JSON line each, like the C drivers.
import CohereMetal
import Foundation

let engine = try Engine(folder: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
while let line = readLine() {
    let field = line.components(separatedBy: "\t")
    let audio = try AudioLoader.load16kMono(path: field[2])
    let start = DispatchTime.now().uptimeNanoseconds
    let (text, timing) = try engine.transcribe(audio, mode: field[1] == "clean" ? .clean : .verbatim, language: field[0])
    let wall = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    let row: [String: Any] = ["wall_ms": wall, "encoder_ms": timing.encoder * 1000, "decoder_ms": timing.decoder * 1000,
                              "tokens": timing.tokens, "steps": timing.steps, "text": text]
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: row) + Data("\n".utf8))
}
