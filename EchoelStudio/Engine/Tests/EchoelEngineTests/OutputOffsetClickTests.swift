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
}
