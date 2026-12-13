import XCTest
@testable import EchoelEngine

final class JamClockWindowTests: XCTestCase {
    let host = JamPeer(linkName: "Host#123abc")

    @discardableResult
    private func answer(_ id: Int, hostOffsetAtTurnaround: Double, duration: Double,
                        in window: inout JamProbeWindow) -> JamPong {
        let start = Double(id)
        window.sent(JamPing(id: UInt32(id), sentAt: start))
        let turnaround = start + hostOffsetAtTurnaround
        let pong = JamPong(id: UInt32(id), guestSentAt: start, hostReceivedAt: turnaround, hostSentAt: turnaround)
        XCTAssertTrue(window.received(pong, from: host, at: start + duration))
        return pong
    }

    func testTwoDirectionalPathsGiveIdenticalObservations() throws {
        var window = JamProbeWindow(host: host)
        var clock = JamClockEstimate()
        for id in 0..<4 {
            let pong = answer(id, hostOffsetAtTurnaround: 0.010, duration: 0.100, in: &window)
            XCTAssertTrue(clock.add(pong, receivedAt: Double(id) + 0.100))
        }
        let summary = window.summary(at: 3.100)
        guard case let .bounded(range) = summary.clockWindow else { return XCTFail("Missing range") }
        XCTAssertEqual(range.lowerBound, -0.090, accuracy: 1e-10)
        XCTAssertEqual(range.upperBound, 0.01001, accuracy: 1e-10)
        XCTAssertTrue(range.contains(0))       // 10 ms forward, 90 ms return
        XCTAssertTrue(range.contains(-0.080))  // 90 ms forward, 10 ms return
        XCTAssertEqual(try XCTUnwrap(summary.variation), 0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(clock.offset), -0.040, accuracy: 1e-12)
    }

    func testOlderInformationWidensByTheDriftBudgetOnBothSides() {
        var window = JamProbeWindow(host: host)
        for id in 0..<4 { answer(id, hostOffsetAtTurnaround: 0.005, duration: 0.010, in: &window) }
        guard case let .bounded(first) = window.summary(at: 10).clockWindow,
              case let .bounded(later) = window.summary(at: 20).clockWindow else { return XCTFail("Missing range") }
        XCTAssertEqual(first.lowerBound - later.lowerBound, 0.001, accuracy: 1e-12)
        XCTAssertEqual(later.upperBound - first.upperBound, 0.001, accuracy: 1e-12)
    }

    func testLateInspectionDoesNotHideConflictingHistory() {
        var window = JamProbeWindow(host: host)
        for id in 0..<4 {
            answer(id, hostOffsetAtTurnaround: id < 2 ? 0.010 : 0.510, duration: 0.020, in: &window)
        }
        XCTAssertEqual(window.summary(at: 3.1).clockWindow, .incompatible)
        XCTAssertEqual(window.summary(at: 10_000).clockWindow, .incompatible)
    }

    func testOnlyFourDistinctMatchedAnswersProduceARange() {
        var window = JamProbeWindow(host: host)
        for id in 0..<3 { answer(id, hostOffsetAtTurnaround: 0.005, duration: 0.010, in: &window) }
        window.sent(JamPing(id: 3, sentAt: 3))
        let pong = JamPong(id: 3, guestSentAt: 3, hostReceivedAt: 3.005, hostSentAt: 3.005)
        XCTAssertFalse(window.received(pong, from: JamPeer(linkName: "Other"), at: 3.01))
        XCTAssertEqual(window.summary(at: 4).clockWindow, .collecting)
        XCTAssertTrue(window.received(pong, from: host, at: 3.01))
        XCTAssertFalse(window.received(pong, from: host, at: 3.02))
        guard case .bounded = window.summary(at: 4).clockWindow else { return XCTFail("Missing range") }
    }
}
