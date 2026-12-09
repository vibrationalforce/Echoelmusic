import EchoelCore
import EchoelDSP
@testable import EchoelKernels
import XCTest

/// The click hunt through the standard effects (AUD, 2026-11-01): each one plays a held tone, and
/// each of its number parameters is thrown from one end of its range to the other at once — as an
/// automation step, a MIDI knob or a route moves it — while the tone plays through.
final class EffectClickHuntTests: XCTestCase {
    private let rate = 48_000.0

    /// A tone with some harmonics, as an instrument plays into an insert: 220 Hz at 0.3, a third
    /// of that at 660 Hz.
    private func tone(_ count: Int) -> [Float] {
        (0..<count).map { (i: Int) -> Float in
            let t = Double(i) / 48_000
            let fundamental: Double = sin(2 * Double.pi * 220 * t)
            let third: Double = sin(2 * Double.pi * 660 * t)
            return Float(0.3 * fundamental + 0.1 * third)
        }
    }

    /// `frames` of the tone through `kernel` in 256-frame blocks, `change` applied before block
    /// `at`.
    private func play(_ kernel: EffectKernel, frames: Int, changeAt at: Int, _ change: () -> Void) -> (left: [Float], right: [Float]) {
        play(kernel, frames: frames) { block in
            if block == at { change() }
        }
    }

    /// `frames` of the tone through `kernel` in 256-frame blocks, `before` called with each
    /// block's number before that block.
    private func play(_ kernel: EffectKernel, frames: Int, before: (Int) -> Void) -> (left: [Float], right: [Float]) {
        let input = tone(frames)
        var left = input, right = input
        var start = 0, block = 0
        while start < frames {
            let n = Swift.min(256, frames - start)
            before(block)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    kernel.process(left: lp + start, right: rp + start, frames: n)
                }
            }
            start += n
            block += 1
        }
        return (left, right)
    }

    /// The effects whose parameters are thrown both ways inside one short render (`bothWays`).
    /// The mastering chain is about eight times the work of the next most expensive effect for a
    /// second of sound in a debug build, and it has 85 number parameters: thrown as the others
    /// are, in two renders of a second each, its sweep was nine tenths of this test's time (289 of
    /// 319 seconds on the Linux machine, 2026-12-04), and the macOS job, some four times slower,
    /// ran into its limit with it.
    private static let thrownBothWaysInOneRender: Set<StandardEffect> = [.deepmaster]
    /// The blocks before which `bothWays` throws: up after 85 ms of the tone, down a tenth of a
    /// second later.
    private static let upBlock = 16, downBlock = 35

    /// How far a render goes past the last sample read: far enough that the detector sees the
    /// samples a step leaves after it (`ClickDetector.guardBand`, and one more to tell a step from
    /// a kink). Its neighbourhood of the last samples read is cut short there, which can only make
    /// it hear more: a shorter neighbourhood is quieter, so it masks less and its floor is lower.
    private static var pastTheRead: Int { ClickDetector().guardBand + 2 }

    /// One parameter thrown from the low end of its range to the high end and back inside one
    /// render, each throw read from the second half of the block before it to a tenth of a second
    /// after. The render ends just past the last sample read (`pastTheRead`).
    private func bothWays(_ effect: StandardEffect, _ parameter: EffectParameter) -> [String] {
        let low = parameter.range.lowerBound, high = parameter.range.upperBound
        let kernel = EffectKernel(effect: effect, sampleRate: rate)
        kernel.setParameter(parameter.address, low)
        let read = (Self.downBlock - Self.upBlock) * 256
        let out = play(kernel, frames: Self.downBlock * 256 + read + Self.pastTheRead) { block in
            if block == Self.upBlock { kernel.setParameter(parameter.address, high) }
            if block == Self.downBlock { kernel.setParameter(parameter.address, low) }
        }
        let clicks = ClickDetector().clicks(in: out.left)
        var found: [String] = []
        for (block, from, to) in [(Self.upBlock, low, high), (Self.downBlock, high, low)] {
            let window = (block * 256 - 128)..<(block * 256 + read)
            if let first = clicks.first(where: { window.contains($0.index) }) {
                found.append("\(effect.rawValue).\(parameter.identifier) \(from)→\(to): \(first)")
            }
        }
        return found
    }

    /// One parameter thrown from one end of its range to the other in a render of its own, each
    /// way, read from the second half of the block before the throw to 0.2 s after.
    private func eachWay(_ effect: StandardEffect, _ parameter: EffectParameter) -> [String] {
        var found: [String] = []
        for (from, to) in [(parameter.range.lowerBound, parameter.range.upperBound),
                           (parameter.range.upperBound, parameter.range.lowerBound)] {
            let kernel = EffectKernel(effect: effect, sampleRate: rate)
            kernel.setParameter(parameter.address, from)
            // The render ends just past the last sample read (`pastTheRead`).
            let window = (94 * 256 - 128)..<(94 * 256 + 9_600)
            let out = play(kernel, frames: window.upperBound + Self.pastTheRead, changeAt: 94) {
                kernel.setParameter(parameter.address, to)
            }
            let clicks = ClickDetector().clicks(in: Array(out.left)).filter { window.contains($0.index) }
            if let first = clicks.first {
                found.append("\(effect.rawValue).\(parameter.identifier) \(from)→\(to): \(first)")
            }
        }
        return found
    }

    /// Every (effect, parameter, direction) whose throw clicks, as text — empty when none does.
    /// Each parameter's renders have kernels of their own and run side by side (`sideBySide`),
    /// the mastering chain's first, as the longest; what they find is read in the order they
    /// would have run in one after another.
    private func sweep(_ effects: [StandardEffect]) -> [String] {
        var all: [(effect: StandardEffect, parameter: EffectParameter)] = []
        for effect in effects {
            for parameter in EffectKernel.parameters(for: effect) where parameter.unit != .choice && parameter.unit != .boolean {
                all.append((effect, parameter))
            }
        }
        let thrown = all
        // The test case is only read by the renders: the rate, and the tone they play.
        let test = Apart(value: self)
        let longest = thrown.indices.filter { EffectClickHuntTests.thrownBothWaysInOneRender.contains(thrown[$0].effect) }
        return sideBySide(thrown.count, startingWith: longest) { index -> [String] in
            let (effect, parameter) = thrown[index]
            return EffectClickHuntTests.thrownBothWaysInOneRender.contains(effect)
                ? test.value.bothWays(effect, parameter) : test.value.eachWay(effect, parameter)
        }.flatMap { $0 }
    }

    func testThrowingAParameterOfAnEffectDoesNotClick() {
        let found = sweep(StandardEffect.allCases.filter { $0 != .bitcrusher })
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    /// The harmonizer's styles (VOX): each one sung over a held voice, and a style changed while
    /// the voice sounds — a named choice changes at once, so its voices must enter without a click.
    func testEveryHarmonyStyleAndAChangeOfStyleSingWithoutAClick() throws {
        let kernel = EffectKernel(effect: .harmonizer, sampleRate: rate)
        let style = try XCTUnwrap(kernel.parameters.first { $0.identifier == "style" })
        let level = try XCTUnwrap(kernel.parameters.first { $0.identifier == "level" })
        // Each style has a kernel of its own; they run side by side and are read in order.
        let test = Apart(value: self)
        let found = sideBySide(style.choices.count) { index -> [String] in
            let held = EffectKernel(effect: .harmonizer, sampleRate: test.value.rate)
            held.setParameter(level.address, 1)
            held.setParameter(style.address, Float(index))
            let next = (index + 1) % style.choices.count
            let out = test.value.play(held, frames: 48_000, changeAt: 94) { held.setParameter(style.address, Float(next)) }
            let clicks = ClickDetector().clicks(in: out.left).filter { $0.index > 4_800 }
            guard let first = clicks.first else { return [] }
            return ["\(style.choices[index]) → \(style.choices[next]): \(clicks.count) — \(first)"]
        }.flatMap { $0 }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }

    /// Each effect at its defaults plays the tone through without a click of its own. Each has a
    /// kernel of its own and they run side by side, the mastering chain first: its two seconds
    /// are the longest render. What they find is read in the effects' order.
    func testEveryEffectPlaysAToneThroughWithoutAClick() {
        let effects = StandardEffect.allCases.filter { $0 != .bitcrusher }
        let longest = effects.indices.filter { EffectClickHuntTests.thrownBothWaysInOneRender.contains(effects[$0]) }
        let test = Apart(value: self)
        let found = sideBySide(effects.count, startingWith: longest) { index -> [String] in
            let effect = effects[index]
            let kernel = EffectKernel(effect: effect, sampleRate: test.value.rate)
            let out = test.value.play(kernel, frames: 96_000, changeAt: -1) {}
            let clicks = ClickDetector().clicks(in: out.left).filter { $0.index > 4_800 }
            guard let first = clicks.first else { return [] }
            return ["\(effect.rawValue): \(clicks.count) — \(first)"]
        }.flatMap { $0 }
        XCTAssertEqual(found, [], found.joined(separator: "\n"))
    }
}
