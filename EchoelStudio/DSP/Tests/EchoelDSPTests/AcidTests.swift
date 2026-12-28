import XCTest
@testable import EchoelDSP

final class AcidTests: XCTestCase {
    private func patch(_ engine: SynthEngine = .acid) -> SynthPatch {
        var p = SynthPatch(waveform: .saw, cutoff: 310, resonance: 0.63, filterEnvelopeAmount: 2,
                           filterEnvelope: .init(attack: 0.002, decay: 0.08, sustain: 0, release: 0.03),
                           ampEnvelope: .init(attack: 0.003, decay: 0.06, sustain: 0.6, release: 0.03), level: 0.32)
        p.engine = engine
        p.filterModel = .ladder
        p.accent = 0.7
        p.slide = 0.065
        return p
    }

    private func render(_ synth: inout PolySynth, _ frames: Int, block: Int = 256) -> [Float] {
        var result = [Float](repeating: 0, count: frames)
        for start in stride(from: 0, to: frames, by: block) {
            let end = min(start + block, frames)
            result[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
        }
        return result
    }

    func testAcidTiePreservesEnvelopesAndAnUnfinishedGlide() {
        func tail(_ engine: SynthEngine, tie: Bool, gliding: Bool, slide: Float = 0.065) -> [Float] {
            var p = patch(engine)
            p.slide = slide
            var synth = PolySynth(patch: p)
            synth.noteOn(pitch: gliding ? 36 : 43, velocity: 83)
            _ = render(&synth, 6_000)
            if gliding {
                synth.noteOn(pitch: 43, velocity: 83)
                _ = render(&synth, 700)
            }
            if tie { synth.noteOn(pitch: 43, velocity: 83) }
            return render(&synth, 4_800)
        }
        for glide in [true, false] {
            XCTAssertEqual(tail(.acid, tie: true, gliding: glide), tail(.acid, tie: false, gliding: glide))
        }
        for mode: SynthEngine in [.classic, .acid] {
            let slide: Float = mode == .acid ? 0 : 0.065
            XCTAssertNotEqual(tail(mode, tie: true, gliding: false, slide: slide),
                              tail(mode, tie: false, gliding: false, slide: slide))
        }
    }

    func testTheAccentBuildsAndDecaysAtTheSameSpeedAcrossRates() {
        for rate: Float in [44_100, 48_000, 96_000] {
            var sweep = AcidSweep(sampleRate: rate)
            sweep.strike(depth: .nan)
            XCTAssertEqual(sweep.next(), 0)
            sweep.strike(depth: 0.55)
            var peak: Float = 0
            var frame = 0
            for i in 0..<Int(rate / 10) {
                let x = sweep.next()
                if x > peak { peak = x; frame = i }
            }
            XCTAssertEqual(Float(frame) / rate, 0.0122, accuracy: 0.0005)
            XCTAssertEqual(peak, 0.464, accuracy: 0.01)
            let tail = sweep.next()
            XCTAssertLessThan(tail, peak / 2)
            for _ in 0..<1_000 { sweep.strike(depth: 1) }
            for _ in 0..<Int(rate / 50) { XCTAssertTrue((0...1).contains(sweep.next())) }
            XCTAssertGreaterThan(sweep.next(), peak)
            for _ in 0..<Int(rate * 2.2) { _ = sweep.next() }
            XCTAssertEqual(sweep.next(), 0)
        }
    }

    func testVelocityThresholdReopensFilterAfterDecayWithoutReattacking() {
        func brightness(_ velocity: UInt8, accent: Float) -> Float {
            var p = patch()
            p.accent = accent
            p.filterEnvelopeAmount = 0
            var synth = PolySynth(patch: p)
            synth.noteOn(pitch: 36, velocity: 80)
            _ = render(&synth, 9_600)
            synth.noteOn(pitch: 36, velocity: velocity)
            let samples = render(&synth, 1_600).dropFirst(320)
            var delta: Float = 0, power: Float = 0, last = samples.first ?? 0
            for x in samples {
                delta += (x - last) * (x - last)
                power += x * x
                last = x
            }
            return delta / max(power, 1e-12)
        }
        XCTAssertEqual(brightness(99, accent: 1), brightness(99, accent: 0))
        XCTAssertGreaterThan(brightness(100, accent: 1), 2 * brightness(100, accent: 0))
    }

    func testOwnerTransferPedalPanicAndNoStaleSweep() {
        func play(_ owner: UInt64) -> [Float] {
            let p = patch()
            var synth = PolySynth(patch: p)
            synth.noteOn(pitch: 45, velocity: 120, owner: 1)
            _ = render(&synth, 720)
            synth.noteOn(pitch: 45, velocity: 90, owner: 2)
            synth.applyNoteExpression(.brightness(.max), pitch: 45, owner: owner)
            synth.applyNoteExpression(.pressure(.max), pitch: 45, owner: owner)
            synth.applyNoteExpression(.pitchBend(.max), pitch: 45, owner: owner)
            let line = render(&synth, 2_400)
            synth.controller(64, 127)
            synth.noteOff(pitch: 45)
            XCTAssertEqual(synth.activeVoiceCount, 1)
            synth.controller(123, 0)
            _ = render(&synth, 4_800)
            XCTAssertEqual(synth.activeVoiceCount, 0)
            synth.noteOn(pitch: 45, velocity: 121)
            _ = render(&synth, 512)
            synth.controller(120, 0)
            XCTAssertTrue(render(&synth, 512).allSatisfy { $0 == 0 })
            var reference = PolySynth(patch: p)
            synth.noteOn(pitch: 45, velocity: 80)
            reference.noteOn(pitch: 45, velocity: 80)
            XCTAssertEqual(render(&synth, 2_400), render(&reference, 2_400))
            return line
        }
        let plain = play(0)
        XCTAssertEqual(plain, play(1))
        XCTAssertNotEqual(plain, play(2))
    }

    func testCutoffDriveAndResonanceSweepsStayFiniteAndIndependentOfBlockSize() {
        func line(_ rate: Float, block: Int, drive: Float) -> [Float] {
            var p = patch()
            p.character = drive
            var synth = PolySynth(patch: p, sampleRate: rate)
            var audio: [Float] = []
            for n in 0..<16 {
                p.cutoff = n.isMultiple(of: 2) ? 20 : 18_000
                p.resonance = n.isMultiple(of: 3) ? 0 : 0.95
                p.waveform = n < 8 ? .saw : .square
                synth.setPatch(p)
                synth.noteOn(pitch: UInt8(36 + n % 3), velocity: n.isMultiple(of: 2) ? 127 : 80)
                audio += render(&synth, Int(rate / 10), block: block)
                XCTAssertEqual(synth.activeVoiceCount, 1)
            }
            synth.allNotesOff()
            audio += render(&synth, Int(rate / 10), block: block)
            XCTAssertEqual(synth.activeVoiceCount, 0)
            return audio
        }
        for rate: Float in [44_100, 48_000, 96_000] {
            let played = line(rate, block: 127, drive: 1)
            XCTAssertTrue(played.allSatisfy { $0.isFinite && abs($0) < 1 })
            XCTAssertTrue(played.contains { abs($0) > 0.02 })
            XCTAssertTrue(played == line(rate, block: 512, drive: 1))
            XCTAssertTrue(played != line(rate, block: 127, drive: 0))
        }
    }
}
