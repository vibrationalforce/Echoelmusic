import EchoelCore
import EchoelKernels
import XCTest

final class VideoPadEffectsRenderTests: XCTestCase {
    private func render(_ style: VideoPadEffects, at depth: Double, input: [Float]) throws -> ([Float], [Float]) {
        let song = Project(tempo: 150)
        var left = input, right = input.map { $0 * 0.7 }
        for stage in try style.stages(in: song, at: 0) {
            var settings = stage.settings
            settings["mix"] = stage.mix(at: depth)
            let data = try XCTUnwrap(StandardEffectSettings.state(settings, for: stage.effect))
            let restored = StandardEffectSettings.values(in: data, for: stage.effect)
            let rows = EffectKernel.parameters(for: stage.effect)
            var values = rows.map(\.defaultValue)
            XCTAssertEqual(restored.count, settings.count, stage.effect.title)
            for pair in restored {
                let key = rows[pair.address].identifier
                XCTAssertEqual(settings[key], pair.value, "\(stage.effect.title) \(key)")
                values[pair.address] = pair.value
            }
            let kernel = EffectKernel(effect: stage.effect, sampleRate: 48_000, values: values)
            kernel.reset()
            left.withUnsafeMutableBufferPointer { a in
                right.withUnsafeMutableBufferPointer { b in
                    guard let l = a.baseAddress, let r = b.baseAddress else { return }
                    for start in stride(from: 0, to: a.count, by: 127) {
                        kernel.process(left: l + start, right: r + start, frames: min(127, a.count - start))
                    }
                }
            }
        }
        return (left, right)
    }

    func testPairsRestoreWithoutClampingAndKeepADrySignal() throws {
        var input = [Float](repeating: 0, count: 36_000)
        for i in 0..<12_000 {
            let time = Double(i) / 48_000
            input[i] = Float(0.52 * cos(2 * .pi * 220 * time) * exp(-12 * time))
        }
        for style in VideoPadEffects.allCases {
            let dry = try render(style, at: 0, input: input)
            XCTAssertEqual(dry.0, input, style.rawValue)
            XCTAssertEqual(dry.1, input.map { $0 * 0.7 }, style.rawValue)
            let wet = try render(style, at: 1, input: input)
            for output in [wet.0, wet.1] {
                XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) < 1 }, style.rawValue)
                XCTAssertGreaterThan(output.prefix(32).map { abs($0) }.max() ?? 0, 0.15)
            }
            let delta = zip(wet.0, dry.0).map { abs($0 - $1) }.max() ?? 0
            XCTAssertGreaterThan(delta, 0.01, style.rawValue)
        }
    }

    func testDottedEchoAt150BPM() throws {
        var input = [Float](repeating: 0, count: 20_000)
        input[0] = 0.5
        let wet = try render(.dub, at: 1, input: input)
        let echo = wet.0[14_398...14_403].map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(echo, 0.015)
    }
}
