import Foundation
import XCTest
@testable import EchoelCore

final class ScreenAwakeTests: XCTestCase {
    func testConnectingAndLiveHoldTheScreenUntilStopOrFailure() throws {
        var policy = ScreenAwake()
        var stream = StreamLifecycle()
        let window = UUID()
        XCTAssertNil(policy.update(.stream(stream), for: window, idleTimerDisabled: false))
        let attempt = try XCTUnwrap(stream.begin())
        XCTAssertEqual(policy.update(.stream(stream), for: window, idleTimerDisabled: false), true)
        XCTAssertTrue(stream.wentLive(attempt, at: Date()))
        XCTAssertEqual(policy.update(.stream(stream), for: window, idleTimerDisabled: true), true)
        XCTAssertTrue(stream.beginStopping())
        XCTAssertEqual(policy.update(.stream(stream), for: window, idleTimerDisabled: true), false)
        stream.stopped()
        XCTAssertNil(policy.update(.stream(stream), for: window, idleTimerDisabled: false))
        stream.begin()
        XCTAssertEqual(policy.update(.stream(stream), for: window, idleTimerDisabled: false), true)
        XCTAssertTrue(stream.beginStopping())
        XCTAssertEqual(policy.update(.stream(stream), for: window, idleTimerDisabled: true), false)
    }

    func testAnExportOnItsOwnHoldsTheScreenAcrossActivationAndReleasesItOnExit() {
        var policy = ScreenAwake()
        let movie = UUID()
        XCTAssertNil(policy.onActivation)
        XCTAssertEqual(policy.update(.pictureExport, for: movie, idleTimerDisabled: false), true)
        XCTAssertEqual(policy.onActivation, true)
        XCTAssertEqual(policy.update(nil, for: movie, idleTimerDisabled: true), false)
        XCTAssertNil(policy.onActivation)
    }

    func testClosingACameraAndCancellingOneMovieLeaveTheOtherMovieAwake() throws {
        var policy = ScreenAwake()
        var camera = VideoTakeLifecycle()
        let sheet = UUID(), first = UUID(), second = UUID()
        let generation = try XCTUnwrap(camera.open())
        camera.handle(.opened, stamped: generation)
        XCTAssertNil(policy.update(.camera(camera), for: sheet, idleTimerDisabled: false))
        XCTAssertTrue(camera.record())
        XCTAssertEqual(policy.update(.camera(camera), for: sheet, idleTimerDisabled: false), true)
        XCTAssertEqual(policy.update(.pictureExport, for: first, idleTimerDisabled: true), true)
        XCTAssertTrue(camera.stop())
        XCTAssertEqual(policy.update(.camera(camera), for: sheet, idleTimerDisabled: true), true)
        camera.handle(.fileClosed(usable: true), stamped: generation)
        XCTAssertEqual(policy.update(.camera(camera), for: sheet, idleTimerDisabled: true), true)
        XCTAssertEqual(policy.update(.pictureExport, for: second, idleTimerDisabled: true), true)
        XCTAssertEqual(policy.update(nil, for: first, idleTimerDisabled: true), true)
        XCTAssertEqual(policy.onActivation, true)
        XCTAssertEqual(policy.update(nil, for: second, idleTimerDisabled: true), false)
        XCTAssertNil(policy.onActivation)
    }

    func testEachWindowReleasesOnlyItsOwnClaimAndRestoresAPreexistingHold() {
        var policy = ScreenAwake()
        let first = UUID(), second = UUID()
        var stream = StreamLifecycle()
        stream.begin()
        XCTAssertEqual(policy.update(.stream(stream), for: first, idleTimerDisabled: true), true)
        XCTAssertEqual(policy.update(.stream(stream), for: second, idleTimerDisabled: true), true)
        XCTAssertEqual(policy.update(nil, for: first, idleTimerDisabled: true), true)
        XCTAssertNil(policy.update(nil, for: first, idleTimerDisabled: true))
        XCTAssertEqual(policy.onActivation, true)
        XCTAssertEqual(policy.update(nil, for: second, idleTimerDisabled: false), true)
        XCTAssertNil(policy.onActivation)
    }
}
