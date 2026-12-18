import XCTest
@testable import EchoelDSP

final class VideoPadTailTests: XCTestCase {
    func testStealingKeepsTheOldMPEFilterAndStartsTheNewVoiceNeutral() throws {
        let samples: [Float] = (0..<4096).map { $0.isMultiple(of: 2) ? 0.5 : -0.5 }
        let audio = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 48_000))
        var voice = SamplerVoice(envelope: .init(attack: 0.0001, decay: 0.0001, sustain: 1, release: 0.1),
                                 sampleRate: 48_000)
        func render(_ count: Int) -> [Float] {
            var buffer = [Float](repeating: 0, count: count)
            buffer.withUnsafeMutableBufferPointer {
                voice.render(into: $0, sample: audio, level: 1, step: 0, glide: 1)
            }
            return buffer
        }
        voice.start(pitch: 36, velocity: 127, increment: 1, order: 1)
        voice.express(semitones: 0, pressure: 1, slide: -1)
        let before = render(512)
        voice.start(pitch: 37, velocity: 127, increment: 1, order: 2)
        let tail = render(31) + render(SamplerVoice.stealFadeFrames - 31)
        let level = abs(before[511])
        XCTAssertGreaterThan(level, 0.04)
        XCTAssertLessThan(level, 0.05)
        for (frame, value) in tail.enumerated() {
            let ramp = 1 - Float(frame) / Float(tail.count)
            XCTAssertEqual(abs(value), level * ramp, accuracy: 0.00001)
        }
        XCTAssertEqual(abs(render(512)[511]), 0.5, accuracy: 0.00001)
    }
}
