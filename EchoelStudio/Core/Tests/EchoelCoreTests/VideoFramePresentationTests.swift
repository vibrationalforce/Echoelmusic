import EchoelCore
import XCTest

final class VideoFramePresentationTests: XCTestCase {
    private let side = VideoFlashLimit.cellsPerSide

    @discardableResult
    private func submit(_ level: UInt8, to monitor: inout VideoFramePresentation<UInt8>,
                        at time: Double, blended: Bool = false) -> Bool {
        let bgra = [UInt8](repeating: level, count: side * side * 4)
        return bgra.withUnsafeBytes {
            monitor.present(level, measuring: $0, width: side, height: side, bytesPerRow: side * 4,
                            blended: blended, at: time)
        }
    }

    func testUnreadableCandidateCannotReplaceOrBrightenTheApprovedPicture() {
        var monitor = VideoFramePresentation<UInt8>()
        let invalid = [UInt8](repeating: 255, count: 4)
        func reject(at time: Double) -> Bool {
            invalid.withUnsafeBytes {
                monitor.present(255, measuring: $0, width: side, height: side, bytesPerRow: side * 4,
                                blended: false, at: time)
            }
        }
        XCTAssertFalse(reject(at: 0))
        XCTAssertNil(monitor.picture)
        let oneRow = [UInt8](repeating: 255, count: side * 4)
        XCTAssertFalse(oneRow.withUnsafeBytes {
            monitor.present(255, measuring: $0, width: side, height: side, bytesPerRow: Int.max,
                            blended: false, at: 0)
        })
        for index in 1...8 {
            XCTAssertTrue(submit(index.isMultiple(of: 2) ? 0 : 255, to: &monitor, at: Double(index) / 30))
        }
        XCTAssertEqual(monitor.gain, VideoFlashLimit.engagedGain)
        XCTAssertFalse(reject(at: 1))
        XCTAssertEqual(monitor.picture, 0)
        XCTAssertEqual(monitor.gain, VideoFlashLimit.engagedGain)
    }

    func testOnlyDrawnFramesReachTheSurfaceWhenTheDecoderRunsThroughAStall() {
        var monitor = VideoFramePresentation<UInt8>()
        var levels: [Double] = []
        for tick in 0..<90 {
            let source: UInt8 = tick.isMultiple(of: 2) ? 0 : 255
            if !(7..<40).contains(tick) {
                XCTAssertTrue(submit(source, to: &monitor, at: Double(tick) / 30, blended: true))
            }
            levels.append(Double(monitor.picture ?? 0) / 255 * monitor.gain)
        }
        XCTAssertEqual(levels[5], VideoFlashLimit.engagedGain, "the triggering picture is already limited")
        XCTAssertTrue(levels[7..<40].allSatisfy { $0 == levels[6] }, "the decoder cannot present its intermediate changes")
        XCTAssertTrue(levels[41...].allSatisfy { $0 <= VideoFlashLimit.engagedGain })
    }

    func testAlternatingBrightCutsAndEmptyTimelineCountTheirBlackFrames() {
        var monitor = VideoFramePresentation<UInt8>()
        for tick in 0..<8 {
            let time = Double(tick) / 30
            monitor.discardPicture()
            if tick.isMultiple(of: 2) {
                monitor.hold(blended: false, at: time)
                XCTAssertNil(monitor.picture)
            } else {
                XCTAssertTrue(submit(255, to: &monitor, at: time))
            }
        }
        XCTAssertEqual(monitor.picture, 255)
        XCTAssertEqual(monitor.gain, VideoFlashLimit.engagedGain)
    }
}
