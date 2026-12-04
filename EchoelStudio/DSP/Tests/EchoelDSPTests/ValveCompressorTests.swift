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

    func testTheProgramsDifferInHowLongTheyHold() {
        func left(_ program: Int, sounding: Int, after: Int) -> (during: Double, after: Double) {
            let compressor = ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18, time: program))
            run(compressor, sine(1_000, amplitude: 0.7, frames: sounding))
            let during = Double(compressor.reduction)
            run(compressor, [Float](repeating: 0, count: after))
            return (during, Double(compressor.reduction))
        }
        // 0.3 s after the sound: the fast program is a time constant on, the slow one hardly moved.
        let fast = left(0, sounding: 48_000, after: 14_400), slow = left(3, sounding: 48_000, after: 14_400)
        XCTAssertLessThan(fast.during, -6)
        XCTAssertEqual(fast.after / fast.during, exp(-1), accuracy: 0.05)
        XCTAssertGreaterThan(slow.after / slow.during, 0.9)
        // The automatic program lets a short peak go as the fast one does, and holds what lasted.
        let peak = left(5, sounding: 2_400, after: 48_000), passage = left(5, sounding: 240_000, after: 48_000)
        XCTAssertLessThan(peak.after / peak.during, 0.25)
        XCTAssertGreaterThan(passage.after / passage.during, 0.6)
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

    func testTheValveAddsASecondHarmonicWhileItHolds() {
        func second(at dBFS: Double) -> Double {
            let out = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 12, threshold: -18)),
                          sine(1_000, amplitude: pow(10, dBFS / 20), frames: 96_000)).left
            return decibels(amplitude(out, at: 2_000)) - decibels(amplitude(out, at: 1_000))
        }
        XCTAssertGreaterThan(second(at: -6), -45)
        XCTAssertGreaterThan(second(at: -6), second(at: -40) + 10)
    }

    func testTheCurveDoesNotFoldBack() {
        // 15 kHz, driven hard: the 3rd is at 45 kHz and would fold back to 3 kHz.
        let out = run(ValveCompressor(sampleRate: rate, settings: .init(drive: 18, threshold: -32)),
                      sine(15_000, amplitude: 0.9, frames: 96_000)).left
        XCTAssertLessThan(decibels(amplitude(out, at: 3_000)) - decibels(amplitude(out, at: 15_000)), -70)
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
