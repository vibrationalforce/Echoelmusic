import Foundation
import XCTest
@testable import EchoelDSP

final class AcousticMorphTests: XCTestCase {
    private func patch(_ x: Float, _ y: Float) -> SynthPatch {
        var p = SynthPatch(cutoff: 17_000, resonance: 0, filterEnvelopeAmount: 0,
                           ampEnvelope: .init(attack: 0.001, decay: 0.5, sustain: 1, release: 0.2), level: 0.22)
        p.engine = .acousticMorph
        p.morphX = x
        p.morphY = y
        return p
    }

    private func render(_ p: SynthPatch, velocity: UInt8 = 110, rate: Float = 48_000, frames: Int = 24_000,
                        block: Int = 256, change: SynthPatch? = nil, pitch: UInt8 = 57) -> [Float] {
        var synth = PolySynth(patch: p, voiceCount: 1, sampleRate: rate)
        synth.noteOn(pitch: pitch, velocity: velocity)
        var buffer = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            if let change, start == 2_013 { synth.setPatch(change) }
            let end = min(start + block, start < 2_013 ? min(frames, 2_013) : frames)
            buffer[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
            start = end
        }
        return buffer
    }

    private func energy(_ a: ArraySlice<Float>) -> Float {
        a.reduce(0) { $0 + $1 * $1 }
    }

    private func magnitude(_ a: ArraySlice<Float>, hz: Double) -> Double {
        var real = 0.0, imag = 0.0
        for (i, sample) in a.enumerated() {
            let rad = 2 * Double.pi * hz * Double(i) / 48_000
            real += Double(sample) * cos(rad)
            imag += Double(sample) * sin(rad)
        }
        return hypot(real, imag) / Double(a.count)
    }

    func testMaterialSpectraAndDecay() {
        let nylon = render(patch(0, 0))
        let steel = render(patch(0, 1))
        let wood = render(patch(1, 0))
        let metal = render(patch(1, 1))
        for a in [nylon, steel, wood, metal] {
            XCTAssertTrue(a.allSatisfy(\.isFinite))
            XCTAssertGreaterThan(magnitude(a[...], hz: 220), 8 * magnitude(a[...], hz: 233.08))
        }
        XCTAssertGreaterThan(magnitude(steel.prefix(6_000), hz: 440), 1.3 * magnitude(nylon.prefix(6_000), hz: 440))
        XCTAssertGreaterThan(magnitude(wood.prefix(6_000), hz: 878), 5 * magnitude(metal.prefix(6_000), hz: 878))
        XCTAssertGreaterThan(magnitude(metal.prefix(6_000), hz: 606), 5 * magnitude(wood.prefix(6_000), hz: 606))
        XCTAssertGreaterThan(energy(metal.suffix(4_800)), 10 * energy(wood.suffix(4_800)))
        XCTAssertGreaterThan(energy(steel.suffix(4_800)), energy(nylon.suffix(4_800)))
    }

    func testVelocityChangesTheSpectrumAfterLevelMatching() {
        for x: Float in [0, 1] {
            func upper(_ velocity: UInt8) -> Double {
                let a = render(patch(x, 1), velocity: velocity, frames: 6_000)[...]
                return magnitude(a, hz: x == 0 ? 880 : 606) / magnitude(a, hz: 220)
            }
            XCTAssertGreaterThan(upper(120), 1.5 * upper(50))
        }
    }

    func testBothAxesAreContinuousOnAHeldNoteAndIndependentOfBufferSize() {
        let initial = patch(0, 0)
        let plain = render(initial)
        for end in [patch(0, 1), patch(1, 0), patch(1, 1)] {
            let moved = render(initial, block: 63, change: end)
            XCTAssertEqual(moved, render(initial, block: 4_096, change: end))
            XCTAssertEqual(moved.prefix(2_013), plain.prefix(2_013))
            XCTAssertLessThan(abs(moved[2_013] - plain[2_013]), 0.001)
            XCTAssertGreaterThan(zip(moved, plain).map { abs($0 - $1) }.max() ?? 0, 0.01)
        }
    }

    func testHighPitchesAndMissingOrInvalidCoordinates() throws {
        for rate: Float in [44_100, 48_000, 96_000] {
            let a = render(patch(.nan, .infinity), rate: rate, frames: 3_000, pitch: 127)
            XCTAssertTrue(a.allSatisfy { $0.isFinite && abs($0) < 1 })
            XCTAssertEqual(a, render(patch(0.5, 0.5), rate: rate, frames: 3_000, pitch: 127))
        }
        var old = SynthPatch()
        old.engine = .pluck
        let saved = try JSONEncoder().encode(old)
        XCTAssertEqual(try JSONDecoder().decode(SynthPatch.self, from: saved), old)
        let high = render(patch(1, 1), frames: 4_800, pitch: 117)
        let folded = 48_000 - 7_040 * 5.404
        XCTAssertLessThan(magnitude(high[512...], hz: folded), magnitude(high[512...], hz: 7_040) * 0.02)
    }
}

extension AcousticMorphTests {
    func testRegisterDependentLossAndSplitModeOptIn() {
        let nylon = AcousticDetail(pitch: 64, steel: false)
        let steel = AcousticDetail(pitch: 64, steel: true)
        XCTAssertEqual(nylon.b, 0.000043, accuracy: 1e-9)
        XCTAssertGreaterThan(nylon.loss(partial: 8, step: 0.055, rate: 48_000),
                             steel.loss(partial: 8, step: 0.055, rate: 48_000))
        for x: Float in [0, 1] {
            var p = patch(x, 0.75)
            let base = render(p)
            p.acousticDetail = 0
            XCTAssertEqual(base, render(p))
            p.acousticDetail = .nan
            XCTAssertEqual(base, render(p))
            p.acousticDetail = 1
            let rich = render(p, block: 47)
            XCTAssertNotEqual(base, rich)
            XCTAssertEqual(rich, render(p, block: 1024))
            XCTAssertTrue(rich.allSatisfy { $0.isFinite && abs($0) < 1 })
            XCTAssertGreaterThan(magnitude(rich[...], hz: 220), 8 * magnitude(rich[...], hz: 233.08))
            let ramp = render(patch(x, 0.75), change: p)
            XCTAssertEqual(ramp.prefix(2013), base.prefix(2013))
            XCTAssertLessThan(abs(ramp[2013] - base[2013]), 0.001)
            XCTAssertNotEqual(ramp, base)
        }
    }
}
