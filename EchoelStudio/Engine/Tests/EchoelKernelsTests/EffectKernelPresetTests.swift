import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

/// The factory presets of Echoel's effects: which effects offer them, that each has a value for
/// every address inside its range, and that a kernel set to one sounds as its processor does.
final class EffectKernelPresetTests: XCTestCase {
    private let rate = 48_000.0

    func testSquishAndDeepmasterPreserveTheirDesktopPresetNumbers() {
        XCTAssertEqual(EffectKernelPreset.factory(for: .squish).map(\.name), Squish.presets.map(\.name))
        XCTAssertEqual(EffectKernelPreset.factory(for: .deepmaster).map(\.name), Deepmaster.presets.map(\.name))
    }

    /// The program table names every one of Squish's parameters, so no address falls back to its
    /// default by a missing name.
    func testTheProgramsNameEveryParameter() {
        let identifiers = Set(EffectKernel.parameters(for: .squish).map(\.identifier))
        XCTAssertEqual(Set(EffectKernelPreset.values(of: Squish.Settings()).keys), identifiers)
    }

    /// Deepmaster's table has a value for every address, from the kernel's mapping read backwards:
    /// a kernel given a value at every address applies settings whose table is those values again.
    /// Seven rounds, each switch on or off by one bit of its address and each number at a place of
    /// its own, so two addresses swapped or a number in the wrong unit comes back different.
    func testDeepmastersTableIsTheKernelsMappingBackwards() throws {
        let rows = EffectKernel.parameters(for: .deepmaster)
        XCTAssertEqual(EffectKernelPreset.values(of: Deepmaster.Settings()).count, rows.count)
        for round in 0..<7 {
            let sent = rows.map { row -> Float in
                let span = row.range.upperBound - row.range.lowerBound
                switch row.unit {
                case .boolean: return Float((row.address >> round) & 1)
                case .choice: return Float((row.address + round) % (Int(span) + 1))
                default:
                    let place = Float((row.address * 37 + round * 13) % 101) / 100
                    return row.range.lowerBound + span * (0.1 + 0.8 * place)
                }
            }
            let kernel = EffectKernel(effect: .deepmaster, sampleRate: rate)
            for (address, value) in sent.enumerated() { kernel.setParameter(address, value) }
            var left = [Float](repeating: 0, count: 64), right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    kernel.process(left: lp, right: rp, frames: 64)
                }
            }
            let back = EffectKernelPreset.values(of: try XCTUnwrap(kernel.deepmaster).settings)
            XCTAssertEqual(back.count, rows.count)
            for (row, (value, read)) in zip(rows, zip(sent, back)) {
                XCTAssertEqual(read, value, accuracy: 1e-5 * Swift.max(1, Swift.abs(value)),
                               "round \(round): \(row.identifier)")
            }
        }
    }

    func testDisabledLinkedCalibrationRemainsEditableAndDoesNotRaiseGain() throws {
        for effect in [StandardEffect.deepmaster, .deepmasterLive] {
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            let fields: [String: Float] = ["linkedMode": 0, "linkedTarget": -8.125,
                                           "linkedReference": -24, "linkedGain": 2, "linkedResponse": 0.75]
            for (name, value) in fields {
                let address = try XCTUnwrap(kernel.parameters.first { $0.identifier == name }?.address)
                kernel.setParameter(address, value)
            }
            var left = [Float](repeating: 0.01, count: 64), right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let leftStart = l.baseAddress, let rightStart = r.baseAddress else {
                        return XCTFail("Missing stereo test buffer")
                    }
                    kernel.process(left: leftStart, right: rightStart, frames: l.count)
                }
            }
            let master = try XCTUnwrap(kernel.deepmaster)
            let saved = try XCTUnwrap(master.settings.linkedLoudness)
            XCTAssertFalse(saved.isEnabled)
            XCTAssertEqual(saved.target, -8.125)
            XCTAssertEqual(saved.reference, -24)
            XCTAssertEqual(saved.referenceGain, 2)
            XCTAssertEqual(saved.response, 0.75)
            XCTAssertEqual(master.linkedGainDB, 0)
        }
    }

    func testEveryValueIsInsideItsRangeAndTheFirstIsTheDefaults() {
        for effect in [StandardEffect.squish, .deepmaster] {
            let rows = EffectKernel.parameters(for: effect)
            let presets = EffectKernelPreset.factory(for: effect)
            XCTAssertEqual(presets.first?.values, rows.map(\.defaultValue),
                           "\(effect): the first is the kernel's defaults")
            for preset in presets {
                XCTAssertEqual(preset.values.count, rows.count, preset.name)
                for (row, value) in zip(rows, preset.values) {
                    XCTAssertTrue(row.range.contains(value), "\(preset.name): \(row.identifier) \(value)")
                }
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

    /// A kernel set to a Deepmaster preset plays the preset: the same stereo program through the
    /// kernel and through Deepmaster with the preset's settings comes out the same, within the
    /// Float precision of the kernel's values.
    func testAKernelSetToADeepmasterPresetSoundsAsThePreset() {
        let frames = 12_000
        let program = (0..<frames).map { (n: Int) -> (Float, Float) in
            let t = Double(n) / rate, kick = Double(n % 6_000) / rate
            let hit = Foundation.exp(-kick * 22) * Foundation.sin(2 * Double.pi * 52 * kick) * 0.8
            return (Float(hit + 0.3 * Foundation.sin(2 * Double.pi * 220 * t)),
                    Float(0.9 * hit + 0.25 * Foundation.sin(2 * Double.pi * 3_300 * t)))
        }
        let presets = EffectKernelPreset.factory(for: .deepmaster)
        let worst = sideBySide(presets.count) { index -> Float in
            let kernel = EffectKernel(effect: .deepmaster, sampleRate: 48_000)
            for (address, value) in presets[index].values.enumerated() { kernel.setParameter(address, value) }
            let master = Deepmaster(sampleRate: 48_000, settings: Deepmaster.presets[index].settings)
            var a = program.map(\.0), b = program.map(\.1), c = a, d = b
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
                    master.process(left: lp, right: rp, frames: frames)
                }
            }
            let left = zip(a, c).reduce(Float(0)) { Swift.max($0, Swift.abs($1.0 - $1.1)) }
            return zip(b, d).reduce(left) { Swift.max($0, Swift.abs($1.0 - $1.1)) }
        }
        for (preset, apart) in zip(presets, worst) {
            XCTAssertLessThan(apart, 1e-3, "\(preset.name) plays as the preset")
        }
    }
}
