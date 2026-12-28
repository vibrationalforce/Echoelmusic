import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// The Live EQ in its kernel: each control reaches the unit as it is set, the kernel plays what
/// the unit with the same settings plays, sample for sample, and a flat kernel plays the input.
final class LiveEQKernelTests: XCTestCase {
    private let rate = 48_000.0

    private var tone: [Float] {
        (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.5 * sin(2 * Double.pi * 110 * t) + 0.2 * sin(2 * Double.pi * 2_300 * t))
        }
    }

    /// The kernel holds every value as a Float; the expected unit gets the same.
    private func held(_ value: Double) -> Double { Double(Float(value)) }

    private func play(sideOnly: Bool = false, _ process: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void) -> [Float] {
        var l = tone, r = sideOnly ? tone.map { -$0 } : tone
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                process(x, y, a.count)
            }
        }
        return l
    }

    func testTheControlsKeepTheirOrderAndTheKernelIsFlatAtItsDefaults() {
        var expected: [String] = []
        for band in 1...6 {
            expected += ["band\(band)Shape", "band\(band)Frequency", "band\(band)Gain", "band\(band)Q", "band\(band)Place"]
        }
        expected += ["lowCutFrequency", "lowCutSlope", "highCutFrequency", "highCutSlope", "output"]
        let parameters = EffectKernel.parameters(for: .liveEQ)
        XCTAssertEqual(Array(parameters.prefix(expected.count)).map(\.identifier), expected)
        XCTAssertEqual(parameters.dropFirst(expected.count).map(\.identifier), (1...6).map { "band\($0)MidSideFocus" })
        XCTAssertTrue(parameters.dropFirst(expected.count).allSatisfy { $0.defaultValue == 0 })
        let kernel = EffectKernel(effect: .liveEQ, sampleRate: rate)
        let input = tone
        let out = play { kernel.process(left: $0, right: $1, frames: $2) }
        XCTAssertEqual(out.map(\.bitPattern), input.map(\.bitPattern), "every gain at 0 and both cuts off: the sound as it came")
    }

    func testFocusChangesOnlyTheEQCorrection() {
        func render(focus: Float, sideOnly: Bool) -> [Float] {
            let kernel = EffectKernel(effect: .liveEQ, sampleRate: rate)
            let gain = kernel.parameters.firstIndex { $0.identifier == "band4Gain" }!
            let focusAddress = kernel.parameters.firstIndex { $0.identifier == "band4MidSideFocus" }!
            kernel.setParameter(gain, 12)
            kernel.setParameter(focusAddress, focus)
            XCTAssertTrue(EffectKernel.canRamp(.liveEQ, focusAddress))
            XCTAssertEqual(kernel.latencySeconds, 0)
            return play(sideOnly: sideOnly) { kernel.process(left: $0, right: $1, frames: $2) }
        }
        let dry = tone, full = render(focus: 0, sideOnly: false)
        XCTAssertNotEqual(full, dry)
        XCTAssertEqual(render(focus: 1, sideOnly: false), dry, "Side EQ delta does not change mono")
        XCTAssertEqual(render(focus: -1, sideOnly: true), dry, "Mid EQ delta does not change pure side")
        XCTAssertEqual(render(focus: -1, sideOnly: false), full)
        XCTAssertEqual(render(focus: 1, sideOnly: true), full)
        let half = render(focus: 0.5, sideOnly: false)
        let worst = zip(zip(half, dry), full).map { abs($0.0.0 - ($0.0.1 + $0.1) / 2) }.max() ?? 1
        XCTAssertLessThan(worst, 1e-6)
    }

    func testTheKernelHandsItsControlsToTheUnitAndReportsNoWait() {
        let kernel = EffectKernel(effect: .liveEQ, sampleRate: rate)
        let turned: [(String, Float)] = [("band1Gain", 7), ("band1Frequency", 100), ("band3Shape", 0), ("band3Gain", -6),
                                         ("band3Frequency", 2_000), ("band3Q", 2.5), ("band3Place", 1), ("band6Gain", 5),
                                         ("band6Place", 2), ("lowCutFrequency", 40), ("lowCutSlope", 2),
                                         ("highCutFrequency", 16_000), ("highCutSlope", 1), ("output", -2)]
        for (identifier, value) in turned {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                XCTFail("no parameter \(identifier)")
                continue
            }
            kernel.setParameter(address, value)
        }
        let out = play { kernel.process(left: $0, right: $1, frames: $2) }

        let unit = LiveEQ(sampleRate: rate)
        unit.setBand(0, .init(shape: .lowShelf, frequency: 100, gain: 7, q: held(0.7071), place: .stereo))
        unit.setBand(2, .init(shape: .bell, frequency: 2_000, gain: -6, q: 2.5, place: .mid))
        unit.setBand(5, .init(shape: .highShelf, frequency: 12_000, gain: 5, q: held(0.7071), place: .side))
        unit.lowCut = .init(frequency: 40, slope: .db24)
        unit.highCut = .init(frequency: 16_000, slope: .db12)
        unit.output = -2
        XCTAssertEqual(out, play { unit.process(left: $0, right: $1, frames: $2) })
        XCTAssertNotEqual(out, tone, "and the equaliser does play")

        for kernelRate in [44_100.0, 48_000, 96_000] {
            let other = EffectKernel(effect: .liveEQ, sampleRate: kernelRate)
            XCTAssertEqual(other.latencySeconds, 0)
            XCTAssertEqual(other.tailSeconds, LiveEQ.tailSeconds, accuracy: 1e-12)
        }
        XCTAssertEqual(EffectKernel.parameters(for: .liveEQ).first { $0.identifier == "band2Shape" }?.choices, LiveEQ.shapeNames)
        XCTAssertEqual(EffectKernel.parameters(for: .liveEQ).first { $0.identifier == "lowCutSlope" }?.choices, LiveEQ.slopeNames)
    }
}
