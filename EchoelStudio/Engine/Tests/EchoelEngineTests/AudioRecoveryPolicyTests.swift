import XCTest
@testable import EchoelEngine

final class AudioRecoveryPolicyTests: XCTestCase {
    func testIdleInputWaitsAcrossBackgroundWakesAndOnlyReturnsToItsDocument() {
        var input = IdleInputRestoration()
        XCTAssertFalse(input.waiting)
        input.suspended(document: 1)
        XCTAssertTrue(input.waiting)
        input.suspended(document: 2)
        XCTAssertEqual(input.foreground(document: 2, microphoneGranted: true), false)
        XCTAssertFalse(input.waiting)
        XCTAssertNil(input.foreground(document: 2, microphoneGranted: true))
        input.suspended(document: 3)
        XCTAssertEqual(input.foreground(document: 3, microphoneGranted: true), true)
        XCTAssertNil(input.foreground(document: 3, microphoneGranted: true))
        input.suspended(document: 4)
        XCTAssertEqual(input.foreground(document: 4, microphoneGranted: false), false)
        XCTAssertFalse(input.waiting)
    }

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

    func testResumeBelongsToTheInterruptedDocumentAndIsConsumedOnce() {
        for mask in 0..<16 {
            let playing = mask & 1 != 0
            let recording = mask & 2 != 0
            let allowed = mask & 4 != 0
            let sameDocument = mask & 8 != 0
            var state = InterruptionPlayback()
            state.began(playing: playing, recording: recording, document: 0)
            XCTAssertEqual(state.ended(shouldResume: allowed, document: sameDocument ? 0 : 1),
                           playing && !recording && allowed && sameDocument, "mask \(mask)")
            XCTAssertFalse(state.ended(shouldResume: true, document: 0))
        }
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
        XCTAssertEqual(policy.failed(), AudioRecoveryPolicy.settle)
        XCTAssertTrue(policy.deferIfStartDenied(inBackground: true, startDenied: true))
        XCTAssertTrue(policy.waitingForForeground)
        for _ in 0..<AudioRecoveryPolicy.retryLimit { XCTAssertNil(policy.failed()) }
        XCTAssertEqual(policy.failures, 1, "a denied start spends no further retries")

        policy.reset()
        XCTAssertFalse(policy.waitingForForeground)
        XCTAssertEqual(policy.failed(), AudioRecoveryPolicy.settle)
    }
}
