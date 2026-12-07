import XCTest
@testable import EchoelDSP

final class CameraBeatHistoryTests: XCTestCase {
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
