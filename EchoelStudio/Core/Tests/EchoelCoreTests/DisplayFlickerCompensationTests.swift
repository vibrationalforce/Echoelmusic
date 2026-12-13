import EchoelCore
import XCTest

final class DisplayFlickerCompensationTests: XCTestCase {
    private typealias Display = DisplayFlickerCompensation
    private typealias RGB = ToneLight.RGB

    func testSteadyRatesKeepColourAndElapsedTimeWithinMotionBudget() {
        let source = RGB(red: 1, green: 0.02, blue: 0.03)
        for rate in [24, 30, 48, 50, 60, 90, 120] {
            var display = Display()
            var total = 0.0
            for index in 0...rate {
                let frame = display.advance(at: Double(index) / Double(rate), lowFlicker: false)
                total += frame.motionSeconds
                XCTAssertEqual(frame.strength, 0)
                XCTAssertEqual(frame.colour(source), source)
                XCTAssertEqual(frame.opacity(approvedGain: 0.4), 0.4)
            }
            XCTAssertEqual(total, min(1, Double(rate) / 30), accuracy: 1e-10)
        }
    }

    func testHitchAdvancesTheRealFieldByAtMostOneAndAQuarterIntervals() {
        for rate in [30.0, 60.0, 120.0] {
            var display = Display()
            var motion = FieldMotion()
            let still = FieldFrame(level: 0)
            for i in 0...20 {
                let frame = display.advance(at: Double(i) / rate, lowFlicker: false)
                _ = motion.step(still, after: frame.motionSeconds, still: false, patternScale: 1)
            }
            let frame = display.advance(at: 300, lowFlicker: false)
            let resumed = motion.step(FieldFrame(level: 1, pulse: 1), after: frame.motionSeconds,
                                      still: false, patternScale: 1)
            XCTAssertGreaterThan(resumed.levelLight, 0)
            XCTAssertLessThanOrEqual(resumed.levelLight, min(0.02, 0.6 * 1.25 / rate) + 1e-10)
            XCTAssertEqual(resumed.levelLight, resumed.centreLight)
            XCTAssertLessThanOrEqual(display.advance(at: 300 + 1 / rate, lowFlicker: false).motionSeconds,
                                     1 / rate + 1e-10)
        }
    }

    func testRepeatedAndInvalidCallbacksCannotSpendTimeOrReleaseProtection() {
        var display = Display()
        _ = display.advance(at: 10, lowFlicker: true)
        for now in [10.0, 7, .nan, .infinity, -.infinity] {
            let frame = display.advance(at: now, lowFlicker: false)
            XCTAssertEqual(frame.motionSeconds, 0)
            XCTAssertEqual(frame.strength, 1)
        }
        let next = display.advance(at: 10.01, lowFlicker: false)
        XCTAssertEqual(next.motionSeconds, 0.005, accuracy: 1e-10)
        XCTAssertEqual(next.strength, 1)
    }

    func testIrregularCallbacksAttenuateOnlyTheirViewAndReleaseAfterQuiet() {
        var jitter = Display(), steady = Display()
        var now = 0.0
        var strength = 0.0
        for i in 0...240 {
            let frame = jitter.advance(at: now, lowFlicker: false)
            XCTAssertGreaterThanOrEqual(frame.strength, strength)
            XCTAssertLessThanOrEqual(frame.strength - strength, 0.0200001)
            strength = frame.strength
            XCTAssertEqual(steady.advance(at: Double(i) / 60, lowFlicker: false).strength, 0)
            now += i.isMultiple(of: 2) ? 1.0 / 120 : 1.0 / 25
        }
        XCTAssertGreaterThan(strength, 0.5)
        XCTAssertLessThan(strength, 1)
        for i in 0..<540 {
            let frame = jitter.advance(at: now, lowFlicker: false)
            if i < 55 { XCTAssertGreaterThanOrEqual(frame.strength, 0.5) }
            XCTAssertLessThanOrEqual(strength - frame.strength, 0.15 / 60 + 1e-10)
            strength = frame.strength
            now += 1.0 / 60
        }
        XCTAssertEqual(strength, 0)
    }

    func testLocalAndSystemSettingsAreIndependentAndFirstFrameIsProtected() {
        for local in [false, true] {
            for system in [false, true] {
                var display = Display()
                let enabled = Display.lowFlicker(requested: local, system: system)
                let first = display.advance(at: 0, lowFlicker: enabled)
                XCTAssertEqual(first.strength, local || system ? 1 : 0)
                XCTAssertEqual(first.colour(.init(grey: 1)).luminance, local || system ? 0.08 : 1, accuracy: 1e-10)
            }
        }
        var display = Display()
        for i in 0...900 {
            let frame = display.advance(at: Double(i) / 60, lowFlicker: i.isMultiple(of: 4))
            XCTAssertEqual(frame.strength, 1, "Rapid switching must not pulse the output")
        }
    }

    func testStrongOutputAfterSRGBRoundingAcrossColourCubeAndShadows() {
        var display = Display()
        let frame = display.advance(at: 0, lowFlicker: true)
        // Sample 8-bit RGB inputs including one-code red and the near-black transition.
        let codes = (0...32).map { Double($0) / 255 } + (5...31).map { Double($0) / 31 }
        func quantise(_ encoded: Double) -> Double { (encoded * 255).rounded() / 255 }
        var highestY = 0.0, largestRedFraction = 0.0
        for r in codes {
            for g in codes {
                for b in codes {
                    let source = RGB(encodedRed: r, green: g, blue: b)
                    let output = frame.colour(source)
                    XCTAssertLessThanOrEqual(output.peak, 0.0800001)
                    XCTAssertLessThanOrEqual(output.luminance, source.luminance + 1e-9)
                    let encoded = output.encoded
                    let pixel = RGB(encodedRed: quantise(encoded.red), green: quantise(encoded.green),
                                    blue: quantise(encoded.blue))
                    highestY = max(highestY, pixel.luminance)
                    let sum = pixel.red + pixel.green + pixel.blue
                    if sum > 0 { largestRedFraction = max(largestRedFraction, pixel.red / sum) }
                }
            }
        }
        XCTAssertGreaterThan(highestY, 0.075, "The image must remain visible")
        XCTAssertLessThan(highestY, 0.085)
        XCTAssertLessThan(largestRedFraction, 0.80)
    }

    func testVideoStillCountsRealFramesAndItsDecisionCanOnlyGetStricter() {
        let side = VideoFlashLimit.cellsPerSide
        for blended in [false, true] {
            var video = VideoFramePresentation<Int>()
            var display = Display()
            for index in 0..<40 {
                let now = Double(index) / 60
                let pixels = [UInt8](repeating: index.isMultiple(of: 2) ? 0 : 255, count: side * side * 4)
                let accepted = pixels.withUnsafeBytes {
                    video.present(index, measuring: $0, width: side, height: side,
                                  bytesPerRow: side * 4, blended: blended, at: now)
                }
                XCTAssertTrue(accepted)
                let frame = display.advance(at: now, lowFlicker: index < 3)
                XCTAssertLessThanOrEqual(frame.opacity(approvedGain: video.gain), video.gain)
                XCTAssertEqual(frame.opacity(approvedGain: .nan), 0)
                if index >= VideoFlashLimit.engageTransitions {
                    XCTAssertEqual(video.gain, VideoFlashLimit.engagedGain)
                    XCTAssertEqual(frame.opacity(approvedGain: video.gain), video.gain)
                }
            }
        }
    }
}
