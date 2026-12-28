import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// The calibration's click track (week 50): one silent beat, then clicks on whole frames, and the
/// arithmetic that turns a tap into a beat position for `OutputOffset.lag`.
final class OutputOffsetClickTests: XCTestCase {
    private let rate = 48_000.0

    func testTheTrackOpensWithASilentBeatAndClicksOnWholeFrames() throws {
        let click = try XCTUnwrap(OutputOffsetClick(bpm: 80, sampleRate: rate, clicks: 4))
        XCTAssertEqual(click.framesPerBeat, 36_000)
        XCTAssertEqual(click.firstClickFrame, 36_000)
        XCTAssertEqual(click.frameCount, 36_000 * 5)
        let samples = click.samples(level: 1)
        XCTAssertEqual(samples.count, click.frameCount)
        XCTAssertTrue(samples[0..<click.firstClickFrame].allSatisfy { $0 == 0 }, "the first beat is silent")
        for k in 0..<4 {
            let start = click.firstClickFrame + k * click.framesPerBeat
            XCTAssertEqual(samples[start], 0, "a sine burst starts at phase zero")
            XCTAssertEqual(samples[start - 1], 0, "nothing sounds just before click \(k)")
            let onset = samples[start..<(start + 64)].map { Swift.abs($0) }.max() ?? 0
            XCTAssertGreaterThan(onset, 0.1, "click \(k) sounds at its frame")
            let tail = samples[(start + 2_000)..<(start + click.framesPerBeat)]
            XCTAssertTrue(tail.allSatisfy { $0 == 0 }, "click \(k) is over long before the next")
        }
        let accent = samples[click.firstClickFrame..<(click.firstClickFrame + 200)].map { Swift.abs($0) }.max() ?? 0
        let second = click.firstClickFrame + click.framesPerBeat
        let plain = samples[second..<(second + 200)].map { Swift.abs($0) }.max() ?? 0
        XCTAssertGreaterThan(accent, plain, "the first of four is accented")
    }

    func testTheTempoIsHeldBetweenSixtyAndAHundred() throws {
        XCTAssertEqual(OutputOffsetClick(bpm: 20, sampleRate: rate)?.framesPerBeat, 48_000)
        XCTAssertEqual(OutputOffsetClick(bpm: 400, sampleRate: rate)?.framesPerBeat, 28_800)
        XCTAssertEqual(OutputOffsetClick(bpm: 90, sampleRate: 44_100)?.framesPerBeat, 29_400)
    }

    func testNoNumberOrNoClicksGivesNoTrack() {
        XCTAssertNil(OutputOffsetClick(bpm: .nan, sampleRate: rate))
        XCTAssertNil(OutputOffsetClick(bpm: 0, sampleRate: rate))
        XCTAssertNil(OutputOffsetClick(bpm: 80, sampleRate: .infinity))
        XCTAssertNil(OutputOffsetClick(bpm: 80, sampleRate: 0))
        XCTAssertNil(OutputOffsetClick(bpm: 80, sampleRate: 1e20), "no audio rate, and no overflow")
        XCTAssertNotNil(OutputOffsetClick(bpm: 60, sampleRate: OutputOffsetClick.maximumSampleRate,
                                          clicks: OutputOffsetClick.maximumClicks))
        XCTAssertNil(OutputOffsetClick(bpm: 80, sampleRate: rate, clicks: 0))
        XCTAssertNil(OutputOffsetClick(bpm: 80, sampleRate: rate, clicks: OutputOffsetClick.maximumClicks + 1))
    }

    func testALevelThatIsNoNumberIsSilence() throws {
        let click = try XCTUnwrap(OutputOffsetClick(sampleRate: rate, clicks: 2))
        XCTAssertTrue(click.samples(level: .nan).allSatisfy { $0 == 0 })
        XCTAssertTrue(click.samples(level: -1).allSatisfy { $0 == 0 })
        XCTAssertEqual(click.samples(level: .infinity), click.samples(level: 1), "above one is one")
        let buffer = try XCTUnwrap(click.buffer(level: 0.5))
        XCTAssertEqual(buffer.frameCount, click.frameCount)
        XCTAssertEqual(buffer.sampleRate, rate)
    }

    func testATapOnTheHeardClickIsItsBeat() throws {
        let click = try XCTUnwrap(OutputOffsetClick(bpm: 60, sampleRate: rate))
        let start = 100.0, latency = 0.012
        for k in 0..<5 {
            let heard = start + 1 + Double(k) + latency
            XCTAssertEqual(click.beatPosition(tapSeconds: heard, startSeconds: start, outputLatency: latency),
                           Double(k), accuracy: 1e-9)
        }
        XCTAssertTrue(click.beatPosition(tapSeconds: .nan, startSeconds: start, outputLatency: 0).isNaN)
    }

    func testTapsThirtyMillisecondsLateMeasureThirtyMilliseconds() throws {
        let click = try XCTUnwrap(OutputOffsetClick(bpm: 80, sampleRate: rate))
        let start = 5.0, latency = 0.005
        let positions = (0..<12).map { k -> Double in
            let tap = start + click.secondsPerBeat * Double(k + 1) + latency + 0.03
            return click.beatPosition(tapSeconds: tap, startSeconds: start, outputLatency: latency)
        }
        let lag = try XCTUnwrap(OutputOffset.lag(beatPositions: positions, secondsPerBeat: click.secondsPerBeat))
        XCTAssertEqual(lag, 0.03, accuracy: 1e-6)
    }

    /// Taps in the silent beat and after the last click belong to no click and are left out; the
    /// rest measure the lag.
    func testTapsOutsideTheClicksAreLeftOut() throws {
        let click = try XCTUnwrap(OutputOffsetClick(bpm: 60, sampleRate: rate, clicks: 12))
        let start = 2.0, latency = 0.01
        var taps = (0..<12).map { start + 1 + Double($0) + latency + 0.08 }
        taps += [start + 0.2, start + 0.5, start + 14.5]
        let lag = try XCTUnwrap(click.lag(taps: taps, startSeconds: start, outputLatency: latency))
        XCTAssertEqual(lag, 0.08, accuracy: 1e-9)
        XCTAssertNil(click.lag(taps: [start + 0.2, start + 0.4], startSeconds: start, outputLatency: latency))
    }

    /// The external producer uses scheduled onset times and known physical delay, not the
    /// estimator or the wrapped beat-position API under test.
    private func twoTempoTaps(rate: Double, origin: Double, residual: Double) -> [Double] {
        let fastFrames = (rate * 0.75).rounded()
        let slowFrames = rate.rounded()
        let first = (0..<16).map { Double($0 + 1) * fastFrames / rate }
        let second = (0..<16).map { (18 * fastFrames + Double($0) * slowFrames) / rate }
        return (first + second).enumerated().map {
            origin + $0.element + residual + Double(($0.offset % 5) - 2) * 0.002
        }
    }

    func testTwoTemposDoNotFoldLongDelayIntoTheWrongCycle() throws {
        for rate in [44_100.0, 48_000, 48_001, 96_000] {
            let click = try XCTUnwrap(OutputOffsetClick(sampleRate: rate, clicks: 32, distinguishCycles: true))
            for expected in [-0.20, 0.03, 0.65, 1.20, 2.12] {
                let taps = twoTempoTaps(rate: rate, origin: 43.02, residual: expected)
                let measured = try XCTUnwrap(click.lag(taps: taps, startSeconds: 43, outputLatency: 0.02))
                XCTAssertEqual(measured, expected, accuracy: 0.006, "rate \(rate), lag \(expected)")
            }
        }
    }

    func testOneTempoAndIncompatiblePhasesRefuseToSave() throws {
        let click = try XCTUnwrap(OutputOffsetClick(sampleRate: rate, clicks: 32, distinguishCycles: true))
        let first = twoTempoTaps(rate: rate, origin: 12, residual: 0.065)
        let second = twoTempoTaps(rate: rate, origin: 12, residual: 0.175)
        XCTAssertNil(click.lag(taps: Array(first.prefix(16)), startSeconds: 12, outputLatency: 0))
        XCTAssertNil(click.lag(taps: Array(first.prefix(16)) + Array(second.suffix(16)),
                               startSeconds: 12, outputLatency: 0))
        XCTAssertNil(click.lag(taps: first.flatMap { [$0, $0 + 0.01] }, startSeconds: 12, outputLatency: 0))
        XCTAssertNil(OutputOffsetClick(sampleRate: 1, clicks: 32, distinguishCycles: true))
        XCTAssertNil(OutputOffsetClick(sampleRate: rate, clicks: 4, distinguishCycles: true))
    }

    func testCalibrationActuallyRendersTheTwoTempoOnsets() throws {
        let click = try XCTUnwrap(OutputOffsetClick(sampleRate: rate, clicks: 32, distinguishCycles: true))
        let samples = click.samples(level: 1)
        for seconds in [0.75, 12, 13.5, 14.5, 28.5] {
            let frame = Int(seconds * rate)
            XCTAssertTrue(samples[(frame - 32)..<frame].allSatisfy { $0 == 0 })
            XCTAssertGreaterThan(samples[frame..<(frame + 64)].map { abs($0) }.max() ?? 0, 0.1)
        }
        let between = Int(12.75 * rate)
        XCTAssertTrue(samples[between..<(between + 64)].allSatisfy { $0 == 0 })
    }
}
