import XCTest
@testable import EchoelCore

final class MusicClipTimingTests: XCTestCase {
    func testReadbackBoundsAndMovieDuration() throws {
        for seconds in [Double.nan, .infinity, -.infinity, -1, 0, 120.01] {
            XCTAssertNil(MusicClipTiming(seconds: seconds, framesPerSecond: 30))
        }
        XCTAssertNil(MusicClipTiming(seconds: 1, framesPerSecond: 0))
        let clock = try XCTUnwrap(MusicClipTiming(seconds: 120, framesPerSecond: 30))
        XCTAssertTrue(clock.matchesDuration(120 + 1.0 / 30))
        XCTAssertFalse(clock.matchesDuration(119.9))
        XCTAssertFalse(clock.matchesDuration(.nan))
    }

    func testReadsEveryFrameIncludingAFractionalEnd() throws {
        var clock = try XCTUnwrap(MusicClipTiming(seconds: 2.013, framesPerSecond: 30))
        XCTAssertFalse(clock.pictureComplete)
        XCTAssertFalse(clock.acceptPicture(at: -.infinity))
        XCTAssertFalse(clock.acceptPicture(at: 1.0 / 30))
        for index in 0..<59 { XCTAssertTrue(clock.acceptPicture(at: Double(index) / 30)) }
        XCTAssertFalse(clock.pictureComplete)
        XCTAssertFalse(clock.acceptPicture(at: 58.0 / 30))
        XCTAssertFalse(clock.acceptPicture(at: 60.0 / 30))
        XCTAssertTrue(clock.acceptPicture(at: 59.0 / 30))
        XCTAssertTrue(clock.pictureComplete)
        XCTAssertTrue(clock.acceptPicture(at: 2))
        XCTAssertFalse(clock.acceptPicture(at: 61.0 / 30))
    }

    func testAACPrimingPacketRoundingAndShortLastPacket() throws {
        let clock = try XCTUnwrap(MusicClipTiming(seconds: 2, framesPerSecond: 30))
        for rate in [44_100, 48_000] {
            let hz = Double(rate)
            for padding in [-1_024, -79, 0, 1_024] {
                let end = rate * 2 + padding
                var sound = try XCTUnwrap(MusicClipTiming.Sound(clip: clock, sampleRate: hz, start: 0, end: Double(end) / hz))
                XCTAssertFalse(sound.complete)
                for frame in stride(from: -2_112, to: end, by: 1_024) {
                    XCTAssertTrue(sound.acceptPCM(at: Double(frame) / hz, frames: min(1_024, end - frame)))
                }
                XCTAssertTrue(sound.complete)
            }
        }
    }

    func testRejectsBrokenClockMissingBlocksAndAudioTail() throws {
        let clock = try XCTUnwrap(MusicClipTiming(seconds: 2, framesPerSecond: 30))
        XCTAssertNil(MusicClipTiming.Sound(clip: clock, sampleRate: .nan, start: 0, end: 2))
        XCTAssertNil(MusicClipTiming.Sound(clip: clock, sampleRate: 48_000, start: 0.1, end: 2))
        XCTAssertNil(MusicClipTiming.Sound(clip: clock, sampleRate: 48_000, start: 0, end: 1.97))
        var sound = try XCTUnwrap(MusicClipTiming.Sound(clip: clock, sampleRate: 48_000, start: 0, end: 2))
        XCTAssertFalse(sound.acceptPCM(at: -1, frames: 48_000))
        XCTAssertFalse(sound.acceptPCM(at: .nan, frames: 0))
        XCTAssertFalse(sound.acceptPCM(at: 0, frames: Int.max))
        XCTAssertTrue(sound.acceptPCM(at: 0, frames: 48_000))
        XCTAssertFalse(sound.acceptPCM(at: 0.5, frames: 48_000))
        XCTAssertFalse(sound.acceptPCM(at: 1.1, frames: 43_200))
        XCTAssertFalse(sound.acceptPCM(at: 1 + 2.0 / 48_000, frames: 47_998))
        XCTAssertTrue(sound.acceptPCM(at: 1, frames: 46_900))
        XCTAssertFalse(sound.complete)
    }
}
