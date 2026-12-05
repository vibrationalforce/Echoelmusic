import XCTest
@testable import EchoelEngine

final class HeardHistoryTests: XCTestCase {
    func testAReadingIsTheValueRecordedLastAtOrBeforeTheTimeAsked() {
        var history = HeardHistory<Int>(capacity: 8, forgetAfter: 0.5)
        history.record(1, at: 0.0)
        history.record(2, at: 0.1)
        history.record(3, at: 0.2)
        XCTAssertEqual(history.reading(at: 0.15), 2)
        XCTAssertEqual(history.reading(at: 0.1), 2, "a record made exactly then counts")
        XCTAssertEqual(history.reading(at: 0.2), 3)
        XCTAssertEqual(history.reading(at: 9.0), 3, "after the newest record, the newest")
    }

    /// The speaker plays what the engine rendered a while ago: a reader that asks for the time
    /// the output latency ago gets the value recorded then, not the newest.
    func testAReaderBehindByTheOutputLatencyGetsWhatWasRenderedThen() {
        var history = HeardHistory<Int>(capacity: 512, forgetAfter: 0.5)
        for frame in 0..<120 { history.record(frame, at: Double(frame) / 60) }
        let now = 119.0 / 60
        XCTAssertEqual(history.reading(at: now - 0.231), 105, "1.7523 s falls between the records at 1.75 and 1.7667 s")
        XCTAssertEqual(history.reading(at: now), 119)
    }

    func testBeforeTheFirstRecordTheOldestIsReadAndAnEmptyHistoryReadsNothing() {
        var history = HeardHistory<Int>(capacity: 4, forgetAfter: 0.5)
        XCTAssertNil(history.reading(at: 1))
        history.record(7, at: 1.0)
        history.record(8, at: 1.1)
        XCTAssertEqual(history.reading(at: 0.5), 7)
    }

    func testATimeThatDoesNotMoveForwardOrIsNotFiniteRecordsNothing() {
        var history = HeardHistory<Int>(capacity: 4, forgetAfter: 0.5)
        history.record(1, at: 1.0)
        history.record(2, at: 1.0)
        history.record(3, at: 0.9)
        history.record(4, at: .nan)
        history.record(5, at: .infinity)
        XCTAssertEqual(history.reading(at: 0.0), 1)
        XCTAssertEqual(history.reading(at: 2.0), 1)
    }

    func testANonFiniteTimeReadsNothing() {
        var history = HeardHistory<Int>(capacity: 4, forgetAfter: 0.5)
        history.record(1, at: 1.0)
        XCTAssertNil(history.reading(at: .nan))
        XCTAssertNil(history.reading(at: -.infinity))
    }

    /// After a pause in recording (the picture was closed, the app was away) nothing from before
    /// it is read back: the first record after the gap is the oldest there is.
    func testAGapLongerThanTheLimitStartsTheHistoryAfresh() {
        var history = HeardHistory<Int>(capacity: 8, forgetAfter: 0.5)
        history.record(1, at: 0.0)
        history.record(2, at: 0.1)
        history.record(3, at: 5.0)
        XCTAssertEqual(history.reading(at: 4.8), 3, "the reading from before the gap is gone")
        history.record(4, at: 5.4)
        XCTAssertEqual(history.reading(at: 5.2), 3, "a gap within the limit keeps the history")
    }

    func testTheOldestRecordsMakeRoomForNewOnes() {
        var history = HeardHistory<Int>(capacity: 3, forgetAfter: 0.5)
        for value in 1...5 { history.record(value, at: Double(value) / 10) }
        XCTAssertEqual(history.reading(at: 0.0), 3, "three records kept: 3, 4 and 5")
        XCTAssertEqual(history.reading(at: 0.45), 4)
        XCTAssertEqual(history.reading(at: 0.5), 5)
    }

    func testAHistoryKeepsAtLeastOneRecord() {
        var history = HeardHistory<Int>(capacity: 0, forgetAfter: 0.5)
        history.record(1, at: 0.0)
        history.record(2, at: 0.1)
        XCTAssertEqual(history.capacity, 1)
        XCTAssertEqual(history.reading(at: 0.0), 2)
    }
}
