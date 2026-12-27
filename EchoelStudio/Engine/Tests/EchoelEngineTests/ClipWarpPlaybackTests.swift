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

    /// Two beats at 120 BPM: a 440 Hz tone for the first, silence for the second — or, `whole`,
    /// the tone through both.
    private func toneThenRest(whole: Bool = false) throws -> SampleBuffer {
        let beat = 24_000
        let samples = (0..<(2 * beat)).map { (i: Int) -> Float in
            i < beat || whole ? Float(0.5 * sin(2 * Double.pi * 440 * Double(i) / 48_000)) : 0
        }
        return try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: rate))
    }

    /// A song at `tempo` with one audio track and a two-beat clip of the file, played at 120 BPM,
    /// following the song's tempo when `follows`; the tone through the whole clip when `whole`.
    private func stage(tempo: Double, follows: Bool = true, whole: Bool = false) throws -> Stage {
        var project = Project(tempo: tempo)
        let track = TrackID(), clip = ClipID()
        let buffer = try toneThenRest(whole: whole)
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

    private func peak<C: Collection<Float>>(_ samples: C) -> Float { samples.reduce(0) { Swift.max($0, Swift.abs($1)) } }

    /// The largest difference between neighbouring samples.
    private func largestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).reduce(Float(0)) { Swift.max($0, Swift.abs($1.1 - $1.0)) }
    }

    /// The tone's own largest step: its amplitude, centred, times its phase step.
    private var steadyStep: Float { 0.5 * centre * 2 * Float.pi * 440 / Float(rate) }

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

    /// An engine playing a stage's clip from its launch, with the snapshots published by hand.
    private final class Live {
        let engine: EngineCore
        let stage: Stage
        private var slots: SlotAssigner
        private var generation: UInt64 = 0

        init(_ stage: Stage, rate: Double) throws {
            self.stage = stage
            engine = EngineCore(sampleRate: rate)
            engine.setClickEnabled(false)
            engine.setLaunchQuantum(0)
            slots = SlotAssigner(capacity: engine.slotCapacity)
            slots.update(for: stage.project)
        }

        /// Publishes `project` with `warped` as the stretches in.
        func publish(_ project: Project, _ warped: [RegionWarp.Key: SampleBuffer]) {
            generation += 1
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                          sampleRate: engine.sampleRate, generation: generation, samples: stage.samples,
                                          warped: warped))
        }

        /// Launches the clip at once and starts the transport, unless `playing` is false.
        func launch(playing: Bool = true) throws {
            let slot = try XCTUnwrap(slots.slots[stage.track])
            engine.launch(slot: slot, .launch(stage.clip))
            if playing { engine.play() }
        }

        /// Stops the clip, on the launch quantum's boundary.
        func stop() throws {
            engine.launch(slot: try XCTUnwrap(slots.slots[stage.track]), .stop)
        }

        /// The left side of the next `frames`, rendered in blocks of 256.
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
    }

    /// A launched clip whose stretch is not in stays launched: silent, then sounding once a
    /// snapshot brings the stretch. A new tempo needs a new stretch, and the clip waits for it the
    /// same way instead of stopping, so a tempo that moves under a playing clip does not end it.
    /// The change comes mid-tone: what the old tempo played fades out instead of being cut, then
    /// the clip is silent until the new stretch is in. Where in its pass it sounds when the
    /// stretch comes mid-pass: the test after this one.
    func testAClipWaitsSilentlyForItsStretchAndSoundsWhenItArrives() throws {
        let s = try stage(tempo: 60)
        let beat = 48_000
        let live = try Live(s, rate: rate)
        let loud = 0.5 * Double(centre) / 2.squareRoot()

        // Launched before its stretch is in: silent for the first pass.
        live.publish(s.project, [:])
        try live.launch()
        let waiting = live.render(2 * beat)
        XCTAssertEqual(waiting.reduce(0) { Swift.max($0, abs($1)) }, 0, "silent while the stretch is made")
        // The stretch arrives: the next pass plays the tone for its beat.
        live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
        let arrived = live.render(2 * beat)
        XCTAssertEqual(rms(arrived, (beat / 10)..<(9 * beat / 10)), loud, accuracy: 0.2 * loud, "it sounds without a new launch")

        // Half a beat into the next pass's tone, a new tempo: what played fades out from the old
        // stretch over the move's fade, then silence until the new stretch is in, and then it
        // sounds, still launched.
        let toning = live.render(24_064)
        let last = try XCTUnwrap(toning.last)
        XCTAssertGreaterThan(abs(last), 10 * steadyStep, "the change comes where the tone is far from zero")
        var faster = s.project
        faster.tempo = 80
        live.publish(faster, [:])
        let retuning = live.render(beat)
        XCTAssertLessThan(largestStep([last] + retuning[0..<512]), 1.25 * steadyStep, "what played fades out, not cut")
        XCTAssertGreaterThan(peak(retuning[0..<16]), 0.5 * abs(last), "the fade starts where the tone was")
        XCTAssertEqual(peak(retuning[Int(EngineCore.moveFadeFrames)...]), 0, "no stretch for 80 BPM yet: silent after the fade")
        live.publish(faster, RegionWarp.prepare(faster, samples: s.samples, clips: true))
        let beatAt80 = beat * 3 / 4
        let again = live.render(4 * beatAt80)
        XCTAssertGreaterThan(rms(again, 0..<(4 * beatAt80)), 0.2 * loud, "the clip plays on at the new tempo")
    }

    /// A stretch that comes in mid-pass joins the pass where it stands: the clip, launched at 0,
    /// plays the rest of its first beat and rests for its second, as if it had sounded all along,
    /// where a clip launched anew when the stretch came would play a whole beat from there. It
    /// fades in over a few milliseconds instead of stepping up from silence: no neighbouring
    /// samples lie more than a quarter further apart than in the steady tone.
    func testAStretchArrivingMidPassFadesInOnItsBeat() throws {
        let s = try stage(tempo: 60)
        let beat = 48_000
        let live = try Live(s, rate: rate)
        let loud = 0.5 * Double(centre) / 2.squareRoot()
        live.publish(s.project, [:])
        try live.launch()
        let early = 24_037
        XCTAssertEqual(live.render(early).reduce(0) { Swift.max($0, abs($1)) }, 0, "silent while the stretch is made")
        live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
        let out = live.render(4 * beat - early)
        func at(_ frame: Int) -> Int { frame - early }

        XCTAssertEqual(rms(out, at(30_000)..<at(46_000)), loud, accuracy: 0.2 * loud, "the rest of the first beat sounds")
        XCTAssertLessThan(rms(out, at(beat + 2_000)..<at(2 * beat - 2_000)), 0.02 * loud, "the second beat rests")
        XCTAssertEqual(rms(out, at(2 * beat + 4_800)..<at(3 * beat - 4_800)), loud, accuracy: 0.2 * loud,
                       "the next pass starts on its beat")

        let steady = largestStep(Array(out[at(30_000)..<at(40_000)]))
        XCTAssertLessThan(abs(out[0]), 0.15 * steady, "it starts from silence")
        // From the silent sample before it on.
        XCTAssertLessThan(largestStep([0] + out[0..<512]), 1.25 * steady, "and rises without a step")
    }

    /// A stretch that comes in the chunk a jump, a stop or a tempo point also lands in: the clip
    /// played nothing before it, so nothing fades out — no burst of frames nobody heard — and
    /// what follows rises from silence.
    func testAnArrivalMetByAJumpAStopOrATempoPointRisesFromSilence() throws {
        let s = try stage(tempo: 60)
        var later = s.project
        later.tempoChanges = [TempoChange(tick: 64 * MusicalTime.ticksPerQuarter, bpm: 90)]
        let meetings: [(String, (Live) -> Project)] = [
            ("a jump", { $0.engine.jump(bySamples: 1_000); return s.project }),
            ("a stop", { $0.engine.pause(); return s.project }),
            ("a tempo point", { _ in later }),
        ]
        for (name, meet) in meetings {
            let live = try Live(s, rate: rate)
            live.publish(s.project, [:])
            try live.launch()
            XCTAssertEqual(peak(live.render(24_037)), 0, "\(name): silent while the stretch is made")
            let project = meet(live)
            live.publish(project, RegionWarp.prepare(project, samples: s.samples, clips: true))
            let out = live.render(4_096)
            XCTAssertLessThan(abs(out[0]), 0.15 * steadyStep, "\(name): it starts from silence")
            XCTAssertLessThan(largestStep([0] + out[0..<512]), 1.25 * steadyStep, "\(name): and rises without a step")
        }
    }

    /// A stop that falls due while an arriving clip still rises: the clip falls from the level it
    /// had reached, not from full. Due on the chunk's first frame, it is barely heard; due a few
    /// frames in (a launch quantum of one tick puts it on the next tick, frame 12), it falls
    /// without a step. Against the same arrival without the stop, it falls frame by frame over
    /// the switch's fade instead of being cut.
    func testAStopDueWhileTheArrivalRisesFallsFromWhereItGot() throws {
        let s = try stage(tempo: 60)
        for (early, due) in [(24_000, 0), (24_037, 12)] {
            func arrival(stopping: Bool) throws -> [Float] {
                let live = try Live(s, rate: rate)
                live.publish(s.project, [:])
                try live.launch()
                XCTAssertEqual(peak(live.render(early)), 0, "\(early): silent while the stretch is made")
                live.engine.setLaunchQuantum(1)
                live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
                if stopping { try live.stop() }
                return live.render(2_048)
            }
            let out = try arrival(stopping: true), on = try arrival(stopping: false)
            XCTAssertLessThan(largestStep([0] + out[0..<512]), 1.25 * steadyStep, "\(early): no step")
            XCTAssertLessThan(peak(out), 0.15 * 0.5 * centre, "\(early): never near the tone's level")
            XCTAssertEqual(peak(out[512...]), 0, "\(early): stopped")
            // Its share of the arrival that plays on: still there through the fade, and falling.
            let fade = Int(EngineCore.regionFadeFrames)
            let shares = (due..<(due + fade - 1)).filter { abs(on[$0]) > 1e-4 }.map { out[$0] / on[$0] }
            XCTAssertGreaterThan(shares.count, fade / 2, "\(early): the share is measured over the fade")
            XCTAssertTrue(shares.allSatisfy { $0 > 0 && $0 < 1 }, "\(early): still sounding through the fade, below the arrival")
            XCTAssertTrue(zip(shares, shares.dropFirst()).allSatisfy { $1 < $0 * 1.001 }, "\(early): and falling")
        }
    }

    /// Two changes that give a playing clip another loop without moving the playhead: a new
    /// native tempo (a stretch not in yet) and following switched off (the file at its own speed,
    /// here its rest). Each comes mid-tone, and what played fades out instead of being cut.
    func testANewNativeTempoOrFollowingOffUnderAPlayingClipFadesWhatPlayed() throws {
        let s = try stage(tempo: 60)
        let warped = RegionWarp.prepare(s.project, samples: s.samples, clips: true)
        for (name, native, follows) in [("a new native tempo", 100.0, true), ("following off", 120.0, false)] {
            let live = try Live(s, rate: rate)
            live.publish(s.project, warped)
            try live.launch()
            let toning = live.render(24_064)
            let last = try XCTUnwrap(toning.last)
            XCTAssertGreaterThan(abs(last), 10 * steadyStep, "\(name): the change comes where the tone is far from zero")
            var changed = s.project
            try Command.setClipWarp(s.clip, nativeBPM: native, followsTempo: follows).apply(to: &changed)
            live.publish(changed, warped)
            let out = live.render(4_096)
            XCTAssertLessThan(largestStep([last] + out[0..<512]), 1.25 * steadyStep, "\(name): what played fades out")
            XCTAssertEqual(peak(out[Int(EngineCore.moveFadeFrames)...]), 0, "\(name): then the new loop, silent here")
        }
    }

    /// A faster tempo late in a pass, past where the new tempo's pass would already have ended:
    /// what fades out is the old stretch where the old tempo played it, read in the old tempo's
    /// time. Read in the new tempo's, the playhead lies in the next pass, and the fade-out played
    /// the stretch's start at another phase — a step of 21.5 (60 → 80) and 32.4 (60 → 63) times the
    /// tone's own, measured on the engine before the fix.
    /// Through the whole pass the tone fades out without a step; where the old tempo rested, the
    /// fade-out rests too, the new stretch in or not.
    func testATempoRiseLateInAPassFadesOutWhatPlayedThere() throws {
        // 60 → 80: the new pass is 72,000 samples, the playhead is past it. 60 → 63: 91,429.
        for (tempo, at) in [(80.0, 80_064), (63.0, 93_536)] {
            let s = try stage(tempo: 60, whole: true)
            let live = try Live(s, rate: rate)
            live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
            try live.launch()
            let last = try XCTUnwrap(live.render(at).last)
            XCTAssertGreaterThan(abs(last), 10 * steadyStep, "\(tempo): the change comes where the tone is far from zero")
            var faster = s.project
            faster.tempo = tempo
            live.publish(faster, [:])
            let out = live.render(4_096)
            XCTAssertLessThan(largestStep([last] + out[0..<512]), 1.25 * steadyStep, "\(tempo): what played fades out")
            XCTAssertEqual(peak(out[Int(EngineCore.moveFadeFrames)...]), 0, "\(tempo): silent until its stretch is in")
        }
        for prepared in [false, true] {
            let s = try stage(tempo: 60)
            let live = try Live(s, rate: rate)
            live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
            try live.launch()
            XCTAssertEqual(peak(live.render(80_064)[50_000...]), 0, "the second beat rests")
            var faster = s.project
            faster.tempo = 80
            live.publish(faster, prepared ? RegionWarp.prepare(faster, samples: s.samples, clips: true) : [:])
            XCTAssertEqual(peak(live.render(4_096)), 0, "stretch in: \(prepared): nothing played here, nothing fades out")
        }
    }

    /// A clip at the file's own speed, launched, under a tempo of 280 BPM late in its pass (past
    /// where the new pass ends): its fade-out, too, is read where the old tempo played it, so the file crossfades into
    /// the place the new tempo gives it instead of stepping.
    func testATempoRiseLateInAPassCrossfadesAClipAtTheFilesSpeed() throws {
        let s = try stage(tempo: 60, follows: false, whole: true)
        let live = try Live(s, rate: rate)
        live.publish(s.project, [:])
        try live.launch()
        let last = try XCTUnwrap(live.render(22_016).last)
        XCTAssertGreaterThan(abs(last), 10 * steadyStep, "the change comes where the tone is far from zero")
        var faster = s.project
        faster.tempo = 280
        live.publish(faster, [:])
        let out = live.render(4_096)
        XCTAssertLessThan(largestStep([last] + out[0..<512]), 1.6 * steadyStep, "what played crossfades")
        XCTAssertGreaterThan(peak(out[512...]), 0.8 * 0.5 * centre, "the file plays on at its new place")
    }

    /// The same clip at the file's own speed, under 280 BPM late in its pass, stopped before the
    /// next chunk: it falls from what it played, read where the old tempo played it. Its loop is
    /// the same file, so no swap marks it; read where the new tempo puts the playhead, the fade-out
    /// steps (33 times the tone's own, measured).
    func testAStopWithATempoRiseFadesAClipAtTheFilesSpeedFromWhatPlayed() throws {
        let s = try stage(tempo: 60, follows: false, whole: true)
        let live = try Live(s, rate: rate)
        live.publish(s.project, [:])
        try live.launch()
        let last = try XCTUnwrap(live.render(22_016).last)
        XCTAssertGreaterThan(abs(last), 10 * steadyStep, "the stop comes where the tone is far from zero")
        var faster = s.project
        faster.tempo = 280
        live.publish(faster, [:])
        live.engine.pause()
        let out = live.render(4_096)
        XCTAssertLessThan(largestStep([last] + out[0..<512]), 1.25 * steadyStep, "what played fades out")
        XCTAssertEqual(peak(out[Int(EngineCore.regionFadeFrames)...]), 0, "then silent")
    }

    /// A clip launched while the transport stands, the playhead sought into its tone, and a start
    /// in the chunk that takes a snapshot: it heard nothing, so nothing fades out, and it rises
    /// from silence (without that, a fade-out of the tone where it was sought starts at a third of
    /// full scale).
    func testAStartAfterASeekWithASnapshotRisesFromSilence() throws {
        for tempo in [60.0, 61.0] {
            let s = try stage(tempo: 60)
            let live = try Live(s, rate: rate)
            live.publish(s.project, RegionWarp.prepare(s.project, samples: s.samples, clips: true))
            try live.launch(playing: false)
            XCTAssertEqual(peak(live.render(256)), 0, "\(tempo): stopped, silent")
            live.engine.seek(toSample: 24_064)
            XCTAssertEqual(peak(live.render(256)), 0, "\(tempo): sought, still silent")
            var project = s.project
            project.tempo = tempo
            live.publish(project, RegionWarp.prepare(project, samples: s.samples, clips: true))
            live.engine.play()
            let out = live.render(4_096)
            XCTAssertLessThan(abs(out[0]), 0.15 * steadyStep, "\(tempo): it starts from silence")
            XCTAssertLessThan(largestStep([0] + out[0..<1_024]), 1.25 * steadyStep, "\(tempo): and rises without a step")
            XCTAssertGreaterThan(peak(out[1_024...]), 0.8 * 0.5 * centre, "\(tempo): to the tone")
        }
    }

    /// An edit of a playing clip's loop points mid-pass — another Start and part of the file, or a
    /// loop length that puts the playhead in another pass — crossfades from what played to what
    /// the new points read there, instead of jumping (12 and 32 times the tone's own, measured).
    func testAnEditOfAPlayingClipsLoopPointsCrossfades() throws {
        let s = try stage(tempo: 60, follows: false, whole: true)
        let beat = 48_000
        let edits: [(String, Int, (inout Project) throws -> Void)] = [
            ("another part", 12_032, { try Command.setClipAudio(s.clip, offset: 1_000, length: 40_000).apply(to: &$0) }),
            ("a shorter loop", beat + 12_032,
             { try Command.setClipLength(s.clip, length: MusicalTime.ticksPerQuarter + 1).apply(to: &$0) }),
        ]
        for (name, at, edit) in edits {
            let live = try Live(s, rate: rate)
            live.publish(s.project, [:])
            try live.launch()
            let last = try XCTUnwrap(live.render(at).last)
            var edited = s.project
            try edit(&edited)
            live.publish(edited, [:])
            let out = live.render(4_096)
            XCTAssertLessThan(largestStep([last] + out[0..<1_024]), 1.6 * steadyStep, "\(name): no jump")
            XCTAssertGreaterThan(peak(out[1_024...]), 0.8 * 0.5 * centre, "\(name): the new points play on")
        }
    }

    /// A tempo change taken in the chunk where the transport stops, or the playhead jumps: the
    /// fade-out is read where the old tempo played, not where the new tempo puts the playhead, so
    /// the clip falls from the waveform it was playing.
    func testAStopOrAJumpWithANewTempoFadesFromWhatPlayed() throws {
        let s = try stage(tempo: 60)
        let warped = RegionWarp.prepare(s.project, samples: s.samples, clips: true)
        let meetings: [(String, (Live) -> Void)] = [
            ("a stop", { $0.engine.pause() }),
            ("a jump", { $0.engine.jump(bySamples: 1_000) }),
        ]
        for (name, meet) in meetings {
            for tempo in [61.0, 80.0] {
                let live = try Live(s, rate: rate)
                live.publish(s.project, warped)
                try live.launch()
                let last = try XCTUnwrap(live.render(24_064).last)
                XCTAssertGreaterThan(abs(last), 10 * steadyStep, "\(name): the change comes where the tone is far from zero")
                var faster = s.project
                faster.tempo = tempo
                live.publish(faster, [:])
                meet(live)
                let out = live.render(4_096)
                XCTAssertLessThan(largestStep([last] + out[0..<512]), 1.25 * steadyStep, "\(name), \(tempo): what played fades out")
                XCTAssertEqual(peak(out[Int(EngineCore.moveFadeFrames)...]), 0, "\(name), \(tempo): then silent")
            }
        }
    }

    /// A clip that waits for its stretch has the file and no frames; switched to the file's own
    /// speed it has frames of the same file. It sounds from there mid-tone, and rises.
    func testFollowingOffWhileTheClipWaitsFadesTheFileIn() throws {
        let s = try stage(tempo: 60)
        let live = try Live(s, rate: rate)
        live.publish(s.project, [:])
        try live.launch()
        XCTAssertEqual(peak(live.render(12_037)), 0, "silent while the stretch is made")
        var plain = s.project
        try Command.setClipWarp(s.clip, nativeBPM: 120, followsTempo: false).apply(to: &plain)
        live.publish(plain, [:])
        let out = live.render(4_096)
        XCTAssertGreaterThan(peak(out[256...]), 0.8 * 0.5 * centre, "the file sounds mid-tone")
        XCTAssertLessThan(largestStep([0] + out[0..<512]), 1.25 * steadyStep, "and rises without a step")
    }

    /// A following clip whose part starts past the end of its file as loaded (a file shorter on
    /// disk than when it was measured) has nothing to stretch: no key, no stretch to wait for and
    /// no loop, as for the same clip not following, so its launch does not show it playing silent.
    func testAFollowingClipPastTheLoadedFileHasNoLoop() throws {
        var project = Project(tempo: 60)
        let track = TrackID(), follows = ClipID(), plain = ClipID()
        let buffer = try toneThenRest()
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 2 * buffer.frameCount, sampleRate: rate)
        try Command.addTrack(id: track, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        let part = ClipAudio(media: media.id, offset: buffer.frameCount, length: 24_000)
        try Command.createAudioClip(track: track, id: follows, name: "Follows", length: MusicalTime.ticksPerQuarter,
                                    audio: part).apply(to: &project)
        try Command.setClipWarp(follows, nativeBPM: 120, followsTempo: true).apply(to: &project)
        try Command.createAudioClip(track: track, id: plain, name: "Plain", length: MusicalTime.ticksPerQuarter,
                                    audio: part).apply(to: &project)
        let samples = [media.id: buffer]
        XCTAssertTrue(RegionWarp.pending(in: project, samples: samples).isEmpty, "nothing to stretch")
        var slots = SlotAssigner(capacity: 16)
        slots.update(for: project)
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, samples: samples, warped: [:])
        let lane = try XCTUnwrap(snapshot.audioLanes.first { $0.track == track })
        XCTAssertTrue(lane.loops.isEmpty, "neither clip has a loop: \(lane.loops.map(\.clip))")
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

    func testDeletingAPlayingClipFadesItOut() throws {
        let s = try stage(tempo: 60, follows: false, whole: true)
        let live = try Live(s, rate: rate)
        live.publish(s.project, [:])
        try live.launch()
        let last = try XCTUnwrap(live.render(12_032).last)
        XCTAssertGreaterThan(abs(last), 10 * steadyStep, "the clip goes where the tone is far from zero")
        var without = s.project
        try Command.deleteClip(s.clip).apply(to: &without)
        live.publish(without, [:])
        let out = live.render(4_096)
        XCTAssertLessThan(largestStep([last] + out[0..<1_024]), 1.6 * steadyStep, "what played fades out")
        XCTAssertEqual(peak(out[1_024...]), 0, "then silent")
    }
}
