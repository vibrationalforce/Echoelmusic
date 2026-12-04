@testable import EchoelDSP
import XCTest

final class TubeEQTests: XCTestCase {
    private let rate = 48_000.0
    private let late = TubeEQ.latencySamples

    private func sine(_ hz: Double, amplitude: Double = 0.25, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    private func run(_ eq: TubeEQ, _ left: [Float], _ right: [Float]? = nil, block: Int = 512) -> [Float] {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                var done = 0
                while done < a.count {
                    let frames = Swift.min(block, a.count - done)
                    eq.process(left: x + done, right: y + done, frames: frames)
                    done += frames
                }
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

    /// What the network alone does to a tone at `hz`, in dB (the valve not heard).
    private func gain(_ settings: TubeEQ.Settings, at hz: Double) -> Double {
        var s = settings
        s.valve = 0
        let out = run(TubeEQ(sampleRate: rate, settings: s), sine(hz))
        return decibels(amplitude(out, at: hz)) - decibels(0.25)
    }

    func testWithEveryBandFlatAndNoValveTheSoundOnlyWaits() {
        let input = sine(440, frames: 4_800)
        let out = run(TubeEQ(sampleRate: rate, settings: .init(valve: 0)), input)
        XCTAssertEqual(Array(out[late...]), Array(input[..<(input.count - late)]), "bit for bit, `latencySamples` late")
        XCTAssertTrue(out[..<late].allSatisfy { $0 == 0 })
    }

    func testTheLowBoostLiftsTheBottomAndLeavesTheMiddle() {
        let settings = TubeEQ.Settings(lowFrequency: 100, lowBoost: 9)
        XCTAssertEqual(gain(settings, at: 20), 9, accuracy: 0.5)
        XCTAssertEqual(gain(settings, at: 100), 4.5, accuracy: 0.5, "half of it at the corner")
        XCTAssertEqual(gain(settings, at: 2_000), 0, accuracy: 0.1)
    }

    func testBoostAndAttenuationTogetherOpenADipAboveTheBoost() {
        let settings = TubeEQ.Settings(lowFrequency: 60, lowBoost: 12, lowAttenuation: 6)
        XCTAssertGreaterThan(gain(settings, at: 30), 4, "the boost stays below")
        XCTAssertEqual(gain(settings, at: 100), -3.3, accuracy: 0.5, "and a dip opens above it")
        XCTAssertEqual(gain(settings, at: 800), 0, accuracy: 0.1)
        // The attenuation alone is a plain shelf two and a half times up.
        XCTAssertEqual(gain(.init(lowFrequency: 60, lowAttenuation: 6), at: 150), -3, accuracy: 0.4)
    }

    func testTheHighBoostIsABellThatSharpensWithItsQ() {
        let broad = TubeEQ.Settings(highFrequency: 5_000, highBoost: 8, highQ: 0.35)
        let sharp = TubeEQ.Settings(highFrequency: 5_000, highBoost: 8, highQ: 2)
        XCTAssertEqual(gain(broad, at: 5_000), 8, accuracy: 0.3)
        XCTAssertEqual(gain(sharp, at: 5_000), 8, accuracy: 0.3)
        XCTAssertGreaterThan(gain(broad, at: 2_500), gain(sharp, at: 2_500) + 3, "an octave below")
        XCTAssertEqual(gain(sharp, at: 500), 0, accuracy: 0.1)
    }

    func testTheHighAttenuationIsAShelfWithItsOwnFrequency() {
        let settings = TubeEQ.Settings(highFrequency: 10_000, highCutFrequency: 5_000, highAttenuation: 10)
        XCTAssertEqual(gain(settings, at: 5_000), -5, accuracy: 0.6)
        XCTAssertEqual(gain(settings, at: 18_000), -10, accuracy: 1)
        XCTAssertEqual(gain(settings, at: 500), 0, accuracy: 0.15)
    }

    func testTheValveColoursMoreTheHarderItIsDriven() {
        /// The 2nd and 3rd of a tone at −6 dBFS together, against the tone, in dB.
        func overtones(drive: Double, valve: Double = 1) -> Double {
            let out = run(TubeEQ(sampleRate: rate, settings: .init(drive: drive, valve: valve)), sine(1_000, amplitude: 0.5))
            let second = amplitude(out, at: 2_000), third = amplitude(out, at: 3_000)
            return decibels((second * second + third * third).squareRoot()) - decibels(amplitude(out, at: 1_000))
        }
        XCTAssertLessThan(overtones(drive: -12), -40)
        XCTAssertGreaterThan(overtones(drive: 0), overtones(drive: -12) + 8)
        XCTAssertGreaterThan(overtones(drive: 12), overtones(drive: 0) + 5)
        XCTAssertLessThan(overtones(drive: 12, valve: 0), -100, "not heard: none of it")
        XCTAssertEqual(overtones(drive: 12, valve: 0.5), overtones(drive: 12) - 6, accuracy: 1.5, "half heard: half of it")
    }

    func testTheValveKeepsTheLevelOfAToneAtMinusSix() {
        for drive in [-12.0, 0, 12, 24] {
            let out = run(TubeEQ(sampleRate: rate, settings: .init(drive: drive)), sine(1_000, amplitude: 0.5))
            XCTAssertEqual(decibels(amplitude(out, at: 1_000)), -6, accuracy: 1.2, "drive \(drive)")
        }
    }

    func testOutputSetsTheLevel() {
        let plain = run(TubeEQ(sampleRate: rate, settings: .init(drive: 0)), sine(1_000))
        let lower = run(TubeEQ(sampleRate: rate, settings: .init(drive: 0, output: -12)), sine(1_000))
        XCTAssertEqual(decibels(amplitude(lower, at: 1_000)), decibels(amplitude(plain, at: 1_000)) - 12, accuracy: 0.05)
    }

    func testTheLatencyIsTheSameWithAndWithoutTheValve() {
        for valve in [0.0, 1] {
            var click = [Float](repeating: 0, count: 2_048)
            click[100] = 0.5
            let out = run(TubeEQ(sampleRate: rate, settings: .init(drive: -12, valve: valve)), click)
            let loudest = out.indices.max { Swift.abs(out[$0]) < Swift.abs(out[$1]) }
            XCTAssertEqual(loudest, 100 + late, "valve \(valve)")
        }
    }

    func testBlocksOfAnyLengthSoundTheSame() {
        let settings = TubeEQ.Settings(lowBoost: 6, lowAttenuation: 3, highBoost: 4, highAttenuation: 2, drive: 6)
        let input = sine(180, amplitude: 0.6, frames: 10_000)
        XCTAssertEqual(run(TubeEQ(sampleRate: rate, settings: settings), input, block: 10_000),
                       run(TubeEQ(sampleRate: rate, settings: settings), input, block: 37))
    }

    func testResetEmptiesTheBandsAndTheValve() {
        let eq = TubeEQ(sampleRate: rate, settings: .init(lowFrequency: 20, lowBoost: 12, drive: 12))
        _ = run(eq, sine(30, amplitude: 0.9, frames: 9_600))
        eq.reset()
        let out = run(eq, [Float](repeating: 0, count: 4_800))
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
    }

    /// The low bands ring down and the valve's blocker gives back the offset of a driven sound.
    /// `tailSeconds` after the latency the equaliser is 80 dB down, at the hardest settings.
    func testAfterADrivenSoundTheEqualiserIsQuietWithinItsTail() {
        let tail = TubeEQ.latencySamples + Int(TubeEQ.tailSeconds * 48_000)
        for settings in [TubeEQ.Settings(lowFrequency: 20, lowBoost: 12, drive: 24), .init(lowFrequency: 120, lowBoost: 12, lowAttenuation: 12, drive: 24),
                         .init(drive: 24), .init(lowFrequency: 20, lowBoost: 12, valve: 0)] {
            let eq = TubeEQ(sampleRate: 48_000, settings: settings)
            _ = run(eq, sine(80, amplitude: 0.9, frames: 24_000))
            let after = run(eq, [Float](repeating: 0, count: 2 * tail))
            let rest = after[tail...].map { Swift.abs($0) }.max() ?? 1
            XCTAssertLessThan(rest, 1e-4, "\(settings): \(rest) after the tail")
        }
    }

    func testASampleThatIsNotANumberComesOutAsSilenceAndTheEqualiserGoesOn() {
        let eq = TubeEQ(sampleRate: rate, settings: .init(lowBoost: 12, highBoost: 12, drive: 12))
        var input = sine(1_000, amplitude: 0.7, frames: 9_600)
        input[4_000] = .nan
        input[4_001] = -.infinity
        let out = run(eq, input)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(amplitude(out, at: 1_000, last: 2_400), 0.1, "it plays on")
        // What was in the bands when the bad sample came is gone with it.
        let after = Array(out[(4_002 + late)..<(4_002 + late + 4)])
        XCTAssertTrue(after.allSatisfy { Swift.abs($0) < 2 }, "no burst")
        // In blocks of any length the same comes out: the valve hears what came before the bad
        // sample before it is emptied.
        XCTAssertEqual(run(TubeEQ(sampleRate: rate, settings: .init(lowBoost: 12, highBoost: 12, drive: 12)), input, block: 37), out)
        // Also with the bad sample first in its block, and last in it.
        for block in [4_000, 4_001] {
            XCTAssertEqual(run(TubeEQ(sampleRate: rate, settings: .init(lowBoost: 12, highBoost: 12, drive: 12)), input, block: block),
                           out, "blocks of \(block)")
        }
    }

    func testSettingsOutsideTheirRangesAreHeld() {
        let wild = TubeEQ.Settings(lowFrequency: 5, lowBoost: 40, lowAttenuation: -1, highFrequency: .nan, highBoost: .infinity,
                                   highQ: 9, highCutFrequency: 100, highAttenuation: 99, drive: 80, valve: -1, output: 50).clamped
        XCTAssertEqual(wild, TubeEQ.Settings(lowFrequency: 20, lowBoost: 12, lowAttenuation: 0, highFrequency: 10_000,
                                             highBoost: 0, highQ: 2, highCutFrequency: 5_000, highAttenuation: 12,
                                             drive: 24, valve: 0, output: 12))
    }
}
