import XCTest
import EchoelCore

final class TransportAndTouchTests: XCTestCase {
    func testMagicTapAndPlayKeyPriorities() {
        typealias Action = ShortcutMap.TransportPress
        // High bits mean stall and running. Low bits mean pending jam and playing.
        let expected: [Action] = [
            .unavailable, .unavailable, .unavailable, .unavailable,
            .start, .stop, .cancelPending, .cancelPending,
            .restart, .restart, .restart, .restart,
            .restart, .restart, .restart, .restart
        ]
        for (i, outcome) in expected.enumerated() {
            XCTAssertEqual(Action.action(stalled: i & 8 != 0, running: i & 4 != 0,
                                         pending: i & 2 != 0, playing: i & 1 != 0), outcome)
        }
    }

    func testScrubCannotOwnADiagonalOrTheOtherAxis() {
        for x in -32...32 {
            for y in -32...32 {
                let pan = DragPrecision.startsHorizontalEdit(x: Double(x), y: Double(y))
                let level = DragPrecision.startsVerticalEdit(x: Double(x), y: Double(y))
                XCTAssertFalse(pan && level)
                if abs(x) < 8 || 2 * abs(x) <= 3 * abs(y) { XCTAssertFalse(pan) }
                if abs(y) < 8 || 2 * abs(y) <= 3 * abs(x) { XCTAssertFalse(level) }
            }
        }
        XCTAssertFalse(DragPrecision.startsHorizontalEdit(x: 12, y: -8))
        XCTAssertTrue(DragPrecision.startsHorizontalEdit(x: Double(12).nextUp, y: -8))
    }
}
