@testable import EchoelDSP
import XCTest

final class LiveEQTests: XCTestCase {
    private let rate = 48_000.0

    private func sine(_ hz: Double, amplitude: Double = 0.25, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    /// `left` and `right` through `eq`, in blocks of `block` frames; the left and the right result.
    private func run(_ eq: LiveEQ, _ left: [Float], _ right: [Float]? = nil, block: Int = 512) -> (left: [Float], right: [Float]) {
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

    /// What `eq` does to a tone at `hz`, in dB.
    private func gain(_ eq: LiveEQ, at hz: Double) -> Double {
        decibels(amplitude(run(eq, sine(hz)).left, at: hz)) - decibels(0.25)
    }

    private func equaliser(_ band: LiveEQ.Band, at index: Int = 0) -> LiveEQ {
        let eq = LiveEQ(sampleRate: rate)
        eq.setBand(index, band)
        return eq
    }

    /// A stereo signal with the awkward values in it: both zeros, a subnormal, full scale.
    private var awkward: (left: [Float], right: [Float]) {
        var l = (0..<4_800).map { (index: Int) -> Float in
            let slow = 0.7 * sin(Double(index) * 0.031)
            let fast = 0.2 * sin(Double(index) * 1.7)
            return Float(slow + fast)
        }
        var r = (0..<4_800).map { (index: Int) -> Float in
            let value = 0.6 * sin(Double(index) * 0.047)
            return Float(value)
        }
        l[10] = -0.0
        l[11] = 0.0
        l[12] = Float.leastNonzeroMagnitude
        r[12] = -Float.leastNonzeroMagnitude
        l[13] = 1
        r[13] = -1
        return (l, r)
    }

    func testWithEveryBandAtZeroAndTheCutsOffTheSoundIsUntouchedBitForBit() {
        let input = awkward
        let out = run(LiveEQ(sampleRate: rate), input.left, input.right)
        XCTAssertEqual(out.left.map(\.bitPattern), input.left.map(\.bitPattern))
        XCTAssertEqual(out.right.map(\.bitPattern), input.right.map(\.bitPattern))
    }

    func testEveryStageSwitchedOnAtZeroStrengthStillLeavesTheSoundUntouched() {
        let eq = LiveEQ(sampleRate: rate)
        for index in 0..<LiveEQ.bandCount {
            eq.setBand(index, .init(shape: LiveEQ.Shape.allCases[index % LiveEQ.Shape.allCases.count], frequency: 100 * Double(index + 1),
                                    gain: 0, q: 1.4, place: LiveEQ.Place.allCases[index % LiveEQ.Place.allCases.count]))
        }
        let input = awkward
        let out = run(eq, input.left, input.right)
        XCTAssertEqual(out.left.map(\.bitPattern), input.left.map(\.bitPattern))
        XCTAssertEqual(out.right.map(\.bitPattern), input.right.map(\.bitPattern))
    }

    func testTheCoreWaitsForNothing() {
        XCTAssertEqual(LiveEQ.latencySamples, 0)
        XCTAssertEqual(LiveEQ(sampleRate: rate).latencySamples, 0)
        var impulse = [Float](repeating: 0, count: 64)
        impulse[0] = 1
        let out = run(equaliser(.init(shape: .bell, frequency: 1_000, gain: 6, q: 1)), impulse).left
        XCTAssertNotEqual(out[0], 0, "an impulse at sample 0 sounds at sample 0")
        XCTAssertGreaterThan(out[0], 1, "a boost adds to it from the first sample")
    }

    func testABellMakesTheSetGainAtItsCentreAndLeavesTheFarAwayAlone() {
        for setting in [9.0, -9, 12, -12] {
            let eq = equaliser(.init(shape: .bell, frequency: 1_000, gain: setting, q: 1))
            XCTAssertEqual(gain(eq, at: 1_000), setting, accuracy: 0.1, "\(setting) dB")
        }
        let eq = equaliser(.init(shape: .bell, frequency: 1_000, gain: 9, q: 1))
        XCTAssertEqual(gain(eq, at: 100), 0.1, accuracy: 0.3)
        XCTAssertEqual(gain(eq, at: 10_000), 0.1, accuracy: 0.3)
        XCTAssertEqual(gain(equaliser(.init(shape: .bell, frequency: 8_000, gain: 12, q: 4)), at: 8_000), 12, accuracy: 0.1)
    }

    func testABoostAndACutOfTheSameBellCancelInSeries() {
        let noise = (0..<9_600).map { (index: Int) -> Float in
            let carrier = sin(Double(index) * 0.9)
            let swell = cos(Double(index) * 0.013)
            return Float(0.5 * carrier * swell)
        }
        let eq = LiveEQ(sampleRate: rate)
        eq.setBand(0, .init(shape: .bell, frequency: 1_000, gain: 9, q: 1))
        eq.setBand(1, .init(shape: .bell, frequency: 1_000, gain: -9, q: 1))
        let out = run(eq, noise).left
        var worst: Float = 0
        for (a, b) in zip(out.dropFirst(2_000), noise.dropFirst(2_000)) { worst = Swift.max(worst, abs(a - b)) }
        XCTAssertLessThan(worst, 1e-4)
    }

    func testAShelfMakesItsGainBeyondTheCornerAndHalfOfItAtTheCorner() {
        let low = equaliser(.init(shape: .lowShelf, frequency: 200, gain: 6, q: 0.7071))
        XCTAssertEqual(gain(low, at: 20), 6, accuracy: 0.1)
        XCTAssertEqual(gain(low, at: 200), 3, accuracy: 0.1)
        XCTAssertEqual(gain(low, at: 5_000), 0, accuracy: 0.1)
        let high = equaliser(.init(shape: .highShelf, frequency: 4_000, gain: -6, q: 0.7071))
        XCTAssertEqual(gain(high, at: 100), 0, accuracy: 0.1)
        XCTAssertEqual(gain(high, at: 4_000), -3, accuracy: 0.1)
        XCTAssertEqual(gain(high, at: 16_000), -6, accuracy: 0.1)
    }

    func testTheCutsAreButterworthAtTheirCornerAndFallAtTheirSlope() {
        let low = LiveEQ(sampleRate: rate)
        low.lowCut = .init(frequency: 100, slope: .db12)
        XCTAssertEqual(gain(low, at: 100), -3.01, accuracy: 0.15)
        XCTAssertEqual(gain(low, at: 50), -12.3, accuracy: 0.3)
        XCTAssertEqual(gain(low, at: 1_000), 0, accuracy: 0.1)
        low.lowCut = .init(frequency: 100, slope: .db24)
        XCTAssertEqual(gain(low, at: 100), -3.01, accuracy: 0.15)
        XCTAssertEqual(gain(low, at: 50), -24.1, accuracy: 0.5)
        let high = LiveEQ(sampleRate: rate)
        high.highCut = .init(frequency: 8_000, slope: .db12)
        XCTAssertEqual(gain(high, at: 8_000), -3.01, accuracy: 0.15)
        XCTAssertEqual(gain(high, at: 16_000), -19.1, accuracy: 0.4)
        high.highCut = .init(frequency: 8_000, slope: .db48)
        XCTAssertEqual(gain(high, at: 8_000), -3.01, accuracy: 0.15)
        XCTAssertLessThan(gain(high, at: 16_000), -65)
    }

    func testABandOnTheMidLeavesTheSideAloneAndABandOnTheSideLeavesTheMid() {
        let tone = sine(1_000)
        let mono = tone
        let opposed = tone.map { -$0 }
        // The side of an in-phase tone is silence, so a side band has nothing to bend: bit for bit.
        let side = run(equaliser(.init(shape: .bell, frequency: 1_000, gain: 9, q: 1, place: .side)), mono, mono)
        XCTAssertEqual(side.left.map(\.bitPattern), mono.map(\.bitPattern))
        XCTAssertEqual(side.right.map(\.bitPattern), mono.map(\.bitPattern))
        // The mid of an opposed tone is silence: a mid band leaves it as it is.
        let mid = run(equaliser(.init(shape: .bell, frequency: 1_000, gain: 9, q: 1, place: .mid)), tone, opposed)
        XCTAssertEqual(mid.left.map(\.bitPattern), tone.map(\.bitPattern))
        XCTAssertEqual(mid.right.map(\.bitPattern), opposed.map(\.bitPattern))
        // And each does bend what it is set on, by the gain it is set to.
        let bentMid = run(equaliser(.init(shape: .bell, frequency: 1_000, gain: 9, q: 1, place: .mid)), mono, mono)
        XCTAssertEqual(decibels(amplitude(bentMid.left, at: 1_000)) - decibels(0.25), 9, accuracy: 0.1)
        XCTAssertEqual(bentMid.left, bentMid.right)
        let bentSide = run(equaliser(.init(shape: .bell, frequency: 1_000, gain: 9, q: 1, place: .side)), tone, opposed)
        XCTAssertEqual(decibels(amplitude(bentSide.left, at: 1_000)) - decibels(0.25), 9, accuracy: 0.1)
        var mostMid: Float = 0
        for (a, b) in zip(bentSide.left, bentSide.right) { mostMid = Swift.max(mostMid, abs(a + b)) }
        XCTAssertEqual(mostMid, 0, accuracy: 1e-6, "the mid is still silence")
    }

    func testTheBlockSizeNeverChangesTheSound() {
        let eq1 = LiveEQ(sampleRate: rate)
        let eq2 = LiveEQ(sampleRate: rate)
        for eq in [eq1, eq2] {
            eq.setBand(0, .init(shape: .lowShelf, frequency: 120, gain: 5, q: 0.8))
            eq.setBand(2, .init(shape: .bell, frequency: 2_500, gain: -7, q: 2.2, place: .mid))
            eq.setBand(4, .init(shape: .highShelf, frequency: 9_000, gain: 4, q: 0.7, place: .side))
            eq.highCut = .init(frequency: 15_000, slope: .db24)
            eq.output = -3
        }
        let input = awkward
        let whole = run(eq1, input.left, input.right, block: 4_800)
        let sliced = run(eq2, input.left, input.right, block: 7)
        XCTAssertEqual(whole.left.map(\.bitPattern), sliced.left.map(\.bitPattern))
        XCTAssertEqual(whole.right.map(\.bitPattern), sliced.right.map(\.bitPattern))
    }

    func testAValueThatIsNotANumberOrOutOfRangeTakesTheDefaultOrTheNearestEdge() {
        let wild = LiveEQ.Band(shape: .bell, frequency: .nan, gain: .infinity, q: -3, place: .stereo).clamped
        let flat = LiveEQ.Band()
        XCTAssertEqual(wild.frequency, flat.frequency)
        XCTAssertEqual(wild.gain, flat.gain)
        XCTAssertEqual(wild.q, 0.1)
        let loud = LiveEQ.Band(shape: .highShelf, frequency: 1e9, gain: 99, q: 1e9, place: .side).clamped
        XCTAssertEqual(loud.frequency, 20_000)
        XCTAssertEqual(loud.gain, 18)
        XCTAssertEqual(loud.q, 10)
        let cut = LiveEQ.Cut(frequency: -5, slope: .db48).clamped
        XCTAssertEqual(cut.frequency, 20)
    }

    func testASampleThatIsNotANumberComesOutAsSilenceAndEmptiesTheEqualiser() {
        let eq = LiveEQ(sampleRate: rate)
        eq.setBand(0, .init(shape: .bell, frequency: 500, gain: 12, q: 3))
        eq.lowCut = .init(frequency: 80, slope: .db24)
        var input = sine(500, frames: 9_600)
        input[4_000] = .nan
        input[4_001] = .infinity
        let out = run(eq, input).left
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertEqual(out[4_000], 0)
        XCTAssertEqual(out[4_001], 0)
        let clean = run(LiveEQ(sampleRate: rate).configured(), Array(input[4_002...])).left
        XCTAssertEqual(Array(out[4_002...]), clean, "after it the equaliser plays as one that has just begun")
    }

    func testTheOutputLevelScalesTheSoundAndZeroLeavesItAlone() {
        let eq = LiveEQ(sampleRate: rate)
        eq.output = -6
        XCTAssertEqual(gain(eq, at: 1_000), -6, accuracy: 0.01)
        eq.output = 0
        let input = awkward
        XCTAssertEqual(run(eq, input.left, input.right).left.map(\.bitPattern), input.left.map(\.bitPattern))
    }

    func testTheRingAfterTheHardestBandHasDiedAwayWithinTheTail() {
        let eq = equaliser(.init(shape: .bell, frequency: 20, gain: 18, q: 10))
        var input = sine(20, frames: 4_800)
        input += [Float](repeating: 0, count: Int((LiveEQ.tailSeconds + 0.5) * rate))
        let out = run(eq, input).left
        let peak = out.prefix(24_000).map { abs($0) }.max() ?? 0
        let rest = out.suffix(Int(0.5 * rate)).map { abs($0) }.max() ?? 1
        XCTAssertLessThan(rest, peak * 1e-3, "60 dB down by the end of the tail")
    }

    func testRisingFromZeroGainDoesNotJumpWhereTheKernelGlidesItInSteps() {
        // The kernel moves a gain in 32-frame steps; each step is a small change of the delta.
        let eq = LiveEQ(sampleRate: rate)
        let tone = sine(1_000, amplitude: 0.25, frames: 9_600)
        var l = tone, r = tone
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                var done = 0, step = 0
                while done < a.count {
                    let frames = Swift.min(32, a.count - done)
                    eq.setBand(0, .init(shape: .bell, frequency: 1_000, gain: Swift.min(12, Double(step) * 0.05), q: 1))
                    eq.process(left: x + done, right: y + done, frames: frames)
                    done += frames
                    step += 1
                }
            }
        }
        var second: Float = 0
        for index in 2..<l.count {
            let bend = l[index] - 2 * l[index - 1] + l[index - 2]
            second = Swift.max(second, abs(bend))
        }
        XCTAssertLessThan(second, 1.0 * 0.0172 * 2 + 0.001, "no larger a bend than the full boost's own tone")
    }
}

private extension LiveEQ {
    /// The equaliser of `testASampleThatIsNotANumber…` as it is set there, before any sound.
    func configured() -> LiveEQ {
        setBand(0, .init(shape: .bell, frequency: 500, gain: 12, q: 3))
        lowCut = .init(frequency: 80, slope: .db24)
        return self
    }
}
