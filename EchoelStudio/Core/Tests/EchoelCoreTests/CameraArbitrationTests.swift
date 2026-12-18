import XCTest
@testable import EchoelCore

/// One camera, one producer: a take wins over the pulse and gives the camera back (wave W7).
final class CameraArbitrationTests: XCTestCase {
    func testOffDuringTakeThenExplicitRetryAcceptsOnlyTheNewRun() throws {
        var camera = CameraArbitration()
        var channel = BodyChannel()
        _ = camera.beginTake()
        _ = camera.choosePulse()
        for event in camera.pulseStart(permission: .granted) { _ = try channel.step(event, at: 1) }
        XCTAssertEqual(channel.state, .suspended)
        let oldEpoch = channel.epoch
        _ = camera.dropPulse()
        _ = try channel.step(.stop, at: 2)
        XCTAssertEqual(camera.endTake(), [.closeTake])
        XCTAssertTrue(camera.pulseStart(permission: .granted).isEmpty)
        _ = camera.choosePulse()
        for event in camera.pulseStart(permission: .granted) { _ = try channel.step(event, at: 3) }
        XCTAssertEqual(channel.state, .waiting)
        for epoch in [oldEpoch, channel.epoch] {
            _ = try channel.step(.sample(.init(source: .camera, epoch: epoch, sequence: 1,
                                               capturedMilliseconds: 4, value: 0.6, quality: 1)), at: 4)
            XCTAssertEqual(channel.value, epoch == oldEpoch ? nil : 0.6)
        }
    }

    func testFailedPulseReleasesTheLensAndNeverResumesAfterATake() {
        var camera = CameraArbitration()
        XCTAssertEqual(camera.choosePulse(), [.openPulse])
        let retired = camera.generation
        XCTAssertEqual(camera.dropPulse(), [.closePulse])
        XCTAssertEqual(camera.holder, .none)
        XCTAssertFalse(camera.pulseChosen)
        XCTAssertEqual(camera.beginTake(), [.openTake])
        XCTAssertEqual(camera.endTake(), [.closeTake])
        XCTAssertEqual(camera.holder, .none)
        XCTAssertFalse(camera.isCurrent(retired))
        XCTAssertEqual(camera.choosePulse(), [.openPulse])
        XCTAssertEqual(camera.pulseStart(permission: .denied), [.resume, .start(.camera, .denied)])
    }

    func testATakeSuspendsThePulseAndGivesTheCameraBack() {
        var camera = CameraArbitration()
        let opened = camera.choosePulse()
        XCTAssertEqual(opened, [.openPulse])
        XCTAssertEqual(camera.holder, .pulse)
        let began = camera.beginTake()
        XCTAssertEqual(began, [.suspendPulse, .openTake], "the pulse pauses before the take opens")
        XCTAssertEqual(camera.holder, .take)
        let again = camera.beginTake()
        XCTAssertNil(again, "one take at a time")
        let ended = camera.endTake()
        XCTAssertEqual(ended, [.closeTake, .resumePulse])
        XCTAssertEqual(camera.holder, .pulse)
        let none = camera.endTake()
        XCTAssertEqual(none, [], "no take to end")
    }

    /// A take on either lens is the one camera: turning to the front lens keeps the pulse
    /// suspended, and ending the take still gives the camera back.
    func testATakeOnEitherLensSuspendsThePulseAndResumesItOnEnd() {
        var camera = CameraArbitration()
        var take = VideoTakeLifecycle()
        _ = camera.choosePulse()
        let began = camera.beginTake()
        XCTAssertEqual(began, [.suspendPulse, .openTake])
        let holder = camera.generation
        take.open()
        take.handle(.opened, stamped: take.generation)
        XCTAssertTrue(take.changeLens(), "front lens")
        take.handle(.opened, stamped: take.generation)
        XCTAssertEqual(camera.holder, .take, "the lens is the take's; the camera stays with it")
        XCTAssertTrue(camera.isCurrent(holder), "a change of lens is no change of holder")
        let again = camera.choosePulse()
        XCTAssertEqual(again, [], "the pulse is chosen already and waits")
        let ended = camera.endTake()
        XCTAssertEqual(ended, [.closeTake, .resumePulse])
        XCTAssertEqual(camera.holder, .pulse)
    }

    func testAPulseChosenDuringATakeWaitsForIt() {
        var camera = CameraArbitration()
        let began = camera.beginTake()
        XCTAssertEqual(began, [.openTake])
        let waiting = camera.choosePulse()
        XCTAssertEqual(waiting, [], "the take keeps the camera")
        XCTAssertTrue(camera.pulseChosen)
        let ended = camera.endTake()
        XCTAssertEqual(ended, [.closeTake, .resumePulse])
        let dropped = camera.dropPulse()
        XCTAssertEqual(dropped, [.closePulse])
        XCTAssertEqual(camera.holder, .none)
    }

    func testAPulseDroppedDuringATakeIsNotResumed() {
        var camera = CameraArbitration()
        _ = camera.choosePulse()
        _ = camera.beginTake()
        let dropped = camera.dropPulse()
        XCTAssertEqual(dropped, [], "the take holds the camera; nothing to close")
        let ended = camera.endTake()
        XCTAssertEqual(ended, [.closeTake])
        XCTAssertEqual(camera.holder, .none)
    }

    func testALateCallbackFromAnEarlierHolderIsStale() {
        var camera = CameraArbitration()
        _ = camera.beginTake()
        let take = camera.generation
        XCTAssertTrue(camera.isCurrent(take))
        _ = camera.endTake()
        XCTAssertFalse(camera.isCurrent(take), "the take's callbacks are dropped once it has ended")
        _ = camera.beginTake()
        XCTAssertFalse(camera.isCurrent(take), "and a new take has its own generation")
    }

    func testCameraRemainsIdleUntilExplicitlyRequested() {
        var camera = CameraArbitration()
        let idle = camera.generation
        XCTAssertEqual(camera.endTake(), [])
        XCTAssertEqual(camera.dropPulse(), [])
        XCTAssertEqual(camera.pulseStart(permission: .granted), [])
        XCTAssertEqual(camera.holder, .none)
        XCTAssertTrue(camera.isCurrent(idle))
        XCTAssertEqual(camera.beginTake(), [.openTake])
        XCTAssertFalse(camera.isCurrent(idle))
        XCTAssertEqual(camera.endTake(), [.closeTake])
        XCTAssertEqual(camera.holder, .none)
        XCTAssertFalse(camera.pulseChosen)
    }

    func testPulseChangesDuringTakeKeepTheTakeCurrentAndResumeOnlyTheLastSelection() {
        var camera = CameraArbitration()
        XCTAssertEqual(camera.choosePulse(), [.openPulse])
        let originalPulse = camera.generation
        XCTAssertEqual(camera.beginTake(), [.suspendPulse, .openTake])
        let take = camera.generation
        XCTAssertFalse(camera.isCurrent(originalPulse))
        XCTAssertEqual(camera.dropPulse(), [])
        XCTAssertEqual(camera.choosePulse(), [])
        XCTAssertEqual(camera.pulseStart(permission: .granted), [.start(.camera, .granted), .suspend])
        XCTAssertTrue(camera.isCurrent(take))
        XCTAssertEqual(camera.holder, .take)
        XCTAssertEqual(camera.endTake(), [.closeTake, .resumePulse])
        XCTAssertFalse(camera.isCurrent(take))
        XCTAssertFalse(camera.isCurrent(originalPulse))
        XCTAssertEqual(camera.holder, .pulse)
        XCTAssertEqual(camera.endTake(), [])
    }

    func testStoppingAResumedPulseClosesTheCameraExactlyOnce() {
        var camera = CameraArbitration()
        _ = camera.choosePulse()
        _ = camera.beginTake()
        XCTAssertEqual(camera.endTake(), [.closeTake, .resumePulse])
        let resumed = camera.generation
        XCTAssertEqual(camera.dropPulse(), [.closePulse])
        XCTAssertFalse(camera.isCurrent(resumed))
        let idle = camera.generation
        XCTAssertEqual(camera.dropPulse(), [])
        XCTAssertEqual(camera.endTake(), [])
        XCTAssertTrue(camera.isCurrent(idle))
        XCTAssertEqual(camera.holder, .none)
    }
}
