import XCTest
@testable import EchoelEngine

final class MPEOutputScheduleTests: XCTestCase {
    func testLatencyDropAndDeselectCannotOvertakePendingNotes() {
        var schedule = MPEOutputSchedule()
        let on = schedule.time(for: 1_250, now: 1_000)
        let chord = schedule.time(for: 1_250, now: 1_000)
        let off = schedule.time(for: 1_110, now: 1_100)
        let removed = schedule.time(for: 0, now: 1_101)
        let reconnected = schedule.time(for: 0, now: 1_103)
        XCTAssertEqual(on, 1_250)
        XCTAssertEqual(chord, on)
        XCTAssertGreaterThan(off, on)
        XCTAssertGreaterThan(removed, off)
        XCTAssertGreaterThan(reconnected, removed)
        XCTAssertEqual(schedule.time(for: 0, now: 1_260), 0)
        XCTAssertEqual(schedule.time(for: 1_275, now: 1_265), 1_275)
    }

    func testClockConversionCannotWrapOrTrap() {
        XCTAssertEqual(MPEOutputSchedule.adding(ticks: 4.9, to: 900), 904)
        for ticks: Double in [.infinity, .nan, -1, .greatestFiniteMagnitude, Double(UInt64.max)] {
            XCTAssertEqual(MPEOutputSchedule.adding(ticks: ticks, to: 900), 900)
        }
        XCTAssertEqual(MPEOutputSchedule.adding(ticks: 100, to: .max - 1), .max - 1)
    }
}
