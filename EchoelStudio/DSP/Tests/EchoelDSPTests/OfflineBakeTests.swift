@testable import EchoelDSP
import XCTest

/// The region bake's two edits (W3): pitch correction lands a detuned note on its target and
/// leaves it alone at strength 0; the granular texture repeats bit for bit under one seed; silence
/// stays silence and nothing that is not a number comes out.
final class OfflineBakeTests: XCTestCase {
    private let rate = 48_000.0

    private func sine(hertz: Double, seconds: Double, level: Double = 0.5) -> [Float] {
        let count = Int(seconds * rate)
        return (0..<count).map { (index: Int) -> Float in
            let phase = 2 * Double.pi * hertz * Double(index) / rate
            return Float(level * sin(phase))
        }
    }

    /// The frequency from the rising zero crossings in `range`, each placed between its two
    /// samples — independent of the tracker under test.
    private func measuredHertz(_ samples: [Float], in range: Range<Int>) -> Double? {
        var first: Double?, last = 0.0, crossings = 0
        var index = Swift.max(range.lowerBound, 1)
        while index < Swift.min(range.upperBound, samples.count) {
            let before = samples[index - 1], after = samples[index]
            if before < 0, after >= 0 {
                let fraction = Double(-before) / Double(after - before)
                let at = Double(index - 1) + fraction
                if first == nil { first = at }
                last = at
                crossings += 1
            }
            index += 1
        }
        guard let start = first, crossings > 2, last > start else { return nil }
        return Double(crossings - 1) / ((last - start) / rate)
    }

    private func cents(_ hertz: Double, from reference: Double) -> Double {
        1_200 * Foundation.log2(hertz / reference)
    }

    func testANoteThirtyCentsSharpLandsOnItsTargetAtFullStrength() throws {
        let sharp = 440 * Foundation.pow(2, 30.0 / 1_200)
        let input = sine(hertz: sharp, seconds: 2)
        let settings = PitchCorrector.Settings(speed: 0.02, amount: 1)
        let output = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: input), sampleRate: rate, settings: settings))
        XCTAssertEqual(output.frameCount, input.count)
        XCTAssertNil(output.right)
        let hertz = try XCTUnwrap(measuredHertz(output.left, in: Int(0.5 * rate)..<Int(1.8 * rate)))
        XCTAssertEqual(cents(hertz, from: 440), 0, accuracy: 5, "the note lands on A within 5 cents")
        let before = try XCTUnwrap(measuredHertz(input, in: Int(0.5 * rate)..<Int(1.8 * rate)))
        XCTAssertEqual(cents(before, from: 440), 30, accuracy: 1, "the measurement itself is sound")
    }

    func testAKeyPullsToItsOwnNotesOnly() throws {
        // B♭ sharp by 30 cents in C major: B♭ is not in the key, A and B are; it lands on the nearer.
        let flatB = 440 * Foundation.pow(2, 130.0 / 1_200)
        let mask = PitchCorrector.Settings.mask(root: 0, steps: [0, 2, 4, 5, 7, 9, 11])
        let settings = PitchCorrector.Settings(allowed: mask, speed: 0, amount: 1)
        let output = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: sine(hertz: flatB, seconds: 2)), sampleRate: rate,
                                                              settings: settings))
        let hertz = try XCTUnwrap(measuredHertz(output.left, in: Int(0.5 * rate)..<Int(1.8 * rate)))
        XCTAssertEqual(cents(hertz, from: 440 * Foundation.pow(2, 2.0 / 12)), 0, accuracy: 5, "B, the nearest note of C major")
    }

    func testAVibratoAroundADetunedNoteKeepsItsSwing() throws {
        // A 6 Hz vibrato of ±40 cents around A + 30 cents: the centre moves, the swing stays.
        let count = Int(2 * rate)
        var phase = 0.0
        let input = (0..<count).map { (index: Int) -> Float in
            let t = Double(index) / rate
            let hertz = 440 * Foundation.pow(2, (30 + 40 * sin(2 * Double.pi * 6 * t)) / 1_200)
            phase += 2 * Double.pi * hertz / rate
            return Float(0.5 * sin(phase))
        }
        let output = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: input), sampleRate: rate,
                                                              settings: .init(speed: 0.02, amount: 1)))
        let mean = try XCTUnwrap(measuredHertz(output.left, in: Int(0.5 * rate)..<Int(1.5 * rate)))
        XCTAssertEqual(cents(mean, from: 440), 0, accuracy: 8, "the centre lands on A")
        // Over a twelfth of a second at the peak and the trough of the swing, a sixth apart.
        var spans: [Double] = []
        for start in stride(from: 0.75, to: 1.25, by: 1.0 / 24) {
            if let hertz = measuredHertz(output.left, in: Int(start * rate)..<Int((start + 1.0 / 24) * rate)) {
                spans.append(cents(hertz, from: 440))
            }
        }
        let swing = (spans.max() ?? 0) - (spans.min() ?? 0)
        XCTAssertGreaterThan(swing, 40, "the vibrato is still there")
    }

    func testAtZeroStrengthTheOutputIsTheOriginal() throws {
        let input = sine(hertz: 447.7, seconds: 1)
        let right = sine(hertz: 300, seconds: 1)
        let output = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: input, right: right), sampleRate: rate,
                                                              settings: .init(amount: 0)))
        XCTAssertEqual(output.left, input)
        XCTAssertEqual(output.right, right)
    }

    func testSilenceStaysSilenceThroughBoth() throws {
        let silence = OfflineBake.Audio(left: [Float](repeating: 0, count: 24_000))
        let tuned = try XCTUnwrap(OfflineBake.pitchCorrected(silence, sampleRate: rate, settings: .init(amount: 1)))
        XCTAssertTrue(tuned.left.allSatisfy { $0 == 0 })
        let grains = try XCTUnwrap(OfflineBake.texture(silence, sampleRate: rate, settings: .init(pitch: 7, seed: 3)))
        XCTAssertEqual(grains.frameCount, 24_000)
        XCTAssertTrue(grains.left.allSatisfy { $0 == 0 } && (grains.right ?? []).allSatisfy { $0 == 0 })
    }

    func testTheSameSeedGivesTheSameGrainsBitForBit() throws {
        let input = OfflineBake.Audio(left: sine(hertz: 220, seconds: 1.5))
        let settings = OfflineBake.Texture(size: 0.06, density: 0.8, scatter: 0.1, pitch: -5, seed: 42)
        let first = try XCTUnwrap(OfflineBake.texture(input, sampleRate: rate, settings: settings))
        let second = try XCTUnwrap(OfflineBake.texture(input, sampleRate: rate, settings: settings))
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.left.contains { $0 != 0 }, "the cloud sounds")
        var other = settings
        other.seed = 43
        XCTAssertNotEqual(try XCTUnwrap(OfflineBake.texture(input, sampleRate: rate, settings: other)), first)
    }

    func testNothingThatIsNotANumberGoesInOrComesOut() throws {
        var input = sine(hertz: 447.7, seconds: 1)
        for index in stride(from: 0, to: input.count, by: 997) { input[index] = index % 2 == 0 ? .nan : .infinity }
        let wild = OfflineBake.Texture(size: .nan, density: .infinity, scatter: -3, pitch: .nan, seed: 0)
        let grains = try XCTUnwrap(OfflineBake.texture(.init(left: input), sampleRate: .nan, settings: wild))
        XCTAssertTrue(grains.left.allSatisfy(\.isFinite) && (grains.right ?? []).allSatisfy(\.isFinite))
        let tuned = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: input), sampleRate: rate,
                                                             settings: .init(speed: .nan, amount: .infinity)))
        XCTAssertTrue(tuned.left.allSatisfy(\.isFinite))
        let untouched = try XCTUnwrap(OfflineBake.pitchCorrected(.init(left: input), sampleRate: rate, settings: .init(amount: 0)))
        XCTAssertTrue(untouched.left.allSatisfy(\.isFinite), "even the untouched copy reads a non-number as silence")
    }

    func testABakeStopsWhenItIsCancelled() {
        let input = OfflineBake.Audio(left: sine(hertz: 447.7, seconds: 1))
        XCTAssertNil(OfflineBake.pitchCorrected(input, sampleRate: rate, settings: .init(), isCancelled: { true }))
        XCTAssertNil(OfflineBake.texture(input, sampleRate: rate, settings: .init(), isCancelled: { true }))
        let move = OfflineBake.NoteMove(start: 0, length: 24_000, cents: 300)
        XCTAssertNil(OfflineBake.notesMoved(input, sampleRate: rate, moves: [move], isCancelled: { true }))
    }

    // MARK: - Moved notes

    /// Two notes of a held 220 Hz tone moved, a fifth up and a fourth down: each sounds at its new
    /// pitch, and before, between and after them the tone keeps its own.
    func testAMovedNoteSoundsAtItsNewPitchAndTheRestKeepsItsOwn() throws {
        let input = sine(hertz: 220, seconds: 3)
        let moves = [OfflineBake.NoteMove(start: Int(0.5 * rate), length: Int(0.7 * rate), cents: 700),
                     OfflineBake.NoteMove(start: Int(1.8 * rate), length: Int(0.7 * rate), cents: -500)]
        let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input), sampleRate: rate, moves: moves))
        XCTAssertEqual(output.frameCount, input.count)
        XCTAssertNil(output.right)
        let fifth = try XCTUnwrap(measuredHertz(output.left, in: Int(0.6 * rate)..<Int(1.1 * rate)))
        XCTAssertEqual(cents(fifth, from: 220), 700, accuracy: 5, "the first note a fifth up")
        let fourth = try XCTUnwrap(measuredHertz(output.left, in: Int(1.9 * rate)..<Int(2.4 * rate)))
        XCTAssertEqual(cents(fourth, from: 220), -500, accuracy: 5, "the second a fourth down")
        for (name, range) in [("before", 0.1..<0.45), ("between", 1.3..<1.75), ("after", 2.55..<2.95)] {
            let hertz = try XCTUnwrap(measuredHertz(output.left, in: Int(range.lowerBound * rate)..<Int(range.upperBound * rate)))
            XCTAssertEqual(cents(hertz, from: 220), 0, accuracy: 5, "\(name): the tone's own pitch")
        }
    }

    func testSparseMovesOnATenMinuteTakeAgreeWithAReferenceInBothDirections() throws {
        let frames = 600 * 48_000
        let moves: [OfflineBake.NoteMove] = [
            .init(start: 0, length: 700, cents: -300),
            .init(start: frames - 1_200, length: 900, cents: 365),
            .init(start: frames - 700, length: 700, cents: -172)
        ]
        let curve = try XCTUnwrap(OfflineBake.moveCurve(moves, count: frames, sampleRate: rate))
        let half = Int((OfflineBake.moveGlideSeconds * rate / 2).rounded())
        var cursor = OfflineBake.MoveCurve.Cursor()
        for sample in [0, 901, frames / 2, frames - 967, frames - 32, frames - 1_150, 17] {
            var sum = 0.0
            for raw in (sample - half)...(sample + half) {
                let index = min(max(raw, 0), frames - 1)
                for move in moves where (move.start..<(move.start + move.length)).contains(index) {
                    sum += move.cents / 100
                }
            }
            XCTAssertEqual(curve.value(at: sample, cursor: &cursor), sum / Double(half * 2 + 1), accuracy: 1e-8)
        }
    }

    /// The edges of a move glide: the pitch passes the halfway point on the edge itself, and
    /// a straight line takes it there from `moveGlideSeconds` / 2 before to as long after.
    /// Overlapping moves add; a move past the stretch is held to it, and its cents to an octave.
    func testAMovesEdgeIsAGlideCentredOnIt() throws {
        let curve = try XCTUnwrap(OfflineBake.moveCurve([.init(start: 10_000, length: 10_000, cents: 200)],
                                                        count: 30_000, sampleRate: rate))
        let half = Int((OfflineBake.moveGlideSeconds * rate / 2).rounded())
        XCTAssertEqual(curve[10_000 - half - 1], 0, "still at its own pitch before the glide")
        XCTAssertEqual(curve[10_000], 2 * Double(half + 1) / Double(2 * half + 1), accuracy: 1e-9, "half way on the edge")
        XCTAssertEqual(curve[10_000 + half], 2, accuracy: 1e-9, "the whole move after the glide")
        XCTAssertEqual(curve[10_000 - half / 2] * 2, curve[10_000 - half / 2 - 1] + curve[10_000 - half / 2 + 1],
                       accuracy: 1e-9, "a straight line")
        XCTAssertEqual(curve[20_000 - 1], 1 + 1 / Double(2 * half + 1), accuracy: 1e-9, "and down again, half way on its end")
        XCTAssertEqual(curve[20_000 + half], 0, accuracy: 1e-9)

        let overlapping = try XCTUnwrap(OfflineBake.moveCurve([.init(start: 0, length: 20_000, cents: 100),
                                                               .init(start: 5_000, length: 10_000, cents: -300)],
                                                              count: 20_000, sampleRate: rate))
        XCTAssertEqual(overlapping[10_000], -2, accuracy: 1e-9, "overlapping moves add")
        XCTAssertEqual(overlapping[0], 1, accuracy: 1e-9, "a move from the first frame is whole there")
        XCTAssertEqual(overlapping[19_999], 1, accuracy: 1e-9, "and to the last frame")

        let wild = try XCTUnwrap(OfflineBake.moveCurve([.init(start: -5_000, length: 10_000, cents: 5_000),
                                                        .init(start: 15_000, length: .max, cents: -3_000)],
                                                       count: 20_000, sampleRate: rate))
        XCTAssertEqual(wild[0], 12, accuracy: 1e-9, "held to an octave up, from the stretch's first frame")
        XCTAssertEqual(wild[19_999], -12, accuracy: 1e-9, "an octave down, a length past the stretch held to its end")
    }

    /// A move of no frames, of 0 cents, not a number or wholly outside the stretch moves nothing,
    /// and without a move the output is the input itself, every non-number read as silence.
    func testNoMoveLeavesTheOriginal() throws {
        var input = sine(hertz: 447.7, seconds: 1)
        let right = sine(hertz: 300, seconds: 1)
        input[100] = .nan
        let none: [OfflineBake.NoteMove] = [.init(start: 0, length: 0, cents: 300), .init(start: 0, length: 10_000, cents: 0),
                                            .init(start: 0, length: 10_000, cents: .nan),
                                            .init(start: 48_000, length: 10_000, cents: 300),
                                            .init(start: -20_000, length: 10_000, cents: 300)]
        XCTAssertNil(OfflineBake.moveCurve(none, count: input.count, sampleRate: rate))
        for moves in [[], none] {
            let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input, right: right), sampleRate: rate, moves: moves))
            var expected = input
            expected[100] = 0
            XCTAssertEqual(output.left, expected)
            XCTAssertEqual(output.right, right)
        }
    }

    /// A moved held tone never clicks, at its edges or inside: no two neighbouring samples lie
    /// further apart than in a steady tone at the highest pitch it reaches, here an octave up.
    /// The glide's own shape is pinned by `testAMovesEdgeIsAGlideCentredOnIt`.
    func testMovedNotesKeepTheReferenceTonesSampleStepsBounded() throws {
        let input = sine(hertz: 220, seconds: 2)
        let moves = [OfflineBake.NoteMove(start: Int(0.5 * rate), length: Int(0.5 * rate), cents: 1_200),
                     OfflineBake.NoteMove(start: Int(1.0 * rate), length: Int(0.5 * rate), cents: -700)]
        let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input, right: input), sampleRate: rate, moves: moves))
        let steady = 0.5 * 2 * Double.pi * 440 / rate
        let largest = zip(output.left, output.left.dropFirst()).reduce(0.0) { Swift.max($0, Double(Swift.abs($1.1 - $1.0))) }
        XCTAssertLessThan(largest, 1.1 * steady)
        XCTAssertEqual(output.left, output.right, "both sides move alike")
        XCTAssertTrue(output.left.allSatisfy(\.isFinite))
    }

    /// A tone of two partials with a phase that is not zero at its end.
    private func voice(seconds: Double) -> [Float] {
        let count = Int(seconds * rate)
        return (0..<count).map { (index: Int) -> Float in
            let t = Double(index) / rate
            return Float(0.4 * sin(2 * Double.pi * 233 * t + 0.7) + 0.1 * sin(2 * Double.pi * 699 * t + 0.3))
        }
    }

    /// Before a move and once it has glided out, the output is the input sample for sample: the
    /// moved note leaves the rest of the take where it was, in time and in sound, whichever way
    /// it moved. A head left where the move parked it plays the rest up to 11 ms off.
    func testTheRestOfTheTakeIsTheOriginalSampleForSample() throws {
        let input = voice(seconds: 1.2)
        for shift in [1_200.0, 300, -500] {
            let move = OfflineBake.NoteMove(start: Int(0.3 * rate), length: Int(0.3 * rate), cents: shift)
            let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input, right: input), sampleRate: rate, moves: [move]))
            let glide = Int(OfflineBake.moveGlideSeconds * rate / 2) + 1
            let before = 0..<(move.start - glide)
            // After the glide, the head's farthest reach and the way back to the input.
            let after = (move.start + move.length + glide + Int((SpliceHead.farthest + OfflineBake.moveReturnSeconds) * rate))..<input.count
            XCTAssertEqual(Array(output.left[before]), Array(input[before]), "\(shift): before the move")
            XCTAssertEqual(Array(output.left[after]), Array(input[after]), "\(shift): after it")
            let moved = try XCTUnwrap(measuredHertz(output.left, in: Int(0.35 * rate)..<Int(0.55 * rate)))
            XCTAssertEqual(cents(moved, from: 233), shift, accuracy: 8, "\(shift): the note itself moved")
        }
    }

    /// A move up to the stretch's end still ends in sound, never in a run of silence with a step
    /// before it: past the end the head reads the take mirrored, not zeros.
    func testAMoveUpToTheEndEndsWithoutASilence() throws {
        let input = voice(seconds: 1)
        for shift in [1_200.0, 300, 100] {
            let move = OfflineBake.NoteMove(start: Int(0.3 * rate), length: input.count, cents: shift)
            let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input), sampleRate: rate, moves: [move]))
            let silentTail = output.left.reversed().prefix { $0 == 0 }.count
            XCTAssertEqual(silentTail, 0, "\(shift): no silent tail")
            let top = 699 * Foundation.pow(2, shift / 1_200)
            let steady = (0.4 * 233 + 0.1 * 699) * Foundation.pow(2, shift / 1_200) * 2 * Double.pi / rate
            let tail = Array(output.left[(input.count - 4_800)...])
            let largest = zip(tail, tail.dropFirst()).reduce(0.0) { Swift.max($0, Double(Swift.abs($1.1 - $1.0))) }
            XCTAssertLessThan(largest, 1.25 * steady, "\(shift): no step at the end (partial up to \(Int(top)) Hz)")
        }
    }

    /// A second move after the voice has gone back to the input starts from the input without a
    /// seam: the head waits at its centre between moves, not where the first one left it.
    func testASecondMoveStartsFromTheInputWithoutASeam() throws {
        let input = voice(seconds: 1.2)
        let moves = [OfflineBake.NoteMove(start: Int(0.2 * rate), length: Int(0.2 * rate), cents: 1_200),
                     OfflineBake.NoteMove(start: Int(0.7 * rate), length: Int(0.2 * rate), cents: 300)]
        let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input), sampleRate: rate, moves: moves))
        let steady = (0.4 * 233 + 0.1 * 699) * 2 * 2 * Double.pi / rate
        let largest = zip(output.left, output.left.dropFirst()).reduce(0.0) { Swift.max($0, Double(Swift.abs($1.1 - $1.0))) }
        XCTAssertLessThan(largest, 1.1 * steady)
    }

    /// Moves whose cents do not add up evenly in binary still hand back to the input exactly once
    /// they are over: the curve comes back to exactly 0 (pinned; measured so, no fix behind it).
    func testMovesThatAddUnevenlyStillEndInTheInput() throws {
        let input = voice(seconds: 1)
        let moves = [OfflineBake.NoteMove(start: Int(0.10 * rate), length: Int(0.30 * rate), cents: 33.3),
                     OfflineBake.NoteMove(start: Int(0.15 * rate), length: Int(0.10 * rate), cents: 71.7),
                     OfflineBake.NoteMove(start: Int(0.20 * rate), length: Int(0.15 * rate), cents: -10.1)]
        let output = try XCTUnwrap(OfflineBake.notesMoved(.init(left: input), sampleRate: rate, moves: moves))
        let after = Int(0.55 * rate)..<input.count
        XCTAssertEqual(Array(output.left[after]), Array(input[after]))
    }
}
