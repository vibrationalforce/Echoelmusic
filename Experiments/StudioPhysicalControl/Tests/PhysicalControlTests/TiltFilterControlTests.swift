import PhysicalControl
import XCTest

final class TiltFilterControlTests: XCTestCase {
    func testNeutralIsThePlayersOwnPoseIncludingAcrossThePiSeam() throws {
        var control = TiltFilterControl()
        let run = control.begin(range: .standard)
        control.take(roll: 3.13, stamp: 1, now: 1, run: run)
        XCTAssertEqual(control.value, 0.5)
        control.take(roll: -3.13, stamp: 1.1, now: 1.1, run: run)
        let crossed = try XCTUnwrap(control.value)
        XCTAssertGreaterThan(crossed, 0.5)
        XCTAssertLessThan(crossed, 0.52)
    }

    func testRangeAndTimeBasedGlideLimitLargeMovement() throws {
        func sweep(_ range: TiltFilterControl.Range) throws -> Double {
            var control = TiltFilterControl()
            let run = control.begin(range: range)
            control.take(roll: 0, stamp: 1, now: 1, run: run)
            control.take(roll: .pi / 4, stamp: 1.01, now: 1.01, run: run)
            let first = try XCTUnwrap(control.value)
            XCTAssertGreaterThan(first, 0.5)
            XCTAssertLessThan(first, 0.57)
            for i in 2...100 {
                let t = 1 + Double(i) * 0.01
                control.take(roll: .pi / 4, stamp: t, now: t, run: run)
            }
            return try XCTUnwrap(control.value)
        }
        XCTAssertEqual(try sweep(.smallMovement), 1, accuracy: 1e-5)
        XCTAssertEqual(try sweep(.wideMovement), 0.75, accuracy: 1e-5)
    }

    func testWatchdogDropsStalePacketsAndReacquiresAtNeutral() {
        var control = TiltFilterControl()
        let run = control.begin(range: .standard)
        control.take(roll: -0.5, stamp: 2, now: 2, run: run)
        control.expire(at: 2.5, run: run)
        XCTAssertEqual(control.state, .waiting)
        XCTAssertNil(control.value)
        control.take(roll: -0.1, stamp: 2.25, now: 2.52, run: run)
        XCTAssertNil(control.value)
        control.take(roll: 0.8, stamp: 2.55, now: 2.56, run: run)
        XCTAssertEqual(control.value, 0.5)
        control.take(roll: .nan, stamp: 2.65, now: 2.65, run: run)
        XCTAssertNil(control.value)
        control.take(roll: 1, stamp: 2.64, now: 2.66, run: run)
        XCTAssertNil(control.value)
    }

    func testPauseStopAndLateCallbacksCannotRestoreAReading() {
        var control = TiltFilterControl()
        let old = control.begin(range: .standard)
        control.take(roll: 1, stamp: 1, now: 1, run: old)
        control.pause()
        control.take(roll: 2, stamp: 1.1, now: 1.1, run: old)
        XCTAssertEqual(control.state, .paused)
        XCTAssertNil(control.value)
        let new = control.begin(range: .standard)
        control.take(roll: 1, stamp: 2, now: 2, run: new)
        control.expire(at: 10, run: old)
        XCTAssertEqual(control.value, 0.5)
        control.stop()
        control.take(roll: 2, stamp: 3, now: 3, run: new)
        control.pause()
        XCTAssertNil(control.value)
        XCTAssertEqual(control.state, .off)
    }
}
