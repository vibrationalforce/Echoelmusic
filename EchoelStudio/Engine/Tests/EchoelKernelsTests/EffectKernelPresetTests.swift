import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// The factory presets of Echoel's effects: which effects offer them, that each has a value for
/// every address inside its range, and that a kernel set to one sounds as its processor does.
final class EffectKernelPresetTests: XCTestCase {
    private let rate = 48_000.0

    func testSquishOffersTheDesktopProgramsAndNoOtherEffectAnyYet() {
        XCTAssertEqual(EffectKernelPreset.factory(for: .squish).map(\.name), Squish.presets.map(\.name))
        let others = StandardEffect.allCases.filter { $0 != .squish && !EffectKernelPreset.factory(for: $0).isEmpty }
        XCTAssertEqual(others, [])
    }

    /// The program table names every one of Squish's parameters, so no address falls back to its
    /// default by a missing name.
    func testTheProgramsNameEveryParameter() {
        let identifiers = Set(EffectKernel.parameters(for: .squish).map(\.identifier))
        XCTAssertEqual(Set(EffectKernelPreset.values(of: Squish.Settings()).keys), identifiers)
    }

    func testEveryValueIsInsideItsRangeAndInitIsTheDefaults() {
        let rows = EffectKernel.parameters(for: .squish)
        let presets = EffectKernelPreset.factory(for: .squish)
        XCTAssertEqual(presets.first?.values, rows.map(\.defaultValue), "Init is the kernel's defaults")
        for preset in presets {
            XCTAssertEqual(preset.values.count, rows.count, preset.name)
            for (row, value) in zip(rows, preset.values) {
                XCTAssertTrue(row.range.contains(value), "\(preset.name): \(row.identifier) \(value)")
            }
        }
    }

    /// A kernel set to a preset plays the program: the same drum loop through the kernel and
    /// through Squish with the program's settings comes out the same, within the Float precision of
    /// the kernel's values.
    func testAKernelSetToAPresetSoundsAsTheProgram() {
        let frames = 24_000
        let input = (0..<frames).map { (n: Int) -> Float in
            let t = Double(n % 12_000) / rate
            return Float(Foundation.exp(-t * 18) * Foundation.sin(2 * Double.pi * 55 * t) * 0.8 + (n % 12_000 < 24 ? 0.5 : 0))
        }
        let presets = EffectKernelPreset.factory(for: .squish)
        let worst = sideBySide(presets.count) { index -> Float in
            let preset = presets[index]
            let kernel = EffectKernel(effect: .squish, sampleRate: 48_000)
            for (address, value) in preset.values.enumerated() { kernel.setParameter(address, value) }
            let squish = Squish(sampleRate: 48_000, settings: Squish.presets[index].settings)
            var a = input, b = input, c = input, d = input
            a.withUnsafeMutableBufferPointer { l in
                b.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    var start = 0
                    while start < frames {
                        let n = Swift.min(256, frames - start)
                        kernel.process(left: lp + start, right: rp + start, frames: n)
                        start += n
                    }
                }
            }
            c.withUnsafeMutableBufferPointer { l in
                d.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    squish.process(left: lp, right: rp, frames: frames)
                }
            }
            return zip(a, c).reduce(Float(0)) { Swift.max($0, Swift.abs($1.0 - $1.1)) }
        }
        for (preset, apart) in zip(presets, worst) {
            XCTAssertLessThan(apart, 1e-3, "\(preset.name) plays as its program")
        }
    }
}
