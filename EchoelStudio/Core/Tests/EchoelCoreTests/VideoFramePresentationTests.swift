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

    func testSpatiallyBalancedPatternReversalDimsTheTriggeringPresentedAndExportedFrame() {
        let size = VideoFlashCells.pixelsPerSide
        for red in [false, true] {
            var presentation = VideoFramePresentation<Int>()
            var export = ExportFlashGains(framesPerSecond: 30, blended: false)
            var frame = VideoFlashCells()
            var baselineLuminance: [Double] = [], baselineRed: [Double] = []
            for tick in 0..<12 {
                let bytes = stripes(size: size, phase: tick, red: red)
                bytes.withUnsafeBytes { raw in
                    XCTAssertTrue(frame.measure(bgra: raw, width: size, height: size, bytesPerRow: size * 4))
                    XCTAssertTrue(presentation.present(tick, measuring: raw, width: size, height: size,
                                                       bytesPerRow: size * 4, blended: false, at: Double(tick) / 30))
                }
                if tick == 0 {
                    baselineLuminance = frame.luminance
                    baselineRed = frame.red
                }
                for (first, next) in zip(baselineLuminance, frame.luminance) { XCTAssertEqual(first, next, accuracy: 1e-7) }
                for (first, next) in zip(baselineRed, frame.red) { XCTAssertEqual(first, next, accuracy: 1e-7) }
                let capped = red ? 0.0 : VideoFlashLimit.engagedGain
                let expected = tick < VideoFlashLimit.engageTransitions ? 1.0 : capped
                XCTAssertEqual(presentation.gain, expected)
                XCTAssertEqual(export.add(frame), expected)
            }
        }
    }

    func testStationaryPatternAndMonotoneFadeRetainFullGain() {
        let size = VideoFlashCells.pixelsPerSide
        for moving in [false, true] {
            var presentation = VideoFramePresentation<Int>()
            for tick in 0..<32 {
                var bgra = stripes(size: size, phase: 0, red: false)
                if moving {
                    for byte in bgra.indices where byte % 4 != 3 {
                        bgra[byte] = UInt8(Int(bgra[byte]) * tick / 31)
                    }
                }
                bgra.withUnsafeBytes { raw in
                    XCTAssertTrue(presentation.present(tick, measuring: raw, width: size, height: size,
                                                       bytesPerRow: size * 4, blended: false, at: Double(tick) / 30))
                }
                XCTAssertEqual(presentation.gain, 1)
            }
        }
    }

    private func stripes(size: Int, phase: Int, red: Bool) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let lighter = ((x / 4 + phase) % 2) == 1
                let offset = (y * size + x) * 4
                bytes[offset] = !red && lighter ? 255 : 0
                bytes[offset + 1] = red ? (lighter ? 0 : 148) : bytes[offset]
                bytes[offset + 2] = lighter ? 255 : 0
            }
        }
        return bytes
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
