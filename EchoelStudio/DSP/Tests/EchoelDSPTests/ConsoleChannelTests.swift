@testable import EchoelDSP
import XCTest

final class ConsoleChannelTests: XCTestCase {
    private let rate = 48_000.0
    private let late = ConsoleChannel.latencySamples

    private func sine(_ hz: Double, amplitude: Double = 0.5, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    private func run(_ channel: ConsoleChannel, _ left: [Float], _ right: [Float]? = nil, block: Int = 512)
        -> (left: [Float], right: [Float]) {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                var done = 0
                while done < a.count {
                    let frames = Swift.min(block, a.count - done)
                    channel.process(left: x + done, right: y + done, frames: frames)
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

    /// The 1st, 2nd and 3rd of the 1 kHz tone in `out`, in dBFS.
    private func harmonics(of out: [Float]) -> (h1: Double, h2: Double, h3: Double) {
        (decibels(amplitude(out, at: 1_000)), decibels(amplitude(out, at: 2_000)), decibels(amplitude(out, at: 3_000)))
    }

    /// The 1st, 2nd and 3rd of a 1 kHz tone at `amplitude` through `settings`, in dBFS.
    private func harmonics(_ settings: ConsoleChannel.Settings, amplitude a: Double = 0.5) -> (h1: Double, h2: Double, h3: Double) {
        harmonics(of: run(ConsoleChannel(sampleRate: rate, settings: settings), sine(1_000, amplitude: a)).left)
    }

    /// What the channel does to a quiet tone at `hz`, in dB.
    private func gain(_ settings: ConsoleChannel.Settings, at hz: Double) -> Double {
        let out = run(ConsoleChannel(sampleRate: rate, settings: settings), sine(hz, amplitude: 0.01)).left
        return decibels(amplitude(out, at: hz)) - decibels(0.01)
    }

    func testTheCleanCircuitAddsNothing() {
        let clean = harmonics(.init(circuit: 0, drive: 24))
        XCTAssertEqual(clean.h1, -6.02, accuracy: 0.02)
        XCTAssertLessThan(clean.h2, -110)
        XCTAssertLessThan(clean.h3, -110)
    }

    func testTheTransformerAddsOddHarmonicsOnly() {
        let iron = harmonics(.init(circuit: 1, drive: 6)), hot = harmonics(.init(circuit: 1, drive: 18))
        XCTAssertGreaterThan(iron.h3, iron.h1 - 30)
        XCTAssertLessThan(iron.h2, -100)
        XCTAssertGreaterThan(hot.h3 - hot.h1, iron.h3 - iron.h1 + 6, "driven harder, more of it")
    }

    func testTheValveAddsMoreOfTheSecondThanOfTheThird() {
        let valve = harmonics(.init(circuit: 2, drive: 0))
        XCTAssertEqual(valve.h2 - valve.h1, -25, accuracy: 2)
        XCTAssertGreaterThan(valve.h2, valve.h3 + 6)
        let classA = harmonics(.init(circuit: 3, drive: 0), amplitude: 0.1)
        XCTAssertGreaterThan(classA.h2, classA.h3 + 10, "class A, quiet: a little of the second")
        XCTAssertLessThan(classA.h2 - classA.h1, valve.h2 - valve.h1 - 15)
    }

    func testEvenAndOddAddAHarmonicOfTheirOwnToTheCleanCircuit() {
        let even = harmonics(.init(circuit: 0, drive: 6, even: 1))
        XCTAssertGreaterThan(even.h2, even.h1 - 30)
        XCTAssertLessThan(even.h3, even.h2 - 20)
        let odd = harmonics(.init(circuit: 0, drive: 6, odd: 1))
        XCTAssertGreaterThan(odd.h3, odd.h1 - 35)
        XCTAssertLessThan(odd.h2, -100)
    }

    /// Even and Odd add to what each circuit gives of its own: step by step more Even is more of
    /// the 2nd against the tone and more Odd more of the 3rd, with no hole on the way. (Added the
    /// other way round, Even first took the valve's own 2nd away.)
    ///
    /// Each render has a channel of its own; they run side by side (`sideBySide`) and are read in
    /// the order the steps compare them.
    func testEvenAndOddAddToWhatEachCircuitGives() {
        let drives = [0.0, 12], shares = [0.25, 0.5, 0.75, 1]
        // Every render the steps read, in their order: none, then even and odd for each share.
        var all: [ConsoleChannel.Settings] = []
        for circuit in 0...3 {
            for drive in drives {
                all.append(.init(circuit: circuit, drive: drive))
                for share in shares {
                    all.append(.init(circuit: circuit, drive: drive, even: share))
                    all.append(.init(circuit: circuit, drive: drive, odd: share))
                }
            }
        }
        let settings = all
        let test = Apart(value: self)
        let measured = sideBySide(settings.count) { index in test.value.harmonics(settings[index]) }
        guard measured.count == settings.count else { return XCTFail("\(measured.count) of \(settings.count) renders") }
        var next = 0
        for circuit in 0...3 {
            for drive in drives {
                let which = "\(ConsoleChannel.circuitNames[circuit]) at \(drive) dB"
                let none = measured[next]
                next += 1
                var second = none.h2 - none.h1, third = none.h3 - none.h1
                for share in shares {
                    let even = measured[next], odd = measured[next + 1]
                    next += 2
                    XCTAssertGreaterThan(even.h2 - even.h1, second + 0.1, "\(which), even \(share)")
                    second = even.h2 - even.h1
                    XCTAssertGreaterThan(odd.h3 - odd.h1, third + 0.1, "\(which), odd \(share)")
                    third = odd.h3 - odd.h1
                }
            }
        }
    }

    func testDriveChangesTheColourMoreThanTheLevel() {
        // A tone at −6 dBFS keeps its level whatever it is driven into, and however hard.
        for circuit in 0...3 {
            for drive in [0.0, 12, 24] {
                let out = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: circuit, drive: drive, even: 0.5, odd: 0.5)),
                              sine(1_000)).left
                let power = out.suffix(24_000).reduce(0.0) { $0 + Double($1) * Double($1) } / 24_000
                XCTAssertEqual(10 * log10(power), -9.03, accuracy: 0.3, "\(ConsoleChannel.circuitNames[circuit]) at \(drive) dB")
                // The tone itself stays the loudest thing there and the right way up: the curve
                // never turns back, so no drive makes the tone give way to its overtones.
                XCTAssertGreaterThan(decibels(amplitude(out, at: 1_000)), -10, "\(ConsoleChannel.circuitNames[circuit]) at \(drive) dB")
                var dot = 0.0
                for index in 24_000..<48_000 { dot += Double(out[index]) * sin(2 * Double.pi * 1_000 * Double(index - late) / 48_000) }
                XCTAssertGreaterThan(dot, 0, "\(ConsoleChannel.circuitNames[circuit]) at \(drive) dB")
            }
        }
        // A stage that bends holds the loud sound back, so a quiet one comes up with the drive;
        // the clean circuit only passes it on.
        XCTAssertGreaterThan(gain(.init(circuit: 1, drive: 24), at: 1_000), 6)
        XCTAssertEqual(gain(.init(circuit: 0, drive: 24), at: 1_000), 0, accuracy: 0.01)
    }

    func testTheCurveFoldsBackFarLessThanItWouldAtTheSampleRate() {
        // A tone at 14 kHz, driven hard: its 3rd is at 42 kHz, which a curve at the sample rate
        // folds back to 6 kHz. At four times the rate only far higher overtones can land there.
        let input = sine(14_000)
        let plain = input.map { Float(tanh(Double($0) * 8)) }
        let folded = decibels(amplitude(plain, at: 6_000)) - decibels(amplitude(plain, at: 14_000))
        let out = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: 1, drive: 18)), input).left
        let kept = decibels(amplitude(out, at: 6_000)) - decibels(amplitude(out, at: 14_000))
        XCTAssertGreaterThan(folded, -15)
        XCTAssertLessThan(kept, folded - 30)
        // Driven as it comes, nothing of it is left to hear.
        let mild = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: 1, drive: 6)), input).left
        XCTAssertLessThan(decibels(amplitude(mild, at: 6_000)) - decibels(amplitude(mild, at: 14_000)), -80)
    }

    func testCrosstalkLetsALittleOfEachSideIntoTheOther() {
        let silent = [Float](repeating: 0, count: 48_000)
        let none = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: 0)), sine(1_000), silent)
        XCTAssertTrue(none.right.allSatisfy { $0 == 0 })
        let some = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: 0, crosstalk: -40)), sine(1_000), silent)
        XCTAssertEqual(decibels(amplitude(some.right, at: 1_000)) - decibels(amplitude(some.left, at: 1_000)), -40, accuracy: 0.2)
    }

    func testTheLowCutFallsAtTwelveDecibelsAnOctave() {
        XCTAssertEqual(gain(.init(circuit: 0, lowCut: 120), at: 30), -24, accuracy: 1)
        XCTAssertEqual(gain(.init(circuit: 0, lowCut: 120), at: 120), -3, accuracy: 0.3)
        XCTAssertEqual(gain(.init(circuit: 0, lowCut: 20), at: 30), 0, accuracy: 0.1, "at 20 Hz it is out of the path")
    }

    /// The cut fades in and out of the path: turned to 20 Hz under a low tone, and back up, the
    /// sound never steps further between two samples than the tone itself does at its steepest.
    func testTheLowCutComesIntoAndOutOfThePathWithoutAStep() {
        let tone = sine(70, amplitude: 0.8, frames: 14_400)
        let usual = 0.8 * 2 * Double.pi * 70 / 48_000
        // Turned where the tone crosses zero (10.5 cycles in) and at its crest (10.75).
        for turn in [7_200, 7_371] {
            for (from, to) in [(400.0, 20.0), (20, 400), (120, 20)] {
                let channel = ConsoleChannel(sampleRate: 48_000, settings: .init(circuit: 0, drive: 0, lowCut: from))
                let before = run(channel, Array(tone[..<turn])).left
                channel.settings.lowCut = to
                let after = run(channel, Array(tone[turn...])).left
                var worst = 0.0
                var last = Double(before.last ?? 0)
                for sample in after.prefix(2_400) {
                    worst = Swift.max(worst, Swift.abs(Double(sample) - last))
                    last = Double(sample)
                }
                XCTAssertLessThan(worst, 1.5 * usual, "low cut \(from) → \(to) at \(turn): a step of \(worst) against \(usual)")
            }
        }
    }

    /// A bent sound carries an offset; the blocker gives it back after the sound has ended.
    /// `tailSeconds` after the latency the channel is 80 dB down, at the hardest drive.
    func testAfterAHardDrivenSoundTheChannelIsQuietWithinItsTail() {
        let tail = ConsoleChannel.latencySamples + Int(ConsoleChannel.tailSeconds * 48_000)
        for (circuit, even) in [(2, 0.0), (3, 0), (0, 1), (2, 1)] {
            let channel = ConsoleChannel(sampleRate: 48_000, settings: .init(circuit: circuit, drive: 24, even: even, low: 12))
            _ = run(channel, sine(300, amplitude: 0.9, frames: 24_000))
            let after = run(channel, [Float](repeating: 0, count: 2 * tail)).left
            let rest = after[tail...].map { Swift.abs($0) }.max() ?? 1
            XCTAssertLessThan(rest, 1e-4, "circuit \(circuit), even \(even): \(rest) after the tail")
        }
        let valve = ConsoleChannel(sampleRate: 48_000, settings: .init(circuit: 2, drive: 24))
        _ = run(valve, sine(300, amplitude: 0.9, frames: 24_000))
        let soon = run(valve, [Float](repeating: 0, count: 600)).left[ConsoleChannel.latencySamples..<300].map { Swift.abs($0) }.max() ?? 0
        XCTAssertGreaterThan(soon, 0.003, "right after the sound the offset is there: \(soon)")
    }

    func testTheThreeBandsEachMoveTheirOwnRange() {
        XCTAssertEqual(gain(.init(circuit: 0, low: 6), at: 25), 6, accuracy: 0.5)
        XCTAssertEqual(gain(.init(circuit: 0, low: 6), at: 2_000), 0, accuracy: 0.1)
        XCTAssertEqual(gain(.init(circuit: 0, mid: -9, midFrequency: 3_000), at: 3_000), -9, accuracy: 0.2)
        XCTAssertEqual(gain(.init(circuit: 0, mid: -9, midFrequency: 3_000), at: 100), 0, accuracy: 0.15)
        XCTAssertEqual(gain(.init(circuit: 0, high: 8), at: 20_000), 8, accuracy: 0.8)
        XCTAssertEqual(gain(.init(circuit: 0, high: 8), at: 300), 0, accuracy: 0.1)
    }

    func testTheLatencyIsTheSameInEveryCircuit() {
        for circuit in 0...3 {
            var click = [Float](repeating: 0, count: 2_048)
            click[100] = 0.5
            let out = run(ConsoleChannel(sampleRate: rate, settings: .init(circuit: circuit, drive: 0)), click).left
            let loudest = out.indices.max { Swift.abs(out[$0]) < Swift.abs(out[$1]) }
            XCTAssertEqual(loudest, 100 + late, ConsoleChannel.circuitNames[circuit])
        }
    }

    func testOutputSetsTheLevelAndGlidesThere() {
        let channel = ConsoleChannel(sampleRate: rate, settings: .init(circuit: 0))
        let input = sine(1_000, amplitude: 0.1)
        _ = run(channel, input)
        channel.settings.output = -12
        let out = run(channel, input).left
        XCTAssertEqual(decibels(amplitude(out, at: 1_000)), -32, accuracy: 0.05)
        let first = out[..<48].map { Swift.abs($0) }.max() ?? 0
        XCTAssertGreaterThan(first, 0.08, "the first millisecond is hardly quieter: no step")
    }

    /// Drive pushes the sound into the stage and the level is brought back behind it. Thrown while
    /// a tone plays, the two move together: the level is the one of the drive that plays.
    func testDriveThrownWhileATonePlaysIsNoLouderOnTheWay() {
        for circuit in 0...3 {
            for (from, to) in [(0.0, 24.0), (24.0, 0.0)] {
                let channel = ConsoleChannel(sampleRate: rate, settings: .init(circuit: circuit, drive: from, even: 0.5, odd: 0.5))
                let before = run(channel, sine(1_000, frames: 24_000)).left.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
                channel.settings.drive = to
                let after = run(channel, sine(1_000, frames: 24_000)).left
                let onTheWay = after.prefix(4_800).map { Swift.abs($0) }.max() ?? 0
                let settled = after.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
                XCTAssertLessThan(onTheWay, 1.25 * Swift.max(before, settled),
                                  "\(ConsoleChannel.circuitNames[circuit]), drive \(from) → \(to)")
            }
        }
    }

    /// A circuit is a choice and changes at once, and the level that belongs to its curve with it.
    func testACircuitSwitchedWhileATonePlaysKeepsTheLevel() {
        for (from, to) in [(1, 0), (0, 1), (2, 0), (0, 3), (3, 2)] {
            let channel = ConsoleChannel(sampleRate: rate, settings: .init(circuit: from, drive: 24))
            let before = run(channel, sine(1_000, frames: 24_000)).left.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
            channel.settings.circuit = to
            let after = run(channel, sine(1_000, frames: 24_000)).left
            let onTheWay = after.prefix(4_800).map { Swift.abs($0) }.max() ?? 0
            let settled = after.suffix(4_800).map { Swift.abs($0) }.max() ?? 0
            XCTAssertLessThan(onTheWay, 1.25 * Swift.max(before, settled),
                              "\(ConsoleChannel.circuitNames[from]) → \(ConsoleChannel.circuitNames[to])")
            XCTAssertGreaterThan(after.prefix(480).map { Swift.abs($0) }.max() ?? 0, 0.6 * Swift.min(before, settled),
                                 "and no hole: \(ConsoleChannel.circuitNames[from]) → \(ConsoleChannel.circuitNames[to])")
        }
    }

    /// Even and Odd work on what the circuit gives, which is bounded, so the whole curve never
    /// turns back: however hard it is driven, the tone does not give way to its own overtone.
    ///
    /// One render a case, read twice — its harmonics and which way up the tone comes out — each
    /// with a channel of its own, side by side (`sideBySide`).
    func testOddAtItsMostNeverLetsTheToneGiveWayToItsOvertone() {
        XCTAssertEqual(ConsoleChannel.circuitNames.count, ConsoleChannel.circuitCount)
        var all: [(settings: ConsoleChannel.Settings, tone: Double)] = []
        for circuit in 0...3 {
            for drive in [12.0, 19.5, 24] {
                for tone in [0.5, 1.0] { all.append((.init(circuit: circuit, drive: drive, even: 1, odd: 1), tone)) }
            }
        }
        let cases = all
        let test = Apart(value: self)
        let outs = sideBySide(cases.count) { index in
            test.value.run(ConsoleChannel(sampleRate: test.value.rate, settings: cases[index].settings),
                           test.value.sine(1_000, amplitude: cases[index].tone)).left
        }
        XCTAssertEqual(outs.count, cases.count, "every case rendered")
        for (played, out) in zip(cases, outs) {
            let h = harmonics(of: out)
            let which = "\(ConsoleChannel.circuitNames[played.settings.circuit]) at \(played.settings.drive) dB, tone \(played.tone)"
            XCTAssertGreaterThan(h.h1, h.h3 + 3, which)
            XCTAssertGreaterThan(h.h1, h.h2 + 3, which)
            // And the right way up: a curve that turned back would give the tone back upside down.
            var dot = 0.0
            for index in 24_000..<48_000 { dot += Double(out[index]) * sin(2 * Double.pi * 1_000 * Double(index - late) / 48_000) }
            XCTAssertGreaterThan(dot, 0, which)
        }
    }

    func testResetEmptiesTheChannel() {
        let channel = ConsoleChannel(sampleRate: rate, settings: .init(circuit: 2, drive: 24, lowCut: 80, low: 12, high: 12))
        _ = run(channel, sine(60, amplitude: 0.9, frames: 9_600))
        channel.reset()
        let out = run(channel, [Float](repeating: 0, count: 4_800))
        XCTAssertTrue(out.left.allSatisfy { $0 == 0 } && out.right.allSatisfy { $0 == 0 })
    }

    func testBlocksOfAnyLengthSoundTheSame() {
        let settings = ConsoleChannel.Settings(circuit: 2, drive: 12, even: 0.3, odd: 0.2, crosstalk: -50, lowCut: 80, low: 3,
                                               mid: -2, high: 4)
        let input = sine(180, amplitude: 0.6, frames: 10_000)
        XCTAssertEqual(run(ConsoleChannel(sampleRate: rate, settings: settings), input, block: 10_000).left,
                       run(ConsoleChannel(sampleRate: rate, settings: settings), input, block: 37).left)
    }

    func testASampleThatIsNotANumberComesOutAsSilenceAndTheChannelGoesOn() {
        let channel = ConsoleChannel(sampleRate: rate, settings: .init(circuit: 2, drive: 24, low: 12, high: 12))
        var input = sine(1_000, amplitude: 0.7, frames: 9_600)
        input[4_000] = .nan
        input[4_001] = .infinity
        let out = run(channel, input)
        XCTAssertTrue(out.left.allSatisfy(\.isFinite) && out.right.allSatisfy(\.isFinite))
        XCTAssertEqual(out.left[4_000], 0)
        XCTAssertGreaterThan(amplitude(out.left, at: 1_000, last: 2_400), 0.1, "it plays on")
    }

    func testSettingsOutsideTheirRangesAreHeld() {
        let wild = ConsoleChannel.Settings(circuit: 12, drive: -5, even: 3, odd: .nan, crosstalk: 0, lowCut: 1, low: 40, mid: -40,
                                           midFrequency: 50_000, high: .infinity, output: -90).clamped
        XCTAssertEqual(wild, ConsoleChannel.Settings(circuit: 3, drive: 0, even: 1, odd: 0, crosstalk: -30, lowCut: 20, low: 12,
                                                     mid: -12, midFrequency: 8_000, high: 0, output: -24))
    }
}
