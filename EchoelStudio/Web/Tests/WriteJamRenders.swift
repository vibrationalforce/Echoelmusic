import Foundation
import EchoelEngine

// Test input from the native writer, including a marker that must stay local.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let left: [Float] = (0..<24000).map { i in
    Float(0.5 * sin(2 * Double.pi * Double(i) / 120))
}
let right = Array(repeating: Float(-0.25), count: left.count)
for depth in [WAVFile.BitDepth.sixteen, .twentyFour, .float32] {
    var signal = left
    if depth == .float32 { signal[0] = 1.25 }
    let bytes = WAVFile.data(left: signal, right: right, sampleRate: 48000, bitDepth: depth,
                             cues: [WAVCue(frame: 100, name: "PRIVATE MARKER")])
    try bytes.write(to: output.appendingPathComponent("native-\(depth.rawValue).wav"))
}
