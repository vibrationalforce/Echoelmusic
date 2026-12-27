import XCTest
@testable import EchoelEngine

/// What a route change does to a take — simulated here, where the app's audio session is not:
/// the app's engine drives `TakeLifecycle` from `AVAudioSession.routeChangeNotification`, the
/// configuration change that rebuilds the graph, a pause from outside and the stop
/// (review 2026-10-28, 2.1). The route change under a real take is device-verified.
final class TakeLifecycleTests: XCTestCase {
    func testARouteChangeUnderAnArmedTrackWithoutATakeEndsNothing() {
        var take = TakeLifecycle()
        XCTAssertEqual(take.phase, .idle)
        XCTAssertFalse(take.endedFromOutside(), "nothing records, so nothing is announced")
        XCTAssertEqual(take.phase, .idle)
        XCTAssertFalse(take.ownsRecorder, "the rebuilt graph records through a recorder of its own")
        XCTAssertTrue(take.canBegin, "the input simply reopens and Record is ready")
    }

    func testARouteChangeUnderARecordingTakeEndsItOnceAndTheNextTakeWaitsForTheFile() {
        var take = TakeLifecycle()
        XCTAssertTrue(take.begin())
        XCTAssertEqual(take.phase, .recording)
        XCTAssertFalse(take.begin(), "one take at a time")

        // The route changes and the graph is rebuilt under the take.
        XCTAssertTrue(take.endedFromOutside(), "the song pauses for the take and the controller is told")
        XCTAssertEqual(take.phase, .ended)
        XCTAssertTrue(take.ownsRecorder, "the take keeps the recorder it began on; the new graph gets a new one")
        XCTAssertFalse(take.canBegin, "no new take before this one is written out")

        // The pause that follows, or a second route change, ends it no second time.
        XCTAssertFalse(take.endedFromOutside(), "announced once")
        XCTAssertEqual(take.phase, .ended)

        // The controller stops it: the file is written out, the recorder and ring still in use.
        XCTAssertTrue(take.stop())
        XCTAssertEqual(take.phase, .finishing)
        XCTAssertFalse(take.ownsRecorder)
        XCTAssertFalse(take.canBegin, "its writer still drains the ring")
        XCTAssertFalse(take.stop(), "stopped once")
        XCTAssertFalse(take.endedFromOutside(), "a route change while the file is written changes nothing")

        take.finished()
        XCTAssertEqual(take.phase, .idle)
        XCTAssertTrue(take.canBegin)
        XCTAssertTrue(take.begin(), "Record starts the next take on the new recorder")
    }

    func testTheTransportsOwnStopWritesARecordingTakeOut() {
        var take = TakeLifecycle()
        take.begin()
        XCTAssertTrue(take.stop(), "a take that nothing ended from outside stops as well")
        XCTAssertEqual(take.phase, .finishing)
        XCTAssertFalse(take.endedFromOutside(), "too late to end: it is being written")
        take.finished()
        XCTAssertEqual(take.phase, .idle)
    }

    func testFinalWriteEndsCaptureEvenWhenTheFileFitsExactly() {
        for rate in [44_100, 48_000, 88_200, 96_000, 192_000] {
            let limit = min(600 * rate, 28_800_000)
            for remaining in [1, 63, 64, 256, 1_024, 4_096, 8_192] {
                for offered in [remaining - 1, remaining, remaining + 1] {
                    let step = TakeLifecycle.WriteWindow(maximum: limit, written: limit - remaining, offered: offered)
                    XCTAssertEqual(step.count, min(remaining, offered))
                    XCTAssertEqual(step.reachesLimit, offered >= remaining)
                }
            }
        }
    }

    func testNoFurtherFramesAreWrittenAtOrBeyondCapacity() {
        for written in [256, 257, Int.max] {
            let step = TakeLifecycle.WriteWindow(maximum: 256, written: written, offered: 8_192)
            XCTAssertTrue(step.reachesLimit)
            XCTAssertEqual(step.count, 0)
        }
    }

    func testAFullTakeCanBeClosedOnceAndCannotRearmWhileFinishing() {
        var life = TakeLifecycle()
        XCTAssertTrue(life.begin())
        var frames = 0
        var notifications = 0
        for n in [64, 128, 64, 8_192] {
            let step = TakeLifecycle.WriteWindow(maximum: 256, written: frames, offered: n)
            frames += step.count
            if step.reachesLimit && life.endedFromOutside() { notifications += 1 }
        }
        XCTAssertEqual(frames, 256)
        XCTAssertEqual(notifications, 1)
        XCTAssertTrue(life.stop())
        XCTAssertFalse(life.stop())
        XCTAssertFalse(life.begin())
        life.finished()
        XCTAssertTrue(life.begin())
    }

    func testFinishingWithoutATakeIsHarmless() {
        var take = TakeLifecycle()
        XCTAssertFalse(take.stop())
        take.finished()
        XCTAssertEqual(take.phase, .idle)
        XCTAssertEqual(take, TakeLifecycle())
    }
}
