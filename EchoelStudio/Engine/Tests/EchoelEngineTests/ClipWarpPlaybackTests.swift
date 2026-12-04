import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// A session clip that follows the song's tempo: it plays a stretch made off the render thread,
/// so each pass spans its beats at the song's tempo with its pitch unchanged, and it is silent
/// until the stretch is in, never heard at the wrong speed.
final class ClipWarpPlaybackTests: XCTestCase {
    private let rate = 48_000.0
    private let centre = Float(0.5).squareRoot()

    private struct Stage {
        var project: Project
        var track: TrackID
        var clip: ClipID
        var samples: [MediaID: SampleBuffer]
    }

    /// Two beats at 120 BPM: a 440 Hz tone for the first, silence for the second.
    private func toneThenRest() throws -> SampleBuffer {
        let beat = 24_000
        let samples = (0..<(2 * beat)).map { (i: Int) -> Float in
            i < beat ? Float(0.5 * sin(2 * Double.pi * 440 * Double(i) / 48_000)) : 0
        }
        return try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: rate))
    }

    /// A song at `tempo` with one audio track and a two-beat clip of the file, played at 120 BPM,
    /// following the song's tempo when `follows`.
    private func stage(tempo: Double, follows: Bool = true) throws -> Stage {
        var project = Project(tempo: tempo)
        let track = TrackID(), clip = ClipID()
        let buffer = try toneThenRest()
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: buffer.frameCount, sampleRate: rate)
        try Command.addTrack(id: track, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.createAudioClip(track: track, id: clip, name: "Tone", length: 2 * MusicalTime.ticksPerQuarter,
                                    audio: ClipAudio(media: media.id, length: buffer.frameCount)).apply(to: &project)
        try Command.setClipWarp(clip, nativeBPM: 120, followsTempo: follows).apply(to: &project)
        return Stage(project: project, track: track, clip: clip, samples: [media.id: buffer])
    }

    /// The clip launched at once and played for `frames`, with `warped` as the stretches in.
    private func play(_ s: Stage, frames: Int, warped: [RegionWarp.Key: SampleBuffer]) throws -> [Float] {
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        engine.setLaunchQuantum(0)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        let slot = try XCTUnwrap(slots.slots[s.track], "an audio track gets a session slot")
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, samples: s.samples, warped: warped))
        engine.launch(slot: slot, .launch(s.clip))
        engine.play()
        var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(256, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    engine.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return left
    }

    private func rms(_ signal: [Float], _ range: Range<Int>) -> Double {
        let part = signal[range]
        guard !part.isEmpty else { return 0 }
        return (part.reduce(0) { $0 + Double($1) * Double($1) } / Double(part.count)).squareRoot()
    }

    /// Cycles per second in `signal[range]`, from its rising zero crossings.
    private func frequency(_ signal: [Float], in range: Range<Int>) -> Double {
        var crossings: [Double] = []
        for i in range.dropFirst() where signal[i - 1] < 0 && signal[i] >= 0 {
            let a = Double(signal[i - 1]), b = Double(signal[i])
            crossings.append(Double(i - 1) + a / (a - b))
        }
        guard let first = crossings.first, let last = crossings.last, crossings.count > 2 else { return 0 }
        return Double(crossings.count - 1) / ((last - first) / rate)
    }

    /// At 60 BPM a beat is a second: the tone fills the first second of every pass and rests for
    /// the second, where at the file's speed it would stop after half a second. Its pitch stays.
    func testEveryPassSpansItsBeatsAtTheSongsTempoWithItsPitch() throws {
        let s = try stage(tempo: 60)
        let beat = 48_000
        let warped = RegionWarp.prepare(s.project, samples: s.samples, clips: true)
        XCTAssertEqual(warped.count, 1, "one stretch for the clip")
        let out = try play(s, frames: 4 * beat, warped: warped)
        let loud = 0.5 * Double(centre) / 2.squareRoot()
        for pass in [0, 2 * beat] {
            let tone = rms(out, (pass + beat / 10)..<(pass + 9 * beat / 10))
            let late = rms(out, (pass + 6 * beat / 10)..<(pass + 9 * beat / 10))
            let rest = rms(out, (pass + 11 * beat / 10)..<(pass + 19 * beat / 10))
            XCTAssertEqual(tone, loud, accuracy: 0.2 * loud, "pass at \(pass): the tone sounds for its beat")
            XCTAssertGreaterThan(late, 0.8 * loud, "pass at \(pass): still sounding past the file's half second")
            XCTAssertLessThan(rest, 0.02 * loud, "pass at \(pass): the second beat rests")
            XCTAssertEqual(frequency(out, in: (pass + beat / 10)..<(pass + 9 * beat / 10)), 440, accuracy: 4,
                           "pass at \(pass): the pitch is the file's")
        }
    }

    /// The same clip not following plays the file as it is: the tone stops after half a second.
    /// This is what the test above tells apart.
    func testAClipThatDoesNotFollowPlaysTheFileAtItsOwnSpeed() throws {
        let s = try stage(tempo: 60, follows: false)
        let beat = 48_000
        XCTAssertTrue(RegionWarp.prepare(s.project, samples: s.samples, clips: true).isEmpty, "nothing to stretch")
        let out = try play(s, frames: 2 * beat, warped: [:])
        let loud = 0.5 * Double(centre) / 2.squareRoot()
        XCTAssertEqual(rms(out, (beat / 10)..<(4 * beat / 10)), loud, accuracy: 0.2 * loud)
        XCTAssertLessThan(rms(out, (6 * beat / 10)..<(9 * beat / 10)), 0.02 * loud)
    }

    func testAClipWhoseStretchIsNotInYetIsSilent() throws {
        let s = try stage(tempo: 60)
        let out = try play(s, frames: 48_000, warped: [:])
        XCTAssertEqual(out.reduce(0) { Swift.max($0, abs($1)) }, 0, "never heard at the file's speed")
    }

    /// A launched clip whose stretch is not in stays launched: silent, then sounding on its beat
    /// once a snapshot brings the stretch. A new tempo needs a new stretch, and the clip waits for
    /// it the same way instead of stopping, so a tempo that moves under a playing clip does not
    /// end it.
    func testAClipWaitsSilentlyForItsStretchAndSoundsWhenItArrives() throws {
        let s = try stage(tempo: 60)
        let beat = 48_000
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        engine.setLaunchQuantum(0)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        let slot = try XCTUnwrap(slots.slots[s.track])
        var generation: UInt64 = 0
        func publish(_ project: Project, _ warped: [RegionWarp.Key: SampleBuffer]) {
            generation += 1
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                          sampleRate: rate, generation: generation, samples: s.samples, warped: warped))
        }
        func render(_ frames: Int) -> [Float] {
            var left = [Float](repeating: 0, count: frames), right = [Float](repeating: 0, count: frames)
            var start = 0
            while start < frames {
                let n = Swift.min(256, frames - start)
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                        engine.render(frameCount: n, left: lp + start, right: rp + start)
                    }
                }
                start += n
            }
            return left
        }
        let loud = 0.5 * Double(centre) / 2.squareRoot()

        // Launched before its stretch is in: silent for the first pass.
        publish(s.project, [:])
        engine.launch(slot: slot, .launch(s.clip))
        engine.play()
        let waiting = render(2 * beat)
        XCTAssertEqual(waiting.reduce(0) { Swift.max($0, abs($1)) }, 0, "silent while the stretch is made")
        // The stretch arrives: the next pass plays the tone for its beat.
        publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
        let arrived = render(2 * beat)
        XCTAssertEqual(rms(arrived, (beat / 10)..<(9 * beat / 10)), loud, accuracy: 0.2 * loud, "it sounds without a new launch")

        // A new tempo: silent again until its stretch is in, and then it sounds, still launched.
        var faster = s.project
        faster.tempo = 80
        publish(faster, [:])
        let retuning = render(beat)
        XCTAssertEqual(retuning[256...].reduce(0) { Swift.max($0, abs($1)) }, 0, "no stretch for 80 BPM yet: silent")
        publish(faster, RegionWarp.prepare(faster, samples: s.samples, clips: true))
        let pass = beat * 3 / 4
        let again = render(4 * pass)
        XCTAssertGreaterThan(rms(again, 0..<(4 * pass)), 0.2 * loud, "the clip plays on at the new tempo")
    }

    /// The clip's stretch is made for the song's opening tempo, whatever changes later, so its key
    /// is the key of the same clip in a song that never changes tempo; an export, which plays no
    /// session clip, does not make it.
    func testTheStretchIsMadeForTheOpeningTempoAndOnlyForLivePlay() throws {
        let plain = try stage(tempo: 60)
        var changing = plain
        changing.project.tempoChanges = [TempoChange(tick: MusicalTime.ticksPerQuarter, bpm: 140)]
        let a = RegionWarp.pending(in: plain.project, samples: plain.samples)
        let b = RegionWarp.pending(in: changing.project, samples: changing.samples)
        XCTAssertEqual(a.count, 1)
        XCTAssertEqual(a.map(\.0), b.map(\.0), "the tempo change after the start does not enter")
        XCTAssertEqual(b.first?.0.tempo, .constant(60))
        XCTAssertTrue(b.first?.3.tempoChanges.isEmpty ?? false, "it is made in a song without the change")
        XCTAssertTrue(RegionWarp.prepare(changing.project, samples: changing.samples).isEmpty, "an export makes none")
        XCTAssertTrue(RegionWarp.pending(in: plain.project, samples: plain.samples, clips: false).isEmpty)

        // A second clip of the same part shares the stretch.
        var twice = plain
        try Command.createAudioClip(track: twice.track, id: ClipID(), name: "Again", length: 2 * MusicalTime.ticksPerQuarter,
                                    audio: ClipAudio(media: try XCTUnwrap(twice.samples.keys.first), length: 48_000,
                                                     nativeBPM: 120, followsTempo: true)).apply(to: &twice.project)
        XCTAssertEqual(RegionWarp.pending(in: twice.project, samples: twice.samples).count, 1)
    }
}
