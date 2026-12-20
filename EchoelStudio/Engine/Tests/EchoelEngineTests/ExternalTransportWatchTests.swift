import XCTest
@testable import EchoelEngine

final class ExternalTransportWatchTests: XCTestCase {
    func testAudioHoldRequiresStartOrSongPositionBeforeContinue() {
        var watch = ExternalTransportWatch()
        XCTAssertTrue(watch.accepts(0xFA, at: 0))
        XCTAssertTrue(watch.accepts(0xF8, at: 0.1))
        watch.invalidateAnchor()
        XCTAssertEqual(watch.state, .lost)
        XCTAssertFalse(watch.check(at: 2))
        XCTAssertFalse(watch.accepts(0xF8, at: 2))
        XCTAssertFalse(watch.accepts(0xFB, at: 2))
        XCTAssertTrue(watch.accepts(0xFC, at: 2))
        XCTAssertFalse(watch.accepts(0xFB, at: 2.1))

        var follower = ClockFollower()
        XCTAssertTrue(watch.accepts(0xF2, at: 3))
        XCTAssertEqual(follower.receive(status: 0xF2, 8, 0, at: 3), .position(8))
        XCTAssertTrue(watch.accepts(0xFB, at: 3.1))
        XCTAssertEqual(follower.receive(status: 0xFB, at: 3.1), .resume)
        XCTAssertTrue(watch.accepts(0xF8, at: 3.1))
        _ = follower.receive(status: 0xF8, at: 3.1)
        XCTAssertEqual(follower.position(at: 3.1), 1_920)

        watch.disconnected()
        watch.invalidateAnchor()
        XCTAssertEqual(watch.state, .disconnected)
        XCTAssertFalse(watch.accepts(0xFA, at: 4))
        watch.reconnected()
        XCTAssertFalse(watch.accepts(0xFB, at: 4.1))
        XCTAssertTrue(watch.accepts(0xFA, at: 4.2))
    }

    func testMPCAt150AndContinueAfterDeliberateStop() {
        var watch = ExternalTransportWatch()
        var follower = ClockFollower()
        XCTAssertTrue(watch.accepts(0xFA, at: 0))
        XCTAssertEqual(follower.receive(status: 0xFA, at: 0), .start)
        for pulse in 0...24 {
            let time = Double(pulse) / 60
            XCTAssertFalse(watch.check(at: time))
            XCTAssertTrue(watch.accepts(0xF8, at: time))
            _ = follower.receive(status: 0xF8, at: time)
            if follower.tempo != nil { watch.measuredTempo() }
        }
        XCTAssertEqual(watch.state, .receiving)
        XCTAssertEqual(follower.tempo, 150)
        XCTAssertTrue(watch.accepts(0xFC, at: 0.41))
        XCTAssertTrue(watch.accepts(0xF8, at: 0.42))
        XCTAssertFalse(watch.check(at: 120))
        XCTAssertEqual(watch.state, .stopped)
        XCTAssertTrue(watch.accepts(0xFB, at: 121))
    }

    func testDropoutCannotRewindPlaybackOrResumeAgainstAnUnknownPosition() {
        var watch = ExternalTransportWatch()
        XCTAssertTrue(watch.accepts(0xFA, at: 8))
        XCTAssertTrue(watch.check(at: 8 + ExternalTransportWatch.silence))
        XCTAssertFalse(watch.check(at: 10))
        XCTAssertFalse(watch.accepts(0xF8, at: 11))
        XCTAssertFalse(watch.accepts(0xFB, at: 12))
        XCTAssertTrue(watch.accepts(0xFC, at: 13))
        XCTAssertEqual(watch.state, .lost)
        XCTAssertTrue(watch.accepts(0xF2, at: 14))
        XCTAssertTrue(watch.accepts(0xFB, at: 15))
        XCTAssertTrue(watch.accepts(0xF8, at: 15.01))
        XCTAssertEqual(watch.state, .measuring)
    }

    func testReconnectRequiresAFreshPositionAndFiniteTimestamps() {
        var watch = ExternalTransportWatch()
        watch.disconnected()
        XCTAssertFalse(watch.accepts(0xFA, at: 1))
        watch.reconnected()
        XCTAssertFalse(watch.accepts(0xFB, at: 2))
        XCTAssertFalse(watch.accepts(0xFA, at: .nan))
        XCTAssertTrue(watch.accepts(0xFA, at: 3))
        XCTAssertFalse(watch.check(at: .infinity))
        XCTAssertEqual(watch.state, .waiting)
    }
}
