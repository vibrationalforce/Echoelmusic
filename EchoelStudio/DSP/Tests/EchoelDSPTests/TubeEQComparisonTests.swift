import Foundation
import XCTest
@testable import EchoelDSP

final class TubeEQComparisonTests: XCTestCase {
    // Fixture for a proposed preview-only loudness match; not a processor setting.
    func testLevelMatchedABPreservesTheToneDifferenceAtBothRates() {
        for rate in [44_100, 48_000] {
            let count = rate, delay = TubeEQ.latencySamples, start = count / 2
            let dry: [Float] = (0..<count).map { frame in
                let phase = 2 * Double.pi * Double(frame) / Double(rate)
                return Float(0.08 * sin(phase * 1_000) + 0.08 * sin(phase * 5_000))
            }
            var left = dry + [Float](repeating: 0, count: delay), right = left
            let eq = TubeEQ(sampleRate: Double(rate), settings: .init(highFrequency: 5_000, highBoost: 8, highQ: 1, valve: 0))
            left.withUnsafeMutableBufferPointer { a in
                right.withUnsafeMutableBufferPointer { b in
                    eq.process(left: a.baseAddress!, right: b.baseAddress!, frames: a.count)
                }
            }
            let reference = Array(dry[start..<count])
            let wet = Array(left[(start + delay)..<(count + delay)])
            func rms(_ values: [Float]) -> Double {
                sqrt(values.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(values.count))
            }
            func powerAt(_ frequency: Double, in values: [Float]) -> Double {
                var inPhase = 0.0, quadrature = 0.0
                for (i, sample) in values.enumerated() {
                    let phase = 2 * Double.pi * frequency * Double(i + start) / Double(rate)
                    inPhase += Double(sample) * cos(phase)
                    quadrature += Double(sample) * sin(phase)
                }
                return hypot(inPhase, quadrature)
            }
            let raw = 20 * log10(rms(wet) / rms(reference))
            let trim = min(6, max(-6, -raw))
            let matched = wet.map { $0 * Float(pow(10, trim / 20)) }
            let residual = 20 * log10(rms(matched) / rms(reference))
            let dryColor = powerAt(5_000, in: reference) / powerAt(1_000, in: reference)
            let wetColor = powerAt(5_000, in: matched) / powerAt(1_000, in: matched)
            let tint = 20 * log10(wetColor / dryColor)
            print("\(rate) Hz, delay \(delay), raw \(raw) dB RMS, residual \(residual) dB, relative 5k boost \(tint) dB")
            XCTAssertGreaterThan(raw, 3)
            XCTAssertLessThan(abs(residual), 0.3)
            XCTAssertGreaterThan(tint, 5)
            XCTAssertEqual(left, right)
        }
    }
}
