import EchoelCore
import XCTest

/// Synthetic byte arrays only. Nothing here displays the test stimulus.
final class RedExcursionTests: XCTestCase {
    private let side = 32
    private typealias RGB = (UInt8, UInt8, UInt8)
    private let red: RGB = (24, 0, 0)
    private let grey: RGB = (6, 6, 6)

    private func pixels(_ a: RGB, _ b: RGB? = nil, width: Int = 32) -> [UInt8] {
        var bytes = [UInt8]()
        for _ in 0..<side {
            for x in 0..<side {
                let rgb = x >= width ? grey : (x.isMultiple(of: 2) ? a : b ?? a)
                bytes.append(contentsOf: [rgb.2, rgb.1, rgb.0, 255])
            }
            bytes.append(contentsOf: [255, 0, 0, 255])
        }
        return bytes
    }

    private func gains(_ frames: [[UInt8]], fps: Int = 30, blended: Bool = false) -> [Double] {
        var monitor = VideoFramePresentation<Int>()
        var export = ExportFlashGains(framesPerSecond: fps, blended: blended)
        var measured = VideoFlashCells()
        for (tick, bytes) in frames.enumerated() {
            bytes.withUnsafeBytes { raw in
                XCTAssertTrue(measured.measure(bgra: raw, width: side, height: side, bytesPerRow: 4 * (side + 1)))
                XCTAssertTrue(monitor.present(tick, measuring: raw, width: side, height: side,
                                              bytesPerRow: 4 * (side + 1), blended: blended, at: Double(tick) / Double(fps)))
            }
            XCTAssertEqual(export.add(measured), monitor.gain, accuracy: 1e-12)
        }
        return export.gains
    }

    func testDarkChromaticReversalBelowBothLegacySteps() {
        // With sRGB D65, red and grey are 0.258 apart in u′v′ despite near-equal luminance.
        XCTAssertLessThan(VideoFlashLimit.linear(24 / 255.0), VideoFlashLimit.redWindowStep)
        for fps in [24, 30, 60, 120] {
            for blended in [false, true] {
                let a = pixels(red), b = pixels(grey)
                let sequence = (0..<fps).map { ($0 / (fps / 10)).isMultiple(of: 2) ? a : b }
                let levels = gains(sequence, fps: fps, blended: blended)
                let trigger = (fps / 10) * VideoFlashLimit.engageTransitions
                XCTAssertEqual(levels[trigger - 1], 1)
                XCTAssertTrue(levels[trigger...].allSatisfy { $0 == 0 })
            }
        }
    }

    func testOpposingPixelsInSmallRegionAndGentleRelease() {
        let a = pixels(red, grey, width: 4), b = pixels(grey, red, width: 4)
        let levels = gains((0..<30).map { $0.isMultiple(of: 2) ? a : b } + Array(repeating: a, count: 210))
        XCTAssertEqual(levels[5], 0)
        XCTAssertEqual(levels[60], 0)
        XCTAssertEqual(levels.last, 1)
        for (before, after) in zip(levels.dropFirst(30), levels.dropFirst(31)) {
            XCTAssertTrue(after >= before && after - before <= VideoFlashLimit.releasePerSecond / 30 + 1e-9)
        }
    }

    func testNoPumpingOnStillOrSmallExcursions() {
        let a = pixels(red), b = pixels((22, 0, 0)), c = pixels(grey)
        XCTAssertTrue(gains(Array(repeating: a, count: 45)).allSatisfy { $0 == 1 })
        XCTAssertTrue(gains((0..<45).map { $0.isMultiple(of: 2) ? a : b }).allSatisfy { $0 == 1 })
        XCTAssertTrue(gains((0..<90).map { ($0 / 10).isMultiple(of: 2) ? a : c }).allSatisfy { $0 == 1 })
    }
}
