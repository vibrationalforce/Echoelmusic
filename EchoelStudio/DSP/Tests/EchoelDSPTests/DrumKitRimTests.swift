import XCTest
@testable import EchoelDSP

/// The rim: a stick on the hoop, the General MIDI side stick on note 37. A kit plays the clap
/// there until the rim is chosen, so a song that has always heard a clap on 37 still does.
final class DrumKitRimTests: XCTestCase {
    private let rate: Float = 48_000

    private func hit(_ pitch: UInt8, seconds: Float = 0.5, velocity: UInt8 = 127, at sampleRate: Float = 48_000,
                     _ setup: (inout DrumKit) -> Void = { _ in }) -> [Float] {
        var kit = DrumKit(sampleRate: sampleRate)
        setup(&kit)
        kit.noteOn(pitch: pitch, velocity: velocity)
        var buffer = [Float](repeating: 0, count: Int(seconds * sampleRate))
        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        return buffer
    }

    private let rim: (inout DrumKit) -> Void = { $0.setSideStick(.rim) }

    private func peak(_ samples: ArraySlice<Float>) -> Float { samples.reduce(0) { Swift.max($0, Swift.abs($1)) } }
    private func peak(_ samples: [Float]) -> Float { peak(samples[...]) }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    private func rises(_ samples: ArraySlice<Float>) -> Int {
        zip(samples, samples.dropFirst()).reduce(0) { $0 + ($1.0 < 0 && $1.1 >= 0 ? 1 : 0) }
    }

    /// How long a hit at `sampleRate` sounds, in seconds: up to its last sample that is not 0.
    private func ring(_ setup: @escaping (inout DrumKit) -> Void, at sampleRate: Float = 48_000) -> Double {
        let out = hit(37, seconds: 2, at: sampleRate, setup)
        return Double(out.lastIndex { $0 != 0 } ?? 0) / Double(sampleRate)
    }

    func testNote37PlaysTheClapUntilTheRimIsChosen() {
        XCTAssertEqual(hit(37), hit(39), "by default 37 is the clap, sample for sample")
        XCTAssertNotEqual(hit(37, rim), hit(39), "chosen, 37 is the rim")
        XCTAssertEqual(hit(39, rim), hit(39), "and 39 stays the clap")
        XCTAssertEqual(hit(38, rim), hit(38), "the snare is untouched")
        var kit = DrumKit(sampleRate: rate)
        XCTAssertEqual(kit.piece(forPitch: 37), .clap)
        kit.setSideStick(.rim)
        XCTAssertEqual(kit.piece(forPitch: 37), .rim)
        XCTAssertEqual(kit.piece(forPitch: 39), .clap)
        XCTAssertNil(kit.piece(forPitch: 60))
        kit.setSideStick(.clap)
        XCTAssertEqual(kit.piece(forPitch: 37), .clap, "and back")
        XCTAssertEqual(DrumKit.Piece.forPitch(37), .clap, "the map a kit plays by default")
    }

    /// A short knock: it starts without a step, is loud for a few milliseconds and pitched above
    /// a drum's body, stays under full scale, and ends on its own; reset silences it.
    func testTheRimIsAShortKnockThatStaysBoundedAndEnds() {
        let out = hit(37, rim)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        let top = peak(out)
        XCTAssertGreaterThan(top, 0.3, "\(top)")
        XCTAssertLessThan(top, 1, "\(top)")
        XCTAssertLessThan(abs(out[0]), 0.05 * top, "no step on the first sample")
        let knock = rms(out[0..<1_440]), after = rms(out[2_880..<4_800])
        XCTAssertGreaterThan(knock, 10 * after, "loud for 30 ms, then nearly gone: \(knock) then \(after)")
        XCTAssertGreaterThanOrEqual(rises(out[0..<960]), 8, "pitched above 400 Hz: \(rises(out[0..<960])) rises in 20 ms")

        var kit = DrumKit(sampleRate: rate)
        kit.setSideStick(.rim)
        kit.noteOn(pitch: 37, velocity: 127)
        XCTAssertEqual(kit.activeVoiceCount, 1)
        var buffer = [Float](repeating: 0, count: 24_000)
        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        XCTAssertEqual(kit.activeVoiceCount, 0, "it ends within half a second")
        kit.noteOn(pitch: 37, velocity: 127)
        buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        buffer[0..<10].withUnsafeMutableBufferPointer { kit.render(into: $0) }
        kit.reset()
        XCTAssertEqual(kit.activeVoiceCount, 0)
        buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        XCTAssertEqual(peak(buffer), 0, "reset silences it")
    }

    /// Tune moves its pitch, decay its length, level its level, and it lasts the same time at
    /// every sample rate.
    func testTuneDecayAndLevelActOnTheRim() {
        func rim(_ sound: DrumKit.PieceSound) -> (inout DrumKit) -> Void {
            { kit in
                kit.setSideStick(.rim)
                kit.setSound(sound, for: .rim)
            }
        }
        let plain = hit(37, rim(.init())), high = hit(37, rim(.init(tune: 12)))
        XCTAssertGreaterThan(Double(rises(high[0..<960])), 1.3 * Double(rises(plain[0..<960])), "an octave up")
        let half = hit(37, rim(.init(level: 0.5)))
        for (a, b) in zip(half, plain) { XCTAssertEqual(a, 0.5 * b, accuracy: 1e-6) }
        XCTAssertGreaterThan(ring(rim(.init(decay: 2))), 1.5 * ring(rim(.init())), "twice the decay rings longer")
        let base = ring(rim(.init()))
        XCTAssertEqual(ring(rim(.init()), at: 44_100), base, accuracy: 0.05 * base)
        XCTAssertEqual(ring(rim(.init()), at: 96_000), base, accuracy: 0.05 * base)
    }

    /// Struck hard and fast, tuned to the top, the rim stays under full scale, and a hit on a
    /// ringing rim does not jump.
    func testARollOfRimsStaysUnderFullScaleAndReHitsWithoutAJump() {
        for sampleRate: Float in [44_100, 48_000, 96_000] {
            for tune: Float in [-24, 0, 12, 24] {
                for decay: Float in [0.1, 1, 4] {
                    var kit = DrumKit(sampleRate: sampleRate)
                    kit.setSideStick(.rim)
                    kit.setSound(DrumKit.PieceSound(tune: tune, decay: decay), for: .rim)
                    var loudest: Float = 0
                    var buffer = [Float](repeating: 0, count: Int(0.05 * sampleRate))
                    for _ in 0..<60 {
                        kit.noteOn(pitch: 37, velocity: 127)
                        buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
                        loudest = Swift.max(loudest, peak(buffer))
                    }
                    XCTAssertLessThan(loudest, 1, "\(sampleRate) Hz, tune \(tune), decay \(decay): \(loudest)")
                }
            }
        }
        let single = hit(37, seconds: 0.05, rim)
        let largestStep = zip(single, single.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        var kit = DrumKit(sampleRate: rate)
        kit.setSideStick(.rim)
        kit.noteOn(pitch: 37, velocity: 127)
        var first = [Float](repeating: 0, count: 120)
        first.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        kit.noteOn(pitch: 37, velocity: 127)
        var second = [Float](repeating: 0, count: 120)
        second.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        let seam = abs(second[0] - first[first.count - 1])
        XCTAssertLessThanOrEqual(seam, largestStep, "the re-hit carries the ringing one over: \(seam)")
    }
}
