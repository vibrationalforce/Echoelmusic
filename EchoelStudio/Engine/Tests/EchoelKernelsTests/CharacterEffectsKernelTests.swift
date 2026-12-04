import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// The character effects in their kernels: each control reaches the unit as it is set, so the
/// kernel plays what the unit with the same settings plays, sample for sample.
final class CharacterEffectsKernelTests: XCTestCase {
    private let rate = 48_000.0

    private var tone: [Float] {
        (0..<9_600).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            return Float(0.6 * sin(2 * Double.pi * 110 * t) + 0.2 * sin(2 * Double.pi * 2_300 * t))
        }
    }

    /// The kernel holds every value as a Float; the expected unit gets the same.
    private func held(_ value: Double) -> Double { Double(Float(value)) }

    /// A kernel of `effect` with `turned` set by name, and what it plays for the tone.
    private func played(_ effect: StandardEffect, _ turned: [(String, Float)]) -> (kernel: EffectKernel, out: [Float]) {
        let kernel = EffectKernel(effect: effect, sampleRate: rate)
        for (identifier, value) in turned {
            guard let address = kernel.parameters.firstIndex(where: { $0.identifier == identifier }) else {
                XCTFail("\(effect.rawValue) has no parameter \(identifier)")
                continue
            }
            kernel.setParameter(address, value)
        }
        var l = tone, r = tone
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                kernel.process(left: x, right: y, frames: a.count)
            }
        }
        return (kernel, l)
    }

    /// What `process` makes of the tone, the left side.
    private func direct(_ process: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void) -> [Float] {
        var l = tone, r = tone
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                process(x, y, a.count)
            }
        }
        return l
    }

    /// The latency the kernel reports, and the tail: the latency plus what the unit says it still
    /// gives back after its input has ended.
    private func waits(_ effect: StandardEffect, samples: Int, tail: Double) {
        for kernelRate in [44_100.0, 48_000, 96_000] {
            let kernel = EffectKernel(effect: effect, sampleRate: kernelRate)
            XCTAssertEqual(kernel.latencySeconds, Double(samples) / kernelRate, accuracy: 1e-12, effect.rawValue)
            XCTAssertEqual(kernel.tailSeconds, kernel.latencySeconds + tail, accuracy: 1e-12, effect.rawValue)
        }
    }

    /// The bus compressor's times are seconds on the kernel and milliseconds in the unit; its meter
    /// is the kernel's, and it adds no wait.
    func testTheBusCompressorHandsItsControlsToTheUnitAndShowsItsReduction() {
        let (kernel, out) = played(.busCompressor, [("threshold", -30), ("ratio", 6), ("attack", 0.005), ("release", 0.2),
                                                    ("autoRelease", 1), ("knee", 3), ("detectorHighPass", 120),
                                                    ("circuit", 1), ("mix", 0.8), ("makeup", 4)])
        var unit = BusCompressor(sampleRate: rate, settings: .init(threshold: -30, ratio: 6, attack: held(0.005) * 1_000,
                                                                   release: held(0.2) * 1_000, autoRelease: true, knee: 3,
                                                                   detectorHighPass: 120, circuit: 1, mix: held(0.8), makeup: 4))
        XCTAssertEqual(out, direct { unit.process(left: $0, right: $1, frames: $2) })
        XCTAssertLessThan(unit.reduction, -6, "the unit holds the tone")
        XCTAssertEqual(kernel.gainReduction, unit.reduction)
        XCTAssertEqual(EffectKernel.parameters(for: .busCompressor).first { $0.identifier == "circuit" }?.choices,
                       ["Feed-forward", "Feedback"])
        waits(.busCompressor, samples: 0, tail: 0)
    }

    /// The tube EQ reports the wait of its valve's oversampling, whatever is set.
    func testTheTubeEQHandsItsControlsToTheUnitAndReportsItsWait() {
        let (_, out) = played(.tubeEQ, [("lowFrequency", 80), ("lowBoost", 9), ("lowAttenuation", 4), ("highFrequency", 8_000),
                                        ("highBoost", 6), ("highQ", 1.4), ("highCutFrequency", 9_000), ("highAttenuation", 3),
                                        ("drive", 9), ("valve", 0.6), ("output", -2)])
        let unit = TubeEQ(sampleRate: rate, settings: .init(lowFrequency: 80, lowBoost: 9, lowAttenuation: 4,
                                                            highFrequency: 8_000, highBoost: 6, highQ: held(1.4),
                                                            highCutFrequency: 9_000, highAttenuation: 3, drive: 9,
                                                            valve: held(0.6), output: -2))
        let expected = direct { unit.process(left: $0, right: $1, frames: $2) }
        XCTAssertEqual(out, expected)
        XCTAssertGreaterThan(expected.reduce(0) { $0 + $1 * $1 }, 1, "the equaliser plays")
        waits(.tubeEQ, samples: TubeEQ.latencySamples, tail: TubeEQ.tailSeconds)
    }

    /// The valve compressor's meter is the kernel's, and it reports the wait of its oversampling.
    func testTheValveCompressorHandsItsControlsToTheUnitAndShowsItsReduction() {
        let (kernel, out) = played(.valveCompressor, [("drive", 14), ("threshold", -20), ("time", 5), ("midSide", 1),
                                                      ("link", 0.4), ("mix", 0.9), ("makeup", 3)])
        let unit = ValveCompressor(sampleRate: rate, settings: .init(drive: 14, threshold: -20, time: 5, midSide: true,
                                                                     link: held(0.4), mix: held(0.9), makeup: 3))
        XCTAssertEqual(out, direct { unit.process(left: $0, right: $1, frames: $2) })
        XCTAssertLessThan(unit.reduction, -3, "the unit holds the tone")
        XCTAssertEqual(kernel.gainReduction, unit.reduction)
        XCTAssertEqual(EffectKernel.parameters(for: .valveCompressor).first { $0.identifier == "time" }?.choices,
                       ["Fast", "Smooth", "Medium", "Slow", "Auto", "Auto Long"])
        waits(.valveCompressor, samples: ValveCompressor.latencySamples, tail: ValveCompressor.tailSeconds)
    }

    /// The console channel reports the wait of its stage's oversampling, in every circuit.
    func testTheConsoleChannelHandsItsControlsToTheUnitAndReportsItsWait() {
        let (_, out) = played(.consoleChannel, [("circuit", 2), ("drive", 15), ("even", 0.3), ("odd", 0.2), ("crosstalk", -45),
                                                ("lowCut", 90), ("low", 4), ("mid", -3), ("midFrequency", 2_500), ("high", 5),
                                                ("output", -4)])
        let unit = ConsoleChannel(sampleRate: rate, settings: .init(circuit: 2, drive: 15, even: held(0.3), odd: held(0.2),
                                                                    crosstalk: -45, lowCut: 90, low: 4, mid: -3,
                                                                    midFrequency: 2_500, high: 5, output: -4))
        let expected = direct { unit.process(left: $0, right: $1, frames: $2) }
        XCTAssertEqual(out, expected)
        XCTAssertGreaterThan(expected.reduce(0) { $0 + $1 * $1 }, 1, "the channel plays")
        XCTAssertEqual(EffectKernel.parameters(for: .consoleChannel).first { $0.identifier == "circuit" }?.choices,
                       ["Clean", "Transformer", "Valve", "Class A"])
        waits(.consoleChannel, samples: ConsoleChannel.latencySamples, tail: ConsoleChannel.tailSeconds)
    }
}
