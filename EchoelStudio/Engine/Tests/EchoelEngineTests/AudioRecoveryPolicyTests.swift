import XCTest
@testable import EchoelEngine

final class AudioRecoveryPolicyTests: XCTestCase {
    func testAFailedStartIsTriedAgainAFewTimesEachWaitLonger() {
        var policy = AudioRecoveryPolicy()
        var waits: [Duration] = []
        while let wait = policy.failed() { waits.append(wait) }
        XCTAssertEqual(waits.count, AudioRecoveryPolicy.retryLimit)
        XCTAssertEqual(waits.first, AudioRecoveryPolicy.settle)
        XCTAssertEqual(waits, waits.sorted(), "each wait at least as long as the one before")
        XCTAssertGreaterThan(waits.last ?? .zero, waits.first ?? .zero)
        XCTAssertNil(policy.failed(), "used up, it stays used up until something changes")
    }

    func testAnEventThatCanChangeTheOutcomeStartsTheCountAgain() {
        var policy = AudioRecoveryPolicy()
        while policy.failed() != nil {}
        policy.reset()
        XCTAssertEqual(policy.failures, 0)
        XCTAssertEqual(policy.failed(), AudioRecoveryPolicy.settle)
    }

    func testBackgroundActivityAndInterruptedPlayback() {
        for active in 0..<4 {
            XCTAssertTrue(AudioRecoveryPolicy.needsAudio(playing: active == 0, recording: active == 1,
                                                        monitoring: active == 2, following: active == 3))
        }
        XCTAssertFalse(AudioRecoveryPolicy.needsAudio(playing: false, recording: false, monitoring: false, following: false))
        var state = InterruptionPlayback()
        state.began(playing: true, recording: false)
        XCTAssertFalse(state.ended(shouldResume: false))
        XCTAssertFalse(state.ended(shouldResume: true))
        state.began(playing: true, recording: true)
        XCTAssertFalse(state.ended(shouldResume: true))
        state.began(playing: true, recording: false)
        XCTAssertTrue(state.ended(shouldResume: true))
        XCTAssertFalse(state.ended(shouldResume: true))
    }

    func testDeniedBackgroundStartWaitsUntilForeground() {
        var policy = AudioRecoveryPolicy()
        XCTAssertFalse(policy.deferIfStartDenied(inBackground: false, startDenied: true))
        XCTAssertFalse(policy.deferIfStartDenied(inBackground: true, startDenied: false))
        XCTAssertFalse(policy.waitingForForeground)
        XCTAssertTrue(policy.deferIfStartDenied(inBackground: true, startDenied: true))
        XCTAssertTrue(policy.waitingForForeground)
        XCTAssertNil(policy.failed())
        XCTAssertEqual(policy.failures, 0)

        policy.reset()
        XCTAssertFalse(policy.waitingForForeground)
        XCTAssertEqual(policy.failed(), AudioRecoveryPolicy.settle)
    }
}
