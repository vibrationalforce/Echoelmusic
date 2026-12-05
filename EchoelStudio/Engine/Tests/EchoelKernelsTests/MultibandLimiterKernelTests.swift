import EchoelCore
import EchoelKernels
import XCTest

final class MultibandLimiterKernelTests: XCTestCase {
    private func render(_ kernel: EffectKernel, input: [Float], block: Int = 127) -> [Float] {
        var left = input, right = input.map { $0 * -0.5 }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let a = l.baseAddress, let b = r.baseAddress else { return }
                for i in stride(from: 0, to: input.count, by: block) {
                    kernel.process(left: a + i, right: b + i, frames: min(block, input.count - i))
                }
            }
        }
        for (a, b) in zip(left, right) { XCTAssertEqual(b, a * -0.5, accuracy: 1e-6) }
        return left
    }

    func testEachBandLimitsItsOwnTone() throws {
        let effect = try XCTUnwrap(StandardEffect(rawValue: "multibandLimiter"))
        let rate = 48_000.0
        for (band, frequency) in [40.0, 800, 12_000].enumerated() {
            let input = (0..<4096).map { Float(0.65 * sin(2 * .pi * frequency * Double($0) / rate)) }
            func peak(limited: Int) -> Float {
                let kernel = EffectKernel(effect: effect, sampleRate: rate)
                if limited >= 0 { kernel.setParameter(limited, -18) }
                return render(kernel, input: input).suffix(2048).map(abs).max() ?? 0
            }
            XCTAssertLessThan(peak(limited: band), 0.19)
            let untouched = peak(limited: -1)
            XCTAssertGreaterThan(untouched, 0.5)
            XCTAssertEqual(peak(limited: (band + 1) % 3), untouched, accuracy: 0.025)
        }
    }

    func testTheSumObeysItsOwnCeilingAtEveryRateAndPartition() throws {
        let effect = try XCTUnwrap(StandardEffect(rawValue: "multibandLimiter"))
        for rate in [44_100.0, 48_000, 96_000] {
            let input: [Float] = (0..<2049).map { i in i == 0 ? 8 : Float(sin(Double(i) * 0.4) * 3) }
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            XCTAssertEqual(kernel.parameters.map(\.identifier), ["lowCeiling", "midCeiling", "highCeiling", "ceiling", "release"])
            kernel.setParameter(3, -6)
            let a = render(kernel, input: input)
            let peak = try XCTUnwrap(a.map(abs).max())
            XCTAssertEqual(peak, Float(pow(10.0, -6.0 / 20)), accuracy: 1e-5)
            kernel.reset()
            XCTAssertEqual(render(kernel, input: input, block: 1), a)
        }
    }
}
