@testable import EchoelDSP
import XCTest

final class TubeStageTests: XCTestCase {
    private let rate = 48_000.0
    private let late = TubeStage.latencySamples

    private func sine(_ hz: Double, amplitude: Double = 0.5, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    /// Runs `left`/`right` through; the left side out.
    private func run(_ stage: TubeStage, _ left: [Float], _ right: [Float]? = nil) -> [Float] {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                stage.process(left: x, right: y, frames: a.count)
            }
        }
        return l
    }

    /// The amplitude of `hz` in the last `count` samples of `signal` (Goertzel over whole cycles).
    private func amplitude(_ signal: [Float], at hz: Double, last count: Int = 24_000) -> Double {
        let part = signal.suffix(count)
        let w = 2 * Double.pi * hz / rate
        var s1 = 0.0, s2 = 0.0
        for x in part {
            let s0 = Double(x) + 2 * cos(w) * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - 2 * cos(w) * s1 * s2
        return 2 * power.squareRoot() / Double(part.count)
    }

    private func decibels(_ a: Double) -> Double { 20 * log10(Swift.max(a, 1e-12)) }

    private func level(_ signal: [Float], last count: Int = 24_000) -> Double {
        let part = signal.suffix(count)
        return decibels((part.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(part.count)).squareRoot())
    }

    private func harmonics(type: Int, input: Double, bias: Double = 0, amplitude a: Double = 0.5) -> (h1: Double, h2: Double, h3: Double) {
        let out = run(TubeStage(sampleRate: rate, settings: .init(type: type, input: input, bias: bias)), sine(1_000, amplitude: a))
        return (decibels(amplitude(out, at: 1_000)), decibels(amplitude(out, at: 2_000)), decibels(amplitude(out, at: 3_000)))
    }

    func testATriodeColoursMostlyWithTheSecondHarmonic() {
        let triode = harmonics(type: 0, input: 0)
        XCTAssertEqual(triode.h1, -6, accuracy: 0.5, "the tone keeps its level")
        XCTAssertEqual(triode.h2, -37.8, accuracy: 2, "an octave up, about 2.5 % of the tone")
        XCTAssertLessThan(triode.h3, triode.h2 - 20, "hardly a third")
        // Quieter, it is cleaner: a curve's 2nd falls twice as fast as the tone.
        let quiet = harmonics(type: 0, input: 0, amplitude: 0.1)
        XCTAssertEqual(quiet.h2 - quiet.h1, triode.h2 - triode.h1 - 14, accuracy: 2)
    }

    func testAPentodeAddsMoreOfTheThird() {
        let triode = harmonics(type: 0, input: 0), pentode = harmonics(type: 1, input: 0)
        XCTAssertEqual(pentode.h1, -6, accuracy: 0.5)
        XCTAssertGreaterThan(pentode.h3, triode.h3 + 10)
        XCTAssertEqual(pentode.h3, -48.3, accuracy: 2)
        // Driven into its knee and its cut-off, the 3rd leads.
        let driven = harmonics(type: 1, input: 12)
        XCTAssertGreaterThan(driven.h3, driven.h2 + 5)
    }

    func testMoreInputMakesMoreOvertonesAtAboutTheSameLevel() {
        let soft = harmonics(type: 0, input: 0), hard = harmonics(type: 0, input: 12)
        XCTAssertGreaterThan(hard.h3, soft.h3 + 25)
        for type in 0...1 {
            for input in [-12.0, 0, 12, 24, 36] {
                let out = run(TubeStage(sampleRate: rate, settings: .init(type: type, input: input)), sine(1_000))
                XCTAssertEqual(level(out), -9, accuracy: 1.5, "type \(type), input \(input) dB: a sine at −6 dBFS keeps its level")
            }
        }
    }

    /// `input` thrown while a tone plays: the drive and the level that answers it move together, so
    /// the sound is no louder on the way than at the louder of its two ends. (Gliding apart, the
    /// drive ran ahead of its level: a 0.5 sine peaked at 5.9 on the way from −12 dB to 36 dB.)
    func testInputThrownWhileATonePlaysIsNoLouderOnTheWay() {
        for (from, to) in [(-12.0, 36.0), (36.0, -12.0), (0.0, 24.0)] {
            for type in 0...1 {
                let stage = TubeStage(sampleRate: rate, settings: .init(type: type, input: from))
                let before = run(stage, sine(1_000, frames: 24_000)).suffix(4_800).map { abs($0) }.max() ?? 0
                stage.settings.input = to
                let after = run(stage, sine(1_000, frames: 24_000))
                let onTheWay = after.prefix(4_800).map { abs($0) }.max() ?? 0
                let settled = after.suffix(4_800).map { abs($0) }.max() ?? 0
                XCTAssertLessThan(onTheWay, 1.25 * Swift.max(before, settled), "valve \(type), input \(from) → \(to)")
            }
        }
        // A low tone near full level, thrown from the hardest drive to the softest: it stays
        // under full scale all the way.
        let stage = TubeStage(sampleRate: rate, settings: .init(input: 36))
        _ = run(stage, sine(220, amplitude: 0.9, frames: 24_000))
        stage.settings.input = -12
        let down = run(stage, sine(220, amplitude: 0.9, frames: 24_000)).map { abs($0) }.max() ?? 0
        XCTAssertLessThan(down, 1.15, "0.9 came in")
    }

    func testBiasMovesTheColour() {
        // Cold, the triode idles nearer its cut-off, where its curve bends more: more of the 2nd.
        let cold = harmonics(type: 0, input: 0, bias: -0.5), hot = harmonics(type: 0, input: 0, bias: 0.5)
        XCTAssertGreaterThan(cold.h2, hot.h2 + 8)
        XCTAssertEqual(cold.h1, hot.h1, accuracy: 1, "the level stays")
    }

    func testAQuietSoundPassesAtItsOwnLevelTheRightWayUpAndLate() {
        let tone = sine(1_000, amplitude: 0.01, frames: 9_600)
        let out = run(TubeStage(sampleRate: rate, settings: .init(input: 0)), tone)
        var dot = 0.0, power = 0.0
        for index in 4_800..<9_600 {
            dot += Double(out[index]) * Double(tone[index - late])
            power += Double(tone[index - late]) * Double(tone[index - late])
        }
        XCTAssertEqual(dot / power, 1, accuracy: 0.03, "as loud, not turned over, \(late) samples late")
        XCTAssertEqual(late, 54)
    }

    func testAtMixZeroTheSoundComesOutLateAndUnchanged() {
        let tone = sine(440, amplitude: 0.8, frames: 4_800)
        let out = run(TubeStage(sampleRate: rate, settings: .init(input: 24, mix: 0)), tone)
        XCTAssertEqual(out.prefix(late).map(\.bitPattern), [Float](repeating: 0, count: late).map(\.bitPattern))
        XCTAssertEqual(out.dropFirst(late).map(\.bitPattern), tone.dropLast(late).map(\.bitPattern))
    }

    func testOvertonesUpToThreeAndAHalfTimesTheRateDoNotFoldBack() {
        // 4.1 kHz far into the pentode's clip: its 7th to 11th harmonics lie above half the sample
        // rate and would fold to these places.
        for input in [12.0, 30] {
            let out = run(TubeStage(sampleRate: rate, settings: .init(type: 1, input: input)), sine(4_100, amplitude: 0.9))
            XCTAssertGreaterThan(decibels(amplitude(out, at: 12_300)), -40, "the 3rd is made")
            for folded in [19_300.0, 15_200, 11_100, 7_000, 2_900] {
                XCTAssertLessThan(decibels(amplitude(out, at: folded)), -100, "\(folded) Hz at input \(input) dB")
            }
        }
    }

    /// What the four times does not reach: overtones above three and a half times the rate fold
    /// at the oversampled rate and stay. From 4.1 kHz the 47th lands on 700 Hz and the 45th on
    /// 7.5 kHz. At a moderate drive they are nothing; driven hard they are there, and this is how much.
    func testOvertonesFarAboveTheOversampledRateStillFoldAndThisIsHowMuch() {
        for (type, input, ceiling) in [(1, 12.0, -90.0), (0, 30, -50), (1, 30, -42)] {
            let out = run(TubeStage(sampleRate: rate, settings: .init(type: type, input: input)), sine(4_100, amplitude: 0.9))
            for folded in [700.0, 7_500] {
                XCTAssertLessThan(decibels(amplitude(out, at: folded)), ceiling, "valve \(type), \(folded) Hz at input \(input) dB")
            }
        }
        let hard = run(TubeStage(sampleRate: rate, settings: .init(type: 1, input: 30)), sine(4_100, amplitude: 0.9))
        XCTAssertGreaterThan(decibels(amplitude(hard, at: 700)), -70, "it is not nothing: the header says so")
        // The higher the tone, the more: the 13th of 15 kHz lands on 3 kHz.
        let high = run(TubeStage(sampleRate: rate, settings: .init(type: 1, input: 30)), sine(15_000, amplitude: 0.9))
        let folded = decibels(amplitude(high, at: 3_000))
        XCTAssertLessThan(folded, -28, "some 30 dB under the tone")
        XCTAssertGreaterThan(folded, -40, "and there: the header says so")
    }

    /// A stage driven hard clips more on one side; the DC blocker gives that offset back after the
    /// sound has ended. `tailSeconds` after the latency it is 100 dB down, at the hardest settings.
    func testAfterAHardDrivenSoundTheOffsetIsGoneWithinTheTail() {
        let tail = late + Int(TubeStage.tailSeconds * rate)
        for (type, input, bias) in [(0, 36.0, 0.0), (1, 36, 0), (0, 24, -1), (1, 24, 1), (0, 6, 0)] {
            let stage = TubeStage(sampleRate: rate, settings: .init(type: type, input: input, bias: bias))
            _ = run(stage, sine(300, amplitude: 0.9, frames: 24_000))
            let after = run(stage, [Float](repeating: 0, count: 2 * tail))
            let soon = after[late..<(late + 240)].map { Swift.abs($0) }.max() ?? 0
            let rest = after[tail...].map { Swift.abs($0) }.max() ?? 1
            XCTAssertLessThan(rest, 1e-5, "valve \(type), input \(input), bias \(bias): \(rest) after the tail")
            if input >= 24 { XCTAssertGreaterThan(soon, 0.01, "and right after the sound it is there: \(soon)") }
        }
    }

    func testOutputTurnsTheLevelAndHalfTheMixKeepsAQuietSoundsLevel() {
        let tone = sine(440, amplitude: 0.05)
        let plain = run(TubeStage(sampleRate: rate, settings: .init(input: 6)), tone)
        let quieter = run(TubeStage(sampleRate: rate, settings: .init(input: 6, output: -6)), tone)
        XCTAssertEqual(level(quieter) - level(plain), -6.02, accuracy: 0.05, "output is a gain after the stage")
        // A quiet sound passes the valve at its own level and the dry sound waits as long: half and
        // half is the same sound, not a comb.
        for hz in [100.0, 1_000, 8_000, 16_000] {
            let sound = sine(hz, amplitude: 0.01)
            let half = run(TubeStage(sampleRate: rate, settings: .init(input: 0, mix: 0.5)), sound)
            XCTAssertEqual(level(half), level(sound), accuracy: 0.3, "\(hz) Hz at half the mix")
        }
    }

    func testAfterAResetTheStagePlaysLikeAFreshOneAndAnotherValveStaysInBounds() {
        let tone = sine(220, amplitude: 0.5, frames: 9_600)
        let used = TubeStage(sampleRate: rate, settings: .init(input: 24, tone: 3_000))
        _ = run(used, sine(90, amplitude: 0.9, frames: 9_600))
        used.reset()
        let fresh = TubeStage(sampleRate: rate, settings: .init(input: 24, tone: 3_000))
        XCTAssertEqual(run(used, tone).map(\.bitPattern), run(fresh, tone).map(\.bitPattern))

        // The other valve in the middle of a sound: its curve and its level change together, so the
        // sound stays where a stage that began on that valve plays it.
        let stage = TubeStage(sampleRate: rate, settings: .init(type: 0, input: 6))
        _ = run(stage, tone)
        stage.settings.type = 1
        let switched = run(stage, tone)
        let pentode = run(TubeStage(sampleRate: rate, settings: .init(type: 1, input: 6)), tone)
        XCTAssertTrue(switched.allSatisfy(\.isFinite))
        let peak = switched.map { Swift.abs($0) }.max() ?? 0, usual = pentode.map { Swift.abs($0) }.max() ?? 1
        XCTAssertLessThan(peak, 1.15 * usual, "no burst while a level catches up: \(peak) against \(usual)")
    }

    /// Under a sustained hard drive the grid's current charges the coupling capacitor: the valve
    /// idles colder, a quiet sound right after it passes more quietly, and that passes.
    func testASustainedHardDriveMakesTheValveIdleColderForAWhile() {
        let stage = TubeStage(sampleRate: rate, settings: .init(input: 24))
        _ = run(stage, sine(200, amplitude: 0.9, frames: 48_000))
        let probe = run(stage, sine(1_000, amplitude: 0.002, frames: 48_000))
        // The first ten cycles after the wait of the oversampling, against the last tenth of a second.
        let early = amplitude(Array(probe[100..<580]), at: 1_000, last: 480)
        let later = amplitude(probe, at: 1_000, last: 4_800)
        XCTAssertLessThan(early, 0.93 * later, "early \(early), later \(later)")
        XCTAssertGreaterThan(early, 0.5 * later, "it is never choked: early \(early), later \(later)")
        let fresh = run(TubeStage(sampleRate: rate, settings: .init(input: 24)), sine(1_000, amplitude: 0.002, frames: 48_000))
        XCTAssertEqual(later, amplitude(fresh, at: 1_000, last: 4_800), accuracy: 0.02 * later, "and it comes back")
    }

    func testAfterTheSoundTheStageComesToRestAtExactlyZero() {
        let stage = TubeStage(sampleRate: rate, settings: .init(input: 18, tone: 2_000))
        _ = run(stage, sine(300, amplitude: 0.9, frames: 24_000))
        let silence = run(stage, [Float](repeating: 0, count: 144_000))
        XCTAssertTrue(silence.suffix(4_800).allSatisfy { $0 == 0 })
        // And a stage that has heard nothing says nothing.
        let untouched = run(TubeStage(sampleRate: rate), [Float](repeating: 0, count: 4_800))
        XCTAssertTrue(untouched.allSatisfy { $0 == 0 })
    }

    func testTheToneRollsOffTheTop() {
        let tone = sine(8_000, amplitude: 0.01)
        let open = run(TubeStage(sampleRate: rate, settings: .init(input: 0)), tone)
        let closed = run(TubeStage(sampleRate: rate, settings: .init(input: 0, tone: 1_000)), tone)
        XCTAssertEqual(decibels(amplitude(open, at: 8_000)), -40, accuracy: 0.5, "open, the top passes")
        XCTAssertEqual(decibels(amplitude(closed, at: 8_000)) - decibels(amplitude(open, at: 8_000)), -18, accuracy: 1.5,
                       "first order from 1 kHz: three octaves, 18 dB")
    }

    func testABadSampleComesOutAsSilenceAndTheRestPlays() {
        var tone = sine(300, frames: 9_600)
        tone[100] = .nan
        tone[101] = .infinity
        let out = run(TubeStage(sampleRate: rate), tone)
        XCTAssertEqual(out[100], 0)
        XCTAssertEqual(out[101], 0)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(out.suffix(1_000).map { abs($0) }.max() ?? 0, 0.3)
    }

    /// The loudest number a `Float` holds drives the grid no further than a circuit could, and
    /// what cannot be carried on comes out as silence, never as infinity.
    func testASampleTooLoudToCarryStaysFinite() {
        for mix in [1.0, 0.5] {
            var tone = sine(300, frames: 9_600)
            tone[100] = .greatestFiniteMagnitude
            tone[101] = -.greatestFiniteMagnitude
            let out = run(TubeStage(sampleRate: rate, settings: .init(mix: mix, output: 12)), tone)
            XCTAssertTrue(out.allSatisfy(\.isFinite), "mix \(mix)")
            XCTAssertGreaterThan(out.suffix(1_000).map { abs($0) }.max() ?? 0, 0.3, "mix \(mix): the sound after it plays")
        }
    }

    func testBothSidesAreTheirOwn() {
        let left = sine(500, amplitude: 0.7, frames: 9_600), right = sine(900, amplitude: 0.2, frames: 9_600)
        var l = left, r = right
        let stage = TubeStage(sampleRate: rate, settings: .init(input: 12))
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                stage.process(left: x, right: y, frames: a.count)
            }
        }
        XCTAssertEqual(l.map(\.bitPattern), run(TubeStage(sampleRate: rate, settings: .init(input: 12)), left).map(\.bitPattern))
        XCTAssertEqual(r.map(\.bitPattern), run(TubeStage(sampleRate: rate, settings: .init(input: 12)), right).map(\.bitPattern))
    }

    func testValuesOutsideTheirRangesAreHeldToThem() {
        let stage = TubeStage(sampleRate: rate, settings: .init(type: 7, input: 90, bias: -3, tone: 10, mix: .nan, output: -80))
        XCTAssertEqual(stage.settings, .init(type: 1, input: 36, bias: -1, tone: 1_000, mix: 1, output: -24))
        stage.settings = .init(type: -2, input: .infinity, bias: .nan, tone: 1e9, mix: 2, output: 40)
        XCTAssertEqual(stage.settings, .init(type: 0, input: 6, bias: 0, tone: 20_000, mix: 1, output: 12))
        XCTAssertEqual(TubeStage.typeNames, ["Triode", "Pentode"])
    }

    /// A stage at another rate makes the same colour: the curve does not know the rate.
    func testTheColourIsTheSameAtEveryRate() {
        func second(_ sampleRate: Double) -> Double {
            let stage = TubeStage(sampleRate: sampleRate, settings: .init(input: 0))
            let frames = Int(sampleRate)
            let tone = (0..<frames).map { (index: Int) -> Float in Float(0.5 * sin(2 * Double.pi * 1_000 * Double(index) / sampleRate)) }
            let out = run(stage, tone)
            let part = out.suffix(frames / 2)
            let w = 2 * Double.pi * 2_000 / sampleRate
            var s1 = 0.0, s2 = 0.0
            for x in part {
                let s0 = Double(x) + 2 * cos(w) * s1 - s2
                s2 = s1
                s1 = s0
            }
            return decibels(2 * (s1 * s1 + s2 * s2 - 2 * cos(w) * s1 * s2).squareRoot() / Double(part.count))
        }
        XCTAssertEqual(second(44_100), second(48_000), accuracy: 0.3)
        XCTAssertEqual(second(96_000), second(48_000), accuracy: 0.3)
    }
}

final class OversamplerTests: XCTestCase {
    func testASoundComesBackAsItWentInLateByTheLatency() {
        let over = Oversampler4()
        let late = Oversampler4.latencySamples
        XCTAssertEqual(late, 54)
        XCTAssertEqual(Oversampler4.firstTaps, MultibandClipper.firstTaps)
        XCTAssertEqual(Oversampler4.secondTaps, MultibandClipper.secondTaps)
        for hz in [100.0, 1_000, 10_000, 20_000] {
            over.reset()
            let tone = (0..<4_800).map { (index: Int) -> Float in Float(0.5 * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
            let out = tone.map { (x: Float) -> Float in
                let up = over.up(x)
                return over.down(up.0, up.1, up.2, up.3)
            }
            let worst = (1_000..<4_800).map { abs(out[$0] - tone[$0 - late]) }.max() ?? 1
            XCTAssertLessThan(worst, 0.5 * 0.001, "\(hz) Hz")
        }
    }

    func testWhatIsMadeAboveHalfTheRateIsTakenAwayOnTheWayDown() {
        let over = Oversampler4()
        // At four times 48 kHz: tones a curve could make between 26.4 kHz and 96 kHz.
        for hz in [30_000.0, 41_000, 60_000, 90_000] {
            over.reset()
            var peak: Float = 0
            for index in 0..<4_800 {
                func tone(_ step: Int) -> Float { Float(sin(2 * Double.pi * hz * Double(4 * index + step) / 192_000)) }
                let out = over.down(tone(0), tone(1), tone(2), tone(3))
                if index > 1_000 { peak = Swift.max(peak, abs(out)) }
            }
            XCTAssertLessThan(20 * log10(Double(peak) + 1e-12), -70, "\(hz) Hz")
        }
    }
}
