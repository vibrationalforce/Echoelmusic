import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// Deepmaster Live in its kernel: Deepmaster's controls without the Lookahead, a sample ceiling, no wait.
final class DeepmasterLiveKernelTests: XCTestCase {
    private let rate = 48_000.0

    func testItHasDeepmastersControlsWithoutLookaheadAndASampleCeiling() {
        let full = EffectKernel.parameters(for: .deepmaster)
        let live = EffectKernel.parameters(for: .deepmasterLive)
        XCTAssertEqual(live.map(\.identifier), full.map(\.identifier).filter { $0 != "lookahead" })
        XCTAssertEqual(live.map(\.address), Array(live.indices))
        let ceiling = live.first { $0.identifier == "ceiling" }
        XCTAssertEqual(ceiling?.defaultValue, -1)
        XCTAssertEqual(ceiling?.title, "Sample Ceiling")
    }

    func testItWaitsForNothingAndTheOtherVariantStillDoes() {
        for kernelRate in [44_100.0, 48_000, 96_000] {
            let live = EffectKernel(effect: .deepmasterLive, sampleRate: kernelRate)
            XCTAssertEqual(live.latencySeconds, 0)
            XCTAssertEqual(live.tailSeconds, 0)
            XCTAssertGreaterThan(EffectKernel(effect: .deepmaster, sampleRate: kernelRate).latencySeconds, 0)
        }
    }

    func testTheKernelPlaysWhatTheLiveUnitPlaysAndHoldsTheCeiling() {
        let tone = (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.5 * sin(2 * Double.pi * 110 * t) + 0.2 * sin(2 * Double.pi * 2_300 * t))
        }
        let kernel = EffectKernel(effect: .deepmasterLive, sampleRate: rate)
        guard let push = kernel.parameters.firstIndex(where: { $0.identifier == "push" }) else {
            return XCTFail("no push")
        }
        kernel.setParameter(push, 6)
        var l = tone, r = tone
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                kernel.process(left: x, right: y, frames: a.count)
            }
        }
        var settings = Deepmaster.Settings()
        settings.push = 6
        settings.ceiling = Double(Float(-1))
        settings.limiterRelease = Double(Float(0.12)) * 1_000
        // The kernel is made with the defaults and takes its settings afterwards, so the ceiling glides
        // to its value (10 ms) as it does there; the unit goes the same way.
        let unit = Deepmaster(sampleRate: rate, live: true)
        unit.settings = settings
        var expected = [Float]()
        for x in tone { expected.append(Float(unit.tick(Double(x), Double(x)).0)) }
        var worst: Float = 0
        for (a, b) in zip(l, expected) { worst = Swift.max(worst, abs(a - b)) }
        XCTAssertLessThan(worst, 1e-4)
        let peak = l.dropFirst(4_800).map { abs($0) }.max() ?? 0
        XCTAssertLessThanOrEqual(peak, Float(pow(10.0, -1.0 / 20)) * 1.0001, "no sample above the ceiling once it has glided there (10 time constants of 10 ms)")
        XCTAssertLessThanOrEqual(kernel.gainReduction, 0, "the meter reads a reduction, never a gain")
    }
}
