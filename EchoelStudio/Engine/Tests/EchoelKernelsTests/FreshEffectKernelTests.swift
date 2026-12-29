import EchoelCore
import XCTest
@testable import EchoelKernels

/// An effect plays its set values from the first sample on. An export makes every insert anew, so
/// whatever a new kernel still glides to from its defaults is wrong at the start of the file —
/// where a song's first kick is.
final class FreshEffectKernelTests: XCTestCase {
    /// Made with a song's values, or given them before its first block, a kernel sounds from the
    /// first sample like one that has held them for a while and was then reset.
    func testAFreshEffectPlaysItsSetValuesFromTheFirstSample() {
        for effect in StandardEffect.allCases {
            var numbers = Numbers(state: 0x9E37_79B9_7F4A_7C15)
            for round in 1...2 {
                let values = EffectKernel.parameters(for: effect).map { numbers.value(for: $0) }
                let settled = EffectKernel(effect: effect, sampleRate: 48_000, values: values)
                settled.follow(tempo: 120)
                _ = render(settled, input: Array(repeating: 0, count: 4_800))
                settled.reset()
                let expected = render(settled, input: Self.program)

                let made = EffectKernel(effect: effect, sampleRate: 48_000, values: values)
                made.follow(tempo: 120)
                XCTAssertNil(difference(render(made, input: Self.program), expected),
                             "\(effect), round \(round), made with its values")

                let given = EffectKernel(effect: effect, sampleRate: 48_000)
                for (address, value) in values.enumerated() { given.setParameter(address, value) }
                given.follow(tempo: 120)
                XCTAssertNil(difference(render(given, input: Self.program), expected),
                             "\(effect), round \(round), given its values before its first block")
            }
        }
    }

    /// What it means for a mix: the first kick of an export stays under the ceiling the song sets.
    func testALimitersCeilingHoldsFromTheFirstSampleOfAnExport() throws {
        for effect in [StandardEffect.limiter, .deepmaster, .deepmasterLive] {
            let rows = EffectKernel.parameters(for: effect)
            var values = rows.map(\.defaultValue)
            let ceiling = try XCTUnwrap(rows.first { $0.identifier == "ceiling" }, "\(effect)")
            let push = try XCTUnwrap(rows.first { ["push", "gain"].contains($0.identifier) }, "\(effect)")
            values[ceiling.address] = -3
            values[push.address] = 12
            let kernel = EffectKernel(effect: effect, sampleRate: 48_000, values: values)
            let loudest = render(kernel, input: Self.program).map(abs).max() ?? 0
            XCTAssertGreaterThan(loudest, 0.5, "\(effect) plays")
            XCTAssertLessThanOrEqual(20 * log10(loudest), -3 + 1e-4, "\(effect)'s loudest sample in dB")
        }
    }

    /// Only the first block starts over: a value set while the effect plays leaves the echo and the
    /// room that are still sounding alone.
    func testAValueSetWhileItPlaysCutsNoTail() throws {
        for effect in [StandardEffect.delay, .reverb] {
            let rows = EffectKernel.parameters(for: effect)
            let mix = try XCTUnwrap(rows.first { $0.identifier == "mix" }, "\(effect)")
            let damping = try XCTUnwrap(rows.first { $0.identifier == "damping" }, "\(effect)")
            var values = rows.map(\.defaultValue)
            values[mix.address] = 1
            if let time = rows.first(where: { $0.identifier == "time" }) { values[time.address] = 0.1 }
            let kernel = EffectKernel(effect: effect, sampleRate: 48_000, values: values)
            _ = render(kernel, input: Self.program)
            kernel.setParameter(damping.address, damping.defaultValue * 0.9)
            let tail = render(kernel, input: Array(repeating: 0, count: 4_800)).map(abs).max() ?? 0
            XCTAssertGreaterThan(tail, 0.05, "\(effect)'s tail goes on")
        }
    }

    // MARK: - Helpers

    /// A tenth of a second that begins with a kick on its first sample, with two tones and noise.
    private static let program: [Float] = {
        var seed: UInt32 = 12_345
        return (0..<4_800).map { n in
            let t = Float(n) / 48_000
            seed = seed &* 1_103_515_245 &+ 12_345
            let noise = Float((seed >> 9) & 0xffff) / 32_768 - 1
            return 0.7 * exp(-t * 22) * cos(2 * .pi * 52 * t) + 0.2 * sin(2 * .pi * 220 * t)
                + 0.1 * sin(2 * .pi * 3_150 * t) + 0.05 * noise
        }
    }()

    /// `input` through the kernel in blocks of 256, the right side a little quieter than the left;
    /// the left side, then the right one.
    private func render(_ kernel: EffectKernel, input: [Float]) -> [Float] {
        var left = input, right = input.map { $0 * 0.8 }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let a = l.baseAddress, let b = r.baseAddress else { return }
                for start in stride(from: 0, to: input.count, by: 256) {
                    kernel.process(left: a + start, right: b + start, frames: Swift.min(256, input.count - start))
                }
            }
        }
        return left + right
    }

    /// Where two renderings first differ and by how much at most; nil when they are the same.
    private func difference(_ a: [Float], _ b: [Float]) -> String? {
        guard let first = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else { return nil }
        let most = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        return "from sample \(first % (a.count / 2)), up to \(most)"
    }

    /// The same numbers in every run.
    private struct Numbers {
        var state: UInt64

        mutating func value(for parameter: EffectParameter) -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let range = parameter.range
            let value = range.lowerBound + Float(Double(state >> 11) / Double(1 << 53)) * (range.upperBound - range.lowerBound)
            return parameter.unit == .choice || parameter.unit == .boolean ? value.rounded() : value
        }
    }
}
