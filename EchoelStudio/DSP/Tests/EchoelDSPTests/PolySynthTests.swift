import Foundation
import XCTest
@testable import EchoelDSP

final class PolySynthTests: XCTestCase {
    private let rate: Float = 48_000

    private func render(_ synth: inout PolySynth, seconds: Float) -> [Float] {
        var buffer = [Float](repeating: 0, count: Int(seconds * rate))
        // Render in device-sized blocks, the way the engine will.
        var start = 0
        while start < buffer.count {
            let end = Swift.min(start + 256, buffer.count)
            buffer[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
            start = end
        }
        return buffer
    }

    private func render(_ synth: inout PolySynth, frames: Int) -> [Float] {
        var buffer = [Float](repeating: 0, count: frames)
        var start = 0
        while start < buffer.count {
            let end = Swift.min(start + 256, buffer.count)
            buffer[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
            start = end
        }
        return buffer
    }

    private func peak(_ samples: [Float]) -> Float { samples.reduce(0) { Swift.max($0, Swift.abs($1)) } }

    func testOnsetSoftnessRoundsTheStrikeAndLeavesTheSustainAndSlideAlone() {
        for sampleRate: Float in [44_100, 48_000, 96_000] {
            var patch = SynthPatch(waveform: .saw, cutoff: 12_000, resonance: 0.1, filterEnvelopeAmount: 0,
                                   ampEnvelope: .init(attack: 0.001, decay: 0.1, sustain: 1, release: 0.1))
            patch.slide = 0.12
            var dry = PolySynth(patch: patch, sampleRate: sampleRate)
            patch.onsetSoftness = 1
            var soft = PolySynth(patch: patch, sampleRate: sampleRate)
            dry.noteOn(pitch: 36, velocity: 110)
            soft.noteOn(pitch: 36, velocity: 110)
            let length = Int(sampleRate * 0.04)
            let a = render(&dry, frames: length)
            let b = render(&soft, frames: length)
            let attack = 1..<Int(sampleRate * 0.008)
            func differenceEnergy(_ samples: [Float]) -> Float {
                attack.reduce(0) { sum, i in
                    let delta = samples[i] - samples[i - 1]
                    return sum + delta * delta
                }
            }
            XCTAssertGreaterThan(differenceEnergy(a), 0)
            XCTAssertLessThan(differenceEnergy(b), differenceEnergy(a) * 0.8)
            XCTAssertEqual(Array(a.suffix(length / 2)), Array(b.suffix(length / 2)))
            dry.noteOn(pitch: 43, velocity: 110)
            soft.noteOn(pitch: 43, velocity: 110)
            XCTAssertEqual(render(&dry, frames: length), render(&soft, frames: length))
        }
    }

    func testANoteSoundsAndItsReleaseEndsInSilence() {
        var synth = PolySynth(sampleRate: rate)
        XCTAssertEqual(peak(render(&synth, seconds: 0.05)), 0)
        synth.noteOn(pitch: 60, velocity: 100)
        XCTAssertGreaterThan(peak(render(&synth, seconds: 0.2)), 0.01)
        synth.noteOff(pitch: 60)
        _ = render(&synth, seconds: 1)
        XCTAssertEqual(synth.activeVoiceCount, 0)
        XCTAssertEqual(peak(render(&synth, seconds: 0.05)), 0)
    }

    func testALevelOrCutoffChangeGlidesInsteadOfJumping() {
        var patch = SynthPatch(waveform: .sine, cutoff: 12_000, filterEnvelopeAmount: 0,
                               ampEnvelope: .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.2), level: 1)
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.noteOn(pitch: 69, velocity: 127)
        let before = peak(Array(render(&synth, seconds: 0.1).suffix(480)))
        patch.level = 0
        synth.setPatch(patch)
        let firstMillisecond = peak(render(&synth, seconds: 0.001))
        XCTAssertGreaterThan(firstMillisecond, before * 0.5, "the level glides down, it does not cut")
        let later = peak(Array(render(&synth, seconds: 0.06).suffix(480)))
        XCTAssertLessThan(later, before * 0.01, "and arrives within a few time constants")
    }

    /// A note struck hard and then again softly while it still sounds moves to the softer
    /// level without a step: the largest sample-to-sample change at the re-strike stays near the
    /// sine's own (audit 2026-10-23).
    func testAReStruckNoteGlidesToItsNewVelocityInsteadOfClicking() {
        let patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0,
                               ampEnvelope: .init(attack: 0.003, decay: 0.2, sustain: 0.9, release: 0.2), level: 0.35)
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.noteOn(pitch: 45, velocity: 120)
        // 110 Hz: 33¼ periods, so the re-strike lands near the top of the waveform, where a
        // jump in gain is largest.
        let periodFrames: Double = 48_000 / 110
        let before = render(&synth, frames: Int((33.25 * periodFrames).rounded()))
        synth.noteOff(pitch: 45)
        synth.noteOn(pitch: 45, velocity: 70)
        let after = render(&synth, frames: 480)
        func largestStep(_ samples: [Float]) -> Float {
            var largest: Float = 0
            for index in 1..<samples.count { largest = Swift.max(largest, Swift.abs(samples[index] - samples[index - 1])) }
            return largest
        }
        let steady = largestStep(Array(before.suffix(480)))
        XCTAssertGreaterThan(steady, 0.001, "the note sounds")
        let joined: [Float] = [before[before.count - 1]] + after
        XCTAssertLessThan(largestStep(joined), steady * 1.5, "the softer strike glides, it does not step")
        let settled: Float = peak(Array(render(&synth, seconds: 0.1).suffix(480)))
        let hard: Float = peak(Array(before.suffix(480)))
        XCTAssertLessThan(settled, hard * 0.5, "and arrives at the softer level")
    }

    func testANoteEndsWhileItsPatchIsAutomated() {
        var patch = SynthPatch(waveform: .saw, cutoff: 2_000,
                               ampEnvelope: .init(attack: 0.003, decay: 0.1, sustain: 0.7, release: 0.1))
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.noteOn(pitch: 60, velocity: 100)
        var buffer = [Float](repeating: 0, count: 32)
        // A cutoff sweep, applied every 32 frames as the engine does.
        for step in 0..<Int(0.3 * rate / 32) {
            if step == Int(0.15 * rate / 32) { synth.noteOff(pitch: 60) }
            patch.cutoff = 2_000 + Float(step % 100) * 20
            synth.setPatch(patch)
            buffer.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        }
        XCTAssertEqual(synth.activeVoiceCount, 0, "the release finished although the patch moved every block")
    }

    func testAChordUsesOneVoicePerNoteAndTheSamePitchRetriggersItsOwn() {
        var synth = PolySynth(sampleRate: rate)
        for pitch: UInt8 in [60, 64, 67] { synth.noteOn(pitch: pitch, velocity: 90) }
        XCTAssertEqual(synth.activeVoiceCount, 3)
        synth.noteOn(pitch: 64, velocity: 90)
        XCTAssertEqual(synth.activeVoiceCount, 3)
    }

    func testStealingTakesAReleasedVoiceFirstThenTheOldest() {
        var synth = PolySynth(voiceCount: 4, sampleRate: rate)
        for pitch: UInt8 in [60, 62, 64, 65] { synth.noteOn(pitch: pitch, velocity: 90) }
        synth.noteOff(pitch: 64)                      // released but still ringing
        synth.noteOn(pitch: 67, velocity: 90)
        XCTAssertEqual(Set(synth.voices.map(\.pitch)), [60, 62, 65, 67])

        synth.noteOn(pitch: 69, velocity: 90)         // all held: the oldest (60) goes
        XCTAssertEqual(Set(synth.voices.map(\.pitch)), [62, 65, 67, 69])
        XCTAssertEqual(synth.activeVoiceCount, 4)
    }

    func testThePitchIsInTune() {
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.1)
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.noteOn(pitch: 69, velocity: 127)
        let samples = render(&synth, seconds: 1)
        var crossings = 0
        for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 { crossings += 1 }
        XCTAssertTrue((439...441).contains(crossings), "\(crossings)")
    }

    private func crossings(_ samples: [Float]) -> Int {
        var count = 0
        for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 { count += 1 }
        return count
    }

    private func sineSynth() -> PolySynth {
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.05)
        return PolySynth(patch: patch, sampleRate: rate)
    }

    /// The song's tuning places a note: A at concert pitch 442 Hz is 1200·log2(442/440) ≈ 7.85
    /// cents above every equal-tempered class, and A is then 442 Hz. A note already sounding keeps
    /// the pitch it started at; the next note takes the new tuning.
    func testTheTemperamentPlacesTheNextNoteAndASoundingNoteKeepsItsPitch() throws {
        var synth = sineSynth()
        let shift = Float(1200 * Foundation.log2(442.0 / 440.0))
        synth.setTemperament(Temperament(cents: SIMD16<Float>(repeating: shift)))
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.05)
        let tuned = cycleFrequencies(render(&synth, seconds: 0.5))
        let mean = tuned.reduce(0, +) / Float(tuned.count)
        XCTAssertEqual(mean, 442, accuracy: 0.3)
        synth.setTemperament(.standard)
        let kept = cycleFrequencies(render(&synth, seconds: 0.5))
        XCTAssertEqual(kept.reduce(0, +) / Float(kept.count), 442, accuracy: 0.3, "the sounding note is not retuned")
        synth.allNotesOff()
        _ = render(&synth, seconds: 0.3)
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.05)
        let standard = cycleFrequencies(render(&synth, seconds: 0.5))
        XCTAssertEqual(standard.reduce(0, +) / Float(standard.count), 440, accuracy: 0.3)
    }

    /// One class moved, the others not: a quarter-comma-like E 14 cents flat sounds there, and C
    /// stays at its equal-tempered 261.63 Hz.
    func testTheTemperamentMovesOnlyThePitchClassItNames() throws {
        var lanes = SIMD16<Float>.zero
        lanes[4] = -13.7
        let temperament = Temperament(cents: lanes)
        XCTAssertEqual(temperament.frequency(of: 64), 329.628 * Float(Foundation.pow(2, -13.7 / 1200)), accuracy: 0.01)
        XCTAssertEqual(temperament.frequency(of: 60), 261.626, accuracy: 0.01)
        XCTAssertEqual(temperament.frequency(of: 76), 2 * temperament.frequency(of: 64), accuracy: 0.01)
        var synth = sineSynth()
        synth.setTemperament(temperament)
        synth.noteOn(pitch: 64, velocity: 127)
        _ = render(&synth, seconds: 0.05)
        let cycles = cycleFrequencies(render(&synth, seconds: 0.5))
        XCTAssertEqual(cycles.reduce(0, +) / Float(cycles.count), temperament.frequency(of: 64), accuracy: 0.3)
    }

    func testNativePressureAndBrightnessCannotAlterAReleasedOrReusedVoice() {
        let patch = SynthPatch(waveform: .saw, cutoff: 600, filterEnvelopeAmount: 0,
                               ampEnvelope: .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.01))
        var reference = PolySynth(patch: patch, voiceCount: 1, sampleRate: rate)
        var played = PolySynth(patch: patch, voiceCount: 1, sampleRate: rate)
        reference.noteOn(pitch: 60, velocity: 80, owner: 11)
        played.noteOn(pitch: 60, velocity: 80, owner: 11)
        reference.applyNoteExpression(.pressure(.max), pitch: 60, owner: 11)
        played.applyNoteExpression(.pressure(.max), pitch: 60, owner: 11)
        XCTAssertEqual(render(&reference, frames: 512), render(&played, frames: 512))
        reference.sustain(true)
        played.sustain(true)
        reference.noteOff(pitch: 60)
        played.noteOff(pitch: 60)
        played.applyNoteExpression(.pressure(0), pitch: 60, owner: 11)
        played.applyNoteExpression(.brightness(0), pitch: 60, owner: 11)
        XCTAssertEqual(render(&reference, frames: 1_024), render(&played, frames: 1_024),
                       "pedalling keeps the release's timbre; the physical key is up")
        reference.sustain(false)
        played.sustain(false)
        _ = render(&reference, seconds: 0.5)
        _ = render(&played, seconds: 0.5)
        reference.noteOn(pitch: 60, velocity: 80, owner: 22)
        played.noteOn(pitch: 60, velocity: 80, owner: 22)
        played.applyNoteExpression(.pressure(.max), pitch: 60, owner: 11)
        played.applyNoteExpression(.brightness(.max), pitch: 60, owner: 11)
        XCTAssertEqual(render(&reference, frames: 2_048), render(&played, frames: 2_048))
        var fresh = PolySynth(patch: patch, voiceCount: 1, sampleRate: rate)
        fresh.noteOn(pitch: 60, velocity: 80, owner: 22)
        _ = render(&fresh, frames: 2_048)
        XCTAssertEqual(render(&fresh, frames: 2_048), render(&played, frames: 2_048),
                       "the new owner starts at the original patch level and cutoff")
    }

    func testNativePerNoteBendDetachesAndCannotFollowAReassignedVoice() {
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.05)
        var synth = PolySynth(patch: patch, voiceCount: 1, sampleRate: rate)
        func frequency() -> Float {
            _ = render(&synth, seconds: 0.1)
            let cycles = cycleFrequencies(render(&synth, seconds: 0.12))
            return cycles.reduce(0, +) / Float(cycles.count)
        }
        synth.noteOn(pitch: 69, velocity: 127, owner: 11)
        synth.bendNote(pitch: 69, owner: 11, value: 0)
        XCTAssertEqual(frequency(), 391.995, accuracy: 0.2)
        synth.bendNote(pitch: 69, owner: 11, value: .max, detach: true)
        synth.bendNote(pitch: 69, owner: 11, value: .max)
        XCTAssertEqual(frequency(), 391.995, accuracy: 0.2, "detach freezes the last bend")
        synth.noteOn(pitch: 69, velocity: 127, owner: 22)
        synth.bendNote(pitch: 69, owner: 11, value: 0)
        XCTAssertEqual(frequency(), 440, accuracy: 0.2, "a restrike starts centered under the new owner")
        synth.bendNote(pitch: 69, owner: 22, value: .max)
        synth.noteOn(pitch: 81, velocity: 127)
        synth.bendNote(pitch: 81, owner: 22, value: 0)
        XCTAssertEqual(frequency(), 880, accuracy: 0.2, "a stolen legacy voice has no native owner")
    }

    func testTheWheelBendsTwoSemitonesEachWayAndRestsInTune() {
        var synth = sineSynth()
        synth.noteOn(pitch: 69, velocity: 127)
        synth.pitchBend(16_383)
        _ = render(&synth, seconds: 0.01)
        let up = crossings(render(&synth, seconds: 1))
        XCTAssertTrue((492...496).contains(up), "A4 two semitones up is 493.9 Hz, got \(up)")
        synth.pitchBend(0)
        _ = render(&synth, seconds: 0.01)
        let down = crossings(render(&synth, seconds: 1))
        XCTAssertTrue((391...393).contains(down), "two semitones down is 392 Hz, got \(down)")
        synth.pitchBend(8_192)
        _ = render(&synth, seconds: 0.01)
        XCTAssertTrue((439...441).contains(crossings(render(&synth, seconds: 1))))
    }

    /// The bend glides to the wheel over a few milliseconds instead of stepping: the first cycle
    /// after the wheel moves is on its way from 440 to 494 Hz, the last ones of the 100 ms block
    /// are there. The glide used to stretch over whatever buffer came next, so its length was the
    /// host's buffer size (audit 2026-10-23); `testTheWheelsSoundTheSameAtEveryBufferSize` pins that.
    func testTheBendGlidesInsteadOfStepping() throws {
        var synth = sineSynth()
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.05)
        synth.pitchBend(16_383)
        var block = [Float](repeating: 0, count: 4_800)
        block.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        let cycles = cycleFrequencies(block)
        let first = try XCTUnwrap(cycles.first)
        XCTAssertTrue((441...490).contains(first), "the first cycle is on its way, not at 494 Hz: \(first)")
        XCTAssertTrue(cycles.suffix(10).allSatisfy { (493...495).contains($0) }, "and it arrives: \(Array(cycles.suffix(10)))")
    }

    /// The first note after a rest starts its vibrato from the beginning, however long the silent
    /// synth went on rendering: the engine stops at the end of a chunk, so that length is the
    /// buffer size, and a phase carried through the rest made playback and export differ
    /// (review 2026-10-23).
    func testTheFirstNoteAfterARestSoundsTheSameHoweverLongTheRestWasRendered() {
        func take(renderingTheRestFor frames: Int) -> [Float] {
            var synth = sineSynth()
            synth.modulation(127)
            synth.noteOn(pitch: 69, velocity: 127)
            _ = render(&synth, frames: 4_800)
            synth.noteOff(pitch: 69)
            _ = render(&synth, frames: 9_600)    // the 50 ms release is long over
            XCTAssertEqual(synth.activeVoiceCount, 0)
            _ = render(&synth, frames: frames)
            synth.noteOn(pitch: 72, velocity: 127)
            return render(&synth, frames: 4_800)
        }
        XCTAssertEqual(take(renderingTheRestFor: 0), take(renderingTheRestFor: 4_095))
    }

    /// A wheel let go comes back exactly in tune — not 0.025 cents sharp, where a Float glide stops
    /// moving short of its rest (review 2026-10-23).
    func testABendLetGoReturnsExactlyToPitch() {
        func meanFrequency(_ samples: [Float]) -> Double {
            var rising: [Double] = []
            for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 {
                rising.append(Double(i - 1) + Double(-samples[i - 1] / (samples[i] - samples[i - 1])))
            }
            guard let first = rising.first, let last = rising.last, last > first else { return 0 }
            return Double(rising.count - 1) * Double(rate) / (last - first)
        }
        var still = sineSynth(), bent = sineSynth()
        still.noteOn(pitch: 69, velocity: 127)
        bent.noteOn(pitch: 69, velocity: 127)
        bent.pitchBend(16_383)
        _ = render(&bent, seconds: 0.1)
        bent.pitchBend(8_192)
        _ = render(&still, seconds: 1)
        _ = render(&bent, seconds: 1)    // 200 time constants of the 5 ms glide
        let reference = meanFrequency(render(&still, seconds: 1))
        XCTAssertEqual(reference, 440, accuracy: 0.01)
        XCTAssertEqual(meanFrequency(render(&bent, seconds: 1)), reference, accuracy: 1e-4,
                       "a stalled glide sits 0.006 Hz sharp")
    }

    /// However the song is cut into render calls, a bend and the modulation wheel sound the same,
    /// sample for sample: the engine cuts a call wherever any track has an event, a beat or an
    /// automation step, so this is what makes playback at any buffer size and the export agree.
    func testTheWheelsSoundTheSameAtEveryBufferSize() {
        typealias Move = (sample: Int, apply: (inout PolySynth) -> Void)
        let moves: [Move] = [(0, { $0.noteOn(pitch: 60, velocity: 100) }), (333, { $0.pitchBend(16_383) }),
                             (5_000, { $0.modulation(127) }), (30_000, { $0.pitchBend(4_000) }),
                             (50_000, { $0.modulation(0) })]
        let frames = 72_000
        var outputs: [[Float]] = []
        for block in [64, 256, 1_000, 4_096] {
            var synth = sineSynth()
            var out = [Float](repeating: 0, count: frames)
            var at = 0, next = 0
            while at < frames {
                while next < moves.count, moves[next].sample == at {
                    moves[next].apply(&synth)
                    next += 1
                }
                var end = Swift.min(at + block, frames)
                if next < moves.count { end = Swift.min(end, moves[next].sample) }
                out[at..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
                at = end
            }
            outputs.append(out)
        }
        XCTAssertGreaterThan(outputs[0].map { Swift.abs($0) }.max() ?? 0, 0.05, "the note sounds (level 0.25, trim −4.2 dB)")
        for (index, other) in outputs.enumerated().dropFirst() {
            let differs = other.indices.first { other[$0] != outputs[0][$0] }
            XCTAssertNil(differs, "buffer size \([64, 256, 1_000, 4_096][index]) differs from 64 at sample \(differs ?? -1)")
        }
    }

    func testTheSustainPedalHoldsReleasedKeysUntilItComesUp() {
        var synth = sineSynth()
        synth.sustain(true)
        synth.noteOn(pitch: 60, velocity: 100)
        _ = render(&synth, seconds: 0.05)
        synth.noteOff(pitch: 60)
        XCTAssertGreaterThan(peak(Array(render(&synth, seconds: 0.5).suffix(480))), 0.01, "the pedal holds it")
        synth.sustain(false)
        _ = render(&synth, seconds: 0.5)
        XCTAssertEqual(synth.activeVoiceCount, 0, "pedal up releases it")
    }

    func testAKeyStillDownWhenThePedalComesUpKeepsSounding() {
        var synth = sineSynth()
        synth.sustain(true)
        synth.noteOn(pitch: 60, velocity: 100)
        synth.sustain(false)
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 1)
        synth.noteOff(pitch: 60)
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 0)
    }

    func testAllNotesOffLiftsThePedalAndCentresTheWheel() {
        var synth = sineSynth()
        synth.sustain(true)
        synth.pitchBend(16_383)
        synth.noteOn(pitch: 69, velocity: 127)
        synth.noteOff(pitch: 69)
        synth.allNotesOff()
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 0)
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.01)
        XCTAssertTrue((439...441).contains(crossings(render(&synth, seconds: 1))))
    }

    /// The frequency of every whole cycle, from one rising zero crossing to the next.
    private func cycleFrequencies(_ samples: [Float]) -> [Float] {
        var rising: [Float] = []
        for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 {
            rising.append(Float(i - 1) + -samples[i - 1] / (samples[i] - samples[i - 1]))
        }
        return zip(rising, rising.dropFirst()).map { rate / ($1 - $0) }
    }

    /// Derived, not observed: 440 Hz × 2^(±0.5/12) is 427.5 … 452.9 Hz, and a model of this
    /// algorithm (the vibrato moved per sample) measures exactly that.
    func testTheModulationWheelSwingsThePitchFiftyCentsEachWayAndRestsInTune() throws {
        var synth = sineSynth()
        synth.noteOn(pitch: 69, velocity: 127)
        synth.modulation(127)
        _ = render(&synth, seconds: 0.5)
        let swung = cycleFrequencies(render(&synth, seconds: 2))
        let low = try XCTUnwrap(swung.min()), high = try XCTUnwrap(swung.max())
        XCTAssertTrue((426...429).contains(low), "50 cents down is 427.5 Hz, got \(low)")
        XCTAssertTrue((451...454.5).contains(high), "50 cents up is 452.9 Hz, got \(high)")
        synth.modulation(0)
        _ = render(&synth, seconds: 0.5)
        let rested = cycleFrequencies(render(&synth, seconds: 1))
        XCTAssertTrue(rested.allSatisfy { (439.5...440.5).contains($0) }, "the wheel down, the note is in tune again")
    }

    /// The patch's own vibrato (W12) swings the pitch as far as the wheel at the same depth, with
    /// the wheel at rest — the value a route moves with the pulse — and back at zero the note is in
    /// tune again.
    func testThePatchVibratoSwingsThePitchAsFarAsTheWheelAndRestsInTune() throws {
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.05)
        patch.vibrato = 1
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.5)
        let swung = cycleFrequencies(render(&synth, seconds: 2))
        let low = try XCTUnwrap(swung.min()), high = try XCTUnwrap(swung.max())
        XCTAssertTrue((426...429).contains(low), "50 cents down is 427.5 Hz, got \(low)")
        XCTAssertTrue((451...454.5).contains(high), "50 cents up is 452.9 Hz, got \(high)")
        patch.vibrato = 0
        synth.setPatch(patch)
        _ = render(&synth, seconds: 0.5)
        let rested = cycleFrequencies(render(&synth, seconds: 1))
        XCTAssertTrue(rested.allSatisfy { (439.5...440.5).contains($0) }, "the patch's vibrato at zero, in tune again")
    }

    /// The engine does not render a silent synth, so wheels moved between two notes arrive with
    /// no buffer in between. The next note starts where they are — in tune from its first cycle,
    /// not scooping down from the old bend under a fading vibrato (audit 2026-10-23).
    func testAWheelMovedWhileSilentIsWhereTheNextNoteStarts() {
        var synth = sineSynth()
        synth.noteOn(pitch: 69, velocity: 127)
        synth.pitchBend(16_383)
        synth.modulation(127)
        _ = render(&synth, seconds: 0.2)
        synth.noteOff(pitch: 69)
        _ = render(&synth, seconds: 0.5)
        XCTAssertEqual(synth.activeVoiceCount, 0)
        synth.pitchBend(8_192)
        synth.modulation(0)
        synth.noteOn(pitch: 69, velocity: 127)
        var block = [Float](repeating: 0, count: 4_096)
        block.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        let cycles = cycleFrequencies(block)
        XCTAssertGreaterThan(cycles.count, 30)
        XCTAssertTrue(cycles.allSatisfy { (439...441).contains($0) }, "in tune from the first cycle: \(Array(cycles.prefix(4)))")
    }

    func testAWheelAtRestAndAControllerTheSynthDoesNotReadChangeNothing() {
        var plain = sineSynth(), touched = sineSynth()
        touched.modulation(0)
        touched.controller(7, 20)
        touched.controller(74, 127)
        plain.noteOn(pitch: 64, velocity: 100)
        touched.noteOn(pitch: 64, velocity: 100)
        XCTAssertEqual(render(&plain, seconds: 0.2), render(&touched, seconds: 0.2))
    }

    func testTheControllersAGeneralMIDISynthReads() {
        var synth = sineSynth()
        synth.controller(64, 127)
        synth.noteOn(pitch: 60, velocity: 100)
        synth.noteOff(pitch: 60)
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 1, "controller 64 is the pedal")
        synth.controller(121, 0)
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 0, "121 resets the controllers: the pedal comes up")

        synth.noteOn(pitch: 62, velocity: 100)
        synth.controller(123, 0)
        _ = render(&synth, seconds: 0.3)
        XCTAssertEqual(synth.activeVoiceCount, 0, "123 releases every note")

        synth.noteOn(pitch: 64, velocity: 100)
        _ = render(&synth, seconds: 0.05)
        synth.controller(120, 0)
        XCTAssertEqual(synth.activeVoiceCount, 0, "120 silences at once")

        synth.controller(1, 127)
        synth.pitchBend(16_383)
        synth.controller(121, 0)
        synth.noteOn(pitch: 69, velocity: 127)
        _ = render(&synth, seconds: 0.5)
        let after = cycleFrequencies(render(&synth, seconds: 1))
        XCTAssertTrue(after.allSatisfy { (439.5...440.5).contains($0) }, "121 also centres the wheel and lowers the modulation")
    }

    func testAFullHardChordAtMaximumResonanceNeverRunsAway() {
        var synth = PolySynth(patch: SynthPatch(resonance: 0.95), sampleRate: rate)
        for pitch in stride(from: UInt8(24), through: 120, by: 6) { synth.noteOn(pitch: pitch, velocity: 127) }
        let samples = render(&synth, seconds: 0.5)
        XCTAssertTrue(samples.allSatisfy(\.isFinite))
        // A resonant peak may ring loud (Q 20 on 16 voices); it must not grow without bound.
        XCTAssertLessThan(peak(samples), 100)
    }

    func testVelocityZeroIsANoteOffAndNonsenseIsIgnored() {
        var synth = PolySynth(sampleRate: rate)
        synth.noteOn(pitch: 60, velocity: 100)
        synth.noteOn(pitch: 60, velocity: 0)
        XCTAssertFalse(synth.voices.contains { $0.isHeld })
        synth.noteOn(pitch: 200, velocity: 100)
        synth.noteOff(pitch: 33)
        XCTAssertFalse(synth.voices.contains { $0.isHeld })
    }

    func testAllNotesOffReleasesAndResetSilencesAtOnce() {
        var synth = PolySynth(sampleRate: rate)
        for pitch: UInt8 in [48, 52, 55] { synth.noteOn(pitch: pitch, velocity: 100) }
        _ = render(&synth, seconds: 0.05)
        synth.allNotesOff()
        XCTAssertFalse(synth.voices.contains { $0.isHeld })
        XCTAssertGreaterThan(synth.activeVoiceCount, 0)    // still ringing out
        synth.reset()
        XCTAssertEqual(synth.activeVoiceCount, 0)
    }

    func testAfterResetAndResetControllersTheNextNoteSoundsAsOnAFreshSynth() {
        var used = PolySynth(sampleRate: rate)
        used.noteOn(pitch: 60, velocity: 100)
        used.pitchBend(16_383)
        used.modulation(127)
        used.sustain(true)
        _ = render(&used, seconds: 0.25)
        used.noteOff(pitch: 60)
        used.reset()
        used.resetControllers()

        var fresh = PolySynth(sampleRate: rate)
        used.noteOn(pitch: 64, velocity: 100)
        fresh.noteOn(pitch: 64, velocity: 100)
        let usedHeld = render(&used, seconds: 0.1)
        let freshHeld = render(&fresh, seconds: 0.1)
        used.noteOff(pitch: 64)
        fresh.noteOff(pitch: 64)
        let heard: [Float] = usedHeld + render(&used, seconds: 0.5)
        let expected: [Float] = freshHeld + render(&fresh, seconds: 0.5)
        XCTAssertNil(heard.indices.first { heard[$0] != expected[$0] },
                     "first differing sample: the note is bent, vibrating or held by the pedal")
        XCTAssertGreaterThan(peak(expected), 0.01, "the reference plays")
        XCTAssertEqual(used.activeVoiceCount, 0, "the pedal is up, so the key-up released the note")
    }

    func testAPatchChangeReachesSoundingVoices() {
        var synth = PolySynth(sampleRate: rate)
        synth.noteOn(pitch: 60, velocity: 100)
        var patch = synth.patch
        patch.level = 0
        synth.setPatch(patch)
        // The level glides (5 ms), so the sounding voice falls silent within a few time
        // constants instead of at the next sample.
        _ = render(&synth, seconds: 0.1)
        XCTAssertLessThan(peak(render(&synth, seconds: 0.02)), 1e-6)
    }

    /// A turned Character — a knob, automation, a body route — reaches a sounding voice as a glide,
    /// as the cutoff and the level do. It drives the FM index, the morph's position and the sub's
    /// level straight into the waveform, so a step in the value was a step in the sound: an FM tone
    /// moving from index 2.2 to 5 jumped further in one sample than the brighter tone ever moves
    /// (click hunt, 2026-11-01). Measured on FM with the filter open: around the change no sample
    /// moves further than the steady tone after it does.
    func testACharacterChangeGlidesInsteadOfJumping() {
        // The sub with a sine on top is smooth too: its step is the sub's level.
        for engine in [SynthEngine.fm, .sub] {
            var patch = SynthPatch(waveform: .sine, cutoff: 18_000, resonance: 0, filterEnvelopeAmount: 0)
            patch.engine = engine
            patch.character = 0.36
            var synth = PolySynth(patch: patch, sampleRate: rate)
            synth.noteOn(pitch: 57, velocity: 100)
            // Mid-waveform: at 24,000 samples both FM phases stand at zero and the index moves nothing.
            var heard = render(&synth, frames: 24_037)
            patch.character = engine == .sub ? 1 : 0.84
            synth.setPatch(patch)
            heard += render(&synth, frames: 24_000)
            func steepest(_ range: Range<Int>) -> Float {
                range.map { Swift.abs(heard[$0] - heard[$0 - 1]) }.max() ?? 0
            }
            let steady = steepest(26_000..<48_000)
            let around = steepest(24_030..<24_400)
            XCTAssertLessThanOrEqual(around, steady * 1.05, "\(engine): the change moves no faster than the tone")
        }
    }

    /// A bend that comes with the strike is where the note starts, not where it slides to.
    func testANoteStartsOnTheBendThatComesWithItsStrike() {
        func first(bend: Float, key: UInt8) -> [Float] {
            var synth = sineSynth()
            synth.noteOn(pitch: key, velocity: 100, owner: 7)
            if bend != 0 { synth.applyNoteExpression(.bend(semitones: bend), pitch: key, owner: 7) }
            return render(&synth, frames: 960)
        }
        let crossings = { (samples: [Float]) in zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count }
        let bent = first(bend: 12, key: 60), played = first(bend: 0, key: 72)
        XCTAssertGreaterThan(played.map(abs).max() ?? 0, 0.001)
        XCTAssertEqual(crossings(bent), crossings(played))
        XCTAssertNotEqual(crossings(bent), crossings(first(bend: 0, key: 60)))
    }
}
