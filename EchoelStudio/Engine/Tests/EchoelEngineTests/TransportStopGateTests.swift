import EchoelEngine
import XCTest

final class TransportStopGateTests: XCTestCase {
    @MainActor
    func testStopFromWatchAndTouchDuringAWriteShareOneTransportChange() async {
        let gate = TransportStopGate()
        var cue = PlayStartCue()
        cue.set(9_600)
        var playing = true
        var position: Int64 = 20_000
        var changes = 0
        let started = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let joined = AsyncStream<Void>.makeStream()
        let original = Task { @MainActor in
            await gate.perform {
                started.continuation.yield()
                for await _ in finish.stream { break }
                position = cue.stop(whilePlaying: playing)
                playing = false
                changes += 1
            }
        }
        for await _ in started.stream { break }
        let other = Task { @MainActor in
            joined.continuation.yield()
            let ownsStop = await gate.perform {
                position = cue.stop(whilePlaying: playing)
                playing = false
                changes += 1
            }
            XCTAssertFalse(playing)
            return ownsStop
        }
        for await _ in joined.stream { break }
        XCTAssertEqual(changes, 0)
        finish.continuation.yield()
        let first = await original.value
        let second = await other.value
        XCTAssertTrue(first)
        XCTAssertFalse(second)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(position, 9_600)
        XCTAssertEqual(cue.tick, 9_600)
        // A later deliberate Stop still goes home, even while the file is loading.
        let later = await gate.perform { position = cue.stop(whilePlaying: playing) }
        XCTAssertTrue(later)
        XCTAssertEqual(position, 0)
        XCTAssertNil(cue.tick)
    }
}
