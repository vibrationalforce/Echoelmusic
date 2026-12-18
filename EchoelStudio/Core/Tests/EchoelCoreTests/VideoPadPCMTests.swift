import XCTest
import EchoelCore

final class VideoPadPCMTests: XCTestCase {
    func testKeepsTheMovieOriginGapsAndBothChannels() throws {
        var pcm = try XCTUnwrap(VideoPadPCM(seconds: 9 / VideoPadPCM.rate))
        XCTAssertTrue(pcm.append([1, -1, 0.5, 0.25], at: 2))
        XCTAssertTrue(pcm.append([-1, 0.5, 1, -0.75], at: 6))
        XCTAssertEqual(pcm.left, [0, 0, 1, 0.5, 0, 0, -1, 1, 0])
        XCTAssertEqual(pcm.right, [0, 0, -1, 0.25, 0, 0, 0.5, -0.75, 0])
        XCTAssertTrue(pcm.hasSound)
    }

    func testPrerollOverlapAndTailDoNotShiftTheNextHit() throws {
        var pcm = try XCTUnwrap(VideoPadPCM(seconds: 4 / VideoPadPCM.rate))
        XCTAssertTrue(pcm.append([-1, 1, 0, 0.5, 0, 0.25], at: -1))
        XCTAssertTrue(pcm.append([1, 1, 1, 0, 0.5, -1, 1, 1], at: 1))
        XCTAssertEqual(pcm.left, [0, 0, 1, 0.5])
        XCTAssertEqual(pcm.right, [0.5, 0.25, 0, -1])
    }

    func testStereoPhaseCancellationIsStillSoundAndBadBuffersFail() throws {
        var pcm = try XCTUnwrap(VideoPadPCM(seconds: 0.1))
        XCTAssertFalse(pcm.append([], at: 0))
        XCTAssertFalse(pcm.append([0], at: 0))
        XCTAssertFalse(pcm.append([.nan, 1], at: 0))
        XCTAssertFalse(pcm.append([0, .infinity], at: 0))
        XCTAssertTrue(pcm.append([1, 1], at: .min))
        XCTAssertTrue(pcm.append([1, 1], at: .max))
        XCTAssertTrue(pcm.append([0, 0], at: 0))
        XCTAssertFalse(pcm.hasSound)
        XCTAssertTrue(pcm.append([0.25, -0.25], at: 4_799))
        XCTAssertTrue(pcm.hasSound)
        XCTAssertEqual(pcm.left.count, 4_800)
    }

    func testSplitMicSelectionRecoversCancellationAndRejectsAnEmptySide() throws {
        var take = try XCTUnwrap(VideoPadPCM(seconds: 2 / VideoPadPCM.rate))
        XCTAssertTrue(take.append([0.6, -0.6, 0.2, -0.2], at: 0))
        XCTAssertTrue(take.cancelsInMono)
        var right = take
        right.select(.right)
        XCTAssertEqual(right.left, take.right)
        XCTAssertFalse(right.cancelsInMono)
        take.select(.left)
        XCTAssertEqual(take.left, take.right)
        XCTAssertFalse(take.cancelsInMono)
        var split = try XCTUnwrap(VideoPadPCM(seconds: 2 / VideoPadPCM.rate))
        XCTAssertTrue(split.append([1, 0, 0, 0], at: 0))
        split.select(.right)
        XCTAssertFalse(split.hasSound)
    }

    func testBoundsTheExcerptBeforeConvertingToFrames() {
        for seconds in [Double.nan, .infinity, -1, 0, 0.1 / VideoPadPCM.rate] {
            XCTAssertNil(VideoPadPCM(seconds: seconds))
        }
        XCTAssertEqual(VideoPadPCM(seconds: .greatestFiniteMagnitude)?.left.count, 1_440_000)
    }
}
