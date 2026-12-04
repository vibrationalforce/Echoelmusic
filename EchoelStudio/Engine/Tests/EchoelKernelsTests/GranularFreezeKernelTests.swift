import EchoelCore
import EchoelKernels
import XCTest

final class GranularFreezeKernelTests: XCTestCase {
    private func render(_ kernel: EffectKernel, _ input: [Float], block: Int = 127) -> [Float] {
        var a = input, b = input
        a.withUnsafeMutableBufferPointer { left in
            b.withUnsafeMutableBufferPointer { right in
                guard let l = left.baseAddress, let r = right.baseAddress else { return }
                for i in stride(from: 0, to: input.count, by: block) {
                    kernel.process(left: l + i, right: r + i, frames: min(block, input.count - i))
                }
            }
        }
        return a
    }

    func testAFullWetFreezeKeepsTheWaveIndependentOfLaterInputAndResumesCapture() throws {
        let effect = try XCTUnwrap(StandardEffect(rawValue: "granularFreeze"))
        let rate = 8_000.0
        let tone = (0..<8000).map { Float(sin(2 * .pi * 200 * Double($0) / rate) * 0.5) }
        func capture(next: Float, block: Int) -> [Float] {
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            kernel.setParameter(4, 0)
            kernel.setParameter(5, 0)
            kernel.setParameter(6, 1)
            _ = render(kernel, tone, block: block)
            kernel.setParameter(7, 1)
            XCTAssertEqual(kernel.tailSeconds, EffectKernel.longestTailSeconds)
            let held = render(kernel, Array(repeating: next, count: 40_000), block: block)
            kernel.setParameter(7, 0)
            XCTAssertLessThan(kernel.tailSeconds, 4)
            let released = render(kernel, Array(repeating: 0.3, count: 8_000), block: block)
            XCTAssertEqual(released.last ?? 0, 0.3, accuracy: 0.01)
            return held
        }
        let held = capture(next: 0, block: 127)
        XCTAssertEqual(held, capture(next: -0.75, block: 257))
        let end = held.suffix(4_000)
        XCTAssertGreaterThan(end.max() ?? 0, 0.4)
        XCTAssertLessThan(end.min() ?? 0, -0.4)
        let crossings = zip(end, end.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        XCTAssertEqual(Double(crossings), 100, accuracy: 2)
    }

    func testShortCaptureAndResetWhileFrozen() throws {
        let effect = try XCTUnwrap(StandardEffect(rawValue: "granularFreeze"))
        let kernel = EffectKernel(effect: effect, sampleRate: 44_100)
        XCTAssertEqual(kernel.parameters.map(\.identifier), ["size", "density", "pitch", "position", "spray", "spread", "mix", "freeze"])
        kernel.setParameter(6, 1)
        _ = render(kernel, Array(repeating: 0.5, count: 130))
        kernel.setParameter(7, 1)
        let held = render(kernel, Array(repeating: 0, count: 10_000))
        XCTAssertGreaterThan(held.suffix(2_000).max() ?? 0, 0.2)
        kernel.reset()
        let afterReset = render(kernel, Array(repeating: 0.9, count: 10_000))
        XCTAssertTrue(afterReset.allSatisfy { $0 == 0 })
    }
}
