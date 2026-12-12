import EchoelCore
import XCTest
@testable import EchoelEngine

final class ClockStopOverflowTests: XCTestCase {
    // At 240 BPM and 9600 Hz a tick is 100 frames and a sixteenth is 600.
    private final class Rig {
        let engine = EngineCore(sampleRate: 9_600, slotCapacity: 1)
        var host: UInt64 = 1
        var left = [Float](repeating: 0, count: 1_000)
        var right = [Float](repeating: 0, count: 1_000)

        init() {
            let project = Project(tempo: 240)
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                          slots: [:], sampleRate: 9_600, generation: 1))
            engine.setClockOutEnabled(true)
            engine.play()
            render()
            XCTAssertEqual(drain().first?.status, 0xFA)
            // The destination has received Start. Stall the consumer past ring capacity.
            for _ in 0...(engine.clockOut.capacity / 10 + 1) { render() }
        }

        func render() {
            engine.render(frameCount: 1_000, left: &left, right: &right, hostTime: host)
            host += 1_000
        }

        func drain() -> [TimedMIDIMessage] {
            var messages: [TimedMIDIMessage] = []
            while let message = engine.clockOut.pop() { messages.append(message) }
            return messages
        }
    }

    func testStopReachesStalledSenderAtItsOriginalFrame() throws {
        let rig = Rig()
        let stopHost = rig.host
        rig.engine.stop()
        rig.render()
        rig.render()
        let messages = rig.drain()
        let stop = try XCTUnwrap(messages.last)
        XCTAssertEqual(stop.status, 0xFC)
        XCTAssertEqual(stop.hostTime, stopHost)
        XCTAssertEqual(stop.frame, 0)
        XCTAssertTrue(messages.dropLast().allSatisfy { $0.status == 0xF8 })
        XCTAssertEqual(messages.count, rig.engine.clockOut.capacity)
        rig.render()
        XCTAssertTrue(rig.drain().isEmpty)
    }

    func testRestartWhileStalledRecoversOnTheNextSixteenth() throws {
        let rig = Rig()
        rig.engine.stop()
        rig.render()
        rig.engine.play()
        rig.render()
        XCTAssertEqual(rig.drain().last?.status, 0xFC)

        let resumedHost = rig.host
        rig.render()
        let messages = rig.drain()
        XCTAssertEqual(Array(messages.prefix(3)).map(\.status), [0xF2, 0xFB, 0xF8])
        let position = try XCTUnwrap(messages.first)
        XCTAssertEqual(position.bytes, [0xF2, 2, 0])
        XCTAssertTrue(messages.prefix(3).allSatisfy { $0.hostTime == resumedHost && $0.frame == 200 })
        XCTAssertTrue(messages.dropFirst(3).allSatisfy { $0.status == 0xF8 })
    }

    func testPartialDrainKeepsLocationContinueAndFirstTickTogether() {
        let rig = Rig()
        rig.engine.stop()
        rig.render()
        rig.engine.play()
        rig.render()
        // Three free slots cannot hold the three resume messages AND a later Stop.
        for _ in 0..<3 { XCTAssertEqual(rig.engine.clockOut.pop()?.status, 0xF8) }
        rig.render()
        let oldMessages = rig.drain()
        XCTAssertEqual(oldMessages.last?.status, 0xFC)
        XCTAssertTrue(oldMessages.dropLast().allSatisfy { $0.status == 0xF8 })

        rig.render()
        let resumed = rig.drain()
        XCTAssertEqual(resumed.first?.bytes, [0xF2, 4, 0])
        XCTAssertEqual(resumed.prefix(3).map(\.status), [0xF2, 0xFB, 0xF8])
        XCTAssertTrue(resumed.prefix(3).allSatisfy { $0.frame == 400 })
    }

    func testStoppingAgainCancelsAQueuedRestart() {
        let rig = Rig()
        rig.engine.stop()
        rig.render()
        rig.engine.play()
        rig.render()
        rig.engine.stop()
        rig.render()
        let delivered = rig.drain()
        XCTAssertEqual(delivered.last?.status, 0xFC)
        XCTAssertEqual(delivered.filter { $0.status == 0xFC }.count, 1)
        rig.render()
        XCTAssertTrue(rig.drain().isEmpty)

        rig.engine.play()
        rig.render()
        XCTAssertEqual(rig.drain().prefix(2).map(\.status), [0xFA, 0xF8])
    }

    func testGraphDiesBetweenPauseAndRenderThenPlayReturnsWithoutASilentCallback() {
        let rig = Rig()
        let core = rig.engine
        core.pause()
        core.endClockStream()
        // The pump sent Stop directly. Queued and in-flight writes cannot reopen it.
        let previous = rig.drain()
        XCTAssertFalse(previous.isEmpty)
        XCTAssertTrue(previous.allSatisfy { !core.belongsToClockStream($0) })
        core.play()
        rig.render()
        let next = rig.drain()
        XCTAssertEqual(next.prefix(3).map(\.status), [0xF2, 0xFB, 0xF8])
        XCTAssertTrue(next.allSatisfy { core.belongsToClockStream($0) })
        XCTAssertFalse(next.contains { $0.status == 0xFC })
    }

    func testRepeatedEmergencyStopNeitherReplaysStartNorDuplicatesStop() {
        let rig = Rig()
        _ = rig.drain()
        let core = rig.engine
        core.seek(toSample: 600)
        rig.render()
        core.pause()
        core.endClockStream()
        core.endClockStream()
        let stale = rig.drain()
        XCTAssertTrue(stale.contains { $0.status == 0xFB })
        XCTAssertFalse(stale.contains { core.belongsToClockStream($0) })
        rig.render()
        XCTAssertTrue(rig.drain().isEmpty)
        core.seek(toSample: 0)
        core.play()
        rig.render()
        XCTAssertEqual(rig.drain().prefix(2).map(\.status), [0xFA, 0xF8])
    }

    func testSeekPastSongPositionRangeNeverStartsTheWrongBar() {
        let rig = Rig()
        _ = rig.drain()
        rig.engine.seek(toSample: 16_384 * 600)
        rig.render()
        XCTAssertEqual(rig.drain().map(\.status), [0xFC])
        rig.render()
        XCTAssertTrue(rig.drain().isEmpty)

        // Back at the last addressable sixteenth, an exact locate still works.
        rig.engine.seek(toSample: 16_383 * 600)
        rig.render()
        XCTAssertEqual(rig.drain().prefix(4).map(\.bytes),
                       [[0xFC], [0xF2, 127, 127], [0xFB], [0xF8]])
    }
}
