import Foundation
import XCTest
@testable import EchoelDSP

/// Deliberately independent, slow oracle for small frames. The shipping radix-2 code shares
/// no twiddles, permutation, intermediate values or normalization with this reference.
final class FourierReferenceTests: XCTestCase {
    private struct Complex {
        let re: Double
        let im: Double

        static func + (left: Self, right: Self) -> Self {
            Self(re: left.re + right.re, im: left.im + right.im)
        }

        static func * (left: Self, right: Self) -> Self {
            Self(re: left.re * right.re - left.im * right.im,
                 im: left.re * right.im + left.im * right.re)
        }

        var energy: Double { re * re + im * im }
    }

    private func reference(_ samples: [Complex], inverse: Bool = false) -> [Complex] {
        let n = samples.count
        let scale = inverse ? 1 / Double(n) : 1
        let sign = inverse ? 1.0 : -1.0
        return (0..<n).map { bin in
            var value = Complex(re: 0, im: 0)
            for (index, sample) in samples.enumerated() {
                let phase = sign * 2 * Double.pi * Double(index * bin) / Double(n)
                value = value + sample * Complex(re: Foundation.cos(phase), im: Foundation.sin(phase))
            }
            return Complex(re: value.re * scale, im: value.im * scale)
        }
    }

    private func fixture(_ n: Int) -> [Complex] {
        // Non-symmetric, exactly representable Float values; reference and subject get the same inputs.
        (0..<n).map { i in
            Complex(re: Double((39 * i + 7) % 127 - 63) / 64,
                    im: Double((23 * i + 11) % 61 - 30) / 32)
        }
    }

    private func actual(_ samples: [Complex], size: Int) -> [Complex] {
        var re = samples.map { Float($0.re) }
        var im = samples.map { Float($0.im) }
        let fft = FFT(size: size)
        XCTAssertEqual(fft.size, re.count)
        fft.transform(real: &re, imaginary: &im)
        return zip(re, im).map { Complex(re: Double($0), im: Double($1)) }
    }

    func testEveryComplexBinMatchesTheDirectDFT() {
        for size in [2, 4, 8, 16, 32, 64, 128, 256] {
            let samples = fixture(size)
            let expected = reference(samples)
            let measured = actual(samples, size: size)
            for k in 0..<size {
                XCTAssertEqual(measured[k].re, expected[k].re, accuracy: 3e-5, "real bin \(k), size \(size)")
                XCTAssertEqual(measured[k].im, expected[k].im, accuracy: 3e-5, "imag bin \(k), size \(size)")
            }
        }
    }

    func testShiftedImpulsePreservesPhaseWhenSizeRoundsUp() {
        let impulse = (0..<32).map { Complex(re: $0 == 7 ? 1 : 0, im: 0) }
        let measured = actual(impulse, size: 23)
        for k in 0..<32 {
            let phase = -2 * Double.pi * Double(k * 7) / 32
            XCTAssertEqual(measured[k].re, Foundation.cos(phase), accuracy: 1e-6)
            XCTAssertEqual(measured[k].im, Foundation.sin(phase), accuracy: 1e-6)
        }
    }

    func testIndependentInverseAndParsevalFixNormalization() {
        let original = fixture(128)
        let transformed = actual(original, size: 128)
        let restored = reference(transformed, inverse: true)
        for (sample, expected) in zip(restored, original) {
            XCTAssertEqual(sample.re, expected.re, accuracy: 2e-6)
            XCTAssertEqual(sample.im, expected.im, accuracy: 2e-6)
        }
        let timeEnergy = original.reduce(0) { $0 + $1.energy }
        let frequencyEnergy = transformed.reduce(0) { $0 + $1.energy } / Double(original.count)
        XCTAssertEqual(frequencyEnergy, timeEnergy, accuracy: 1e-4)
    }

    func testWrongBufferSizesAreNotPartlyMutated() {
        let fft = FFT(size: 4)
        var real: [Float] = [1, 2, 3, 4]
        var imaginary: [Float] = [5, 6, 7]
        fft.transform(real: &real, imaginary: &imaginary)
        XCTAssertEqual(real, [1, 2, 3, 4])
        XCTAssertEqual(imaginary, [5, 6, 7])
    }
}
