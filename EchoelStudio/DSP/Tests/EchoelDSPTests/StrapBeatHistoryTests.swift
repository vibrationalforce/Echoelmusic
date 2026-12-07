import XCTest
@testable import EchoelDSP

final class StrapBeatHistoryTests: XCTestCase {
    func testIntervalReadDeadlineIsIndependentOfSubsequentRatePackets() throws {
        var history = StrapBeatHistory(maximumAgeSeconds: 3)
        history.receive(try XCTUnwrap(HeartRateMeasurement([0x16, 72, 0, 3])), at: 1)
        history.receive(try XCTUnwrap(HeartRateMeasurement([6, 72])), at: 3.5)
        XCTAssertTrue(history.hasFreshIntervals(at: 4))
        XCTAssertFalse(history.hasFreshIntervals(at: 4.001))
        XCTAssertFalse(history.hasFreshIntervals(at: 0.5))
        XCTAssertFalse(history.hasFreshIntervals(at: .nan))
    }

    func testBPMOnlyNotificationsDoNotRenewOlderBeatIntervals() throws {
        let pair: [UInt8] = [0x10, 0x03, 0x30, 0x03]
        let intervals = Array(repeating: pair, count: 8).flatMap { $0 }
        let rr = try XCTUnwrap(HeartRateMeasurement([0x16, 75] + intervals))
        let bpmOnly = try XCTUnwrap(HeartRateMeasurement([0x06, 75]))
        var history = StrapBeatHistory(maximumAgeSeconds: 3)
        history.receive(rr, at: 1)
        XCTAssertEqual(history.intervals.count, 16)
        XCTAssertNotNil(history.readings.hrv)
        history.receive(bpmOnly, at: 3)
        XCTAssertNotNil(history.readings.hrv)
        history.receive(bpmOnly, at: 4.001)
        XCTAssertTrue(history.intervals.isEmpty)
        XCTAssertNil(history.readings.hrv)
        XCTAssertNil(history.readings.coherence)
        XCTAssertNil(history.breath)
        let single = try XCTUnwrap(HeartRateMeasurement([0x16, 75, 0x40, 0x03]))
        history.receive(single, at: 5)
        XCTAssertEqual(history.intervals, [812.5])
        XCTAssertNil(history.readings.hrv)
    }

    func testAnAgeGapAndContactResetStartIndependentRuns() throws {
        let single = try XCTUnwrap(HeartRateMeasurement([0x16, 75, 0x00, 0x03]))
        var history = StrapBeatHistory(maximumAgeSeconds: 3)
        for instant in 0..<70 { history.receive(single, at: Double(instant)) }
        XCTAssertEqual(history.intervals.count, 64)
        history.receive(single, at: 75)
        XCTAssertEqual(history.intervals.count, 1)
        history.reset()
        XCTAssertEqual(history.intervals, [])
        XCTAssertNil(history.readings.hrv)
        history.receive(single, at: 76)
        history.age(to: 50)
        XCTAssertTrue(history.intervals.isEmpty)
    }
}
