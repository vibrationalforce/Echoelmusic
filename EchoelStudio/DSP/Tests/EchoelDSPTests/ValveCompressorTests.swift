@testable import EchoelDSP
import XCTest

final class ValveCompressorTests: XCTestCase {
    private let rate = 48_000.0
    private let late = ValveCompressor.latencySamples

    private func sine(_ hz: Double, amplitude: Double = 0.5, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    private func mixed(_ a: [Float], _ b: [Float], sign: Float = 1) -> [Float] { zip(a, b).map { $0 + sign * $1 } }

    @discardableResult
    private func run(_ compressor: ValveCompressor, _ left: [Float], _ right: [Float]? = nil, block: Int = 512)
        -> (left: [Float], right: [Float]) {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                var done = 0
                while done < a.count {
                    let frames = Swift.min(block, a.count - done)
                    compressor.process(left: x + done, right: y + done, frames: frames)
                    done += frames
                }
            }
        }
        return (l, r)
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

    /// The level a 1 kHz tone at `dBFS` comes out at, and the meter, once it has settled.
    private func settled(_ settings: ValveCompressor.Settings, at dBFS: Double) -> (out: Double, meter: Double) {
        let compressor = ValveCompressor(sampleRate: rate, settings: settings)
        let out = run(compressor, sine(1_000, amplitude: pow(10, dBFS / 20), frames: 144_000)).left
        return (decibels(amplitude(out, at: 1_000)), Double(compressor.reduction))
    }

    func testAQuietSoundPassesAtItsLevelALatencyLate() {
        let quiet = settled(.init(), at: -40)
        XCTAssertEqual(quiet.out, -40, accuracy: 0.1)
        XCTAssertEqual(quiet.meter, 0, accuracy: 0.01)
        XCTAssertEqual(Float(quiet.meter).sign, .plus, "a meter at rest reads 0, not −0")
        var click = [Float](repeating: 0, count: 2_048)
        click[100] = 0.01
        let out = run(ValveCompressor(sampleRate: rate), click).left
        XCTAssertEqual(out.indices.max { Swift.abs(out[$0]) < Swift.abs(out[$1]) }, 100 + late)
    }

    func testTheHarderTheSoundTheMoreItIsHeld() {
        // No ratio: each 6 dB more in bring less out than the 6 dB before.
        let levels = [-24.0, -18, -12, -6, 0].map { settled(.init(drive: 6, threshold: -18), at: $0) }
        let steps = zip(levels, levels.dropFirst()).map { $1.out - $0.out }
        for (earlier, later) in zip(steps, steps.dropFirst()) { XCTAssertLessThan(later, earlier + 0.05) }
        XCTAssertGreaterThan(steps[0], 3.5, "softly at first")
        XCTAssertLessThan(steps[3], 2.5, "firmly at the top")
        XCTAssertLessThan(levels[4].meter, levels[2].meter - 3)
    }

    func testDriveAndThresholdBothPushTheSoundIntoTheValve() {
        let base = settled(.init(drive: 0, threshold: -12), at: -12).meter
        XCTAssertLessThan(settled(.init(drive: 12, threshold: -12), at: -12).meter, base - 3)
        XCTAssertLessThan(settled(.init(drive: 0, threshold: -24), at: -12).meter, base - 3)
    }

    func testTheMeterShowsAboutTheGainTheSoundGot() {
        let loud = settled(.init(drive: 6, threshold: -18, link: 1), at: -6)
        XCTAssertLessThan(loud.meter, -4)
        XCTAssertEqual(loud.out - -6, loud.meter, accuracy: 2, "the valve's curve takes a little more off the top")
    }

    /// A square wave at 1 kHz: its level is the same at every sample, so the reduction can be read
    /// as it grows.
    private func square(_ amplitude: Double, frames: Int) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float((index / 24) % 2 == 0 ? amplitude : -amplitude) }
    }

    /// The reduction `after` samples of silence leave of what `sounding` samples of a loud tone built.
    private func left(_ program: Int, sounding: Int, after: Int) -> (during: Double, share: Double) {
        let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, time: program))
        run(compressor, sine(1_000, amplitude: 0.7, frames: sounding))
        let during = Double(compressor.reduction)
        run(compressor, [Float](repeating: 0, count: after))
        return (during, Double(compressor.reduction) / during)
    }

    /// The shares of what `sounding` samples of a loud tone built that are left after each count
    /// of silent samples in `after` (ascending, each counted from the end of the sound), read from
    /// one compressor as it goes: it runs one sample after another whatever the blocks
    /// (`testBlocksOfAnyLengthSoundTheSame`), so each share is what `left` gives for that count.
    private func shares(_ program: Int, sounding: Int, after: [Int]) -> [Double] {
        let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, time: program))
        run(compressor, sine(1_000, amplitude: 0.7, frames: sounding))
        let during = Double(compressor.reduction)
        var heard = 0
        return after.map { silence in
            run(compressor, [Float](repeating: 0, count: silence - heard))
            heard = silence
            return Double(compressor.reduction) / during
        }
    }

    func testTheProgramsAreASeriesOfTheirOwn() {
        XCTAssertEqual(ValveCompressor.timeNames.count, ValveCompressor.programCount)
        for (program, seconds) in [0.000_25, 0.000_75, 0.002_25, 0.006_75, 0.000_75, 0.002_25].enumerated() {
            XCTAssertEqual(ValveCompressor.onsetSeconds(program), seconds, accuracy: 1e-12, ValveCompressor.timeNames[program])
        }
        for (program, seconds) in [0.12, 0.36, 1.08, 3.24, 0.12, 0.36].enumerated() {
            XCTAssertEqual(ValveCompressor.recoverySeconds(program), seconds, accuracy: 1e-9, ValveCompressor.timeNames[program])
        }
        XCTAssertEqual(ValveCompressor.slowRecoverySeconds(4), 3.24, accuracy: 1e-9)
        XCTAssertEqual(ValveCompressor.slowRecoverySeconds(5), 9.72, accuracy: 1e-9)
    }

    func testEachFixedProgramLetsGoInItsOwnTime() {
        // A recovery time after the sound, one time constant of the reduction is gone.
        for program in 0...3 {
            let result = left(program, sounding: 48_000, after: Int(ValveCompressor.recoverySeconds(program) * rate))
            XCTAssertLessThan(result.during, -6, ValveCompressor.timeNames[program])
            XCTAssertEqual(result.share, exp(-1), accuracy: 0.05, ValveCompressor.timeNames[program])
        }
    }

    func testEachProgramTakesHoldInItsOwnTime() {
        // The samples until half of the reduction a steady sound ends on.
        func half(_ program: Int) -> Int {
            let settings = ValveCompressor.Settings(drive: 12, threshold: -18, time: program)
            let whole = ValveCompressor(sampleRate: rate, settings: settings)
            run(whole, square(0.7, frames: 24_000))
            let end = Double(whole.reduction)
            let compressor = ValveCompressor(sampleRate: rate, settings: settings)
            let input = square(0.7, frames: 4_800)
            for index in input.indices {
                var l = input[index], r = input[index]
                compressor.process(left: &l, right: &r, frames: 1)
                if Double(compressor.reduction) <= 0.5 * end { return index + 1 }
            }
            return input.count
        }
        let halves = (0..<ValveCompressor.programCount).map(half)
        XCTAssertGreaterThan(halves[0], 1)
        XCTAssertLessThanOrEqual(halves[0], 12, "the loop closes in faster than the quarter of a millisecond the onset names")
        for program in 1...3 {
            XCTAssertGreaterThan(Double(halves[program]), 2 * Double(halves[program - 1]), ValveCompressor.timeNames[program])
            XCTAssertLessThan(Double(halves[program]), 4 * Double(halves[program - 1]), ValveCompressor.timeNames[program])
        }
        XCTAssertEqual(halves[4], halves[1], "Auto takes hold as Smooth does")
        XCTAssertEqual(halves[5], halves[2], "Auto Long takes hold as Medium does")
    }

    func testTheAutomaticProgramsLetGoByHowLongTheSoundHasLasted() {
        // Four sounds, each on a compressor of its own, side by side (`sideBySide`), the longest
        // first: five seconds in Auto, read after one second of silence and after three; five
        // seconds in Auto Long; a peak of 50 ms in each.
        let sounds: [(program: Int, sounding: Int, after: [Int])] = [
            (4, 240_000, [48_000, 144_000]), (5, 240_000, [144_000]), (5, 2_400, [144_000]), (4, 2_400, [48_000]),
        ]
        let test = Apart(value: self)
        let read = sideBySide(sounds.count) { index in
            test.value.shares(sounds[index].program, sounding: sounds[index].sounding, after: sounds[index].after)
        }
        guard read.count == sounds.count, read.map(\.count) == sounds.map(\.after.count) else {
            return XCTFail("\(read.count) of \(sounds.count) sounds read")
        }
        let autoHeld = read[0], autoLongHeld = read[1][0], autoLongPeak = read[2][0], autoPeak = read[3][0]
        // A peak of 50 ms is let go quickly; five seconds of sound are held.
        XCTAssertLessThan(autoPeak, 0.25)
        XCTAssertGreaterThan(autoHeld[0], 0.6)
        XCTAssertLessThan(autoLongPeak, 0.25)
        XCTAssertGreaterThan(autoLongHeld, 0.6)
        // What lasted, Auto Long holds three times as long as Auto.
        XCTAssertLessThan(autoHeld[1], autoLongHeld - 0.2)
    }

    func testAFixedProgramKeepsCountOfHowLongTheSoundHasLasted() {
        // Five seconds in a fixed program, then Auto: it holds what has lasted, as if it had heard it.
        let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, time: 3))
        run(compressor, sine(1_000, amplitude: 0.7, frames: 240_000))
        compressor.settings.time = 4
        let during = Double(compressor.reduction)
        run(compressor, [Float](repeating: 0, count: 48_000))
        XCTAssertGreaterThan(Double(compressor.reduction) / during, 0.6)
    }

    func testLinkedTheLouderSideSpeaksForBoth() {
        func quietSide(link: Double) -> Double {
            let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, link: link))
            let out = run(compressor, sine(1_000, amplitude: 0.7, frames: 96_000), sine(700, amplitude: 0.01, frames: 96_000))
            return decibels(amplitude(out.right, at: 700)) - decibels(0.01)
        }
        XCTAssertLessThan(quietSide(link: 1), -6, "one gain: the image does not lean")
        XCTAssertEqual(quietSide(link: 0), 0, accuracy: 0.2, "each for itself")
    }

    func testInMidSideTheMiddleIsHeldWithoutTheSides() {
        // A loud tone in the middle and a quiet one on the sides only.
        let middle = sine(200, amplitude: 0.7, frames: 96_000), sides = sine(3_000, amplitude: 0.01, frames: 96_000)
        func sidesOut(midSide: Bool) -> Double {
            let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, midSide: midSide, link: 0))
            let out = run(compressor, mixed(middle, sides), mixed(middle, sides, sign: -1))
            return decibels(amplitude(mixed(out.left, out.right, sign: -1), at: 3_000) / 2) - decibels(0.01)
        }
        XCTAssertEqual(sidesOut(midSide: true), 0, accuracy: 0.3)
        XCTAssertLessThan(sidesOut(midSide: false), -5, "left and right each carry the loud tone")
    }

    /// Middle and sides are made and taken apart again at the same instant, inside the valve's
    /// four-times rate, so the switch leaves no moment in which one is read as the other.
    func testSwitchingMidSideWhileAQuietSoundPlaysLeavesNoStep() {
        // Quiet enough that nothing is held: both ways the sound only passes, a latency late.
        let left = sine(440, amplitude: 0.05, frames: 9_600), right = sine(550, amplitude: 0.04, frames: 9_600)
        let plain = run(ValveCompressor(sampleRate: rate), left, right)
        for start in [false, true] {
            let compressor = ValveCompressor(sampleRate: rate, settings: .init(midSide: start))
            let first = run(compressor, Array(left[..<4_800]), Array(right[..<4_800]))
            compressor.settings.midSide = !start
            let second = run(compressor, Array(left[4_800...]), Array(right[4_800...]))
            let outLeft = first.left + second.left, outRight = first.right + second.right
            let apart = zip(outLeft, plain.left).map { Swift.abs($0 - $1) }.max() ?? 1
            let apartRight = zip(outRight, plain.right).map { Swift.abs($0 - $1) }.max() ?? 1
            XCTAssertLessThan(Swift.max(apart, apartRight), 0.002, "from \(start ? "middle and sides" : "left and right")")
        }
    }

    func testTheValveAddsASecondHarmonicWhileItHolds() {
        func second(at dBFS: Double) -> Double {
            let out = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18)),
                          sine(1_000, amplitude: pow(10, dBFS / 20), frames: 96_000)).left
            return decibels(amplitude(out, at: 2_000)) - decibels(amplitude(out, at: 1_000))
        }
        // 15 dB held: the valve idles nearly twice as far from its middle as at rest. With the
        // bias left where it rests the 2nd would be some 5 dB lower, about −40 dB.
        XCTAssertGreaterThan(second(at: -6), -38)
        XCTAssertGreaterThan(second(at: -6), second(at: -40) + 10)
    }

    func testTheLowOvertonesDoNotFoldBackAndTheHighOnesHardly() {
        // 15 kHz: the 3rd is at 45 kHz and would fold back to 3 kHz. Held hard (threshold −32) the
        // sound is small at the curve; at threshold 0 it hits the curve as hard as it can.
        for threshold in [-32.0, 0] {
            let out = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 18, threshold: threshold)),
                          sine(15_000, amplitude: 0.9, frames: 96_000)).left
            XCTAssertLessThan(decibels(amplitude(out, at: 3_000)) - decibels(amplitude(out, at: 15_000)), -70, "threshold \(threshold)")
        }
        // A 20 kHz tone at full level, the hardest drive: its 9th is at 180 kHz, above three and a
        // half times the rate, and comes back to 12 kHz. That is what still folds.
        let top = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 18, threshold: 0)),
                      sine(20_000, amplitude: 1, frames: 96_000)).left
        let folded = decibels(amplitude(top, at: 12_000)) - decibels(amplitude(top, at: 20_000))
        XCTAssertLessThan(folded, -45)
        XCTAssertGreaterThan(folded, -75, "measured −62 dB: if this fails low, the header's limit can go")
    }

    func testResetPlaysLikeNew() {
        let settings = ValveCompressor.Settings(drive: 12, threshold: -18, time: 5, midSide: true, link: 0.5)
        let used = ValveCompressor(sampleRate: rate, settings: settings)
        run(used, sine(300, amplitude: 0.9, frames: 24_000), sine(200, amplitude: 0.4, frames: 24_000))
        used.reset()
        XCTAssertEqual(used.reduction, 0)
        let left = sine(180, amplitude: 0.6, frames: 4_800), right = sine(260, amplitude: 0.3, frames: 4_800)
        let again = run(used, left, right), new = run(ValveCompressor(sampleRate: rate, settings: settings), left, right)
        XCTAssertEqual(again.left, new.left)
        XCTAssertEqual(again.right, new.right)
    }

    func testMixAndDriveGlideWhereTheyAreTurned() {
        // Mix turned from the held sound to the dry one: the first millisecond is still nearly the held sound.
        let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, time: 0))
        let input = sine(1_000, amplitude: 0.7, frames: 24_000)
        let held = run(compressor, input).left.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
        compressor.settings.mix = 0
        let out = run(compressor, input).left
        XCTAssertLessThan(out[..<48].map { Swift.abs($0) }.max() ?? 1, held + 0.15 * (0.7 - held), "a tenth of the way after a millisecond: no step")
        XCTAssertEqual(out.suffix(4_800).map { Swift.abs($0) }.max() ?? 0, 0.7, accuracy: 0.01, "and it ends on the dry sound")
        // Drive thrown up: the held level rises to where it ends, with no jump on the way.
        let driven = ValveCompressor(sampleRate: rate, settings: .init(drive: 0, threshold: -18, time: 0))
        run(driven, input)
        driven.settings.drive = 18
        let after = run(driven, input).left
        let settled = after.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
        XCTAssertLessThan(after.prefix(4_800).map { Swift.abs($0) }.max() ?? 1, 1.25 * Swift.max(settled, 0.7 * 0.9))
    }

    func testAtAnotherSampleRateItHoldsAsMuch() {
        func settled(at sampleRate: Double) -> (out: Double, meter: Double) {
            let compressor = ValveCompressor(sampleRate: sampleRate, settings: .init(drive: 12, threshold: -18, time: 0))
            let frames = Int(2 * sampleRate)
            let tone = (0..<frames).map { (index: Int) -> Float in Float(0.5 * sin(2 * Double.pi * 1_000 * Double(index) / sampleRate)) }
            let out = run(compressor, tone).left.suffix(Int(sampleRate / 10))
            XCTAssertTrue(out.allSatisfy(\.isFinite))
            return (decibels(Double(out.map { Swift.abs($0) }.max() ?? 0)), Double(compressor.reduction))
        }
        let here = settled(at: 48_000)
        for other in [44_100.0, 96_000] {
            let there = settled(at: other)
            XCTAssertEqual(there.out, here.out, accuracy: 0.3, "\(other) Hz")
            XCTAssertEqual(there.meter, here.meter, accuracy: 0.3, "\(other) Hz")
        }
    }

    func testMixAtNoneIsTheDrySoundALatencyLate() {
        let input = sine(440, amplitude: 0.8, frames: 4_800)
        let out = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 18, threshold: -32, mix: 0)), input).left
        XCTAssertEqual(Array(out[late...]), Array(input[..<(input.count - late)]))
    }

    func testMakeupLiftsTheHeldSound() {
        let plain = settled(.init(drive: 6, threshold: -18), at: -12)
        let lifted = settled(.init(drive: 6, threshold: -18, makeup: 6), at: -12)
        XCTAssertEqual(lifted.out, plain.out + 6, accuracy: 0.05)
        XCTAssertEqual(lifted.meter, plain.meter, accuracy: 0.01, "behind the valve: it changes nothing the detector hears")
    }

    func testBlocksOfAnyLengthSoundTheSame() {
        let settings = ValveCompressor.Settings(drive: 12, threshold: -20, time: 5, midSide: true, link: 0.5)
        let left = sine(180, amplitude: 0.6, frames: 10_000), right = sine(260, amplitude: 0.3, frames: 10_000)
        let whole = run(ValveCompressor(sampleRate: rate, settings: settings), left, right, block: 10_000)
        let pieces = run(ValveCompressor(sampleRate: rate, settings: settings), left, right, block: 37)
        XCTAssertEqual(whole.left, pieces.left)
        XCTAssertEqual(whole.right, pieces.right)
    }

    /// The valve's curve leaves an offset that the 3 Hz blocker gives back after the sound has
    /// ended. `tailSeconds` after the latency the compressor is 80 dB down, at the hardest drive.
    func testAfterADrivenSoundTheCompressorIsQuietWithinItsTail() {
        let tail = ValveCompressor.latencySamples + Int(ValveCompressor.tailSeconds * 48_000)
        for settings in [ValveCompressor.Settings(drive: 18, threshold: -32, time: 0), .init(drive: 18, threshold: -32, time: 5, makeup: 12),
                         .init(drive: 18, threshold: 0, time: 2, makeup: 12)] {
            let compressor = ValveCompressor(sampleRate: 48_000, settings: settings)
            _ = run(compressor, sine(300, amplitude: 0.9, frames: 48_000))
            let after = run(compressor, [Float](repeating: 0, count: 2 * tail)).left
            let rest = after[tail...].map { Swift.abs($0) }.max() ?? 1
            XCTAssertLessThan(rest, 1e-4, "\(settings): \(rest) after the tail")
        }
    }

    func testASampleThatIsNotANumberComesOutAsSilenceAndTheCompressorGoesOn() {
        let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 18, threshold: -32, time: 5))
        var input = sine(1_000, amplitude: 0.7, frames: 9_600)
        input[4_000] = .nan
        input[4_001] = .infinity
        let out = run(compressor, input)
        XCTAssertTrue(out.left.allSatisfy(\.isFinite) && out.right.allSatisfy(\.isFinite))
        XCTAssertEqual(out.left[4_000], 0)
        XCTAssertTrue(compressor.reduction.isFinite)
        XCTAssertGreaterThan(amplitude(out.left, at: 1_000, last: 2_400), 0.02, "it plays on")
    }

    func testSettingsOutsideTheirRangesAreHeld() {
        let wild = ValveCompressor.Settings(drive: 90, threshold: .nan, time: 17, midSide: true, link: -1, mix: 4, makeup: -99).clamped
        XCTAssertEqual(wild, ValveCompressor.Settings(drive: 18, threshold: -12, time: 5, midSide: true, link: 0, mix: 1, makeup: -12))
    }
}
