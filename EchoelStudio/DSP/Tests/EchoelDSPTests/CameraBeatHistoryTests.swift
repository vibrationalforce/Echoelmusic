import XCTest
@testable import EchoelDSP

final class CameraBeatHistoryTests: XCTestCase {
    func testFrameRoundingAloneCannotMoveVariabilityOrCoherence() {
        for rate in [15.0, 29.97, 60.0] {
            for bpm in [66.0, 120.0, 137.0] {
                let frame = 1_000 / rate
                let seconds = (0...60).map { ((Double($0) * 60 / bpm + 0.017) * rate).rounded() / rate }
                let intervals = zip(seconds, seconds.dropFirst()).map { ($1 - $0) * 1_000 }
                var history = CameraBeatHistory(maximumAgeSeconds: 3)
                for end in [24, 42, 60] {
                    history.receive(intervals: Array(intervals.prefix(end)),
                                    endingAt: Array(seconds[1...end]), frameMilliseconds: frame,
                                    now: seconds[end])
                    XCTAssertNil(history.readings.hrv, "constant \(bpm) at \(rate) fps")
                    XCTAssertNil(history.readings.coherence, "constant \(bpm) at \(rate) fps")
                }
            }
        }
    }

    func testMissingOrRejectedPeaksCannotDefeatTheFrameResolutionCheck() {
        let frame = 1_000.0 / 15
        for missing in [2, 7, 23] {
            for compacted in [true, false] {
                var history = CameraBeatHistory(maximumAgeSeconds: 3)
                var intervals: [Double] = [], times: [Double] = []
                var time = 0.0
                for beat in 0..<48 {
                    let step = Double(beat.isMultiple(of: 2) ? 7 : 8) * frame
                    time += step / 1_000
                    if beat == missing {
                        if compacted { continue }
                        // A missed peak left one double interval in the stream.
                        time += 0.5
                        intervals.append(step + 500)
                    } else {
                        intervals.append(step)
                    }
                    times.append(time)
                }
                history.receive(intervals: intervals, endingAt: times, frameMilliseconds: frame, now: time)
                XCTAssertNil(history.readings.hrv, "missing beat \(missing), compacted \(compacted)")
                XCTAssertNil(history.readings.coherence)
            }
        }
    }

    func testChangingPeriodsAreDistinguishableEvenWithTheSameTwoFrameLengths() {
        let frame = 1_000.0 / 15
        // Both this and a constant 120 bpm have only seven- and eight-frame gaps.
        // Clusters of equal-length gaps make the constant-period explanation impossible.
        let intervals = (0..<40).map { Double($0 % 10 < 5 ? 7 : 8) * frame }
        var time = 0.0
        let ends = intervals.map { time += $0 / 1_000; return time }
        var history = CameraBeatHistory(maximumAgeSeconds: 3)
        history.receive(intervals: intervals, endingAt: ends, frameMilliseconds: frame, now: time)
        XCTAssertNotNil(history.readings.hrv)
        XCTAssertNotNil(history.readings.coherence)
    }

    func testOldAndRejectedBeatsDoNotRenewTheIntervalWindow() throws {
        var history = CameraBeatHistory(maximumAgeSeconds: 3)
        let rr = (0..<40).map { 1_000 + 60 * sin(2 * Double.pi * Double($0) / 10) }
        var time = 4.0
        let ends = rr.map { interval in
            time += interval / 1_000
            return time
        }
        let last = try XCTUnwrap(ends.last)
        history.receive(intervals: rr, endingAt: ends, frameMilliseconds: 33, now: last)
        XCTAssertNotNil(history.readings.hrv)
        XCTAssertNotNil(history.readings.coherence)

        // The analyzer can keep estimating BPM while repeating the same peak window.
        history.receive(intervals: rr + [2_500], endingAt: ends + [last + 2],
                        frameMilliseconds: 33, now: last + 3)
        XCTAssertNotNil(history.readings.hrv)
        history.age(to: last + 3.001)
        XCTAssertNil(history.readings.hrv)
        XCTAssertNil(history.readings.coherence)
        XCTAssertNil(history.breath)

        // One new beat must build its own history, even if the scan repeats the old peaks.
        history.receive(intervals: rr + [850], endingAt: ends + [last + 4],
                        frameMilliseconds: 33, now: last + 4)
        XCTAssertNil(history.readings.hrv)
        XCTAssertNil(history.readings.coherence)
    }
}
