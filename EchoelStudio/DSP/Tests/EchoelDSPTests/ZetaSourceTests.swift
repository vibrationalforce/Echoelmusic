import XCTest
@testable import EchoelDSP

final class ZetaSourceTests: XCTestCase {
    /// Independent ordinates, in order, before normalisation.
    private let heights: [Double] = [
        14.134725142, 21.022039639, 25.010857580, 30.424876126, 32.935061588,
        37.586178159, 40.918719012, 43.327073281, 48.005150881, 49.773832478,
        52.970321478, 56.446247697, 59.347044003, 60.831778525, 65.112544048,
        67.079810529, 69.546401711, 72.067157674, 75.704690699, 77.144840069,
        79.337375020, 82.910380854, 84.735492981, 87.425274613, 88.809111208,
        92.491899271, 94.651344041, 95.870634228, 98.831194218
    ]

    func testEveryRatioTravelsFromItsHarmonicToTheNormalisedZero() {
        XCTAssertEqual(ZetaSpectrum.partialCount, heights.count)
        for i in heights.indices {
            let ratio = Float(heights[i] / heights[0])
            let partial = i + 1
            XCTAssertEqual(ZetaSpectrum.ratio(partial: partial, morph: 0), Float(partial))
            XCTAssertEqual(ZetaSpectrum.ratio(partial: partial, morph: 1), ratio, accuracy: 1e-6)
            let middle = (Float(partial) + ratio) / 2
            XCTAssertEqual(ZetaSpectrum.ratio(partial: partial, morph: 0.5), middle, accuracy: 2e-6)
            XCTAssertEqual(ZetaSpectrum.ratio(partial: partial, morph: .nan), middle, accuracy: 2e-6)
        }
        XCTAssertEqual(ZetaSpectrum.ratio(partial: .min, morph: 1), 0)
        XCTAssertEqual(ZetaSpectrum.ratio(partial: .max, morph: 1), 0)
        XCTAssertEqual(ZetaSpectrum.pan(partial: 1), 0)
    }

    /// Hann-windowed amplitude, including the side component's polarity.
    private func projection(_ samples: [Float], at hz: Double) -> SIMD2<Double> {
        var bin = SIMD2<Double>()
        let scale = 2 * Double.pi / Double(samples.count)
        for (frame, sample) in samples.enumerated() {
            let t = Double(frame)
            let angle = t * (2 * Double.pi * hz / 48_000)
            let weighted = Double(sample) * (1 - cos(scale * t))
            bin += SIMD2(cos(angle), sin(angle)) * weighted
        }
        return bin * (2 / Double(samples.count))
    }

    func testActualMidAndSideContainTheExpected29PartialsAtBothEndsAndTheMidpoint() {
        for mix: Float in [0, 0.5, 1] {
            var source = ZetaSource()
            var mid: [Float] = [], side: [Float] = []
            for _ in 0..<12_000 {
                mid.append(source.next(character: mix, dt: 220 / 48_000))
                side.append(source.side)
            }
            for i in heights.indices {
                let ratio = Double(1 - mix) * Double(i + 1) + Double(mix) * heights[i] / heights[0]
                let a = projection(mid, at: 220 * ratio)
                let b = projection(side, at: 220 * ratio)
                XCTAssertGreaterThan((a * a).sum().squareRoot(), 0.012, "partial \(i + 1), morph \(mix)")
                let pan = Double(ZetaSpectrum.pan(partial: i + 1))
                XCTAssertEqual(b.x, a.x * pan, accuracy: 0.0004)
                XCTAssertEqual(b.y, a.y * pan, accuracy: 0.0004)
            }
        }
    }

    func testHighBendsFadeTheLastPartialAndDiscardOutOfBandModes() {
        // At 0.4 even the closest second partial (1.487...) is beyond Nyquist.
        // Only the centred fundamental can sound at every morph value.
        for mix: Float in [0, 0.5, 1] {
            var source = ZetaSource()
            var peak: Float = 0
            for _ in 0..<1_024 {
                let sample = source.next(character: mix, dt: 0.4)
                peak = max(peak, abs(sample))
                XCTAssertEqual(source.side, 0)
            }
            XCTAssertGreaterThan(peak, 0.6)
            for _ in 0..<32 {
                XCTAssertLessThan(abs(source.next(character: mix, dt: 0.499)), 0.001)
            }
        }
    }

    func testMorphNeverResetsThePhaseOfAHeldNote() {
        // With only the fundamental below Nyquist, a continuous morph must
        // null against an identically bent note with Character held still.
        var moving = ZetaSource(), still = ZetaSource()
        for frame in 0..<4_096 {
            let mix = Float(frame) / 4_095
            let dt = 0.35 + mix * 0.04
            XCTAssertEqual(moving.next(character: mix, dt: dt), still.next(character: 0, dt: dt))
        }
    }

    func testResetReplaysTheSameSweepAndInvalidIncrementsClearBothChannels() {
        var source = ZetaSource()
        func sweep() -> [Float] {
            var result: [Float] = []
            for frame in 0..<2_048 {
                let mix = Float(frame) / 2_047
                result.append(source.next(character: mix, dt: (110 + mix * 330) / 48_000))
                result.append(source.side)
            }
            return result
        }
        let first = sweep()
        XCTAssertTrue(first.allSatisfy(\.isFinite))
        for bad: Float in [0, -1, 0.5, .nan, .infinity] {
            XCTAssertEqual(source.next(character: 1, dt: bad), 0)
            XCTAssertEqual(source.side, 0)
        }
        source.reset()
        XCTAssertEqual(sweep(), first)
    }
}
