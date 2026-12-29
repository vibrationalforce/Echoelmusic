@testable import EchoelDSP
import XCTest

/// Deepmaster Live: the chain with no wait (`Deepmaster/tests/live_test.cpp` of the desktop plug-in).
final class DeepmasterLiveTests: XCTestCase {
    func testFastFeedbackAttackCannotExceedTheStaticReductionOnTheFirstFrame() {
        var settings = Deepmaster.Settings()
        settings.glueFeedback = true
        settings.glueMix = 100
        settings.glueRatio = 10
        settings.glueAttack = 0.1
        settings.glueThreshold = -24
        settings.glueDetectorHighPass = 20
        settings.glueKnee = 0
        let peak = 0.5
        let limit = (20 * log10(peak) - settings.glueThreshold) * (1 - 1 / settings.glueRatio)
        for rate in [44_100.0, 48_000, 88_200, 96_000, 192_000] {
            let master = Deepmaster(sampleRate: rate, settings: settings, live: true)
            let first = master.tick(peak, -peak)
            let reduction = 20 * log10(peak / abs(first.0))
            XCTAssertGreaterThan(reduction, 1)
            XCTAssertLessThanOrEqual(reduction, limit + 0.01, "at \(rate) Hz")
            XCTAssertEqual(first.0, -first.1, accuracy: 1e-8)
        }
    }

    private let rate = 48_000.0

    private func sine(_ frequency: Double, amplitude: Double, at index: Int) -> Double {
        amplitude * sin(2 * Double.pi * frequency * Double(index) / 48_000)
    }

    func testNeutralLiveIsAZeroLatencyPassThrough() {
        let live = Deepmaster(sampleRate: rate, live: true)
        XCTAssertTrue(live.isLive)
        XCTAssertEqual(live.latency, 0)
        XCTAssertGreaterThan(Deepmaster(sampleRate: rate).latency, 0, "the other variant still waits")
        let first = live.tick(0.1, -0.1)
        XCTAssertEqual(first.0, 0.1, accuracy: 1e-8)
        XCTAssertEqual(first.1, -0.1, accuracy: 1e-8)
        for index in 0..<4_800 {
            let x = sine(440, amplitude: 0.5, at: index)
            let y = live.tick(x, x)
            XCTAssertEqual(y.0, x, "sample \(index)")
            XCTAssertEqual(y.1, x, "sample \(index)")
        }
    }

    func testALiveChainThatStartsOverSoundsLikeANewOneWithItsSettings() {
        var settings = Deepmaster.Settings()
        settings.console = 2
        settings.consoleDrive = 12
        settings.body.mix = 50
        settings.push = 12
        settings.ceiling = -3
        let new = Deepmaster(sampleRate: rate, settings: settings, live: true)
        let old = Deepmaster(sampleRate: rate, live: true)
        old.settings = settings
        old.reset()
        for n in 0..<2_400 {
            let x = sine(220, amplitude: 0.5, at: n)
            let expected = new.tick(x, -x), heard = old.tick(x, -x)
            XCTAssertEqual(heard.0, expected.0, accuracy: 1e-12, "left \(n)")
            XCTAssertEqual(heard.1, expected.1, accuracy: 1e-12, "right \(n)")
        }
    }

    func testAnUnlimitedSineIsTheInputTimesThePushOnEverySample() {
        var settings = Deepmaster.Settings()
        settings.push = 6
        settings.ceiling = -1
        let live = Deepmaster(sampleRate: rate, settings: settings, live: true)
        let push = Deepmaster.gain(6)
        var inexact = 0
        for index in 0..<48_000 {
            let x = sine(1_000, amplitude: Deepmaster.gain(-14), at: index)
            let y = live.tick(x, x)
            if y.0 != x * push || y.1 != x * push { inexact += 1 }
        }
        XCTAssertEqual(inexact, 0)
        XCTAssertEqual(live.reduction, 0)
    }

    func testPeaksAboveTheCeilingAreHeldOnEverySampleAndTheSineComesBack() {
        var settings = Deepmaster.Settings()
        settings.push = 6
        settings.ceiling = -1
        let live = Deepmaster(sampleRate: rate, settings: settings, live: true)
        let push = Deepmaster.gain(6)
        let ceiling = Deepmaster.gain(-1)
        var samplePeak = 0.0, worst = 0.0, tail = 0.0
        var deepest = 0.0
        for index in 0..<480_000 {
            var x = sine(1_000, amplitude: Deepmaster.gain(-14), at: index)
            if index % 4_800 == 0 && index < 384_000 { x = 0.94 }
            let y = live.tick(x, x)
            samplePeak = Swift.max(samplePeak, Swift.abs(y.0), Swift.abs(y.1))
            worst = Swift.max(worst, Swift.abs(y.0 - x * push))
            if index >= 475_200 { tail = Swift.max(tail, Swift.abs(y.0 - x * push)) }
            deepest = Swift.min(deepest, live.reduction)
        }
        XCTAssertLessThanOrEqual(samplePeak, ceiling * (1 + 1e-12), "the ceiling holds on every sample")
        XCTAssertGreaterThan(worst, 0.5, "the spikes were limited")
        XCTAssertLessThan(tail, 1e-4, "two seconds after the last spike the sine is back at its own level")
        XCTAssertLessThan(deepest, -3, "and the meter saw it")
    }

    func testABandMixStepFromZeroToOneAndBackDoesNotClick() {
        for frequency in [90.0, 200, 3_000] {
            var settings = Deepmaster.Settings()
            settings.bass = Deepmaster.Band(shape: 4, drive: 0, knee: 0, mix: 0, threshold: 0)
            let live = Deepmaster(sampleRate: rate, settings: settings, live: true)
            let amplitude = 0.25
            let slope = amplitude * 2 * sin(Double.pi * frequency / 48_000)
            var worst = 0.0, previous = 0.0
            var firstInexact = -1
            for n in 0..<48_000 {
                if n == 12_000 || n == 30_000 {
                    settings.bass.mix = n == 12_000 ? 100 : 0
                    live.settings = settings
                }
                let x = sine(frequency, amplitude: amplitude, at: n)
                let y = live.tick(x, x)
                if n > 0 { worst = Swift.max(worst, Swift.abs(y.0 - previous)) }
                previous = y.0
                // Before the step and after the fade-out has settled, the neutral path is the input.
                if (n < 12_000 || n > 31_000) && (y.0 != x || y.1 != x) && firstInexact < 0 { firstInexact = n }
            }
            XCTAssertEqual(firstInexact, -1, "\(frequency) Hz: the neutral path is the input, bit for bit")
            XCTAssertLessThanOrEqual(worst, 1.25 * slope, "\(frequency) Hz: no jump at the step")
        }
    }
}
