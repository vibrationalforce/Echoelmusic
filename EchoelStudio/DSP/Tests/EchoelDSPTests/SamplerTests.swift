import Foundation
import XCTest
@testable import EchoelDSP

final class SamplerTests: XCTestCase {
    private let rate: Float = 48_000

    private func render(_ sampler: inout Sampler, frames: Int) -> [Float] {
        var buffer = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let end = Swift.min(start + 256, frames)
            buffer[start..<end].withUnsafeMutableBufferPointer { sampler.render(into: $0) }
            start = end
        }
        return buffer
    }

    /// A ramp 0, 1, 2 … so the read position can be read straight off the output.
    private func ramp(_ count: Int, root: UInt8 = 60) -> SampleBuffer? {
        SampleBuffer(samples: (0..<count).map { Float($0) / Float(count) }, sampleRate: Double(rate), rootPitch: root)
    }

    private func flat() -> SamplerPatch {
        SamplerPatch(envelope: .init(attack: 0.0001, decay: 0.0001, sustain: 1, release: 0.0001), oneShot: true, level: 1)
    }

    func testSampleFineIsBoundedAndOnlyMovesNewUnslicedNotes() throws {
        let sample = try XCTUnwrap(ramp(48_000))
        for cents: Float in [0, -23.75, 50, 1_000, .nan, .infinity] {
            var patch = flat()
            patch.fineCents = cents
            var sampler = Sampler(patch: patch, sampleRate: rate)
            sampler.setSample(sample)
            sampler.noteOn(pitch: 60, velocity: 127)
            sampler.setPatch(flat())
            let played = render(&sampler, frames: 14_400)
            let bounded = cents.isFinite ? min(50, max(-50, cents)) : 0
            XCTAssertEqual(played[12_000], 0.25 * exp2f(bounded / 1_200), accuracy: 1e-5)
            sampler.reset()
            sampler.setPatch(patch)
            sampler.setSlices(SampleSlices(starts: [0], frameCount: sample.frameCount))
            sampler.noteOn(pitch: 36, velocity: 127)
            let pad = render(&sampler, frames: 14_400)
            XCTAssertEqual(pad[12_000], 0.25, accuracy: 1e-5, "a sliced pad keeps its own tune")
        }
    }

    func testABadSampleIsRefused() {
        XCTAssertNil(SampleBuffer(samples: [], sampleRate: 48_000))
        XCTAssertNil(SampleBuffer(samples: [1], sampleRate: .nan))
        XCTAssertNil(try SampleBuffer(capacity: 0, sampleRate: 48_000) { _ in 0 })
        XCTAssertNil(try SampleBuffer(capacity: 4, sampleRate: 48_000) { _ in 0 }, "nothing written, no sample")
        XCTAssertNil(SampleBuffer(samples: [1], sampleRate: 0))
        let cleaned = SampleBuffer(samples: [.nan, .infinity, 0.5], sampleRate: 48_000)
        XCTAssertEqual(cleaned.map { [$0.frames[0], $0.frames[1], $0.frames[2]] }, [0, 0, 0.5])
    }

    /// Decoding writes straight into the sample's own memory, so a file is held once, not twice.
    func testAFillWritesTheSampleInPlace() throws {
        let buffer = try XCTUnwrap(try SampleBuffer(capacity: 4, sampleRate: 44_100) { frames in
            frames[0] = 0.25
            frames[1] = .nan
            frames[2] = -0.5
            return 3
        })
        XCTAssertEqual(buffer.frameCount, 3, "the frames it wrote, not the room it had")
        XCTAssertEqual(buffer.heldFrames, 4, "three of four keep their block, and the block is counted")
        XCTAssertEqual(buffer.copyFrames(), [0.25, 0, -0.5], "a non-finite frame is silence")
        let inPlace: [Float] = buffer.withFrames { (frames: UnsafeBufferPointer<Float>) -> [Float] in Array(frames) }
        XCTAssertEqual(inPlace, [0.25, 0, -0.5], "read in place, the same frames")
        XCTAssertEqual(buffer.sampleRate, 44_100)
        let clamped = try XCTUnwrap(try SampleBuffer(capacity: 2, sampleRate: 48_000) { _ in 10 })
        XCTAssertEqual(clamped.frameCount, 2, "never more than it holds")
        struct Broken: Error {}
        XCTAssertThrowsError(try SampleBuffer(capacity: 2, sampleRate: 48_000) { _ in throw Broken() }) {
            XCTAssertTrue($0 is Broken)
        }
        // A size no memory can hold is said as such, not as a file without audio.
        XCTAssertThrowsError(try SampleBuffer(capacity: Int.max / 2, sampleRate: 48_000) { _ in 1 }) {
            XCTAssertTrue($0 is SampleBuffer.OutOfMemory)
        }
    }

    /// A file whose header promises far more frames than it holds gives the unwritten room back:
    /// the buffer holds what it wrote, and says so.
    func testAShortFillKeepsOnlyTheMemoryItWrote() throws {
        let capacity = 1_000_000
        let buffer = try XCTUnwrap(try SampleBuffer(capacity: capacity, sampleRate: 48_000) { (frames: UnsafeMutableBufferPointer<Float>) -> Int in
            for index in 0..<1_000 { frames[index] = Float(index) / 1_000 }
            return 1_000
        })
        XCTAssertEqual(buffer.frameCount, 1_000)
        XCTAssertGreaterThanOrEqual(buffer.heldFrames, 1_000)
        XCTAssertLessThan(buffer.heldFrames, capacity / 100, "the count gives the room back with the block")
        let kept: [Float] = buffer.copyFrames()
        XCTAssertEqual(kept.first, 0)
        XCTAssertEqual(kept.last, 0.999)
        #if canImport(Darwin)
        XCTAssertEqual(buffer.heldFrames, malloc_size(buffer.frames) / MemoryLayout<Float>.stride,
                       "the count is the block the allocator keeps")
        #else
        XCTAssertEqual(buffer.heldFrames, 1_000)
        #endif
        #if canImport(Darwin)
        let held = malloc_size(buffer.frames)
        XCTAssertGreaterThanOrEqual(held, 1_000 * MemoryLayout<Float>.size)
        XCTAssertLessThan(held, capacity * MemoryLayout<Float>.size / 100, "the unwritten room is given back")
        #endif
    }

    /// A file one frame short keeps its block, and counts it: moving almost all of it into a new
    /// block would cost more at its peak than it gives back.
    func testAFillShortByAFrameKeepsItsBlockAndCountsIt() throws {
        let capacity = 1_600
        let buffer = try XCTUnwrap(try SampleBuffer(capacity: capacity, sampleRate: 48_000) { (frames: UnsafeMutableBufferPointer<Float>) -> Int in
            for index in 0..<(capacity - 1) { frames[index] = Float(index) / Float(capacity) }
            return capacity - 1
        })
        XCTAssertEqual(buffer.frameCount, capacity - 1, "it plays what it wrote")
        XCTAssertEqual(buffer.heldFrames, capacity, "and holds, and is counted for, its whole block")
        let kept: [Float] = buffer.copyFrames()
        XCTAssertEqual(kept.count, capacity - 1)
        XCTAssertEqual(kept.first, 0)
        XCTAssertEqual(kept.last, Float(capacity - 2) / Float(capacity))
    }

    /// A file just under half as long as its header promised: Darwin's `realloc` rounds both sizes
    /// and keeps a block that would shrink by less than half of its rounded size, so the block can
    /// stay whole here — and the count says what the allocator keeps, never the half it was asked
    /// for (seventh night review, 2026-10-23). No second block is made for it: a copy put up to half
    /// the room above a song's memory budget (eighth night review).
    func testAFillJustUnderHalfCountsTheBlockTheAllocatorKeeps() throws {
        let capacity = 1_000_000
        let written = capacity / 2 - 100
        let buffer = try XCTUnwrap(try SampleBuffer(capacity: capacity, sampleRate: 48_000) { (frames: UnsafeMutableBufferPointer<Float>) -> Int in
            for index in 0..<written { frames[index] = 0.25 }
            return written
        })
        XCTAssertEqual(buffer.frameCount, written, "it plays what it wrote")
        let kept: [Float] = buffer.copyFrames()
        XCTAssertEqual(kept.count, written)
        XCTAssertEqual(kept.last, 0.25, "the frames survive the shrink")
        #if canImport(Darwin)
        XCTAssertEqual(buffer.heldFrames, Swift.min(capacity, malloc_size(buffer.frames) / MemoryLayout<Float>.stride),
                       "the count is the block the allocator keeps, whole or shrunk")
        #else
        XCTAssertEqual(buffer.heldFrames, written)
        #endif
    }

    /// A file a quarter as long as its header promised gives the rest back: the block the
    /// allocator holds is smaller than the one it was given, and the buffer counts what it plays.
    func testAFillOfAQuarterGivesTheRestBack() throws {
        let capacity = 1_000_000
        let buffer = try XCTUnwrap(try SampleBuffer(capacity: capacity, sampleRate: 48_000) { (frames: UnsafeMutableBufferPointer<Float>) -> Int in
            for index in 0..<(capacity / 4) { frames[index] = 0.5 }
            return capacity / 4
        })
        XCTAssertEqual(buffer.frameCount, capacity / 4)
        XCTAssertGreaterThanOrEqual(buffer.heldFrames, capacity / 4)
        XCTAssertLessThan(buffer.heldFrames, capacity / 2, "the count gives the room back with the block")
        XCTAssertEqual(buffer.copyFrames().last, 0.5, "the frames survive the shrink")
        #if canImport(Darwin)
        XCTAssertLessThan(malloc_size(buffer.frames), capacity * MemoryLayout<Float>.size, "the room went back")
        XCTAssertEqual(buffer.heldFrames, malloc_size(buffer.frames) / MemoryLayout<Float>.stride,
                       "the count is the block the allocator keeps")
        #else
        XCTAssertEqual(buffer.heldFrames, capacity / 4)
        #endif
    }

    func testWithoutASampleNothingSounds() {
        var sampler = Sampler(sampleRate: rate)
        sampler.noteOn(pitch: 60, velocity: 127)
        XCTAssertEqual(sampler.activeVoiceCount, 0)
        XCTAssertTrue(render(&sampler, frames: 256).allSatisfy { $0 == 0 })
    }

    func testTheRootNotePlaysAtOriginalSpeedAndStopsAtTheEnd() throws {
        let buffer = try XCTUnwrap(ramp(1_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        sampler.noteOn(pitch: 60, velocity: 127)
        let out = render(&sampler, frames: 2_000)
        // After the attack, output tracks the ramp sample for sample.
        XCTAssertEqual(out[500], 0.5, accuracy: 0.01)
        XCTAssertEqual(out[1_500], 0, "the voice stops when the sample ends")
        XCTAssertEqual(sampler.activeVoiceCount, 0)
    }

    /// A sample that ends mid-waveform fades out over its last frames instead of falling to 0 in
    /// one sample (audit 2026-10-23).
    func testAVoiceThatReachesTheSampleEndFadesInsteadOfClicking() throws {
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 1_000), sampleRate: Double(rate))))
        sampler.noteOn(pitch: 60, velocity: 127)
        let out = render(&sampler, frames: 2_000)
        XCTAssertEqual(out[900], 0.5, accuracy: 0.01, "full level before the end")
        let tail = Array(out[900...])
        let steepest: Float = zip(tail.dropFirst(), tail).map { (pair: (Float, Float)) -> Float in abs(pair.0 - pair.1) }.max() ?? 1
        XCTAssertLessThan(steepest, 0.01, "no step at the end")
        XCTAssertEqual(out[1_500], 0, "and the voice stops")
    }

    func testAnOctaveUpPlaysTwiceAsFast() throws {
        let buffer = try XCTUnwrap(ramp(1_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        sampler.noteOn(pitch: 72, velocity: 127)
        let out = render(&sampler, frames: 1_000)
        XCTAssertEqual(out[250], 0.5, accuracy: 0.01)
        XCTAssertEqual(out[600], 0, "half the sample length is the whole note")
    }

    // MARK: - Slices (the break slicer, EchoelTools A11)

    func testTheSlicesAreBuiltFromRisingStartsInsideTheSample() {
        let slices = SampleSlices(starts: [0, 100, 100, 50, 400, 1_200], frameCount: 1_000)
        XCTAssertEqual(slices.count, 3, "a start not past the one before, or past the end, is dropped")
        XCTAssertEqual([slices.starts[0], slices.starts[1], slices.starts[2]], [0, 100, 400])
        XCTAssertEqual([slices.stops[0], slices.stops[1], slices.stops[2]], [100, 400, 1_000])
        XCTAssertEqual(slices.slice(for: 36), 0)
        XCTAssertEqual(slices.slice(for: 38), 2)
        XCTAssertNil(slices.slice(for: 39))
        XCTAssertNil(slices.slice(for: 35))
        XCTAssertEqual(SampleSlices(starts: Array(0..<40), frameCount: 1_000).count, SampleSlices.capacity)
        XCTAssertEqual(SampleSlices(starts: [0, 1], frameCount: 0).count, 0)
        XCTAssertEqual(SampleSlices(starts: [0, 1, 2], frameCount: 10, firstNote: 126).count, 2, "no note past 127")
        let odd = SampleSlices(starts: [0], frameCount: 10, tunes: [.nan], reversed: [true])
        XCTAssertEqual(odd.tunes[0], 0)
        XCTAssertEqual(odd.reversed[0], 1)
    }

    /// Each pad plays its slice at the sample's own speed from its start to the next one's, and
    /// fades at its end; a note outside the pads plays nothing.
    func testEachPadPlaysItsSliceAndNothingElse() throws {
        let buffer = try XCTUnwrap(ramp(1_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        sampler.setSlices(SampleSlices(starts: [0, 400, 700], frameCount: 1_000))
        sampler.noteOn(pitch: 37, velocity: 127)
        let out = render(&sampler, frames: 1_000)
        XCTAssertEqual(out[100], 0.5, accuracy: 0.01, "slice 2 starts at frame 400 of the ramp")
        XCTAssertEqual(out[350], 0, "and stops before 700")
        let tail = Array(out[200..<320])
        let steepest = zip(tail.dropFirst(), tail).map { Swift.abs($0.0 - $0.1) }.max() ?? 1
        XCTAssertLessThan(steepest, 0.02, "the slice's end fades")
        XCTAssertEqual(sampler.activeVoiceCount, 0)
        sampler.noteOn(pitch: 60, velocity: 127)
        sampler.noteOn(pitch: 39, velocity: 127)
        XCTAssertEqual(sampler.activeVoiceCount, 0, "no pad, no sound")
        sampler.noteOn(pitch: 38, velocity: 127)
        let last = render(&sampler, frames: 400)
        XCTAssertEqual(last[100], 0.8, accuracy: 0.01, "the last slice plays to the sample's end")
        sampler.setSlices(.none)
        sampler.noteOn(pitch: 60, velocity: 127)
        XCTAssertEqual(render(&sampler, frames: 600)[500], 0.5, accuracy: 0.01, "unsliced, the keys play it again")
    }

    func testAPadPlaysItsSliceTunedOrBackwards() throws {
        let buffer = try XCTUnwrap(ramp(1_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        sampler.setSlices(SampleSlices(starts: [0, 400], frameCount: 1_000, tunes: [12, 0], reversed: [false, true]))
        sampler.noteOn(pitch: 36, velocity: 127)
        let up = render(&sampler, frames: 400)
        XCTAssertEqual(up[100], 0.2, accuracy: 0.01, "an octave up reads twice as fast")
        XCTAssertEqual(up[250], 0, "and is done in half the time")
        sampler.noteOn(pitch: 37, velocity: 127)
        let back = render(&sampler, frames: 700)
        XCTAssertEqual(back[100], 0.899, accuracy: 0.01, "backwards from the slice's end")
        XCTAssertEqual(back[500], 0.499, accuracy: 0.01)
        XCTAssertEqual(back[650], 0, "done at the slice's start")
        XCTAssertTrue(back.allSatisfy(\.isFinite))
    }

    /// The song's tuning reaches a keymapped sample: a class raised by a whole octave (the limit)
    /// plays its root note twice as fast, and the default leaves the root as recorded.
    func testTheTemperamentPitchesTheKeymappedSample() throws {
        let buffer = try XCTUnwrap(ramp(1_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        var lanes = SIMD16<Float>.zero
        lanes[0] = 1_200
        sampler.setTemperament(Temperament(cents: lanes))
        sampler.noteOn(pitch: 60, velocity: 127)
        let out = render(&sampler, frames: 1_000)
        XCTAssertEqual(out[250], 0.5, accuracy: 0.01)
        XCTAssertEqual(out[600], 0, "C raised an octave plays the sample in half its length")
        XCTAssertEqual(Temperament.standard.ratio(of: 60, from: 60), 1)
        XCTAssertEqual(Temperament(cents: lanes).ratio(of: 62, from: 60), Foundation.pow(2, 2.0 / 12), accuracy: 1e-9,
                       "a class the temperament leaves alone is equal-tempered")
        // A root key of A sharp plays C at the pitch of D: it is still C the tone system raises.
        XCTAssertEqual(Temperament(cents: lanes).ratio(of: 62, from: 60, placing: 60),
                       Foundation.pow(2, (2.0 + 12) / 12), accuracy: 1e-9)
    }

    func testAGatedNoteReleasesAndAOneShotDoesNot() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 48_000), sampleRate: 48_000))
        var gated = Sampler(patch: SamplerPatch(oneShot: false), sampleRate: rate)
        var shot = Sampler(patch: SamplerPatch(oneShot: true), sampleRate: rate)
        gated.setSample(buffer)
        shot.setSample(buffer)
        gated.noteOn(pitch: 60, velocity: 100)
        shot.noteOn(pitch: 60, velocity: 100)
        _ = render(&gated, frames: 1_000)
        _ = render(&shot, frames: 1_000)
        gated.noteOff(pitch: 60)
        shot.noteOff(pitch: 60)
        _ = render(&gated, frames: 24_000)
        _ = render(&shot, frames: 24_000)
        XCTAssertEqual(gated.activeVoiceCount, 0, "released after 0.15 s")
        XCTAssertEqual(shot.activeVoiceCount, 1, "still playing its one second")
    }

    func testSwappingTheSampleStopsTheVoices() throws {
        var sampler = Sampler(sampleRate: rate)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        sampler.noteOn(pitch: 60, velocity: 127)
        sampler.noteOn(pitch: 64, velocity: 127)
        XCTAssertEqual(sampler.activeVoiceCount, 2)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        XCTAssertEqual(sampler.activeVoiceCount, 0)
    }

    func testVoicesAreStolenOldestFirstAndOutputStaysFinite() throws {
        var sampler = Sampler(voiceCount: 2, sampleRate: rate)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        for pitch: UInt8 in [0, 60, 127] { sampler.noteOn(pitch: pitch, velocity: 127) }
        XCTAssertEqual(sampler.activeVoiceCount, 2)
        XCTAssertTrue(render(&sampler, frames: 4_800).allSatisfy(\.isFinite))
    }

    /// A stolen voice fades out what it played before the new note starts (ultra-audit A9): its
    /// read position jumps, so cutting it stepped the waveform. A constant sample makes any step
    /// visible: held at 0.5, a cut fell to the new note's attack at once. The new note waits
    /// for the fade, so the two never add up to more than one voice.
    func testAStolenVoiceFadesOutInsteadOfCutting() throws {
        var sampler = Sampler(patch: SamplerPatch(envelope: .init(attack: 0.01, decay: 0.0001, sustain: 1, release: 0.0001),
                                                  oneShot: true, level: 1),
                              voiceCount: 1, sampleRate: rate)
        sampler.setSample(try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 48_000), sampleRate: Double(rate))))
        sampler.noteOn(pitch: 60, velocity: 127)
        var out = render(&sampler, frames: 4_800)
        XCTAssertEqual(out[4_799], 0.5, accuracy: 1e-3, "held")
        sampler.noteOn(pitch: 64, velocity: 127)
        out += render(&sampler, frames: 4_800)
        let around = out[4_000...]
        let steepest = zip(around.dropFirst(), around).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(steepest, 0.01, "no step where the voice was stolen")
        XCTAssertLessThanOrEqual(out.max() ?? 0, 0.5 + 1e-3, "the new note waits for the fade")
        XCTAssertEqual(out.last ?? 0, 0.5, accuracy: 1e-3, "the new note sounds")
        XCTAssertEqual(sampler.activeVoiceCount, 1)
    }

    func testAStretchReadsOnlyItsFramesAndDoesNotDependOnTheBlockSplit() throws {
        let ramp = (0..<1_000).map { Float($0) }
        let buffer = try XCTUnwrap(SampleBuffer(samples: ramp, sampleRate: 48_000))
        func read(elapsed: Int64, count: Int) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            out.withUnsafeMutableBufferPointer {
                buffer.add(into: $0, elapsed: elapsed, step: 0.75, offset: 100, length: 300, fade: 0)
            }
            return out
        }
        let whole = read(elapsed: -10, count: 500)
        XCTAssertTrue(whole[..<10].allSatisfy { $0 == 0 }, "nothing before the stretch")
        XCTAssertEqual(whole[10], 100, "starts at the offset")
        XCTAssertEqual(whole[14], 103, accuracy: 1e-4, "steps at the given rate")
        XCTAssertTrue(whole[410...].allSatisfy { $0 == 0 }, "nothing after the stretch's 400 output frames")
        XCTAssertEqual(read(elapsed: -10, count: 137) + read(elapsed: 127, count: 363), whole)
    }

    /// A level moved while a note sounds glides there in about 5 ms instead of stepping, the way
    /// an automation lane moves it; at rest the voices play the level itself.
    func testAMovedLevelGlidesWhileANoteSounds() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 48_000), sampleRate: 48_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        sampler.noteOn(pitch: 60, velocity: 127)
        let held = render(&sampler, frames: 1_000)
        XCTAssertEqual(held[999], 0.5, accuracy: 1e-4, "full level at rest")
        var quiet = flat()
        quiet.level = 0
        sampler.setPatch(quiet)
        let fading = render(&sampler, frames: 4_800)
        let jumps: [Float] = zip(fading.dropFirst(), fading).map { (pair: (Float, Float)) -> Float in abs(pair.0 - pair.1) }
        XCTAssertLessThan(jumps.max() ?? 1, 0.01, "no frame steps")
        XCTAssertLessThan(abs(fading[0] - held[999]), 0.01, "the first frame continues from the held level")
        XCTAssertEqual(fading[4_799], 0, accuracy: 1e-5, "and 100 ms later it is silent")
    }

    /// A note on a silent sampler starts at the level set while it was silent.
    func testANoteOnASilentSamplerStartsAtItsLevel() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 48_000), sampleRate: 48_000))
        var sampler = Sampler(patch: flat(), sampleRate: rate)
        sampler.setSample(buffer)
        var quiet = flat()
        quiet.level = 0
        sampler.setPatch(quiet)
        sampler.noteOn(pitch: 60, velocity: 127)
        XCTAssertTrue(render(&sampler, frames: 480).allSatisfy { $0 == 0 }, "silent from the first frame")
    }

    // MARK: Voice handles (Codex handover S2)

    private func held() -> SamplerPatch {
        SamplerPatch(envelope: .init(attack: 0.0001, decay: 0.0001, sustain: 1, release: 0.0001), oneShot: false, level: 1)
    }

    /// Two notes of one pitch are two voices: ending one by its handle leaves the other sounding.
    /// `noteOff(pitch:)` would have ended both.
    func testAHandleReleasesOnlyItsOwnVoiceOfThatPitch() throws {
        var sampler = Sampler(patch: held(), sampleRate: rate)
        sampler.setSample(try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 48_000), sampleRate: Double(rate))))
        let first = try XCTUnwrap(sampler.startNote(pitch: 60, velocity: 127))
        let second = try XCTUnwrap(sampler.startNote(pitch: 60, velocity: 127))
        XCTAssertNotEqual(first, second)
        _ = render(&sampler, frames: 480)
        sampler.noteOff(first)
        let out = render(&sampler, frames: 4_800)
        XCTAssertFalse(sampler.isHolding(first))
        XCTAssertTrue(sampler.isHolding(second), "the other note of the same pitch is still held")
        XCTAssertEqual(sampler.activeVoiceCount, 1)
        XCTAssertEqual(out.last ?? 0, 0.5, accuracy: 1e-3, "and still sounds at one voice's level")
        XCTAssertTrue(out.allSatisfy(\.isFinite))
    }

    /// A voice taken by a newer note no longer belongs to the old handle: releasing the old
    /// handle must not end the note that stole it.
    func testAHandleWhoseVoiceWasStolenDoesNothing() throws {
        var sampler = Sampler(patch: held(), voiceCount: 1, sampleRate: rate)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        let old = try XCTUnwrap(sampler.startNote(pitch: 60, velocity: 127))
        let new = try XCTUnwrap(sampler.startNote(pitch: 64, velocity: 127))
        XCTAssertFalse(sampler.isHolding(old))
        sampler.noteOff(old)
        _ = render(&sampler, frames: 4_800)
        XCTAssertTrue(sampler.isHolding(new), "the stealing note keeps sounding")
        XCTAssertEqual(sampler.activeVoiceCount, 1)
    }

    /// Reset and a new sample silence every voice; a handle from before names nothing, and the
    /// next note on the same voice gets a handle of its own.
    func testAHandleFromBeforeAResetOrASampleSwapNamesNothing() throws {
        var sampler = Sampler(patch: held(), voiceCount: 1, sampleRate: rate)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        let beforeReset = try XCTUnwrap(sampler.startNote(pitch: 60, velocity: 127))
        sampler.reset()
        XCTAssertFalse(sampler.isHolding(beforeReset))
        let afterReset = try XCTUnwrap(sampler.startNote(pitch: 60, velocity: 127))
        XCTAssertNotEqual(beforeReset, afterReset, "the same voice and pitch, a new start")
        sampler.noteOff(beforeReset)
        XCTAssertTrue(sampler.isHolding(afterReset), "the old handle does not end the new note")
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        XCTAssertFalse(sampler.isHolding(afterReset))
        var empty = Sampler(sampleRate: rate)
        let withoutSample = empty.startNote(pitch: 60, velocity: 127)
        XCTAssertNil(withoutSample, "no sample, no note, no handle")
        let silent = sampler.startNote(pitch: 60, velocity: 0)
        XCTAssertNil(silent, "velocity 0 starts nothing")
    }

    /// Over many starts on a small pool no handle repeats, and a one-shot plays out even when
    /// its handle is released.
    func testHandlesNeverRepeatAndAOneShotIgnoresItsRelease() throws {
        var sampler = Sampler(patch: held(), voiceCount: 2, sampleRate: rate)
        sampler.setSample(try XCTUnwrap(ramp(48_000)))
        var seen: [SamplerVoiceHandle] = []
        for n in 0..<64 {
            let handle = try XCTUnwrap(sampler.startNote(pitch: UInt8(40 + n % 8), velocity: 100))
            XCTAssertFalse(seen.contains(handle), "start \(n) reused a handle")
            seen.append(handle)
        }
        XCTAssertEqual(sampler.activeVoiceCount, 2, "the pool never grows")
        var shot = Sampler(patch: flat(), sampleRate: rate)
        shot.setSample(try XCTUnwrap(ramp(48_000)))
        let handle = try XCTUnwrap(shot.startNote(pitch: 60, velocity: 127))
        shot.noteOff(handle)
        _ = render(&shot, frames: 4_800)
        XCTAssertEqual(shot.activeVoiceCount, 1, "a one-shot plays to its end")
    }
}
