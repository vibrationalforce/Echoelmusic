import EchoelDSP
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

    func testValuesOutsideTheirRangesAreHeldToThem() {
        let harmonics = Harmonics(sampleRate: rate, settings: .init(evenDrive: 2, evenFrequency: 1, evenLevel: .nan, oddDrive: -1,
                                                                  oddFrequency: 1e9, oddLevel: 3, channels: 7, output: 40))
        XCTAssertEqual(harmonics.settings, .init(evenDrive: 1, evenFrequency: 20, evenLevel: 0.4, oddDrive: 0, oddFrequency: 8_000,
                                                 oddLevel: 1, channels: 2, output: 12))
    }
}
