import EchoelEngine
import XCTest

/// The played track changes while a wheel, the mod wheel or the pressure is held (finding 16, ST-017).
final class LiveExpressionTests: XCTestCase {
    private let moves: [(moved: (UInt8, UInt8, UInt8), rest: (UInt8, UInt8, UInt8))] = [
        ((0xE0, 0, 127), (0xE0, 0, 64)), ((0xB0, 1, 90), (0xB0, 1, 0)), ((0xD0, 80, 0), (0xD0, 0, 0)),
    ]

    func testTheReturnReachesEveryTrackThatWasMoved() {
        for (moved, rest) in moves {
            var live = LiveExpression()
            XCTAssertEqual(live.others(source: 1, status: moved.0, moved.1, moved.2, slot: 0), 0)
            XCTAssertEqual(live.others(source: 1, status: moved.0, moved.1, moved.2, slot: 3), 0, "a move reaches the played track only")
            XCTAssertEqual(live.others(source: 1, status: rest.0, rest.1, rest.2, slot: 5), 0b1001)
            XCTAssertEqual(live.others(source: 1, status: rest.0, rest.1, rest.2, slot: 5), 0, "once")
        }
    }

    func testTheReturnReachesThemWithNoTrackPlayed() {
        for (moved, rest) in moves {
            var live = LiveExpression()
            _ = live.others(source: 0, status: moved.0, moved.1, moved.2, slot: 63)
            XCTAssertEqual(live.others(source: 0, status: rest.0, rest.1, rest.2, slot: nil), 1 << 63)
        }
    }

    func testAnotherSourceChannelOrControlReturnsNothing() {
        for (moved, rest) in moves {
            var live = LiveExpression()
            _ = live.others(source: 1, status: moved.0, moved.1, moved.2, slot: 0)
            XCTAssertEqual(live.others(source: 2, status: rest.0, rest.1, rest.2, slot: 1), 0, "another keyboard")
            XCTAssertEqual(live.others(source: 1, status: rest.0 | 1, rest.1, rest.2, slot: 1), 0, "another channel")
            XCTAssertEqual(live.others(source: 1, status: 0xB0, 74, 0, slot: 1), 0, "another controller")
            XCTAssertEqual(live.others(source: 1, status: rest.0, rest.1, rest.2, slot: 1), 1)
        }
    }

    func testASourceThatLeftAndATrackOutOfReachAreNotFollowed() {
        for (moved, rest) in moves {
            var live = LiveExpression()
            _ = live.others(source: 1, status: moved.0, moved.1, moved.2, slot: 0)
            _ = live.others(source: 2, status: moved.0, moved.1, moved.2, slot: 0)
            live.disconnect(1)
            XCTAssertEqual(live.others(source: 1, status: rest.0, rest.1, rest.2, slot: 1), 0)
            XCTAssertEqual(live.others(source: 2, status: rest.0, rest.1, rest.2, slot: 1), 1, "the other keyboard still is")
            _ = live.others(source: 1, status: moved.0, moved.1, moved.2, slot: 64)
            _ = live.others(source: 1, status: moved.0, moved.1, moved.2, slot: -1)
            XCTAssertEqual(live.others(source: 1, status: rest.0, rest.1, rest.2, slot: 1), 0)
        }
    }
}
