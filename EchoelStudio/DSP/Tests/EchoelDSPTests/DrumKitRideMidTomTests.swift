import XCTest
@testable import EchoelDSP

/// The mid tom on notes 47 and 48 and the ride on notes 51, 53 and 59, each behind a choice: a
/// kit plays those notes as it always did (the high tom, the crash, nothing on 53) until the
/// choice is made, so a song keeps its sound.
final class DrumKitRideMidTomTests: XCTestCase {
    private let rate: Float = 48_000
    private let rides: (inout DrumKit) -> Void = { $0.setRideNotes(.ride) }
    private let midToms: (inout DrumKit) -> Void = { $0.setMidTomNotes(.midTom) }

    private func hit(_ pitch: UInt8, seconds: Float = 0.5, at sampleRate: Float = 48_000,
                     _ setup: (inout DrumKit) -> Void = { _ in }) -> [Float] {
        var kit = DrumKit(sampleRate: sampleRate)
        setup(&kit)
        kit.noteOn(pitch: pitch, velocity: 127)
        var buffer = [Float](repeating: 0, count: Int(seconds * sampleRate))
        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        return buffer
    }

    private func peak(_ samples: [Float]) -> Float { samples.reduce(0) { Swift.max($0, Swift.abs($1)) } }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    /// The frequency, on a grid of `step` Hz from `low` to `high`, at which `samples` hold the
    /// most energy.
    private func strongest(_ samples: ArraySlice<Float>, at sampleRate: Float, from low: Double, to high: Double,
                           step: Double = 5) -> Double {
        var best = 0.0, strongest = low
        for hz in stride(from: low, through: high, by: step) {
            var re = 0.0, im = 0.0
            for (n, x) in samples.enumerated() {
                let phase = 2 * Double.pi * hz * Double(n) / Double(sampleRate)
                re += Double(x) * cos(phase)
                im += Double(x) * sin(phase)
            }
            if re * re + im * im > best {
                best = re * re + im * im
                strongest = hz
            }
        }
        return strongest
    }

    /// How long a hit sounds, in seconds: up to its last sample that is not 0.
    private func ring(_ pitch: UInt8, seconds: Float, at sampleRate: Float = 48_000,
                      _ setup: (inout DrumKit) -> Void) -> Double {
        let out = hit(pitch, seconds: seconds, at: sampleRate, setup)
        return Double(out.lastIndex { $0 != 0 } ?? 0) / Double(sampleRate)
    }

    func testTheChoicesMoveTheirNotesAndNothingElse() {
        var kit = DrumKit(sampleRate: rate)
        for pitch: UInt8 in [47, 48, 50] { XCTAssertEqual(kit.piece(forPitch: pitch), .highTom, "note \(pitch) before") }
        for pitch: UInt8 in [49, 51, 52, 55, 57, 59] { XCTAssertEqual(kit.piece(forPitch: pitch), .crash, "note \(pitch) before") }
        XCTAssertNil(kit.piece(forPitch: 53), "note 53 plays nothing before")

        kit.setMidTomNotes(.midTom)
        kit.setRideNotes(.ride)
        for pitch: UInt8 in [47, 48] { XCTAssertEqual(kit.piece(forPitch: pitch), .midTom, "note \(pitch)") }
        XCTAssertEqual(kit.piece(forPitch: 50), .highTom, "the high tom keeps note 50")
        XCTAssertEqual(kit.piece(forPitch: 45), .lowTom)
        for pitch: UInt8 in [51, 53, 59] { XCTAssertEqual(kit.piece(forPitch: pitch), .ride, "note \(pitch)") }
        for pitch: UInt8 in [49, 52, 55, 57] { XCTAssertEqual(kit.piece(forPitch: pitch), .crash, "note \(pitch) stays a crash") }

        kit.setMidTomNotes(.highTom)
        kit.setRideNotes(.crash)
        XCTAssertEqual(kit.piece(forPitch: 47), .highTom, "and back")
        XCTAssertEqual(kit.piece(forPitch: 51), .crash)
        XCTAssertNil(kit.piece(forPitch: 53))
        XCTAssertEqual(DrumKit.Piece.allCases.suffix(2), [.midTom, .ride], "new pieces go at the end")
        XCTAssertEqual([DrumKit.Piece.midTom, .ride].map(\.rawValue), [11, 12], "after the clave")
        XCTAssertNil(DrumKit.Piece.forPitch(53), "the General MIDI map without a choice is unchanged")
    }

    /// Without the choices, notes 47 and 51 sound sample for sample as notes 50 and 49 do: the high
    /// tom and the crash, as always.
    func testAKitWithoutTheChoicesSoundsAsBefore() {
        XCTAssertEqual(hit(47), hit(50))
        XCTAssertEqual(hit(48), hit(50))
        XCTAssertEqual(hit(51), hit(49))
        XCTAssertEqual(hit(59), hit(49))
        XCTAssertEqual(peak(hit(53)), 0)
        XCTAssertNotEqual(hit(47, midToms), hit(50, midToms), "the choice changes what 47 plays")
        XCTAssertNotEqual(hit(51, rides), hit(49, rides), "and what 51 plays")
    }

    /// The mid tom is pitched between the low and the high tom, in both tom models, at every rate,
    /// and rings for a length between theirs; a modal tom kit makes it modal too.
    func testTheMidTomSitsBetweenTheLowAndTheHighTom() {
        for sampleRate: Float in [44_100, 48_000, 96_000] {
            for model in [DrumKit.TomModel.sine, .modal] {
                let window = Int(0.003 * sampleRate)..<Int(0.043 * sampleRate)
                let tom: (inout DrumKit) -> Void = { $0.setTomModel(model) }
                let low = strongest(hit(45, seconds: 0.05, at: sampleRate, tom)[window], at: sampleRate, from: 50, to: 400)
                let high = strongest(hit(50, seconds: 0.05, at: sampleRate, tom)[window], at: sampleRate, from: 50, to: 400)
                let mid = strongest(hit(47, seconds: 0.05, at: sampleRate) { tom(&$0); self.midToms(&$0) }[window],
                                    at: sampleRate, from: 50, to: 400)
                XCTAssertGreaterThan(mid, low, "\(model) at \(sampleRate) Hz: \(low) < \(mid) < \(high)")
                XCTAssertLessThan(mid, high, "\(model) at \(sampleRate) Hz: \(low) < \(mid) < \(high)")
            }
        }
        let modal = hit(47) { $0.setTomModel(.modal); self.midToms(&$0) }
        XCTAssertEqual(strongest(modal[150..<2_064], at: rate, from: 50, to: 400), 120, accuracy: 5, "its own modes")
        let low = ring(45, seconds: 3) { _ in }, high = ring(50, seconds: 3) { _ in }
        let mid = ring(47, seconds: 3, midToms)
        XCTAssertLessThan(mid, low)
        XCTAssertGreaterThan(mid, high)
    }

    /// The ride's ping rings at 1.18 kHz over a wash that is strongest far above it, at every
    /// rate, and twelve semitones of tune move the ping an octave up.
    func testTheRidePingsAt1180HzOverItsWash() {
        for sampleRate: Float in [44_100, 48_000, 96_000] {
            let window = Int(0.003 * sampleRate)..<Int(0.043 * sampleRate)
            let plain = hit(51, seconds: 0.05, at: sampleRate, rides)
            XCTAssertEqual(strongest(plain[window], at: sampleRate, from: 600, to: 2_400), 1_180, accuracy: 10,
                           "the ping at \(sampleRate) Hz")
            XCTAssertGreaterThan(strongest(plain[window], at: sampleRate, from: 2_000, to: 12_000, step: 50), 3_000,
                                 "the wash at \(sampleRate) Hz")
            let up = hit(51, seconds: 0.05, at: sampleRate) { self.rides(&$0); $0.setSound(.init(tune: 12), for: .ride) }
            XCTAssertEqual(strongest(up[window], at: sampleRate, from: 1_200, to: 4_800, step: 10), 2_360, accuracy: 20,
                           "an octave up at \(sampleRate) Hz")
        }
    }

    /// A ride hit stays under full scale, ends on its own, and reset silences it. Level scales it
    /// and nothing else, decay lengthens it, and it lasts the same at every rate.
    func testTheRideIsBoundedEndsAndAnswersLevelAndDecay() {
        let plain = hit(51, seconds: 1, rides)
        XCTAssertTrue(plain.allSatisfy(\.isFinite))
        XCTAssertLessThan(peak(plain), 1)
        let half = hit(51, seconds: 1) { self.rides(&$0); $0.setSound(.init(level: 0.5), for: .ride) }
        for (a, b) in zip(half, plain) { XCTAssertEqual(a, 0.5 * b, accuracy: 1e-6) }

        let base = ring(51, seconds: 10, rides)
        XCTAssertLessThan(base, 10, "it ends")
        let short = ring(51, seconds: 10) { self.rides(&$0); $0.setSound(.init(decay: 0.5), for: .ride) }
        XCTAssertLessThan(short, 0.75 * base, "a shorter decay ends sooner")
        XCTAssertEqual(ring(51, seconds: 10, at: 44_100, rides), base, accuracy: 0.05 * base)
        XCTAssertEqual(ring(51, seconds: 10, at: 96_000, rides), base, accuracy: 0.05 * base)

        var kit = DrumKit(sampleRate: rate)
        kit.setRideNotes(.ride)
        kit.noteOn(pitch: 51, velocity: 127)
        var each = [Float](repeating: 0, count: 2_400)
        each[0..<10].withUnsafeMutableBufferPointer { kit.render(into: $0) }
        kit.reset()
        XCTAssertEqual(kit.activeVoiceCount, 0)
        each.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        each.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        XCTAssertEqual(peak(each), 0, "reset silences it")
    }

    /// At the kit's defaults, by RMS over the first 100 ms, the ride sits under the crash and over
    /// the clap.
    func testTheRideSitsUnderTheCrash() {
        let window = 0..<4_800
        let ride = rms(hit(51, rides)[window]), crash = rms(hit(49)[window]), clap = rms(hit(39)[window])
        XCTAssertLessThan(ride, crash, "ride \(ride), crash \(crash)")
        XCTAssertGreaterThan(ride, clap, "ride \(ride), clap \(clap)")
    }

    /// Struck hard and fast at the longest decay and every whole tune, at three rates, a roll of
    /// rides stays under full scale: the next hit lands on the last one's tail. And a hit on a
    /// ringing ride does not jump.
    func testARollOfRidesStaysUnderFullScaleAndReHitsWithoutAJump() {
        let rates: [Float] = [44_100, 48_000, 96_000]
        let tunes = Array(-24...24)
        let loudest = sideBySide(rates.count * tunes.count) { (index: Int) -> Float in
            let sampleRate = rates[index / tunes.count], tune = tunes[index % tunes.count]
            var kit = DrumKit(sampleRate: sampleRate)
            kit.setRideNotes(.ride)
            kit.setSound(DrumKit.PieceSound(tune: Float(tune), decay: 4), for: .ride)
            var loudest: Float = 0
            var buffer = [Float](repeating: 0, count: Int(0.05 * sampleRate))
            for _ in 0..<16 {
                kit.noteOn(pitch: 51, velocity: 127)
                buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
                for sample in buffer { loudest = Swift.max(loudest, Swift.abs(sample)) }
            }
            return loudest
        }
        for (index, level) in loudest.enumerated() {
            let sampleRate = rates[index / tunes.count], tune = tunes[index % tunes.count]
            XCTAssertLessThan(level, 1, "\(sampleRate) Hz, tune \(tune): \(level)")
        }

        let single = hit(51, seconds: 0.05, rides)
        let largestStep = zip(single, single.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        var kit = DrumKit(sampleRate: rate)
        kit.setRideNotes(.ride)
        kit.noteOn(pitch: 51, velocity: 127)
        var first = [Float](repeating: 0, count: 120)
        first.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        kit.noteOn(pitch: 51, velocity: 127)
        var second = [Float](repeating: 0, count: 120)
        second.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        let seam = abs(second[0] - first[first.count - 1])
        XCTAssertLessThanOrEqual(seam, largestStep, "the re-hit carries the ringing one over: \(seam)")
    }
}
