import XCTest
@testable import EchoelEngine

final class InputLanesTests: XCTestCase {
    private typealias Lane = InputLanes.Lane

    func testEachInputHasItsOwnBufferOrItsOwnLane() {
        XCTAssertEqual(InputLanes.find(3, buffers: 4, channelsPerBuffer: 1), Lane(buffer: 3, lane: 0),
                       "one buffer per channel")
        XCTAssertEqual(InputLanes.find(3, buffers: 1, channelsPerBuffer: 4), Lane(buffer: 0, lane: 3),
                       "every channel interleaved in one buffer")
        XCTAssertNil(InputLanes.find(4, buffers: 4, channelsPerBuffer: 1))
        XCTAssertNil(InputLanes.find(4, buffers: 1, channelsPerBuffer: 4))
        XCTAssertNil(InputLanes.find(-1, buffers: 4, channelsPerBuffer: 1))
        XCTAssertNil(InputLanes.find(0, buffers: 0, channelsPerBuffer: 2))
        XCTAssertEqual(InputLanes.find(0, buffers: 1, channelsPerBuffer: 0), Lane(buffer: 0, lane: 0),
                       "a buffer that claims no channels still carries one")
    }

    func testAPairKeepsItsLeftOnTheLeftAndItsRightOnTheRight() throws {
        let split = try XCTUnwrap(InputLanes.resolve(left: 2, right: 3, buffers: 4, channelsPerBuffer: 1))
        XCTAssertEqual(split.left, Lane(buffer: 2, lane: 0))
        XCTAssertEqual(split.right, Lane(buffer: 3, lane: 0))
        let woven = try XCTUnwrap(InputLanes.resolve(left: 2, right: 3, buffers: 1, channelsPerBuffer: 4))
        XCTAssertEqual(woven.left, Lane(buffer: 0, lane: 2))
        XCTAssertEqual(woven.right, Lane(buffer: 0, lane: 3))
        let mono = try XCTUnwrap(InputLanes.resolve(left: 1, right: 1, buffers: 1, channelsPerBuffer: 2))
        XCTAssertEqual(mono.left, mono.right, "a mono take reads one input into both")
    }

    func testAMissingSideNeverLeavesAFrameHalfWritten() throws {
        // A pair on inputs 2/3 of an interface with three: the right is missing and records the left.
        let short = try XCTUnwrap(InputLanes.resolve(left: 2, right: 3, buffers: 1, channelsPerBuffer: 3))
        XCTAssertEqual(short.left, Lane(buffer: 0, lane: 2))
        XCTAssertEqual(short.right, short.left)
        XCTAssertNil(InputLanes.resolve(left: 0, right: 1, buffers: 0, channelsPerBuffer: 2))
    }

    /// Inputs 3/4 of an interface that is unplugged. What is left is the built-in microphone, which no
    /// one chose: until 2026-12-31 the take went on with it.
    func testAMissingInputNeverBecomesTheMicrophone() {
        XCTAssertNil(InputLanes.resolve(left: 2, right: 3, buffers: 1, channelsPerBuffer: 1))
        XCTAssertNil(InputLanes.resolve(left: 2, right: 2, buffers: 1, channelsPerBuffer: 2))
        XCTAssertNil(InputLanes.resolve(left: 2, right: 3, buffers: 2, channelsPerBuffer: 1))
        XCTAssertNotNil(InputLanes.refusal(channel: 2, available: 1))
        XCTAssertEqual(InputLanes.refusal(channel: 2, available: 2)?.hasPrefix("Input 3 "), true)
        XCTAssertNotNil(InputLanes.refusal(channel: -1, available: 2))
        // No input chosen: the first, on the microphone too.
        XCTAssertNil(InputLanes.refusal(channel: 0, available: 1))
        XCTAssertNil(InputLanes.refusal(channel: 3, available: 4))
        XCTAssertEqual(InputLanes.resolve(left: 0, right: 0, buffers: 1, channelsPerBuffer: 1)?.left, Lane(buffer: 0, lane: 0))
    }

    /// The input goes in the middle of a take: what was recorded stays, nothing is added, and the next
    /// take starts afresh.
    func testATakeEndsWithWhatItHoldsWhenItsInputGoes() {
        let take = SingleInputTake(capacityFrames: 1_024)
        take.arm()
        XCTAssertTrue(take.beginBlock())
        take.write([0.1, 0.2, 0.3], count: 3)
        take.endBlock()
        XCTAssertTrue(take.beginBlock())
        take.inputIsMissing()
        take.write([0.9], count: 1)
        take.endBlock()
        XCTAssertTrue(take.isStopped)
        XCTAssertTrue(take.lostItsInput)
        XCTAssertFalse(take.beginBlock(), "an input that comes back does not go on in the same take")
        var held = [Float](repeating: 0, count: 8)
        XCTAssertEqual(take.ring.read(into: &held, count: 8), 3)
        XCTAssertEqual(Array(held.prefix(3)), [0.1, 0.2, 0.3])
        take.arm()
        XCTAssertFalse(take.lostItsInput)
        XCTAssertTrue(take.beginBlock())
        take.endBlock()
    }
}
