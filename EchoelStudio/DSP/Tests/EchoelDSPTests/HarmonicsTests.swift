@testable import EchoelDSP
import XCTest

final class HarmonicsTests: XCTestCase {
    private let rate = 48_000.0

    private func sine(_ hz: Double, amplitude: Double = 0.5, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    /// Runs `left`/`right` through; both sides out.
    private func run(_ harmonics: Harmonics, _ left: [Float], _ right: [Float]? = nil) -> ([Float], [Float]) {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                harmonics.process(left: x, right: y, frames: a.count)
            }
        }
        return (l, r)
    }

    /// The amplitude of `hz` in the last half of `signal` (Goertzel over whole cycles of 1 Hz).
    private func amplitude(_ signal: [Float], at hz: Double) -> Double {
        let part = signal.suffix(24_000)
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

    func testEvenAddsTheSecondHarmonicAndOddTheThird() {
        let tone = sine(1_000)
        let even = Harmonics(sampleRate: rate, settings: .init(evenDrive: 0.5, evenFrequency: 20, evenLevel: 1, oddLevel: 0))
        let (e, _) = run(even, tone)
        XCTAssertGreaterThan(decibels(amplitude(e, at: 2_000)), -40, "an octave up")
        XCTAssertLessThan(amplitude(e, at: 3_000), amplitude(e, at: 2_000) / 30, "hardly a third")
        let odd = Harmonics(sampleRate: rate, settings: .init(evenLevel: 0, oddDrive: 0.5, oddFrequency: 20, oddLevel: 1))
        let (o, _) = run(odd, tone)
        XCTAssertGreaterThan(decibels(amplitude(o, at: 3_000)), -40, "an octave and a fifth up")
        XCTAssertLessThan(amplitude(o, at: 2_000), amplitude(o, at: 3_000) / 30, "hardly a second")
        // The overtones are added: the tone itself is left as it was.
        XCTAssertEqual(amplitude(o, at: 1_000), 0.5, accuracy: 0.005)
        XCTAssertEqual(amplitude(e, at: 1_000), 0.5, accuracy: 0.005)
        // At level 1 the harmonic is half the tone (−6 dB) once the drive weighs it fully.
        let full = run(Harmonics(sampleRate: rate, settings: .init(evenLevel: 0, oddDrive: 1, oddFrequency: 20, oddLevel: 1)), tone).0
        XCTAssertEqual(amplitude(full, at: 3_000), 0.25, accuracy: 0.02)
    }

    func testMoreDriveMakesMoreOvertones() {
        let tone = sine(500, amplitude: 0.2)
        let soft = run(Harmonics(sampleRate: rate, settings: .init(evenDrive: 0, evenFrequency: 20, evenLevel: 1, oddLevel: 0)), tone).0
        let hard = run(Harmonics(sampleRate: rate, settings: .init(evenDrive: 1, evenFrequency: 20, evenLevel: 1, oddLevel: 0)), tone).0
        XCTAssertGreaterThan(decibels(amplitude(hard, at: 1_000)) - decibels(amplitude(soft, at: 1_000)), 10)
        // The 3rd is weighted twice: it grows faster with the drive, as a weak curve's 3rd does.
        let softOdd = run(Harmonics(sampleRate: rate, settings: .init(evenLevel: 0, oddDrive: 0, oddFrequency: 20, oddLevel: 1)), tone).0
        let hardOdd = run(Harmonics(sampleRate: rate, settings: .init(evenLevel: 0, oddDrive: 1, oddFrequency: 20, oddLevel: 1)), tone).0
        XCTAssertGreaterThan(decibels(amplitude(hardOdd, at: 1_500)) - decibels(amplitude(softOdd, at: 1_500)), 20)
    }

    func testTheFrequencyKeepsTheBassClean() {
        let bass = sine(80)
        let low = run(Harmonics(sampleRate: rate, settings: .init(evenDrive: 0.8, evenFrequency: 20, evenLevel: 1, oddLevel: 0)), bass).0
        let high = run(Harmonics(sampleRate: rate, settings: .init(evenDrive: 0.8, evenFrequency: 4_000, evenLevel: 1, oddLevel: 0)), bass).0
        XCTAssertGreaterThan(decibels(amplitude(low, at: 160)) - decibels(amplitude(high, at: 160)), 30)
    }

    func testAtLevelZeroTheSoundPassesUnchanged() {
        let tone = sine(440)
        let (l, r) = run(Harmonics(sampleRate: rate, settings: .init(evenLevel: 0, oddLevel: 0)), tone)
        XCTAssertEqual(l.map(\.bitPattern), tone.map(\.bitPattern))
        XCTAssertEqual(r.map(\.bitPattern), tone.map(\.bitPattern))
    }

    func testMidAndSideLeaveTheOtherPartAlone() {
        let tone = sine(700)
        let settings = Harmonics.Settings(evenDrive: 1, evenFrequency: 20, evenLevel: 1, oddDrive: 1, oddFrequency: 20, oddLevel: 1)
        // A centred sound has no side: on the side it is left as it is.
        var side = settings
        side.channels = 2
        let (l, r) = run(Harmonics(sampleRate: rate, settings: side), tone)
        XCTAssertEqual(zip(l, tone).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 1e-6)
        XCTAssertEqual(zip(r, tone).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 1e-6)
        // A sound wholly on the side has no mid: on the mid it is left as it is.
        var mid = settings
        mid.channels = 1
        let opposite = tone.map { -$0 }
        let (ml, mr) = run(Harmonics(sampleRate: rate, settings: mid), tone, opposite)
        XCTAssertEqual(zip(ml, tone).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 1e-6)
        XCTAssertEqual(zip(mr, opposite).map { abs($0 - $1) }.max() ?? 1, 0, accuracy: 1e-6)
        // And on the mid, a centred sound gains overtones on both sides alike.
        let (cl, cr) = run(Harmonics(sampleRate: rate, settings: mid), tone)
        XCTAssertGreaterThan(amplitude(cl, at: 1_400), 1e-3)
        XCTAssertEqual(cl.map(\.bitPattern), cr.map(\.bitPattern))
    }

    func testNothingFoldsBackFromAHighTone() {
        // An 11 kHz tone: its 3rd, 33 kHz, would fold to 15 kHz; the odd generator's low-pass keeps
        // it from being made. (Its 2nd, 22 kHz, is below half the sample rate and may be made.)
        let tone = sine(11_000, amplitude: 0.8)
        let settings = Harmonics.Settings(evenDrive: 1, evenFrequency: 20, evenLevel: 1, oddDrive: 1, oddFrequency: 20, oddLevel: 1)
        let out = run(Harmonics(sampleRate: rate, settings: settings), tone).0
        for alias in [15_000.0, 4_000, 1_000] {
            XCTAssertLessThan(decibels(amplitude(out, at: alias)), -70, "\(alias) Hz")
        }
        // Where a 3rd (48 kHz − 3f) or a 2nd (2f − 48 kHz) would fold to, for higher tones.
        for (hz, folded) in [(10_000.0, 18_000.0), (14_000, 6_000), (14_000, 20_000)] {
            let o = run(Harmonics(sampleRate: rate, settings: settings), sine(hz, amplitude: 0.8)).0
            XCTAssertLessThan(decibels(amplitude(o, at: folded)), -70, "\(hz) Hz to \(folded) Hz")
        }
        // A 3 kHz tone's 3rd, 9 kHz, is far below the low-pass's reach: it is made.
        let mid = run(Harmonics(sampleRate: rate, settings: settings), sine(3_000, amplitude: 0.8)).0
        XCTAssertGreaterThan(decibels(amplitude(mid, at: 9_000)), -30)
    }

    func testABadSampleComesOutAsSilenceAndTheRestPlays() {
        var tone = sine(300, frames: 4_800)
        tone[100] = .nan
        let (l, _) = run(Harmonics(sampleRate: rate), tone)
        XCTAssertEqual(l[100], 0)
        XCTAssertTrue(l.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(l.suffix(1_000).map { abs($0) }.max() ?? 0, 0.3)
    }

    /// The loudest numbers a `Float` holds, raised by the output's 12 dB, are past what it can
    /// carry: they come out as silence, never as infinity, and the sound after them plays.
    func testASampleTooLoudToCarryComesOutAsSilence() {
        var tone = sine(300, frames: 4_800)
        tone[100] = .greatestFiniteMagnitude
        tone[101] = -.greatestFiniteMagnitude
        var settings = Harmonics.Settings()
        settings.output = 12
        let (l, r) = run(Harmonics(sampleRate: rate, settings: settings), tone)
        XCTAssertTrue(l.allSatisfy(\.isFinite) && r.allSatisfy(\.isFinite))
        XCTAssertEqual(l[100], 0)
        XCTAssertGreaterThan(l.suffix(1_000).map { abs($0) }.max() ?? 0, 0.3)
    }

    // MARK: - Sounds that are not one steady tone

    /// `seconds` of tones (`hz`, `amplitude` each) at `sampleRate`.
    private func tones(_ hz: [Double], amplitude: Double, seconds: Double = 1, sampleRate: Double) -> [Float] {
        (0..<Int(seconds * sampleRate)).map { (index: Int) -> Float in
            Float(hz.reduce(0) { $0 + amplitude * sin(2 * Double.pi * $1 * Double(index) / sampleRate) })
        }
    }

    /// The amplitude of `hz` in the last half second of `signal` at `sampleRate`.
    private func amplitude(_ signal: [Float], at hz: Double, sampleRate: Double) -> Double {
        let part = signal.suffix(Int(sampleRate / 2))
        let w = 2 * Double.pi * hz / sampleRate
        var s1 = 0.0, s2 = 0.0
        for x in part {
            let s0 = Double(x) + 2 * cos(w) * s1 - s2
            s2 = s1
            s1 = s0
        }
        let power = s1 * s1 + s2 * s2 - 2 * cos(w) * s1 * s2
        return 2 * Swift.max(power, 0).squareRoot() / Double(part.count)
    }

    private var everythingUp: Harmonics.Settings {
        .init(evenDrive: 1, evenFrequency: 20, evenLevel: 1, oddDrive: 1, oddFrequency: 20, oddLevel: 1)
    }

    /// When the sound ends, what the generators add ends with it: it is never louder than it was
    /// while the tone sounded, and `tailSeconds` later it is under −100 dBFS at every rate. (A
    /// follower of the level that fell slower than the sound once left the 2nd generator's offset
    /// standing: a thump of −19 dBFS out of silence.)
    func testWhenTheSoundEndsTheHarmonicsEndWithIt() {
        for sampleRate in [44_100.0, 48_000, 96_000] {
            for settings in [Harmonics.Settings(), everythingUp] {
                for hz in [60.0, 240, 2_000] {
                    // Whole cycles, then silence: the tone ends on a zero crossing.
                    let sounding = Int((0.5 * hz).rounded() / hz * sampleRate)
                    var input = tones([hz], amplitude: 0.5, sampleRate: sampleRate)
                    for index in sounding..<input.count { input[index] = 0 }
                    let (out, _) = run(Harmonics(sampleRate: sampleRate, settings: settings), input)
                    let late = out[(sounding + Int(Harmonics.tailSeconds * sampleRate))...].map { abs($0) }.max() ?? 1
                    XCTAssertLessThan(late, 1e-5, "\(hz) Hz at \(sampleRate), even level \(settings.evenLevel)")
                    let added = ((sounding / 2)..<sounding).map { abs(out[$0] - input[$0]) }.max() ?? 0
                    let early = out[sounding...].map { abs($0) }.max() ?? 1
                    XCTAssertLessThan(early, 1.25 * added + 0.01, "and nothing louder than the harmonics were")
                }
            }
        }
    }

    /// Two tones keep their own level and gain tones above them only: their overtones and the
    /// tones at their sums. Nothing of the tones themselves is added or taken, and next to nothing
    /// appears below them.
    func testTwoTonesKeepTheirLevelAndGainTonesAboveThem() {
        let pair = tones([300, 470], amplitude: 0.3, sampleRate: rate)
        var odd = everythingUp
        odd.evenLevel = 0
        let (third, _) = run(Harmonics(sampleRate: rate, settings: odd), pair)
        XCTAssertEqual(amplitude(third, at: 300), 0.3, accuracy: 0.003, "the lower tone as it was")
        XCTAssertEqual(amplitude(third, at: 470), 0.3, accuracy: 0.003, "the upper tone as it was")
        XCTAssertGreaterThan(decibels(amplitude(third, at: 1_070)), -30, "twice the lower plus the upper")
        XCTAssertGreaterThan(decibels(amplitude(third, at: 900)), -40, "the lower tone's 3rd")
        XCTAssertLessThan(decibels(amplitude(third, at: 130)), -60, "twice the lower less the upper: below both")
        var even = everythingUp
        even.oddLevel = 0
        let (second, _) = run(Harmonics(sampleRate: rate, settings: even), pair)
        XCTAssertEqual(amplitude(second, at: 300), 0.3, accuracy: 0.003)
        XCTAssertEqual(amplitude(second, at: 470), 0.3, accuracy: 0.003)
        XCTAssertGreaterThan(decibels(amplitude(second, at: 770)), -30, "the sum of the two")
        XCTAssertLessThan(decibels(amplitude(second, at: 170)), -55, "their difference: below both")
    }

    /// From 48 kHz up the generators listen to the same band, so a sound gains the same overtones
    /// at every rate: a tone well inside the band and one at its edge, where the 2nd generator
    /// hears 3 dB less. (The band once grew with the rate: twice the top at 96 kHz.)
    func testItSoundsTheSameAtEverySampleRateFrom48kHzUp() {
        for hz in [5_000.0, 9_000] {
            var levels: [Double] = []
            for sampleRate in [48_000.0, 96_000, 192_000] {
                var settings = everythingUp
                settings.oddLevel = 0
                let (out, _) = run(Harmonics(sampleRate: sampleRate, settings: settings),
                                   tones([hz], amplitude: 0.5, sampleRate: sampleRate))
                levels.append(decibels(amplitude(out, at: 2 * hz, sampleRate: sampleRate)))
            }
            XCTAssertGreaterThan(levels[0], -20, "the 2nd of a \(hz) Hz tone is made")
            XCTAssertEqual(levels[1], levels[0], accuracy: 0.5, "\(hz) Hz: 96 kHz as 48 kHz")
            XCTAssertEqual(levels[2], levels[0], accuracy: 0.5, "\(hz) Hz: 192 kHz as 48 kHz")
        }
    }

    /// One wild sample that a `Float` still carries does not fill the generators' filters or hold
    /// their followers up: a second later the sound gains what it gains without it. (A follower
    /// once took the sample whole and was seconds in falling.)
    func testAWildSampleDoesNotFillTheGenerators() {
        let tone = tones([300], amplitude: 0.5, seconds: 2, sampleRate: rate)
        var wild = tone
        wild[4_800] = 1e30
        let (clean, _) = run(Harmonics(sampleRate: rate, settings: everythingUp), tone)
        let (out, _) = run(Harmonics(sampleRate: rate, settings: everythingUp), wild)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        let late = zip(out, clean).dropFirst(4_800 + 48_000).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(late, 1e-4, "a second later the generators are back")
    }

    /// A change of `channels` starts every generator empty: the ones that rested do not come in
    /// with what they last heard.
    func testAChangeOfChannelsStartsTheGeneratorsEmpty() {
        let harmonics = Harmonics(sampleRate: rate, settings: everythingUp)
        _ = run(harmonics, sine(200, frames: 4_800))
        harmonics.settings.channels = 1
        _ = run(harmonics, [Float](repeating: 0, count: 1))
        harmonics.settings.channels = 2
        let (l, r) = run(harmonics, [Float](repeating: 0, count: 4_800))
        XCTAssertEqual(l.map { abs($0) }.max(), 0, "silence in, silence out")
        XCTAssertEqual(r.map { abs($0) }.max(), 0)
    }

    /// The two chains of a generator's pair are a quarter cycle apart from 15 Hz up, at every rate.
    func testThePairIsAQuarterCycleApart() {
        for sampleRate in [44_100.0, 48_000, 96_000, 192_000] {
            let sections = Harmonics.pairSections
            let c = Harmonics.quarterCyclePair(sections: sections, edge: Harmonics.pairEdge, sampleRate: sampleRate)
            XCTAssertEqual(c.count, 2 * sections)
            XCTAssertTrue(c.allSatisfy { $0 > 0 && $0 < 1 }, "every section is stable")
            // The phase of one chain at `w` radians a sample: each section is (c − z⁻²)/(1 − c·z⁻²).
            func phase(_ chain: ArraySlice<Double>, _ w: Double, wait: Double) -> Double {
                chain.reduce(-wait * w) { sum, c in
                    sum + atan2(sin(2 * w), c - cos(2 * w)) - atan2(c * sin(2 * w), 1 - c * cos(2 * w))
                }
            }
            var worst = 0.0
            for step in 0...2_000 {
                let hz = Harmonics.pairEdge * pow(sampleRate / 4 / Harmonics.pairEdge, Double(step) / 2_000)
                let w = 2 * Double.pi * hz / sampleRate
                let apart = phase(c[..<sections], w, wait: 0) - phase(c[sections...], w, wait: 1)
                let turned = apart - 2 * Double.pi * (apart / (2 * Double.pi)).rounded()
                worst = Swift.max(worst, abs(abs(turned) - Double.pi / 2))
            }
            XCTAssertLessThan(worst * 180 / Double.pi, sampleRate > 100_000 ? 2 : 1, "degrees off at \(sampleRate)")
        }
    }

    func testValuesOutsideTheirRangesAreHeldToThem() {
        let harmonics = Harmonics(sampleRate: rate, settings: .init(evenDrive: 2, evenFrequency: 1, evenLevel: .nan, oddDrive: -1,
                                                                  oddFrequency: 1e9, oddLevel: 3, channels: 7, output: 40))
        XCTAssertEqual(harmonics.settings, .init(evenDrive: 1, evenFrequency: 20, evenLevel: 0.4, oddDrive: 0, oddFrequency: 8_000,
                                                 oddLevel: 1, channels: 2, output: 12))
    }
}
