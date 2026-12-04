import XCTest
@testable import EchoelDSP

/// The cowbell on note 56 and the clave on note 75, General MIDI's places for them, where a kit
/// played nothing before: struck pieces that ring in their own modes over a short click, as the
/// rim does.
final class DrumKitCowbellClaveTests: XCTestCase {
    private let rate: Float = 48_000
    private let pieces: [(pitch: UInt8, piece: DrumKit.Piece, hz: Double)] = [(56, .cowbell, 560), (75, .clave, 2_500)]

    private func hit(_ pitch: UInt8, seconds: Float = 0.5, at sampleRate: Float = 48_000,
                     _ setup: (inout DrumKit) -> Void = { _ in }) -> [Float] {
        var kit = DrumKit(sampleRate: sampleRate)
        kit.setPercussionNotes(.played)
        setup(&kit)
        kit.noteOn(pitch: pitch, velocity: 127)
        var buffer = [Float](repeating: 0, count: Int(seconds * sampleRate))
        buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
        return buffer
    }

    private func sound(_ sound: DrumKit.PieceSound, for piece: DrumKit.Piece) -> (inout DrumKit) -> Void {
        { $0.setSound(sound, for: piece) }
    }

    private func peak(_ samples: [Float]) -> Float { samples.reduce(0) { Swift.max($0, Swift.abs($1)) } }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    /// The frequency, on a 5 Hz grid from `low` to `high`, at which `samples` hold the most energy.
    private func strongest(_ samples: ArraySlice<Float>, at sampleRate: Float, from low: Double, to high: Double) -> Double {
        var best = 0.0, strongest = low
        for hz in stride(from: low, through: high, by: 5) {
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

    /// How long a hit at `sampleRate` sounds, in seconds: up to its last sample that is not 0.
    private func ring(_ pitch: UInt8, at sampleRate: Float = 48_000, _ setup: (inout DrumKit) -> Void = { _ in }) -> Double {
        let out = hit(pitch, seconds: 4, at: sampleRate, setup)
        return Double(out.lastIndex { $0 != 0 } ?? 0) / Double(sampleRate)
    }

    func testNotes56And75PlayTheCowbellAndTheClave() {
        var kit = DrumKit(sampleRate: rate)
        kit.setPercussionNotes(.played)
        for (pitch, piece, _) in pieces {
            XCTAssertEqual(DrumKit.Piece.forPitch(pitch), piece)
            XCTAssertEqual(kit.piece(forPitch: pitch), piece)
            XCTAssertGreaterThan(peak(hit(pitch)), 0.3, "\(piece) sounds")
        }
        XCTAssertEqual(DrumKit.Piece.forPitch(55), .crash, "the neighbours stay as they were")
        XCTAssertEqual(DrumKit.Piece.forPitch(57), .crash)
        XCTAssertNil(DrumKit.Piece.forPitch(74))
        XCTAssertNil(DrumKit.Piece.forPitch(76))
        XCTAssertEqual([DrumKit.Piece.cowbell, .clave].map(\.rawValue), [9, 10], "they went in at the end, after the rim")
    }

    /// A kit plays nothing on 56 and 75 until the choice is made, as it never did before the
    /// cowbell and the clave existed: an old song or a MIDI file with such notes sounds as it did.
    func testNotes56And75AreSilentUntilTheyAreChosen() {
        var kit = DrumKit(sampleRate: rate)
        for pitch: UInt8 in [56, 75] {
            XCTAssertNil(kit.piece(forPitch: pitch))
            var out = [Float](repeating: 0, count: 4_800)
            kit.noteOn(pitch: pitch, velocity: 127)
            out.withUnsafeMutableBufferPointer { kit.render(into: $0) }
            XCTAssertEqual(peak(out), 0, "note \(pitch) is silent by default")
            XCTAssertEqual(kit.activeVoiceCount, 0)
        }
        kit.setPercussionNotes(.played)
        XCTAssertEqual([56, 75].map { kit.piece(forPitch: $0) }, [.cowbell, .clave])
        kit.setPercussionNotes(.silent)
        XCTAssertEqual([56, 75].map { kit.piece(forPitch: $0) }, [nil, nil], "and silent again when unchosen")
        XCTAssertEqual(kit.piece(forPitch: 55), .crash, "the neighbours are untouched")
    }

    /// Each stays under full scale and ends on its own, and reset silences it. Its modes start
    /// from 0, so the first sample is only the click's noise: across fifty hits it averages out,
    /// where modes struck on their first step would add the same push every time.
    func testEachIsAStrikeThatStaysBoundedAndEnds() {
        for (pitch, piece, _) in pieces {
            let out = hit(pitch)
            XCTAssertTrue(out.allSatisfy(\.isFinite), "\(piece)")
            XCTAssertLessThan(peak(out), 1, "\(piece)")
            XCTAssertLessThan(ring(pitch), 2, "\(piece) ends within two seconds")

            var kit = DrumKit(sampleRate: rate)
            kit.setPercussionNotes(.played)
            var each = [Float](repeating: 0, count: 2_400)
            var firsts = 0.0
            for _ in 0..<50 {
                kit.noteOn(pitch: pitch, velocity: 127)
                each.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                each.withUnsafeMutableBufferPointer { kit.render(into: $0) }
                firsts += Double(each[0])
                kit.reset()
            }
            XCTAssertLessThan(Swift.abs(firsts / 50), 0.02, "\(piece): no step from the modes on the first sample")

            kit.noteOn(pitch: pitch, velocity: 127)
            each.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            each[0..<10].withUnsafeMutableBufferPointer { kit.render(into: $0) }
            kit.reset()
            XCTAssertEqual(kit.activeVoiceCount, 0)
            each.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            each.withUnsafeMutableBufferPointer { kit.render(into: $0) }
            XCTAssertEqual(peak(each), 0, "\(piece): reset silences it")
        }
    }

    /// After the click, the cowbell rings loudest at 560 Hz and the clave at 2.5 kHz, at every
    /// sample rate, and twelve semitones of tune move that an octave up.
    func testEachRingsAtItsOwnPitchAtEveryRateAndTuneMovesIt() {
        for (pitch, piece, hz) in pieces {
            for sampleRate: Float in [44_100, 48_000, 96_000] {
                let window = Int(0.003 * sampleRate)..<Int(0.043 * sampleRate)
                let plain = hit(pitch, seconds: 0.05, at: sampleRate)
                XCTAssertEqual(strongest(plain[window], at: sampleRate, from: hz / 2, to: 2 * hz), hz, accuracy: 10,
                               "\(piece) at \(sampleRate) Hz")
                let up = hit(pitch, seconds: 0.05, at: sampleRate, sound(.init(tune: 12), for: piece))
                XCTAssertEqual(strongest(up[window], at: sampleRate, from: hz, to: 3 * hz), 2 * hz, accuracy: 20,
                               "\(piece) an octave up at \(sampleRate) Hz")
            }
        }
    }

    /// Level scales it and nothing else, decay lengthens it, and it lasts the same at every rate.
    func testLevelAndDecayActOnEach() {
        for (pitch, piece, _) in pieces {
            let plain = hit(pitch), half = hit(pitch, sound(.init(level: 0.5), for: piece))
            for (a, b) in zip(half, plain) { XCTAssertEqual(a, 0.5 * b, accuracy: 1e-6) }
            let base = ring(pitch)
            XCTAssertGreaterThan(ring(pitch, sound(.init(decay: 2), for: piece)), 1.5 * base, "\(piece)")
            XCTAssertEqual(ring(pitch, at: 44_100), base, accuracy: 0.05 * base, "\(piece)")
            XCTAssertEqual(ring(pitch, at: 96_000), base, accuracy: 0.05 * base, "\(piece)")
        }
    }

    /// At the kit's defaults, by RMS over the first 100 ms, both sit under the snare and over the
    /// clap, where the rim sits.
    func testBothSitBetweenTheClapAndTheSnare() {
        let window = 0..<4_800
        let snare = rms(hit(38)[window]), clap = rms(hit(39)[window])
        for (pitch, piece, _) in pieces {
            let level = rms(hit(pitch)[window])
            XCTAssertLessThan(level, snare, "\(piece) \(level), snare \(snare)")
            XCTAssertGreaterThan(level, clap, "\(piece) \(level), clap \(clap)")
        }
    }

    /// Struck hard and fast at every whole tune, each stays under full scale, and a hit on a
    /// ringing one does not jump. The longest decay rings most into the next hit, so it is tried
    /// at every tune, the others at a few.
    func testARollOfEitherStaysUnderFullScaleAndReHitsWithoutAJump() {
        var sounds: [(tune: Float, decay: Float)] = (-24...24).map { (Float($0), 4) }
        for tune: Float in [-24, 0, 12, 24] {
            for decay: Float in [0.1, 1, 3] { sounds.append((tune, decay)) }
        }
        let rates: [Float] = [44_100, 48_000, 96_000]
        let tried = sounds, struck = pieces
        let perPiece = rates.count * tried.count
        let loudest = sideBySide(struck.count * perPiece) { (index: Int) -> Float in
            let (pitch, piece, _) = struck[index / perPiece]
            let rest = index % perPiece
            let sampleRate = rates[rest / tried.count], sound = tried[rest % tried.count]
            var kit = DrumKit(sampleRate: sampleRate)
            kit.setPercussionNotes(.played)
            kit.setSound(DrumKit.PieceSound(tune: sound.tune, decay: sound.decay), for: piece)
            var loudest: Float = 0
            var buffer = [Float](repeating: 0, count: Int(0.05 * sampleRate))
            for _ in 0..<8 {
                kit.noteOn(pitch: pitch, velocity: 127)
                buffer.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
                buffer.withUnsafeMutableBufferPointer { kit.render(into: $0) }
                for sample in buffer { loudest = Swift.max(loudest, Swift.abs(sample)) }
            }
            return loudest
        }
        for (index, level) in loudest.enumerated() {
            let piece = pieces[index / perPiece].piece, rest = index % perPiece
            let sampleRate = rates[rest / sounds.count], sound = sounds[rest % sounds.count]
            XCTAssertLessThan(level, 1, "\(piece) at \(sampleRate) Hz, tune \(sound.tune), decay \(sound.decay): \(level)")
        }
        for (pitch, piece, _) in pieces {
            let single = hit(pitch, seconds: 0.05)
            let largestStep = zip(single, single.dropFirst()).map { abs($1 - $0) }.max() ?? 0
            var kit = DrumKit(sampleRate: rate)
            kit.setPercussionNotes(.played)
            kit.noteOn(pitch: pitch, velocity: 127)
            var first = [Float](repeating: 0, count: 120)
            first.withUnsafeMutableBufferPointer { kit.render(into: $0) }
            kit.noteOn(pitch: pitch, velocity: 127)
            var second = [Float](repeating: 0, count: 120)
            second.withUnsafeMutableBufferPointer { kit.render(into: $0) }
            let seam = abs(second[0] - first[first.count - 1])
            XCTAssertLessThanOrEqual(seam, largestStep, "\(piece): the re-hit carries the ringing one over: \(seam)")
        }
    }
}
