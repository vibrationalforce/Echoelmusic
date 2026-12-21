import XCTest
@testable import EchoelEngine

final class VoiceInputBufferTests: XCTestCase {
    private func send(_ samples: [Float], to input: VoiceInputBuffer, width: Int = 1, frames: Int? = nil) {
        samples.withUnsafeBufferPointer { block in
            input.receive(frames: frames ?? samples.count / width) { (block, width) }
        }
    }

    func testOffMeansNoBufferAccessAndEachRequestStartsEmpty() {
        let input = VoiceInputBuffer(capacity: 8)
        input.receive(frames: 1) { XCTFail("Read without a request"); return nil }
        XCTAssertNil(input.drain())
        XCTAssertTrue(input.start())
        send([1, 2], to: input)
        XCTAssertFalse(input.start())
        input.stop()
        input.stop()
        XCTAssertNil(input.drain())
        XCTAssertTrue(input.start())
        XCTAssertEqual(input.drain(), [])
        send([3], to: input)
        XCTAssertEqual(input.drain(), [3])
        XCTAssertEqual(input.drain(), [])
    }

    func testStereoAndMultichannelDeliverOnlyInputOneAcrossWrapAndScratchBoundaries() {
        let input = VoiceInputBuffer(capacity: 1_100)
        XCTAssertTrue(input.start())
        send([1, 8, 2, 9], to: input, width: 2)
        XCTAssertEqual(input.drain(), [1, 2])
        let first = (0..<1_100).map { Float($0) }
        let interleaved: [Float] = first.flatMap { [$0, -1, -2, -3] }
        send(interleaved, to: input, width: 4)
        XCTAssertEqual(input.drain(), first)
    }

    func testOverrunOrMissingFramesInvalidateTheRequestUntilAFullRestart() {
        let input = VoiceInputBuffer(capacity: 3)
        XCTAssertTrue(input.start())
        send([1, 2], to: input)
        send([3, 4], to: input)
        XCTAssertNil(input.drain())
        send([5], to: input)
        XCTAssertNil(input.drain())
        input.stop()
        XCTAssertTrue(input.start())
        send([6, 7, 8], to: input, width: 2, frames: 2)
        XCTAssertNil(input.drain())
        input.stop()
        XCTAssertTrue(input.start())
        input.receive(frames: 4) { nil }
        XCTAssertNil(input.drain())
        input.stop()
        XCTAssertTrue(input.start())
        send([9], to: input)
        XCTAssertEqual(input.drain(), [9])
    }

    func testNonFiniteSamplesDoNotReachSpeechOrPitchAndTimeIsPreserved() {
        let input = VoiceInputBuffer(capacity: 4)
        XCTAssertTrue(input.start())
        send([.nan, 0.25, -.infinity, .infinity], to: input)
        XCTAssertEqual(input.drain(), [0, 0.25, 0, 0])
    }

    func testStopDuringABorrowCannotDeliverTheOldBlockToANewRequest() {
        let input = VoiceInputBuffer(capacity: 4)
        XCTAssertTrue(input.start())
        [Float(1)].withUnsafeBufferPointer { block in
            input.receive(frames: 1) {
                input.stop()
                XCTAssertFalse(input.start())
                return (block, 1)
            }
        }
        XCTAssertTrue(input.start())
        send([2], to: input)
        XCTAssertEqual(input.drain(), [2])
    }
}
