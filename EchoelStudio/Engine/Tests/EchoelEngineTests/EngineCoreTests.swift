import EchoelCore
import EchoelDSP
@testable import EchoelKernels
import XCTest
@testable import EchoelEngine

/// A master insert that silences what it is given and remembers how loud that was.
private final class Silencer: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private(set) var heardPeak: Float = 0

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        for i in 0..<frames {
            heardPeak = Swift.max(heardPeak, Swift.abs(left[i]), Swift.abs(right[i]))
            left[i] = 0
            right[i] = 0
        }
    }
}

/// A master insert that only keeps what the host told it last.
private final class TransportRecorder: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    private(set) var last: HostTransport?

    init(sampleRate: Double) { self.sampleRate = sampleRate }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}
    func follow(_ transport: HostTransport) { last = transport }
    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {}
}

final class EngineCoreTests: XCTestCase {
    private let rate = 48_000.0
    private let bar = MusicalTime.ticksPerBar(.common)
    private var generation: UInt64 = 0

    /// A clip note that crosses the song loop's end ends at the wrap: 48,000 frames into the next
    /// pass it is silent, where the same song without the loop still holds it. At 120 BPM tick
    /// 3,000 is sample 75,000 and tick 6,000 is 150,000; the loop's end, the bar, is 96,000, and
    /// the note starts again 75,000 into the next pass, at 171,000.
    func testAClipNoteThatCrossesTheLoopsEndIsSilentSoonAfterTheWrap() throws {
        let s = try song([[Note(pitch: 55, start: 3_000, length: 3_000)]])
        var heard: [[Float]] = []
        for looping in [false, true] {
            let engine = core()
            publish(s.project, to: engine)
            engine.setLoop(looping ? 0..<bar : nil)
            engine.play()
            heard.append(render(engine, frames: 168_000).left)
        }
        XCTAssertNotNil(firstSound(Array(heard[0][144_000..<148_000])), "without the loop the note still sounds")
        XCTAssertNotNil(firstSound(Array(heard[1][90_000..<96_000])), "it sounds up to the loop's end")
        XCTAssertNil(firstSound(Array(heard[1][144_000..<168_000])), "48,000 frames after the wrap it is silent")
    }

    /// A key held live ends at Stop, at a pause, at a seek while stopped and at a Stop while
    /// already stopped. A block is rendered between the key and the move, so the key has reached
    /// the instrument before the move releases.
    func testStopPauseASeekAtRestAndASecondStopEachEndAKeyHeldLive() throws {
        let tune = try song([[]])
        for move in ["stop", "pause", "seek at rest", "second stop"] {
            let engine = core()
            publish(tune.project, to: engine)
            if move == "stop" || move == "pause" { engine.play() }
            if move == "second stop" {
                engine.play()
                _ = render(engine, frames: 4_800)
                engine.stop()
            }
            _ = render(engine, frames: 256)
            engine.playLive(slot: 0, status: 0x90, 60, 100)
            XCTAssertNotNil(firstSound(render(engine, frames: 1_024).left), "\(move): the key sounds")
            switch move {
            case "pause": engine.pause()
            case "seek at rest": engine.seek(toSample: 48_000)
            default: engine.stop()
            }
            _ = render(engine, frames: 48_000)
            XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "\(move): the move ended the key")
        }
    }

    // A two-bar loop at 120 BPM ends at sample 192,000. A clip note from tick 7,200 (2 · bar − 480,
    // sample 180,000) for 960 ticks crosses it and starts again only at 372,000, so 48,000 frames
    // after the wrap only what the move left sounding is heard.

    /// A key held live sounds on through the loop's wrap while the song plays, and the clip's own
    /// note on the same track ends there: after the key's release nothing is left.
    func testAKeyHeldLiveSoundsOnThroughTheWrapWhileItsOwnTracksClipNoteEndsThere() throws {
        let s = try song([[Note(pitch: 55, start: 2 * bar - 480, length: 960)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 240_000 - 256)
        XCTAssertEqual(engine.wrapCount, 1)
        let held = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(held[...]), 0.001, "the key sounds on through the wrap")
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left),
                     "the clip's note ended at the wrap, the key at its release")
    }

    /// The same with the crossing note on another track: that track ends it at the wrap, the
    /// key on its own track sounds on, and Stop still ends the key.
    func testAKeyHeldLiveSoundsOnThroughTheWrapWhileAnotherTracksNoteEndsThere() throws {
        let s = try song([[], [Note(pitch: 48, start: 2 * bar - 480, length: 960)]])
        var assigner = SlotAssigner(capacity: EngineCore(sampleRate: rate).slotCapacity)
        assigner.update(for: s.project)
        let keys = try XCTUnwrap(assigner.slots[s.tracks[0]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: keys, status: 0x90, 60, 100)
        _ = render(engine, frames: 240_000 - 256)
        let held = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(held[...]), 0.001, "the key sounds on through the wrap")
        engine.stop()
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left),
                     "Stop ends the key, and the other track's note ended at the wrap")
    }

    /// With a key held and a clip note crossing the loop's end on the same track, the output does
    /// not depend on the buffer size: the clip's note ends on the wrap's sample.
    func testAKeyHeldThroughTheWrapSoundsTheSameAtEveryBlockSize() throws {
        let notes = [Note(pitch: 55, start: 3_000, length: 1_500)]
        var outputs: [[Float]] = []
        for block in [64, 256, 1_000, 4_096] {
            let s = try song([notes])
            let engine = core()
            publish(s.project, to: engine)
            engine.setLoop(0..<bar)
            // Before the first block, so the key lands on sample 0 at every size.
            engine.playLive(slot: 0, status: 0x90, 60, 100)
            engine.play()
            outputs.append(render(engine, frames: 3 * 96_000 + 1_234, block: block).left)
        }
        // 48,000 frames after the first wrap the clip's note has ended and not yet started again
        // (at 171,000): what sounds is the key.
        XCTAssertGreaterThan(rms(outputs[0][144_000..<148_800]), 0.001, "the key sounds on through the wrap")
        for other in outputs.dropFirst() {
            XCTAssertEqual(other, outputs[0])
        }
    }

    /// The note out hears the clip's note-off on the wrap's frame and no all notes off while a key
    /// is held, and the key itself is not let go.
    func testNoteOutHearsTheClipsNoteOffOnTheWrapsFrameAndNoAllNotesOffWhileAKeyIsHeld() throws {
        let s = try song([[Note(pitch: 55, start: 2 * bar - 480, length: 960)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        // The first block takes the snapshot, whose new track lets go of what it holds; the note
        // out is chosen after it, so only what follows is heard.
        _ = render(engine, frames: 256)
        engine.setNoteOut(slot: 0)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        // One call from sample 256: its frames count from there, so the wrap is frame 191,744.
        _ = render(engine, frames: 192_000, block: 192_000)
        var heard: [TimedMIDIMessage] = []
        while let message = engine.noteOut.pop() { heard.append(message) }
        let atWrap: [[UInt8]] = heard.filter { $0.frame == 192_000 - 256 }.map(\.bytes)
        XCTAssertEqual(atWrap, [[0x80, 55, 0]], "the clip's note ends on the wrap's frame")
        XCTAssertFalse(heard.contains { $0.bytes == [0xB0, 123, 0] }, "no all notes off while the key is held")
        XCTAssertFalse(heard.contains { $0.bytes == [0x80, 60, 0] }, "the key is not let go")
    }

    /// A jump and a seek while the song plays leave a key held live sounding; its release ends it.
    func testAKeyHeldLiveSoundsOnThroughAJumpAndASeekWhileTheSongPlays() throws {
        let tune = try song([[]])
        let engine = core()
        publish(tune.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 4_800)
        engine.jump(bySamples: 48_000)
        _ = render(engine, frames: 48_000)
        let afterJump = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(afterJump[...]), 0.001, "a jump while playing")
        engine.seek(toSample: 0)
        _ = render(engine, frames: 48_000)
        let afterSeek = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(afterSeek[...]), 0.001, "a seek while playing")
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the release still ends it")
    }

    /// The sustain pedal the player holds is not lifted by the wrap on a track whose clip plays
    /// nothing: the note it holds after its key went up sounds on until the pedal comes up.
    func testTheLivePedalStaysDownThroughTheWrapOnATrackWhoseClipIsSilent() throws {
        // A two-bar loop: the wrap at 192,000 is passed with the key down, and the last check ends
        // at 305,600, before the second wrap at 384,000 could sweep anything.
        let tune = try song([[]])
        let engine = core()
        publish(tune.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        engine.playLive(slot: 0, status: 0xB0, 64, 127)
        _ = render(engine, frames: 200_000 - 256)
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        _ = render(engine, frames: 48_000)
        let pedalled = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(pedalled[...]), 0.001, "the pedal still holds the note after the wrap")
        engine.playLive(slot: 0, status: 0xB0, 64, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the pedal's release ends the note")
    }

    /// Stop and Play between two blocks reach the render thread as a jump home while playing: a
    /// key held live sounds on through it, as through any jump.
    func testAStopAndAPlayBetweenTwoBlocksAreAJumpHomeThatAKeyHeldLiveSoundsThrough() throws {
        let tune = try song([[]])
        let engine = core()
        publish(tune.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 4_800)
        engine.stop()
        engine.play()
        _ = render(engine, frames: 48_000)
        let after = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(after[...]), 0.001, "the key sounds on")
    }

    /// Where keeping would not be enough, the wrap sweeps as before, and these stay green on the
    /// code before the rule as after it. The player's pedal is down and the clip's note on the
    /// same track ended under it a beat before the loop's end (tick 5,760 to 6,720): the
    /// instrument still holds it, so the wrap ends it and the key with it.
    func testAClipNoteThatEndedUnderTheLivePedalStillEndsAtTheWrapWithAKeyHeld() throws {
        let s = try song([[Note(pitch: 55, start: 2 * bar - 1_920, length: 960)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        engine.playLive(slot: 0, status: 0xB0, 64, 127)
        _ = render(engine, frames: 240_000 - 256)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the parked note and the key ended at the wrap")
    }

    /// The player's pedal is down while the clip's note crosses the loop's end on the same track:
    /// a note-off would only park it, so the wrap sweeps, the key with it.
    func testTheLivePedalDownWhileTheClipsNoteSoundsStillSweepsAtTheWrap() throws {
        let s = try song([[Note(pitch: 55, start: 2 * bar - 480, length: 960)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        engine.playLive(slot: 0, status: 0xB0, 64, 127)
        _ = render(engine, frames: 240_000 - 256)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the wrap swept the slot")
    }

    /// A pitch the clip sounds at the wrap and a key also holds is one note in the instrument:
    /// the wrap's note-off ends it, as the clip's own note-off does mid-song. A stated limit.
    func testAPitchTheClipAlsoSoundsAtTheWrapEndsThereAlthoughItsKeyIsStillDown() throws {
        let s = try song([[Note(pitch: 60, start: 2 * bar - 480, length: 960)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setLoop(0..<(2 * bar))
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 240_000 - 256)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the shared pitch ended at the wrap")
    }

    /// Publishes `project` keeping each track's events revision (`EventRevisions`), so a change
    /// that leaves the notes alone, such as switching the arpeggiator, does not silence a track.
    private func publish(_ project: Project, to core: EngineCore, revisions: inout EventRevisions) {
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        let plan = PlaybackPlan(compiling: project)
        generation += 1
        core.publish(EngineSnapshot(plan: plan, project: project, slots: slots.slots, sampleRate: rate,
                                    generation: generation, revisions: revisions.update(for: plan)))
    }

    /// A key pressed while the track played its keys itself and let go after the track began to
    /// arpeggiate ends at its release: the release reaches the instrument as well as the
    /// arpeggiator, where it used to sound on until the next sweep.
    func testAKeyPressedBeforeTheTrackArpeggiatesEndsAtItsReleaseAfterwards() throws {
        var s = try song([[]])
        var revisions = EventRevisions()
        let engine = core()
        publish(s.project, to: engine, revisions: &revisions)
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 4_800)
        try Command.setArpeggio(s.tracks[0], Arpeggio(rate: .quarter)).apply(to: &s.project)
        publish(s.project, to: engine, revisions: &revisions)
        _ = render(engine, frames: 256)
        let held = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(held[...]), 0.001, "switching the arpeggiator on ends nothing")
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the release ended the note")
    }

    /// A track that arpeggiates is swept at the wrap although a key that reached the instrument
    /// directly is still down: the arpeggiator keeps its own keys, so the slot is not kept.
    func testATrackThatArpeggiatesIsSweptAtTheWrapAlthoughADirectKeyIsHeld() throws {
        var s = try song([[]])
        var revisions = EventRevisions()
        let engine = core()
        publish(s.project, to: engine, revisions: &revisions)
        engine.setLoop(0..<bar)
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        _ = render(engine, frames: 4_800)
        try Command.setArpeggio(s.tracks[0], Arpeggio(rate: .quarter)).apply(to: &s.project)
        publish(s.project, to: engine, revisions: &revisions)
        _ = render(engine, frames: 144_000 - 5_056)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the wrap swept the arpeggiating track")
    }

    /// The note out moving from one slot to another sends all notes off once: the releases of
    /// what the first slot played no longer reach the device through it.
    func testTheNoteOutHearsAllNotesOffOnceWhenItMovesToAnotherSlot() throws {
        let s = try song([[], []])
        var assigner = SlotAssigner(capacity: EngineCore(sampleRate: rate).slotCapacity)
        assigner.update(for: s.project)
        let first = try XCTUnwrap(assigner.slots[s.tracks[0]])
        let second = try XCTUnwrap(assigner.slots[s.tracks[1]])
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)
        engine.setNoteOut(slot: first)
        engine.playLive(slot: first, status: 0x90, 60, 100)
        _ = render(engine, frames: 256)
        var heard: [TimedMIDIMessage] = []
        while let message = engine.noteOut.pop() { heard.append(message) }
        XCTAssertFalse(heard.contains { $0.bytes == [0xB0, 123, 0] }, "choosing a slot first sends nothing")
        engine.setNoteOut(slot: second)
        _ = render(engine, frames: 512)
        heard.removeAll()
        while let message = engine.noteOut.pop() { heard.append(message) }
        XCTAssertEqual(heard.filter { $0.bytes == [0xB0, 123, 0] }.count, 1, "the move sends all notes off once")
    }

    private struct Song {
        var project: Project
        var tracks: [TrackID]
    }

    /// One instrument track per note list, each with one clip placed at 0.
    private func song(_ noteLists: [[Note]], tempo: Double = 120) throws -> Song {
        var project = Project(tempo: tempo)
        var ids: [TrackID] = []
        for (n, notes) in noteLists.enumerated() {
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "T\(n)", kind: .instrument, index: nil).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: "C", length: 8 * bar).apply(to: &project)
            if !notes.isEmpty { try Command.addNotes(clip, notes).apply(to: &project) }
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
            ids.append(track)
        }
        return Song(project: project, tracks: ids)
    }

    private func publish(_ project: Project, to core: EngineCore, outputChannels: Int = 2) {
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        generation += 1
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                    slots: slots.slots, sampleRate: rate, generation: generation,
                                    outputChannels: outputChannels))
    }

    /// Renders `frames` into `count` separate channels.
    private func render(_ core: EngineCore, frames: Int, channels count: Int) -> [[Float]] {
        let buffers = (0..<count).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
        defer { buffers.forEach { $0.deallocate() } }
        buffers.withUnsafeBufferPointer { pointers in
            guard let base = pointers.baseAddress else { return }
            core.render(frameCount: frames, channels: base, channelCount: count)
        }
        return buffers.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }

    private func render(_ core: EngineCore, frames: Int, block: Int = 256) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let n = Swift.min(block, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: n, left: lp + start, right: rp + start)
                }
            }
            start += n
        }
        return (left, right)
    }

    private func firstSound(_ samples: [Float]) -> Int? {
        samples.firstIndex { Swift.abs($0) > 1e-6 }
    }

    private func core() -> EngineCore {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        return core
    }

    func testALiveNoteSoundsWhileStoppedAndAllNotesOffReleasesIt() throws {
        let tune = try song([[]])
        let engine = core()
        publish(tune.project, to: engine)
        _ = render(engine, frames: 256)
        XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "silent before a key is played")
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        XCTAssertNotNil(firstSound(render(engine, frames: 1_024).left))
        engine.playLive(slot: 0, status: 0x90, 60, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "velocity 0 is a note off")
        engine.playLive(slot: 99, status: 0x90, 60, 100)
        XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "a slot that does not exist plays nothing")
    }

    func testCustomA4FromTheNumberPadSoundsInTheReopenedSongAndLiveSynth() throws {
        var tune = try song([[Note(pitch: 69, start: 0, length: bar)]])
        for (parameter, value): (SynthParameter, Double) in [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)] {
            try Command.setInstrumentParameter(tune.tracks[0], key: parameter.key.rawValue, value: value).apply(to: &tune.project)
        }
        let descriptor = try XCTUnwrap(tune.project.descriptor(for: .concertPitch))
        let format = try XCTUnwrap(NumberEntryFormat(descriptor))
        var pad = format.entry(for: descriptor.range)
        for digit in [4, 3, 7] { pad.type(digit) }
        pad.typeDecimal()
        pad.type(2)
        pad.type(5)
        let hertz = format.parameter(fromDisplay: pad.value(else: descriptor.defaultValue))
        try XCTUnwrap(Command.setParameter(.concertPitch, to: hertz)).apply(to: &tune.project)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(tune.project))

        let engine = core()
        publish(reopened, to: engine)
        engine.playLive(slot: 0, status: 0x90, 69, 100)
        let frames = Int(rate)
        let live = render(engine, frames: frames).left
        let mix = OfflineRender.render(reopened, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0, frameCount: frames)
        for signal in [live, mix.left] {
            // Interpolated rising crossings measure the PCM without consulting the tuning table.
            var crossings: [Double] = []
            for i in (frames / 4)..<signal.count where signal[i - 1] <= 0 && signal[i] > 0 {
                let phase = Double(-signal[i - 1]) / Double(signal[i] - signal[i - 1])
                crossings.append(Double(i - 1) + phase)
            }
            XCTAssertGreaterThan(crossings.count, 100)
            let duration = try XCTUnwrap(crossings.last) - XCTUnwrap(crossings.first)
            XCTAssertEqual(Double(crossings.count - 1) * rate / duration, 437.25, accuracy: 0.02)
        }
    }

    func testANativeLiveBendMovesOnlyItsAddressedVoiceInTheRenderedChord() throws {
        var tune = try song([[]])
        for (parameter, value): (SynthParameter, Double) in [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)] {
            try Command.setInstrumentParameter(tune.tracks[0], key: parameter.key.rawValue, value: value).apply(to: &tune.project)
        }
        let engine = core()
        publish(tune.project, to: engine)
        engine.playLive(slot: 0, status: 0x90, 69, 100, noteOwner: 11)
        engine.playLive(slot: 0, status: 0x90, 81, 100, noteOwner: 22)
        engine.bendLiveNote(slot: 0, pitch: 81, owner: 11, value: 0)
        engine.bendLiveNote(slot: 0, pitch: 69, owner: 11, value: .max)
        _ = render(engine, frames: 24_000)
        let samples = render(engine, frames: 24_000).left
        func amplitude(at frequency: Double) -> Double {
            var real = 0.0, imaginary = 0.0
            let increment = 2 * .pi * frequency / rate
            for (i, sample) in samples.enumerated() {
                let phase = increment * Double(i)
                real += Double(sample) * cos(phase)
                imaginary += Double(sample) * sin(phase)
            }
            return 2 * hypot(real, imaginary) / Double(samples.count)
        }
        let shifted = amplitude(at: 493.8833)
        let unchanged = amplitude(at: 880)
        XCTAssertGreaterThan(shifted, 0.005)
        XCTAssertGreaterThan(unchanged, 0.005)
        XCTAssertLessThan(amplitude(at: 440), shifted * 0.03, "the first key moved")
        XCTAssertLessThan(amplitude(at: 783.9909), unchanged * 0.03, "the wrong owner cannot lower the second key")
        XCTAssertLessThan(amplitude(at: 987.7666), unchanged * 0.03, "this was not a channel-wide bend")
    }

    func testNativePressureAndBrightnessAreAudibleOnlyOnTheirAddressedStrike() throws {
        var tune = try song([[]])
        for (parameter, value): (SynthParameter, Double) in [(.waveform, 0), (.cutoff, 200), (.resonance, 0.05), (.filterAmount, 0)] {
            try Command.setInstrumentParameter(tune.tracks[0], key: parameter.key.rawValue, value: value).apply(to: &tune.project)
        }

        // Read the addressed gesture from the same UMP words delivered to a native input port.
        // The other note shares its channel and the control sends the same key in a different group.
        func chord(_ words: [(UInt32, UInt32)]) throws -> [Float] {
            let engine = core()
            publish(tune.project, to: engine)
            for key: UInt8 in [69, 81] {
                let strike = try XCTUnwrap(UMP.Message(0x4592_0000 | UInt32(key) << 8, 0xa000_0000))
                engine.playLive(slot: 0, status: 0x92, key, 80, noteOwner: strike.liveNoteOwner(source: 8, key: key))
            }
            for (first, second) in words {
                let message = try XCTUnwrap(UMP.Message(first, second))
                let addressed = try XCTUnwrap(message.noteExpression)
                engine.applyLiveNoteExpression(addressed.expression, slot: 0, pitch: addressed.key,
                                               owner: message.liveNoteOwner(source: 8, key: addressed.key))
            }
            _ = render(engine, frames: 12_000)
            return render(engine, frames: 12_000).left
        }
        func amplitude(_ samples: [Float], at frequency: Double) -> Double {
            var real = 0.0, imaginary = 0.0
            for (i, sample) in samples.enumerated() {
                let phase = 2 * .pi * frequency * Double(i) / rate
                real += Double(sample) * cos(phase)
                imaginary += Double(sample) * sin(phase)
            }
            return 2 * hypot(real, imaginary) / Double(samples.count)
        }
        let reference = try chord([])
        let pressure = try chord([(0x45a2_4500, .max)])
        let bright = try chord([(0x4502_454a, .max)])
        let dark = try chord([(0x4502_454a, 0)])
        let lower = amplitude(reference, at: 440), upper = amplitude(reference, at: 880)
        XCTAssertGreaterThan(lower, 0.001)
        XCTAssertGreaterThan(upper, 0.001)
        XCTAssertEqual(amplitude(pressure, at: 440) / lower, 1.4125, accuracy: 0.02)
        XCTAssertGreaterThan(amplitude(bright, at: 440), lower * 1.2)
        XCTAssertLessThan(amplitude(dark, at: 440), lower * 0.25)
        for samples in [pressure, bright, dark] {
            XCTAssertEqual(amplitude(samples, at: 880) / upper, 1, accuracy: 0.025)
        }
        XCTAssertEqual(try chord([(0x47a2_4500, .max), (0x4702_454a, 0)]), reference)
        XCTAssertEqual(try chord([(0x45a2_4500, 0), (0x4502_454a, 0x8000_0000)]), reference)
        XCTAssertEqual(try chord([(0x45a2_4500, .max), (0x4502_454a, 0), (0x45f2_4501, 0)]), reference)
        XCTAssertEqual(try chord([(0x45a2_4500, .max), (0x45f2_4502, 0), (0x45a2_4500, 0)]), pressure)
    }

    /// A live event the ring had no room for may have been a key's release: then everything
    /// sounding ends, so the key is not left hanging.
    func testAKeyWhoseReleaseWasLostInAFullRingDoesNotHang() throws {
        let tune = try song([[]])
        let engine = core()
        publish(tune.project, to: engine)
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        XCTAssertNotNil(firstSound(render(engine, frames: 1_024).left), "the key sounds")
        // More controller moves than the ring holds arrive before the next block, then the release.
        for step in 0..<1_100 { engine.playLive(slot: 0, status: 0xB0, 1, UInt8(step % 128)) }
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "the lost release left nothing hanging")
    }

    /// The modulation wheel played live reaches the track's synth (S-16b): a sine at A4 with the
    /// filter open holds 440 Hz, and the wheel all the way up swings it ±50 cents —
    /// 440 · 2^(∓50/1200) = 427.5 … 452.9 Hz (`PolySynth.vibratoRange`).
    func testTheModulationWheelPlayedLiveSwingsTheTracksSynth() throws {
        var s = try song([[]])
        let sine: [(SynthParameter, Double)] = [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)]
        for (parameter, value) in sine {
            try Command.setInstrumentParameter(s.tracks[0], key: parameter.key.rawValue, value: value).apply(to: &s.project)
        }
        let engine = core()
        publish(s.project, to: engine)
        engine.playLive(slot: 0, status: 0x90, 69, 127)
        _ = render(engine, frames: 24_000)
        let held = cycleFrequencies(render(engine, frames: 24_000).left)
        XCTAssertFalse(held.isEmpty)
        XCTAssertTrue(held.allSatisfy { (439...441).contains($0) }, "no wheel, no vibrato")

        engine.playLive(slot: 0, status: 0xB0, 1, 127)
        _ = render(engine, frames: 24_000)
        let swung = cycleFrequencies(render(engine, frames: 96_000).left)
        let low = try XCTUnwrap(swung.min()), high = try XCTUnwrap(swung.max())
        XCTAssertTrue((425.5...429.5).contains(low), "\(low)")
        XCTAssertTrue((451...455).contains(high), "\(high)")
    }

    /// The frequency of every whole cycle, from one rising zero crossing to the next.
    private func cycleFrequencies(_ samples: [Float]) -> [Float] {
        var rising: [Float] = []
        for i in 1..<samples.count where samples[i - 1] < 0 && samples[i] >= 0 {
            rising.append(Float(i - 1) + -samples[i - 1] / (samples[i] - samples[i - 1]))
        }
        return zip(rising, rising.dropFirst()).map { Float(rate) / ($1 - $0) }
    }

    func testANoteStartsOnItsSample() throws {
        let s = try song([[Note(pitch: 60, start: 960, length: 960)]])
        let core = core()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 48_000)
        // Beat 2 at 120 BPM is 0.5 s = sample 24 000; a saw starts at zero, so allow two samples.
        let first = try XCTUnwrap(firstSound(out.left))
        XCTAssertTrue((24_000...24_002).contains(first), "\(first)")
    }

    func testTheOutputDoesNotDependOnTheBlockSize() throws {
        let notes = [Note(pitch: 48, start: 0, length: 700), Note(pitch: 55, start: 333, length: 2_000),
                     Note(pitch: 62, start: 1_920, length: 480)]
        var outputs: [[Float]] = []
        for block in [64, 256, 1_000, 4_096] {
            let s = try song([notes])
            let core = core()
            publish(s.project, to: core)
            core.play()
            outputs.append(render(core, frames: 72_000, block: block).left)
        }
        for other in outputs.dropFirst() {
            XCTAssertEqual(other, outputs[0])
        }
    }

    func testNothingPlaysUntilPlayAndStopRewinds() throws {
        let s = try song([[Note(pitch: 60, start: 0, length: 9_600)]])
        let core = core()
        publish(s.project, to: core)
        XCTAssertNil(firstSound(render(core, frames: 4_800).left))
        XCTAssertEqual(core.positionSample, 0)
        core.play()
        _ = render(core, frames: 4_800)
        XCTAssertEqual(core.positionSample, 4_800)
        core.stop()
        _ = render(core, frames: 48_000)               // the release rings out
        XCTAssertEqual(core.positionSample, 0)
        XCTAssertNil(firstSound(render(core, frames: 4_800).left))
    }

    func testTheSongLoopWrapsOnItsSampleAndPlaysEveryPassAlike() throws {
        // Two bars at 120 BPM are 192 000 samples; the note on beat 2 sounds at 24 000 in every
        // pass, and its release has long rung out before the next one begins.
        let passLength = 192_000
        let s = try song([[Note(pitch: 60, start: 960, length: 480)]])
        let core = core()
        publish(s.project, to: core)
        core.setLoop(0..<(2 * bar))
        core.play()
        let out = render(core, frames: 3 * passLength + 4_800).left
        for pass in 0..<3 {
            let base = pass * passLength
            let window = Array(out[base..<(base + passLength)])
            let first = try XCTUnwrap(firstSound(window), "pass \(pass)")
            XCTAssertTrue((24_000...24_002).contains(first), "pass \(pass): \(first)")
        }
        XCTAssertEqual(core.positionSample, 4_800)
    }

    func testTheLoopWrapDoesNotDependOnTheBlockSize() throws {
        // The second note crosses the loop's end, so the wrap must release it on the same sample
        // whatever the buffer size.
        let notes = [Note(pitch: 48, start: 0, length: 700), Note(pitch: 55, start: 3_000, length: 1_500)]
        var outputs: [[Float]] = []
        for block in [64, 256, 1_000, 4_096] {
            let s = try song([notes])
            let core = core()
            publish(s.project, to: core)
            core.setLoop(0..<bar)
            core.play()
            outputs.append(render(core, frames: 3 * 96_000 + 1_234, block: block).left)
        }
        for other in outputs.dropFirst() {
            XCTAssertEqual(other, outputs[0])
        }
    }

    func testRecordingWaitsForPlayAndCountInAndStopsAtPause() throws {
        let project = Project(tempo: 120)
        let core = core()
        publish(project, to: core)
        XCTAssertFalse(core.acceptsRecordedInput)
        let cue = try XCTUnwrap(CountIn(bars: 1, at: 0, tempoMap: project.tempoMap,
                                        meterMap: project.meterMap, sampleRate: rate))
        core.startCountIn(cue)
        XCTAssertFalse(core.acceptsRecordedInput)
        _ = render(core, frames: 95_744)
        XCTAssertFalse(core.acceptsRecordedInput)
        _ = render(core, frames: 512, block: 512)
        XCTAssertTrue(core.acceptsRecordedInput)
        XCTAssertEqual(core.countInLeadFrames, 256)
        core.pause()
        XCTAssertFalse(core.acceptsRecordedInput)
        core.play()
        XCTAssertTrue(core.acceptsRecordedInput)
    }

    func testPendingLoopWrapUsesTheIncomingTempoAndHonoursLoopOff() throws {
        for keepLoop in [true, false] {
            var s = try song([[]])
            let core = core()
            publish(s.project, to: core)
            core.setLoop(bar..<(2 * bar))
            core.play()
            _ = render(core, frames: 192_000)
            XCTAssertEqual(core.positionSample, 192_000)
            if keepLoop {
                try Command.setTempo(bpm: 60).apply(to: &s.project)
                publish(s.project, to: core)
            } else {
                core.setLoop(nil)
            }
            // In the new map bar two starts at 192000. With loop off we just run on.
            _ = render(core, frames: 512)
            XCTAssertEqual(core.wrapCount, keepLoop ? 1 : 0)
            XCTAssertEqual(core.positionSample, 192_512, "keep loop: \(keepLoop)")
        }
    }

    func testSwitchingTheLoopOffLetsTheSongRunOn() throws {
        let s = try song([[]])
        let core = core()
        publish(s.project, to: core)
        core.setLoop(0..<bar)
        core.setLoop(nil)
        core.play()
        _ = render(core, frames: 120_000)
        XCTAssertEqual(core.positionSample, 120_000)
    }

    /// A timecode chase over a running loop: the sender stands past the loop's end, the chase puts
    /// the song there, and a running loop folds it straight back — far beyond the tolerance, so the
    /// chase jumps again, every quarter frame, and never locks. With the loop resting while the
    /// sender runs (`LoopRecording.loopRuns`), the song stays with the sender: no correction.
    func testATimecodeChaseIsNotThrownOffByTheSongLoop() throws {
        let s = try song([[]])
        let chase = MTCChase(start: Timecode(hours: 0, minutes: 0, seconds: 0, frames: 0))
        let meter = s.project.meterMap
        let sender = 3.0                                  // one bar is 2 s at 120 BPM
        var corrections: [MTCChase.Correction] = []
        for timecodeRuns in [false, true] {
            let core = core()
            publish(s.project, to: core)
            let runs = LoopRecording.loopRuns(isOn: true, freeTake: false, over: 0..<bar, meter: meter,
                                              timecodeRuns: timecodeRuns)
            core.setLoop(runs ? 0..<bar : nil)
            core.seek(toSample: Int64(sender * rate))
            core.play()
            _ = render(core, frames: 4_800)
            let heard = Double(core.positionSample) / rate
            corrections.append(chase.correction(gap: sender + 0.1 - heard))
        }
        XCTAssertEqual(corrections[0], .relocate, "the running loop folds the song off the sender")
        XCTAssertEqual(corrections[1], .nudge(seconds: 0), "resting, the song is where the sender is")
    }

    func testMuteSoloAndPanShapeTheMix() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 9_600)], [Note(pitch: 67, start: 0, length: 9_600)]])
        let core = core()

        try Command.setMute(s.tracks[0], true).apply(to: &s.project)
        try Command.setMute(s.tracks[1], true).apply(to: &s.project)
        publish(s.project, to: core)
        core.play()
        XCTAssertNil(firstSound(render(core, frames: 9_600).left), "both muted")

        try Command.setMute(s.tracks[0], false).apply(to: &s.project)
        try Command.setMute(s.tracks[1], false).apply(to: &s.project)
        try Command.setSolo(s.tracks[0], true).apply(to: &s.project)
        try Command.setPan(.track(s.tracks[0]), pan: -1).apply(to: &s.project)
        core.stop()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 9_600)
        XCTAssertNotNil(firstSound(out.left), "the solo plays")
        XCTAssertNil(firstSound(out.right), "hard left, and the other track is not soloed")
    }

    func testARoutedTrackPlaysOnItsOwnPairPastTheMasterAndFallsBackWithoutOne() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 9_600)], [Note(pitch: 64, start: 0, length: 9_600)]])
        try Command.setOutput(s.tracks[1], channel: 2).apply(to: &s.project)
        try Command.setVolume(.master, db: MixerStrip.volumeRange.lowerBound).apply(to: &s.project)

        let routed = core()
        publish(s.project, to: routed, outputChannels: 4)
        routed.play()
        let out = render(routed, frames: 4_800, channels: 4)
        XCTAssertNil(firstSound(out[0]), "the master is down, and the routed track does not pass through it")
        XCTAssertNil(firstSound(out[1]))
        XCTAssertNotNil(firstSound(out[2]), "outputs 3/4 carry the routed track at its own fader")
        XCTAssertNotNil(firstSound(out[3]))

        let stereo = core()
        publish(s.project, to: stereo, outputChannels: 2)
        stereo.play()
        let folded = render(stereo, frames: 4_800, channels: 2)
        XCTAssertNil(firstSound(folded[0]), "without outputs 3/4 the track plays in the master mix, which is down")

        let mono = core()
        try Command.setVolume(.master, db: 0).apply(to: &s.project)
        publish(s.project, to: mono, outputChannels: 1)
        mono.play()
        XCTAssertNotNil(firstSound(render(mono, frames: 4_800, channels: 1)[0]), "one channel gets the mix")
    }

    /// Clock out switched on mid-song sends the clocks from there, not every clock since the
    /// play started (A10 review): at 120 BPM a clock is due every 1,000 samples, so 480 frames
    /// hold at most one.
    func testClockOutSwitchedOnMidSongSendsNoBurst() throws {
        let s = try song([[]])
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 48_000)
        engine.setClockOutEnabled(true)
        _ = render(engine, frames: 480, block: 480)
        var clocks = 0
        while let message = engine.clockOut.pop() {
            if message.status == 0xF8 { clocks += 1 }
        }
        XCTAssertLessThanOrEqual(clocks, 1)
    }

    func testSeekBetweenSixteenthsResumesClockAtTheNextRepresentablePosition() throws {
        for (start, boundary) in [(3_000, 6_000), (5_999, 6_000), (6_000, 6_000), (6_001, 12_000)] {
            let engine = core()
            publish(Project(tempo: 120), to: engine)
            engine.setClockOutEnabled(true)
            engine.play()
            _ = render(engine, frames: 512)
            while engine.clockOut.pop() != nil {}
            engine.seek(toSample: Int64(start))
            _ = render(engine, frames: 6_144, block: 6_144)
            let messages = Array(sequence(state: engine.clockOut) { $0.pop() })
            XCTAssertEqual(messages.first?.status, 0xFC)
            XCTAssertEqual(messages.first?.frame, 0)
            let resumed = messages.dropFirst().prefix(3)
            XCTAssertEqual(resumed.map(\.status), [0xF2, 0xFB, 0xF8])
            XCTAssertEqual(resumed.first?.bytes, [0xF2, UInt8(boundary / 6_000), 0])
            XCTAssertEqual(resumed.map(\.frame), Array(repeating: boundary - start, count: 3))
        }
    }

    func testStopBeforeFirstRepresentableSixteenthCancelsClockResume() throws {
        let engine = core()
        publish(Project(tempo: 120), to: engine)
        engine.setClockOutEnabled(true)
        engine.seek(toSample: 3_000)
        engine.play()
        _ = render(engine, frames: 1_024)
        XCTAssertNil(engine.clockOut.pop())
        engine.pause()
        _ = render(engine, frames: 8_192)
        XCTAssertEqual(engine.clockOut.pop()?.status, 0xFC)
        XCTAssertNil(engine.clockOut.pop())
    }

    func testMIDIClockStartsTicks24PerQuarterAndRepositionsOnASeek() throws {
        let s = try song([[]])
        let engine = core()
        publish(s.project, to: engine)
        _ = render(engine, frames: 4_800)
        XCTAssertNil(engine.clockOut.pop(), "nothing is timed until clock out is on")

        engine.setClockOutEnabled(true)
        engine.play()
        _ = render(engine, frames: 48_000, block: 48_000)
        var messages: [TimedMIDIMessage] = []
        while let message = engine.clockOut.pop() { messages.append(message) }
        XCTAssertEqual(messages.first?.status, 0xFA, "playing from the top is a Start")
        let clocks = messages.filter { $0.status == 0xF8 }
        // 120 BPM: a quarter is 24 000 samples, a clock every 1 000.
        XCTAssertEqual(clocks.count, 48)
        XCTAssertEqual(clocks.prefix(3).map(\.frame), [0, 1_000, 2_000])

        engine.seek(toSample: 96_000)                  // bar 2 = sixteenth 16
        _ = render(engine, frames: 256)
        let repositioned = Array(sequence(state: engine.clockOut) { $0.pop() }.prefix(3))
        XCTAssertEqual(repositioned.map(\.status), [0xFC, 0xF2, 0xFB])
        XCTAssertEqual(repositioned[1].bytes, [0xF2, 16, 0])

        engine.stop()
        while engine.clockOut.pop() != nil {}
        _ = render(engine, frames: 256)
        XCTAssertEqual(engine.clockOut.pop()?.status, 0xFC)
        XCTAssertNil(engine.clockOut.pop(), "no clock while stopped")
    }

    func testRemovingLastMPETrackReleasesAHeldNoteExactlyOnce() throws {
        let s = try song([[Note(pitch: 60, start: 0, length: 960)]])
        let engine = core()
        var assigner = SlotAssigner(capacity: engine.slotCapacity)
        assigner.update(for: s.project)
        publish(s.project, to: engine)
        engine.setNoteOut(slot: try XCTUnwrap(assigner.slots[s.tracks[0]]))
        engine.play()
        _ = render(engine, frames: 128)
        var heardOn = false
        while let event = engine.noteOut.pop() { if event.status == 0x90 { heardOn = true } }
        XCTAssertTrue(heardOn)
        engine.setNoteOut(slot: nil)
        _ = render(engine, frames: 256)
        XCTAssertEqual(engine.noteOut.pop()?.bytes, [0xB0, 123, 0])
        _ = render(engine, frames: 256)
        XCTAssertNil(engine.noteOut.pop())
    }

    /// MPE out's source (W5b): only the chosen slot's notes are timed into `noteOut`, at their
    /// sample, live keys included; a stop sends its all-notes-off; nothing while none is chosen.
    func testNoteOutCarriesOnlyTheChosenSlotsNotesAndItsRelease() throws {
        let s = try song([[Note(pitch: 60, start: 960, length: 960)], [Note(pitch: 72, start: 0, length: 960)]])
        var assigner = SlotAssigner(capacity: EngineCore(sampleRate: rate).slotCapacity)
        assigner.update(for: s.project)
        let chosen = try XCTUnwrap(assigner.slots[s.tracks[0]])
        let other = try XCTUnwrap(assigner.slots[s.tracks[1]])
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 48_000)
        XCTAssertNil(engine.noteOut.pop(), "nothing is timed while no slot is chosen")

        engine.stop()
        engine.seek(toSample: 0)
        _ = render(engine, frames: 256)
        engine.setNoteOut(slot: chosen)
        while engine.noteOut.pop() != nil {}
        engine.play()
        _ = render(engine, frames: 48_000, block: 48_000)
        var heard: [TimedMIDIMessage] = []
        while let message = engine.noteOut.pop() { heard.append(message) }
        let notes = heard.filter { $0.status == 0x90 || $0.status == 0x80 }
        // 120 BPM, 960 ticks a quarter: tick 960 is sample 24 000, its end at 48 000 is not yet.
        XCTAssertEqual(notes.map(\.status), [0x90])
        XCTAssertEqual(notes.first?.data1, 60)
        XCTAssertEqual(notes.first?.frame, 24_000)
        XCTAssertFalse(heard.contains { $0.data1 == 72 }, "the other slot's note stays out")

        engine.playLive(slot: chosen, status: 0x90, 64, 90)
        engine.playLive(slot: other, status: 0x90, 65, 90)
        engine.stop()
        _ = render(engine, frames: 256)
        heard.removeAll()
        while let message = engine.noteOut.pop() { heard.append(message) }
        XCTAssertTrue(heard.contains { $0.status == 0x90 && $0.data1 == 64 }, "a live key of the slot")
        XCTAssertFalse(heard.contains { $0.data1 == 65 })
        XCTAssertTrue(heard.contains { $0.bytes == [0xB0, 123, 0] }, "the stop releases the zone")

        engine.setNoteOut(slot: nil)
        engine.playLive(slot: chosen, status: 0x90, 67, 90)
        _ = render(engine, frames: 256)
        XCTAssertNil(engine.noteOut.pop())
        XCTAssertEqual(TimedMIDIMessage(hostTime: 0, frame: 0, status: 0xD1, data1: 5, data2: 0).bytes, [0xD1, 5])
    }

    /// The note out's ring holds 2,048 messages; one that does not fit is dropped, and a dropped
    /// release would leave its note hanging on the device. The drop is told to the sender, once,
    /// which then ends every note (render audit 2026-11-25, B4).
    func testANoteOutMessageThatDoesNotFitIsToldToTheSender() throws {
        let s = try song([[Note(pitch: 60, start: 0, length: 960)]])
        var assigner = SlotAssigner(capacity: EngineCore(sampleRate: rate).slotCapacity)
        assigner.update(for: s.project)
        let slot = try XCTUnwrap(assigner.slots[s.tracks[0]])
        let engine = core()
        publish(s.project, to: engine)
        engine.setNoteOut(slot: slot)
        _ = render(engine, frames: 256)
        XCTAssertFalse(engine.takeNoteOutDropped(), "nothing dropped yet")
        for _ in 0..<30 {
            for pitch in 0..<50 {
                engine.playLive(slot: slot, status: 0x90, UInt8(pitch), 90)
                engine.playLive(slot: slot, status: 0x80, UInt8(pitch), 0)
            }
            _ = render(engine, frames: 256)
        }
        XCTAssertTrue(engine.takeNoteOutDropped(), "3,000 messages into 2,048 places that nobody drained")
        XCTAssertFalse(engine.takeNoteOutDropped(), "told once")
        var drained = 0
        while engine.noteOut.pop() != nil { drained += 1 }
        XCTAssertEqual(drained, engine.noteOut.capacity, "the ring kept what fitted")
    }

    func testALaunchedClipLoopsFromTheNextBarAndStopsOnABar() throws {
        var s = try song([[]])
        let loop = ClipID()
        try Command.createClip(track: s.tracks[0], id: loop, name: "L", length: bar).apply(to: &s.project)
        try Command.addNotes(loop, [Note(pitch: 60, start: 0, length: 480)]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)

        // 120 BPM in 4/4: a bar is 96 000 samples.
        engine.launch(slot: 0, .launch(loop))
        let wait = render(engine, frames: 100_800 - 256)
        let start = try XCTUnwrap(firstSound(wait.left), "the clip starts on the next bar")
        XCTAssertTrue((96_000 - 256...96_002 - 256).contains(start), "\(start)")
        _ = render(engine, frames: 192_000 - 100_800)
        XCTAssertNotNil(firstSound(render(engine, frames: 4_800).left), "and plays again on the bar after: it loops")

        engine.launch(slot: 0, .stop)
        _ = render(engine, frames: 288_000 - 196_800)
        _ = render(engine, frames: 96_000)              // the last note rings out
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "stopped on the bar: no further pass")

        engine.launch(slot: 0, .backToArrangement)
        _ = render(engine, frames: 256)
        let states = Array(sequence(state: engine.launchReports) { $0.pop() }).map(\.state)
        XCTAssertEqual(states, [.queued, .playing, .stopped, .arrangement])
    }

    /// A clip only waiting for its bar is called off by a stop, or by the transport stopping, and
    /// the core says which: the session view and a Launchpad stop showing it queued (audit
    /// 2026-10-23).
    func testAStopCallsOffAQueuedClipAndSaysSo() throws {
        var s = try song([[]])
        let loop = ClipID()
        try Command.createClip(track: s.tracks[0], id: loop, name: "L", length: bar).apply(to: &s.project)
        try Command.addNotes(loop, [Note(pitch: 60, start: 0, length: 480)]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)

        engine.launch(slot: 0, .launch(loop))
        _ = render(engine, frames: 256)
        engine.launch(slot: 0, .stop)
        XCTAssertNil(firstSound(render(engine, frames: 100_800 - 512).left), "the queued clip never starts")
        let stopped = Array(sequence(state: engine.launchReports) { $0.pop() })
        XCTAssertEqual(stopped.map(\.state), [.queued, .stopped])
        XCTAssertEqual(stopped.last?.clip, loop, "the stop names the clip it called off")

        engine.launch(slot: 0, .launch(loop))
        _ = render(engine, frames: 256)
        engine.stop()
        _ = render(engine, frames: 256)
        let halted = Array(sequence(state: engine.launchReports) { $0.pop() })
        XCTAssertEqual(halted.map(\.state), [.queued, .stopped], "the transport stopping calls it off too")
        XCTAssertEqual(halted.last?.clip, loop)
    }

    /// A queued clip's report names the tick it will launch on, fixed when it was queued: the
    /// session counts down to that tick, not to a boundary it works out again from the playhead.
    func testAQueuedReportCarriesTheBoundaryItWaitsFor() throws {
        var s = try song([[]])
        let loop = ClipID()
        try Command.createClip(track: s.tracks[0], id: loop, name: "L", length: bar).apply(to: &s.project)
        try Command.addNotes(loop, [Note(pitch: 60, start: 0, length: 480)]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 256)

        engine.launch(slot: 0, .launch(loop))
        _ = render(engine, frames: 256)
        let reports = Array(sequence(state: engine.launchReports) { $0.pop() })
        XCTAssertEqual(reports.map(\.state), [.queued])
        XCTAssertEqual(reports.first?.tick, bar, "queued in bar 1 with the one-bar quantum: it starts on bar 2")
        XCTAssertEqual(reports.first?.clip, loop)
    }

    func testANoteAfterATempoChangeLandsWhereTheMapSays() throws {
        var s = try song([[Note(pitch: 60, start: bar + 960, length: 480)]])
        try Command.setTempoChange(at: bar, bpm: 60).apply(to: &s.project)
        let core = core()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 160_000)
        // One bar at 120 (2 s = 96 000) plus one quarter at 60 (1 s = 48 000).
        let first = try XCTUnwrap(firstSound(out.left))
        XCTAssertTrue((144_000...144_002).contains(first), "\(first)")
    }

    /// A core whose click is on, at the level these energies were measured at (−10.5 dB): since
    /// 2026-11-19 the click starts off and at −24 dB, and these tests ask where it falls, not how loud.
    private func clickingCore() -> EngineCore {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(true)
        core.setClickLevel(0.3)
        return core
    }

    /// The click starts off, and switched on it plays quietly: its downbeat peaks at the standard
    /// level, −24 dB, and at the level chosen after that (2026-11-19).
    func testTheClickStartsOffAndQuiet() throws {
        let s = try song([[]])
        let silent = EngineCore(sampleRate: rate)
        publish(s.project, to: silent)
        silent.play()
        XCTAssertNil(firstSound(render(silent, frames: 4_800).left), "off until it is switched on")
        let quiet = EngineCore(sampleRate: rate)
        quiet.setClickEnabled(true)
        publish(s.project, to: quiet)
        quiet.play()
        let standard = ClickLevel.gain(decibels: ClickLevel.standard)
        let peak = render(quiet, frames: 4_800).left.map { Swift.abs($0) }.max() ?? 0
        XCTAssertLessThanOrEqual(peak, standard * 1.001)
        XCTAssertGreaterThan(peak, standard * 0.9)
        let loud = EngineCore(sampleRate: rate)
        loud.setClickEnabled(true)
        loud.setClickLevel(ClickLevel.gain(decibels: -6))
        publish(s.project, to: loud)
        loud.play()
        let louder = render(loud, frames: 4_800).left.map { Swift.abs($0) }.max() ?? 0
        XCTAssertGreaterThan(louder, standard * 4, "−6 dB is 18 dB above the standard level")
        XCTAssertEqual(ClickLevel.title(-24), "\u{2212}24 dB")
        XCTAssertEqual(ClickLevel.gain(decibels: .nan), standard, "not a number is the standard level")
    }

    /// A chosen click sound plays on the beat at the click's level, for at most
    /// `ClickSound.maximumSeconds`, and nil gives the sine burst back (2026-11-19).
    func testAChosenClickSoundPlaysOnTheBeatAndTheBuiltInOneComesBack() throws {
        let s = try song([[]])
        let core = clickingCore()
        let steady = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.5, count: 48_000), sampleRate: rate))
        core.clickSound.set(steady)
        publish(s.project, to: core)
        core.play()
        let first = render(core, frames: 24_000).left
        XCTAssertEqual(first[4_800], 0.15, accuracy: 0.002, "the downbeat plays the sample at the click's level (0.5 × 0.3)")
        let cut = Int(ClickSound.maximumSeconds * rate)
        XCTAssertEqual(first[cut + 100], 0, "the click stops after its stretch")
        XCTAssertGreaterThanOrEqual(first.min() ?? -1, 0, "the steady sample never swings like the sine")
        core.clickSound.set(nil)
        let next = render(core, frames: 2_400).left
        XCTAssertLessThan(next.min() ?? 0, 0, "the next beat plays the sine burst again")
        XCTAssertEqual(core.clickSound.heldSounds, 1, "only the sound the render thread plays is kept")
    }

    /// A tick shorter than the cut plays whole and at full level: only a cut end fades.
    func testAShortClickSoundPlaysAtFullLevel() throws {
        let s = try song([[]])
        let core = clickingCore()
        let tick = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0.5, count: 144), sampleRate: rate))
        core.clickSound.set(tick)
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 480).left
        XCTAssertEqual(out[72], 0.15, accuracy: 0.002, "3 ms of tick at the click's level, no fade over it")
        XCTAssertEqual(out[200], 0, "and nothing after it")
    }

    func testTheClickFallsOnTheBeatsAndAccentsTheDownbeat() throws {
        let s = try song([[]])
        let core = clickingCore()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 96_000).left
        func energy(_ range: Range<Int>) -> Float { out[range].reduce(0) { $0 + $1 * $1 } }
        XCTAssertGreaterThan(energy(0..<1_440), 1)
        XCTAssertGreaterThan(energy(24_000..<25_440), 0.1)
        XCTAssertEqual(energy(12_000..<23_990), 0)
        XCTAssertGreaterThan(energy(0..<1_440), energy(24_000..<25_440))
    }

    /// The click follows a ramp: each beat sounds on the sample the integrated map gives it,
    /// and between two beats it is silent — an accelerando's beats come closer and closer.
    func testTheClickFollowsATempoRamp() throws {
        var s = try song([[]])
        try Command.setTempoChange(at: 2 * bar, bpm: 240).apply(to: &s.project)
        try Command.setTempoCurve(at: 2 * bar, curve: .linear).apply(to: &s.project)
        let core = clickingCore()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 200_000).left
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let beats = (0...10).map { Int(time.sample(at: Tick($0) * 960)) }
        for (index, beat) in beats.enumerated() {
            let first = try XCTUnwrap(firstSound(Array(out[beat...])), "beat \(index)")
            XCTAssertLessThanOrEqual(first, 2, "beat \(index) sounds on its own sample \(beat)")
            guard index > 0 else { continue }
            XCTAssertEqual(out[(beat - 64)..<beat].reduce(0) { $0 + $1 * $1 }, 0, "silent just before beat \(index)")
        }
        let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }
        XCTAssertEqual(gaps.prefix(8).map { $0 }, gaps.prefix(8).sorted(by: >), "the beats of the ramp come closer")
        XCTAssertEqual(gaps[8], 12_000, "after the ramp, 240 BPM")
    }

    /// One bar of 4/4, then 3/4: the click accents beats 1, 5, 8 and 11 — every bar line of the
    /// meter — and keeps the quarter beat across the change.
    func testTheClickAccentsTheBarLinesOfEachTimeSignature() throws {
        var s = try song([[]])
        try Command.setTimeSignatureChange(at: bar, TimeSignature(3, 4)).apply(to: &s.project)
        let core = clickingCore()
        publish(s.project, to: core)
        core.play()
        let out = render(core, frames: 12 * 24_000).left
        let energies = (0..<12).map { (beat: Int) -> Float in
            out[(beat * 24_000)..<(beat * 24_000 + 1_440)].reduce(0) { $0 + $1 * $1 }
        }
        let accented: Set<Int> = [0, 4, 7, 10]
        let quiet = energies.enumerated().filter { !accented.contains($0.offset) }.map(\.element)
        XCTAssertTrue(quiet.allSatisfy { $0 > 0.1 }, "every beat clicks: \(energies)")
        for beat in accented {
            XCTAssertGreaterThan(energies[beat], quiet.max() ?? 0, "beat \(beat + 1) is a downbeat")
        }
        XCTAssertEqual(out[(24_000 + 1_440)..<47_990].reduce(0) { $0 + $1 * $1 }, 0, "silent between beats")
    }

    /// A clip launched in a 7/8 bar waits for that bar's line, not for 4/4's.
    func testALaunchWaitsForTheBarLineOfTheMeterPlaying() throws {
        var s = try song([[]])
        try Command.setTimeSignatureChange(at: bar, TimeSignature(7, 8)).apply(to: &s.project)
        let loop = ClipID()
        try Command.createClip(track: s.tracks[0], id: loop, name: "L", length: bar).apply(to: &s.project)
        try Command.addNotes(loop, [Note(pitch: 60, start: 0, length: 240)]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 96_000 + 4_800)        // into the first bar of 7/8
        engine.launch(slot: 0, .launch(loop))
        // 7/8 at 120 BPM: 3 360 ticks = 84 000 samples; the next bar line is at 180 000.
        let wait = render(engine, frames: 90_000)
        let start = try XCTUnwrap(firstSound(wait.left))
        XCTAssertTrue((180_000 - 100_800...180_002 - 100_800).contains(start), "\(start + 100_800)")
    }

    /// A hosted unit is told the signature and downbeat of the bar it is in.
    func testAHostedUnitIsToldTheBarOfTheMeterPlaying() throws {
        var s = try song([[]])
        try Command.setTimeSignatureChange(at: bar, TimeSignature(7, 8)).apply(to: &s.project)
        let recorder = TransportRecorder(sampleRate: rate)
        let engine = core()
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, masterEffects: [recorder]))
        engine.play()
        _ = render(engine, frames: 96_000 + 84_000 + 4_800)   // in the second bar of 7/8
        let playing = try XCTUnwrap(recorder.last)
        XCTAssertEqual(playing.numerator, 7)
        XCTAssertEqual(playing.denominator, 8)
        XCTAssertEqual(playing.downbeat, Double(bar + 3_360) / Double(MusicalTime.ticksPerQuarter), accuracy: 1e-9)
    }

    /// While the song loops, a hosted unit is told the loop as its cycle, in beats; once the loop
    /// is off, no cycle.
    func testAHostedUnitIsToldTheSongLoopAsItsCycle() throws {
        let s = try song([[]])
        let recorder = TransportRecorder(sampleRate: rate)
        let engine = core()
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, masterEffects: [recorder]))
        let quarter = MusicalTime.ticksPerQuarter
        engine.setLoop((4 * quarter)..<(8 * quarter))
        engine.play()
        _ = render(engine, frames: 4_800)
        let looping = try XCTUnwrap(recorder.last)
        XCTAssertTrue(looping.isCycling)
        XCTAssertEqual(looping.cycleStart, 4)
        XCTAssertEqual(looping.cycleEnd, 8)

        engine.setLoop(nil)
        _ = render(engine, frames: 256)
        let free = try XCTUnwrap(recorder.last)
        XCTAssertFalse(free.isCycling)
        XCTAssertEqual(free.cycleEnd, 0)
    }

    /// A new snapshot while a ramp plays — a note added, the same map — leaves the playhead
    /// where it is; a ramp edited mid-way keeps the bar and beat, as a step change does.
    func testANewSnapshotInsideARampIsNotATempoJump() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 240)]])
        try Command.setTempoChange(at: 4 * bar, bpm: 180).apply(to: &s.project)
        try Command.setTempoCurve(at: 4 * bar, curve: .linear).apply(to: &s.project)
        let core = core()
        publish(s.project, to: core)
        core.play()
        _ = render(core, frames: 100_000)
        XCTAssertEqual(core.positionSample, 100_000)
        let clip = try XCTUnwrap(s.project.tracks.first?.clips.first?.id)
        try Command.addNotes(clip, [Note(pitch: 64, start: 2 * bar, length: 240)]).apply(to: &s.project)
        publish(s.project, to: core)
        _ = render(core, frames: 256)
        XCTAssertEqual(core.positionSample, 100_256, "same map: no re-seek")

        let before = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate).position(atSample: core.positionSample)
        try Command.setTempoChange(at: 4 * bar, bpm: 90).apply(to: &s.project)
        publish(s.project, to: core)
        _ = render(core, frames: 1)
        let after = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        XCTAssertEqual(after.position(atSample: core.positionSample - 1), before, accuracy: 1 / after.samplesPerTick(at: Tick(before)),
                       "the ramp turned into a ritardando, and the song stays on its tick")
    }

    /// The click is for the musician, not the mix: it reaches the output but never the master
    /// inserts, so a master compressor does not duck on every beat (audit 2026-10-23).
    func testTheClickBypassesTheMasterInserts() throws {
        let s = try song([[]])
        let silencer = Silencer(sampleRate: rate)
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(true)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, masterEffects: [silencer]))
        engine.play()
        let out = render(engine, frames: 4_800).left
        XCTAssertNotNil(firstSound(out), "the downbeat's click is heard")
        XCTAssertEqual(silencer.heardPeak, 0, "and never went through the master insert")
    }

    /// A hosted Audio Unit asks its host for the tempo, the beat and the transport — a synced
    /// delay or an arpeggiator follows them. Before each render call it is told where the song is
    /// at that call's first sample (audit 2026-10-23).
    func testAHostedUnitIsToldTheTempoTheBeatAndThePlayState() throws {
        let s = try song([[]], tempo: 95)
        let recorder = TransportRecorder(sampleRate: rate)
        let engine = core()
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, masterEffects: [recorder]))
        _ = render(engine, frames: 256)
        let stopped = try XCTUnwrap(recorder.last)
        XCTAssertFalse(stopped.isPlaying)
        XCTAssertEqual(stopped.tempo, 95)
        XCTAssertEqual(stopped.beat, 0)

        engine.play()
        _ = render(engine, frames: 256)
        XCTAssertEqual(recorder.last?.changed, true, "the start is news")
        _ = render(engine, frames: 47_744)
        XCTAssertEqual(recorder.last?.changed, false, "a block that only runs on is not")

        let start = engine.positionSample
        _ = render(engine, frames: 256)
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let playing = try XCTUnwrap(recorder.last)
        XCTAssertTrue(playing.isPlaying)
        XCTAssertEqual(playing.tempo, 95)
        XCTAssertEqual(playing.numerator, 4)
        XCTAssertEqual(playing.denominator, 4)
        XCTAssertEqual(playing.sample, Double(start))
        XCTAssertEqual(playing.beat, time.position(atSample: start) / Double(MusicalTime.ticksPerQuarter), accuracy: 1e-9)
        XCTAssertGreaterThan(playing.beat, 1, "a second at 95 BPM is past the second beat")
        XCTAssertEqual(playing.downbeat, 0, "still in the first bar")
        let nextBeat = Tick(playing.beat.rounded(.up)) * MusicalTime.ticksPerQuarter
        XCTAssertEqual(Int64(playing.samplesToNextBeat), time.sample(at: nextBeat) - start)

        engine.pause()
        _ = render(engine, frames: 256)
        XCTAssertEqual(recorder.last?.isPlaying, false)
        XCTAssertEqual(recorder.last?.changed, true, "the stop is news too")
    }

    /// The host's beat and tempo count quarter notes, and so does the distance to the next beat:
    /// in 6/8 it is the next quarter, not the next eighth (review 2026-10-23). At 120 BPM a
    /// quarter is 24,000 samples; at sample 4,864 the next quarter is 19,136 samples away and the
    /// next eighth only 7,136.
    func testInSixEightTheNextBeatIsTheNextQuarter() throws {
        var s = try song([[]], tempo: 120)
        try Command.setTimeSignature(TimeSignature(6, 8)).apply(to: &s.project)
        let recorder = TransportRecorder(sampleRate: rate)
        let engine = core()
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                      sampleRate: rate, generation: 1, masterEffects: [recorder]))
        engine.play()
        _ = render(engine, frames: 4_864)
        _ = render(engine, frames: 256)
        let playing = try XCTUnwrap(recorder.last)
        XCTAssertEqual(playing.numerator, 6)
        XCTAssertEqual(playing.denominator, 8)
        XCTAssertEqual(playing.samplesToNextBeat, 19_136)
    }

    func testEditingWhilePlayingKeepsTimeAndNeverHangsANote() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 8 * bar)]])
        let core = core()
        publish(s.project, to: core)
        core.play()
        _ = render(core, frames: 24_000)
        // Delete the sounding note mid-way: it must release, and time must run on.
        let clip = try XCTUnwrap(s.project.tracks[0].clips.first)
        try Command.removeNotes(clip.id, clip.notes.map(\.id)).apply(to: &s.project)
        publish(s.project, to: core)
        _ = render(core, frames: 48_000)
        XCTAssertEqual(core.positionSample, 72_000)
        XCTAssertNil(firstSound(render(core, frames: 4_800).left))
    }

    func testATempoChangeWhilePlayingKeepsTheSongWhereItIs() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: bar)]])
        let core = core()
        publish(s.project, to: core)
        core.play()
        _ = render(core, frames: 48_000)                  // one second at 120 BPM: beat 2
        let before = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate).position(atSample: core.positionSample)
        try Command.setTempo(bpm: 90).apply(to: &s.project)
        publish(s.project, to: core)
        _ = render(core, frames: 256)
        let after = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate).position(atSample: core.positionSample)
        let block = 256 * 90 * Double(MusicalTime.ticksPerQuarter) / (60 * rate)
        XCTAssertEqual(after - before, block, accuracy: 1, "the song moved on by one block, not by the tempo ratio")
    }

    /// A tempo change that lands on the very sample a note ends still ends it (ultra-audit A10 —
    /// a followed MIDI clock changes the tempo every few beats). 120 → 120.5 BPM puts tick 1,920
    /// at 47,800.83 samples: the playhead used to round to 47,801, one sample past the note-off,
    /// and recounting the cursor from there skipped it as played — the note hung.
    func testATempoChangeOnTheSampleANoteEndsStillEndsIt() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 2 * MusicalTime.ticksPerQuarter)]])
        let engine = core()
        var revisions = EventRevisions()
        func publishKeepingNotes() {
            let plan = PlaybackPlan(compiling: s.project)
            var slots = SlotAssigner(capacity: engine.slotCapacity)
            slots.update(for: s.project)
            generation += 1
            engine.publish(EngineSnapshot(plan: plan, project: s.project, slots: slots.slots, sampleRate: rate,
                                          generation: generation, revisions: revisions.update(for: plan)))
        }
        publishKeepingNotes()
        engine.play()
        _ = render(engine, frames: 48_000, block: 480)    // exactly to tick 1,920: the note-off is next
        XCTAssertEqual(engine.positionSample, 48_000)
        try Command.setTempo(bpm: 120.5).apply(to: &s.project)
        publishKeepingNotes()
        _ = render(engine, frames: 48_000)                // longer than the release
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "the note ended")
    }

    /// A deleted track fades out instead of stopping mid-wave (ultra-audit A9). Published the way
    /// the app publishes — one slot map, one revision counter — the bridge plays it muted, its
    /// mixer ramps over one 256-frame chunk, and only then the song without it. Its synth plays a
    /// sine with the filter open, so a cut would step by the wave itself, while the sine's own
    /// steepest step is 2π · 131 Hz / 48 kHz ≈ 1.7 % of its peak and the ramp adds 1/256 ≈ 0.4 %.
    func testADeletedTrackFadesOutThroughTheBridgeInsteadOfStopping() throws {
        var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)], [Note(pitch: 55, start: 0, length: 8 * bar)]])
        let gone = s.tracks[0]
        let sine: [(SynthParameter, Double)] = [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)]
        for track in s.tracks {
            for (parameter, value) in sine {
                try Command.setInstrumentParameter(track, key: parameter.key.rawValue, value: value).apply(to: &s.project)
            }
        }
        try Command.setMute(s.tracks[1], true).apply(to: &s.project)   // only the deleted track is heard
        let engine = core()
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        var revisions = EventRevisions()
        func publishLikeTheApp(_ project: Project) {
            let plan = PlaybackPlan(compiling: project)
            slots.update(for: project)
            generation += 1
            engine.publish(EngineSnapshot(plan: plan, project: project, slots: slots.slots, sampleRate: rate,
                                          generation: generation, revisions: revisions.update(for: plan)))
        }
        publishLikeTheApp(s.project)
        engine.play()
        let before = render(engine, frames: 9_600)
        let peak = before.left[4_800...].map { Swift.abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.01, "the note sounds")

        var after = s.project
        try Command.removeTrack(gone).apply(to: &after)
        let bridge = try XCTUnwrap(CutFade.bridge(from: s.project, to: after))
        XCTAssertEqual(bridge.tracks.map(\.id), s.project.tracks.map(\.id), "back in at its old place")
        XCTAssertEqual(bridge.tracks.first?.mixer.isMuted, true)
        XCTAssertNil(CutFade.bridge(from: after, to: after), "nothing cut, no bridge")
        publishLikeTheApp(bridge)
        let fading = render(engine, frames: 2_400)
        publishLikeTheApp(after)
        let rest = render(engine, frames: 2_400)

        let joined = Array(before.left.suffix(256)) + fading.left + rest.left
        let steepest = zip(joined.dropFirst(), joined).map { Swift.abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(steepest, peak * 0.05, "no step where the track left")
        XCTAssertNil(firstSound(Array(fading.left.suffix(2_000))), "silent before it is removed")
        XCTAssertNil(firstSound(rest.left))
    }

    func testANudgeMovesThePlayheadWithoutStoppingAHeldNote() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let core = core()
        publish(s.project, to: core)
        core.play()
        _ = render(core, frames: 4_800)
        let before = core.positionSample
        core.nudge(bySamples: -24)
        let out = render(core, frames: 4_800)
        XCTAssertGreaterThan(rms(out.left[4_000...]), 0.001, "the held note sounds on")
        XCTAssertEqual(core.positionSample, before + 4_800 - 24)
        core.nudge(bySamples: -1_000_000)
        _ = render(core, frames: 256)
        XCTAssertEqual(core.positionSample, 256, "never before the top of the song")
    }

    func testTheTimelineAnchorTellsWhereTheSongStoodAtTheBuffersHostTime() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let core = core()
        publish(s.project, to: core)
        var left = [Float](repeating: 0, count: 512), right = left
        func block(hostTime: UInt64) {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    core.render(frameCount: 512, left: a, right: b, hostTime: hostTime)
                }
            }
        }
        block(hostTime: 1_000)
        XCTAssertNil(core.timelineAnchor(), "stopped")
        core.play()
        block(hostTime: 2_000)
        block(hostTime: 3_000)
        let anchor = try XCTUnwrap(core.timelineAnchor())
        XCTAssertEqual(anchor.hostTime, 3_000)
        XCTAssertEqual(anchor.frames, 512)
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        XCTAssertEqual(anchor.tick, time.position(atSample: core.positionSample), accuracy: 1e-9)
        XCTAssertEqual(anchor.samplesPerTick, rate * 60 / (120 * Double(MusicalTime.ticksPerQuarter)), accuracy: 1e-9)
        block(hostTime: 0)
        XCTAssertNil(core.timelineAnchor(), "no host time, no anchor")

        let before = core.positionSample
        core.jump(bySamples: -256)
        block(hostTime: 4_000)
        XCTAssertEqual(core.positionSample, before - 256 + 512, "a jump is relative to where the playhead is")
    }

    /// The speaker plays a buffer the output latency after the render: about a quarter of a second
    /// on Bluetooth headphones. Right after a start, what sounds is the start; right after a seek
    /// or the loop's wrap, it is the line the song left. A light or a picture that read the new
    /// line back from the anchor would show the stretch before it for that long: the cue before the
    /// loop, the bar before the start. A clock is kept in phase with the new line at once.
    func testWhatSoundsAfterAJumpIsTheLineTheSongLeft() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let core = core()
        publish(s.project, to: core)
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let perTick = time.samplesPerTick(at: 0)
        let latency = 12_000.0
        var left = [Float](repeating: 0, count: 512), right = left
        var host: UInt64 = 1_000
        func block() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    core.render(frameCount: 512, left: a, right: b, hostTime: host)
                }
            }
            host += 512
        }

        // A start from bar 3: nothing played before its first frame, so the start sounds.
        core.seek(toSample: time.sample(at: 2 * bar))
        core.play()
        block()
        var anchor = try XCTUnwrap(core.timelineAnchor())
        let start = Double(2 * bar)
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -512 - latency).tick, start, accuracy: 1e-6)
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -256).tick, start + 256 / perTick, accuracy: 1e-6)
        XCTAssertLessThan(anchor.onLine(samplesAfterBuffer: -512 - latency).tick, start)

        // Long after the start nothing jumped: what sounds is the line.
        for _ in 0..<40 { block() }
        anchor = try XCTUnwrap(core.timelineAnchor())
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -latency).tick,
                       anchor.onLine(samplesAfterBuffer: -latency).tick, accuracy: 1e-9)

        // A seek while playing: until the speaker reaches the new place, the old one sounds.
        let wasAt = anchor.tick
        let target = Double(6 * bar)
        core.seek(toSample: time.sample(at: 6 * bar))
        block()
        anchor = try XCTUnwrap(core.timelineAnchor())
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -512 - latency).tick, wasAt - latency / perTick, accuracy: 1e-6)
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -100).tick, target + 412 / perTick, accuracy: 1e-6)

        // The loop's wrap inside a buffer: the end of the pass before sounds, not the bar before the loop.
        core.setLoop(0..<bar)
        core.seek(toSample: 0)
        let loopEnd = time.sample(at: bar)
        let blocks = Int(loopEnd / 512) + 1
        for _ in 0..<blocks { block() }
        let afterWrap = Int64(blocks * 512) - loopEnd
        XCTAssertEqual(core.positionSample, afterWrap, "the wrap fell inside the last buffer")
        anchor = try XCTUnwrap(core.timelineAnchor())
        let heard = anchor.sounding(samplesAfterBuffer: -latency).tick
        XCTAssertEqual(heard, Double(bar) - (latency - Double(afterWrap)) / perTick, accuracy: 1e-6)
        XCTAssertGreaterThan(heard, 0, "never before the loop")
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -1).tick, (Double(afterWrap) - 1) / perTick, accuracy: 1e-6)
        XCTAssertLessThan(anchor.onLine(samplesAfterBuffer: -latency).tick, 0, "the line itself reaches back before the loop")
    }

    /// Two jumps inside the output latency: a cue pressed twice in a row, or a seek right after the
    /// loop's wrap. What sounds goes back through both lines the song left, in the order they
    /// played, and never along a line the song did not play (the bar before the first cue).
    func testTwoJumpsInsideTheOutputLatencySoundInTheOrderTheyPlayed() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let core = core()
        publish(s.project, to: core)
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let perTick = time.samplesPerTick(at: 0)
        var left = [Float](repeating: 0, count: 512), right = left
        var host: UInt64 = 1_000
        func block() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    core.render(frameCount: 512, left: a, right: b, hostTime: host)
                }
            }
            host += 512
        }
        core.play()
        for _ in 0..<40 { block() }
        let firstLineEnd = try XCTUnwrap(core.timelineAnchor()).tick
        core.seek(toSample: time.sample(at: 6 * bar))
        block()
        core.seek(toSample: time.sample(at: 2 * bar))
        block()
        let anchor = try XCTUnwrap(core.timelineAnchor())
        XCTAssertEqual(anchor.departures.count, 2, "both lines left are kept")
        XCTAssertEqual(anchor.departures.map(\.frames), [512, 40 * 512] as [Int64])
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -256).tick, Double(2 * bar) + 256 / perTick, accuracy: 1e-6)
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -612).tick, Double(6 * bar) + 412 / perTick, accuracy: 1e-6,
                       "the second cue sounds for its one buffer")
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -1_124).tick, firstLineEnd - 100 / perTick, accuracy: 1e-6,
                       "before the second cue began, the first line sounds, not the bar before the second cue")
        XCTAssertEqual(anchor.sounding(samplesAfterBuffer: -12_000).tick, firstLineEnd - (12_000 - 1_024) / perTick,
                       accuracy: 1e-6)
    }

    /// A loop shorter than the output latency wraps several times before the speaker plays the
    /// first wrap. What sounds is every pass in turn, inside the loop, exactly where the render
    /// played it: at a wired latency, at 150 ms and at the 250 ms of Bluetooth headphones, and at
    /// every buffer size, also when the loop wraps more than once inside one buffer.
    func testALoopShorterThanTheOutputLatencySoundsEachPassInTurn() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let perTick = time.samplesPerTick(at: 0)
        let loopTicks: Tick = 120
        let loopFrames = time.sample(at: loopTicks)
        XCTAssertEqual(loopFrames, 3_000, "an eighth of a quarter at 120 BPM")
        let played: Int64 = 24_576
        for size in [64, 512, 1_024, 4_096] {
            let core = core()
            publish(s.project, to: core)
            core.setLoop(0..<loopTicks)
            core.seek(toSample: 0)
            core.play()
            var left = [Float](repeating: 0, count: size), right = left
            var host: UInt64 = 1_000
            for _ in 0..<(Int(played) / size) {
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        guard let a = l.baseAddress, let b = r.baseAddress else { return }
                        core.render(frameCount: size, left: a, right: b, hostTime: host)
                    }
                }
                host += UInt64(size)
            }
            let anchor = try XCTUnwrap(core.timelineAnchor())
            for latency in [256, 7_200, 12_000] {
                for back in stride(from: 1, through: latency, by: 37) {
                    let frame = played - Int64(back)
                    let expected = Double(frame % loopFrames) / perTick
                    let heard = anchor.sounding(samplesAfterBuffer: -Double(back)).tick
                    XCTAssertEqual(heard, expected, accuracy: 1e-6, "buffer \(size), latency \(latency), \(back) back")
                    XCTAssertTrue((-1e-9...Double(loopTicks) + 1e-9).contains(heard), "inside the loop")
                }
            }
        }
    }

    /// A loop shorter than an eighth of the output latency wraps more often than the anchor keeps
    /// lines. Back through the lines kept it is exact; before them it holds on the first frame of
    /// the oldest line kept, the loop's start: never outside the loop, never a number that is not
    /// one. A start in the meantime forgets every line, since nothing played before it.
    func testMoreWrapsThanTheAnchorKeepsHoldInsideTheLoop() throws {
        let s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let time = TimeConversion(tempoMap: s.project.tempoMap, sampleRate: rate)
        let perTick = time.samplesPerTick(at: 0)
        let loopTicks: Tick = 24
        let loopFrames = time.sample(at: loopTicks)
        let core = core()
        publish(s.project, to: core)
        core.setLoop(0..<loopTicks)
        core.seek(toSample: 0)
        core.play()
        var left = [Float](repeating: 0, count: 512), right = left
        var host: UInt64 = 1_000
        func block() {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    core.render(frameCount: 512, left: a, right: b, hostTime: host)
                }
            }
            host += 512
        }
        for _ in 0..<60 { block() }
        let played: Int64 = 60 * 512
        let anchor = try XCTUnwrap(core.timelineAnchor())
        XCTAssertEqual(anchor.departures.count, EngineCore.departureCapacity)
        let traced = anchor.framesOnLine + anchor.departures.reduce(0) { $0 + $1.frames }
        XCTAssertLessThan(traced, 12_000, "the latency reaches past the lines kept")
        for back in 1...12_000 {
            let heard = anchor.sounding(samplesAfterBuffer: -Double(back)).tick
            XCTAssertTrue(heard.isFinite)
            XCTAssertTrue((-1e-9...Double(loopTicks) + 1e-9).contains(heard), "\(back) back: \(heard)")
            if Int64(back) <= traced {
                XCTAssertEqual(heard, Double((played - Int64(back)) % loopFrames) / perTick, accuracy: 1e-6)
            } else {
                XCTAssertEqual(heard, 0, accuracy: 1e-9, "held on the oldest line's first frame")
            }
        }
        core.stop()
        block()
        core.play()
        block()
        XCTAssertEqual(try XCTUnwrap(core.timelineAnchor()).departures, [], "a start forgets the lines")
    }

    /// The diagnostic log's sign of life: every render call counts once, stopped or playing,
    /// stereo or multichannel, however many chunks it takes.
    func testEveryRenderCallIsCountedOnceWhateverItsSize() throws {
        let s = try song([[Note(pitch: 60, start: 0, length: 9_600)]])
        let engine = core()
        XCTAssertEqual(engine.renderCount, 0, "a fresh core has rendered nothing")
        publish(s.project, to: engine)
        _ = render(engine, frames: 2_560, block: 256)
        XCTAssertEqual(engine.renderCount, 10, "ten stereo calls while stopped")
        engine.play()
        _ = render(engine, frames: 512, channels: 4)
        XCTAssertEqual(engine.renderCount, 11, "the multichannel call counts too")
        let long = EngineCore.maximumFrames * 2 + 100
        _ = render(engine, frames: long, block: long)
        XCTAssertEqual(engine.renderCount, 12, "a call longer than one chunk is still one call")
    }

    func testAFaderMoveWhilePlayingKeepsAHeldNote() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 8 * bar)]])
        let engine = core()
        var revisions = EventRevisions()
        func publishKeepingNotes() {
            let plan = PlaybackPlan(compiling: s.project)
            var slots = SlotAssigner(capacity: engine.slotCapacity)
            slots.update(for: s.project)
            generation += 1
            engine.publish(EngineSnapshot(plan: plan, project: s.project, slots: slots.slots, sampleRate: rate,
                                          generation: generation, revisions: revisions.update(for: plan)))
        }
        publishKeepingNotes()
        engine.play()
        _ = render(engine, frames: 24_000)
        try Command.setVolume(.track(s.tracks[0]), db: -6).apply(to: &s.project)
        publishKeepingNotes()
        _ = render(engine, frames: 48_000)                // longer than the release: a cut note would be gone
        XCTAssertNotNil(firstSound(render(engine, frames: 4_800).left), "the note held through the fader move")

        let clip = try XCTUnwrap(s.project.tracks[0].clips.first)
        try Command.removeNotes(clip.id, clip.notes.map(\.id)).apply(to: &s.project)
        publishKeepingNotes()
        _ = render(engine, frames: 48_000)
        XCTAssertNil(firstSound(render(engine, frames: 4_800).left), "deleting the note still releases it")
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    func testAVolumeLaneFadesTheTrackOut() throws {
        var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        try Command.setAutomation(.volume(s.tracks[0]), points: [
            AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: bar, value: MixerStrip.volumeRange.lowerBound),
        ]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        let out = render(engine, frames: 110_000).left   // a bar is 96 000 samples
        let early = rms(out[4_800..<14_400]), late = rms(out[80_000..<90_000]), after = rms(out[100_000..<110_000])
        XCTAssertGreaterThan(early, 0.005, "sounding (the classic engine's trim is −4.2 dB)")
        XCTAssertLessThan(late, early * 0.5, "the level falls along the lane")
        XCTAssertEqual(after, 0, "and holds the lane's last value, silence")
    }

    /// Stop sends the playhead home, but the release rings out at the gain it was playing at: a
    /// fade-in at bar 1 does not cut it (audit 2026-10-23).
    func testAfterStopTheTailRingsOutAtTheGainWhereItStopped() throws {
        var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        try Command.setAutomation(.volume(s.tracks[0]), points: [
            AutomationPoint(tick: 0, value: MixerStrip.volumeRange.lowerBound), AutomationPoint(tick: bar / 4, value: 0),
        ]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 2 * 96_000)
        engine.stop()
        let after = render(engine, frames: 4 * 512, block: 512).left
        XCTAssertGreaterThan(rms(after[1_024..<2_048]), 0.001, "the release still sounds after the first chunk")
    }

    /// The tails ring out where the song stopped, but a key played after Stop is new sound: it is
    /// heard at the playhead's level, bar 1 at 0 dB, not in the silence the song stopped in
    /// (review 2026-10-23).
    func testALiveNoteAfterStopIsHeardAtThePlayheadsLevel() throws {
        var s = try song([[]])
        try Command.setAutomation(.volume(s.tracks[0]), points: [
            AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: bar, value: MixerStrip.volumeRange.lowerBound),
        ]).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 2 * 96_000)        // bar 3, where the lane holds silence
        engine.stop()
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        let heard = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(heard[2_400..<4_800]), 0.01, "the key sounds at bar 1's level")
    }

    /// A key played after Stop moves only its own lane to the playhead's gains: another track's
    /// release, under a fade-in at bar 1, keeps ringing at the gain it stopped at (second night
    /// review, 2026-10-23 — the key used to end the hold for the whole mix).
    func testALiveNoteAfterStopLeavesTheOtherTracksTailsAlone() throws {
        var levels: [Float] = []
        for playsKey in [false, true] {
            var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)], []])
            try Command.setAutomation(.volume(s.tracks[0]), points: [
                AutomationPoint(tick: 0, value: MixerStrip.volumeRange.lowerBound), AutomationPoint(tick: bar / 4, value: 0),
            ]).apply(to: &s.project)
            // The second track is silent, so what is heard is the first track's tail alone.
            try Command.setVolume(.track(s.tracks[1]), db: MixerStrip.volumeRange.lowerBound).apply(to: &s.project)
            let engine = core()
            publish(s.project, to: engine)
            engine.play()
            _ = render(engine, frames: 2 * 96_000)
            engine.stop()
            _ = render(engine, frames: 1_024, block: 512)
            if playsKey { engine.playLive(slot: 1, status: 0x90, 60, 100) }
            let after = render(engine, frames: 2_048, block: 512).left
            levels.append(rms(after[1_024..<2_048]))
        }
        XCTAssertGreaterThan(levels[0], 0.001, "the release rings after Stop")
        XCTAssertGreaterThan(levels[1], levels[0] * 0.5, "and a key on another track does not cut it")
    }

    /// A return carries the song's tails and a key played after Stop at once, and one fader gain
    /// cannot serve both: the return stays at the level where the song stopped — here the silence
    /// its lane fell to — so the key's send is not heard through it, until a seek (or Play) lets the
    /// return follow the playhead again (third night review, 2026-10-23: a stated choice).
    func testAKeyAfterStopGoesThroughTheReturnAtTheLevelWhereTheSongStopped() throws {
        var s = try song([[]])
        let verb = TrackID()
        try Command.addTrack(id: verb, name: "Return", kind: .returnTrack, index: nil).apply(to: &s.project)
        try Command.setSend(track: s.tracks[0], to: verb, db: 0).apply(to: &s.project)
        try Command.setAutomation(.volume(verb), points: [
            AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: bar, value: MixerStrip.volumeRange.lowerBound),
        ]).apply(to: &s.project)
        // The return on solo: what is heard is the send alone.
        try Command.setSolo(verb, true).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 2 * 96_000)        // bar 3, where the return's lane holds silence
        engine.stop()
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        let held = render(engine, frames: 4_800).left
        XCTAssertLessThan(rms(held[2_400..<4_800]), 0.000_1, "the return stays where the song stopped")
        // A seek moves the transport, which lets the held key go; the next key is heard through it.
        engine.seek(toSample: 0)
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x90, 62, 100)
        let followed = render(engine, frames: 4_800).left
        XCTAssertGreaterThan(rms(followed[2_400..<4_800]), 0.01, "a seek lets it follow the playhead, bar 1 at 0 dB")
    }

    func testACutoffLaneShapesTheSynth() throws {
        var open = try song([[Note(pitch: 48, start: 0, length: 4 * bar)]])
        var closed = open
        try Command.setAutomation(ParameterAddress(.track(closed.tracks[0]), SynthParameter.cutoff.key),
                                  points: [AutomationPoint(tick: 0, value: 20)]).apply(to: &closed.project)
        try Command.setInstrumentParameter(open.tracks[0], key: SynthParameter.cutoff.key.rawValue, value: 18_000)
            .apply(to: &open.project)
        var levels: [Float] = []
        for tune in [open, closed] {
            let engine = core()
            publish(tune.project, to: engine)
            engine.play()
            levels.append(rms(render(engine, frames: 48_000).left[24_000..<48_000]))
        }
        XCTAssertLessThan(levels[1], levels[0] * 0.5, "the lane, not the stored cutoff, sets the filter")
    }

    func testAWaveformLaneHoldsEachChoiceUntilItsNextPoint() throws {
        var base = try song([[Note(pitch: 48, start: 0, length: 4 * bar)]])
        try Command.setInstrumentParameter(base.tracks[0], key: SynthParameter.waveform.key.rawValue, value: 0)
            .apply(to: &base.project)
        // Both carry a lane, so the engine splits both renders at the same automation stops and
        // the only difference left is the value the lane gives before its second point.
        let address = ParameterAddress(.track(base.tracks[0]), SynthParameter.waveform.key)
        var flat = base, held = base
        try Command.setAutomation(address, points: [AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: 2 * bar, value: 0)])
            .apply(to: &flat.project)
        try Command.setAutomation(address, points: [AutomationPoint(tick: 0, value: 0), AutomationPoint(tick: 2 * bar, value: 3)])
            .apply(to: &held.project)
        var outputs: [[Float]] = []
        for tune in [flat, held] {
            let engine = core()
            publish(tune.project, to: engine)
            engine.play()
            outputs.append(render(engine, frames: 144_000).left)   // a bar and a half, before the point
        }
        let difference = zip(outputs[0], outputs[1]).map { Swift.abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(difference, 1e-6, "sine up to the point: a line would turn to saw a third of the way there")
    }

    func testAMuteRampsDownOverOneChunkInsteadOfClicking() throws {
        var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 24_000)
        try Command.setMute(s.tracks[0], true).apply(to: &s.project)
        publish(s.project, to: engine)
        let chunk = render(engine, frames: 512, block: 512).left
        XCTAssertGreaterThan(rms(chunk[0..<64]), rms(chunk[448..<512]) * 4, "the level falls across the chunk")
        XCTAssertNotNil(firstSound(chunk), "it does not vanish at the first sample")
        XCTAssertNil(firstSound(render(engine, frames: 512, block: 512).left), "and is silent after it")
    }

    /// A muted track's send to a return fades out over one chunk like its dry path, instead of
    /// stepping to silence in one sample for a delay on the return to repeat as clicks, and an
    /// unmuted one fades back in from silence (audit 2026-10-23).
    func testAMutedSendRampsDownAndAnUnmutedOneRampsUp() throws {
        var s = try song([[Note(pitch: 48, start: 0, length: 8 * bar)]])
        let verb = TrackID()
        try Command.addTrack(id: verb, name: "Return", kind: .returnTrack, index: nil).apply(to: &s.project)
        try Command.setSend(track: s.tracks[0], to: verb, db: 0).apply(to: &s.project)
        // The return on solo: what is heard is the send alone.
        try Command.setSolo(verb, true).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        _ = render(engine, frames: 24_000)

        try Command.setMute(s.tracks[0], true).apply(to: &s.project)
        publish(s.project, to: engine)
        let down = render(engine, frames: 512, block: 512).left
        XCTAssertNotNil(firstSound(Array(down[0..<64])), "the send does not vanish at the first sample")
        XCTAssertGreaterThan(rms(down[0..<64]), rms(down[448..<512]) * 4, "it falls across the chunk")
        XCTAssertNil(firstSound(render(engine, frames: 512, block: 512).left), "and is silent after it")

        try Command.setMute(s.tracks[0], false).apply(to: &s.project)
        publish(s.project, to: engine)
        let up = render(engine, frames: 512, block: 512).left
        XCTAssertLessThan(rms(up[0..<64]), rms(up[448..<512]), "it comes back from silence, not at full level")
    }

    func testFaderGainsFollowTheMixerLaw() {
        XCTAssertEqual(EngineSnapshot.linear(MixerStrip.volumeRange.lowerBound), 0)
        XCTAssertEqual(EngineSnapshot.linear(0), 1, accuracy: 1e-6)
        XCTAssertEqual(EngineSnapshot.linear(-6), 0.501, accuracy: 1e-3)
        XCTAssertEqual(EngineSnapshot.linear(.nan), 0)
        let (l, r) = EngineSnapshot.gains(track: MixerStrip(), master: MixerStrip())
        XCTAssertEqual(l, r, accuracy: 1e-6)
        XCTAssertEqual(l * l + r * r, 1, accuracy: 1e-5)   // constant power
    }

    func testSlotsStayWithTheirTrackAndAreReused() throws {
        var project = Project()
        let a = TrackID(), b = TrackID(), c = TrackID()
        for id in [a, b] { try Command.addTrack(id: id, name: "x", kind: .instrument, index: nil).apply(to: &project) }
        try Command.addTrack(id: TrackID(), name: "audio", kind: .audio, index: nil).apply(to: &project)
        var slots = SlotAssigner(capacity: 2)
        slots.update(for: project)
        let slotB = slots.slots[b]
        XCTAssertEqual(slots.slots.count, 2)

        try Command.removeTrack(a).apply(to: &project)
        try Command.addTrack(id: c, name: "y", kind: .instrument, index: 0).apply(to: &project)
        slots.update(for: project)
        XCTAssertEqual(slots.slots[b], slotB)
        XCTAssertNotNil(slots.slots[c])
        XCTAssertNotEqual(slots.slots[c], slotB)

        try Command.addTrack(id: TrackID(), name: "z", kind: .instrument, index: nil).apply(to: &project)
        slots.update(for: project)
        XCTAssertEqual(slots.slots.count, 2, "beyond capacity a track gets no slot")
    }

    func testAnInstrumentGetsASlotEvenWhenAudioTracksTookThemFirst() throws {
        var project = Project()
        let first = TrackID(), second = TrackID(), keys = TrackID()
        for id in [first, second] { try Command.addTrack(id: id, name: "a", kind: .audio, index: nil).apply(to: &project) }
        var slots = SlotAssigner(capacity: 2)
        slots.update(for: project)
        XCTAssertEqual(slots.slots.count, 2)

        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        slots.update(for: project)
        XCTAssertNotNil(slots.slots[keys], "an instrument without a slot would be silent")
        XCTAssertNotNil(slots.slots[first], "the earlier audio track keeps its slot")
        XCTAssertNil(slots.slots[second], "the last audio track gives its slot up; its regions still play")
        XCTAssertEqual(Set(slots.slots.values).count, slots.slots.count, "no slot is shared")
    }

    func testALaneBeyondThePreallocatedSlotsIsDroppedNotIndexed() throws {
        let s = try song([[Note(pitch: 60, start: 0, length: 960)], [Note(pitch: 64, start: 0, length: 960)]])
        let engine = EngineCore(sampleRate: rate, slotCapacity: 1)
        engine.setClickEnabled(false)
        // Slots assigned for a larger engine: the second track gets slot 1, which this engine lacks.
        var slots = SlotAssigner(capacity: 8)
        slots.update(for: s.project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project,
                                      slots: slots.slots, sampleRate: rate, generation: 1))
        engine.play()
        let out = render(engine, frames: 4_800).left
        XCTAssertNotNil(firstSound(out), "the track in slot 0 still plays")
        XCTAssertTrue(out.allSatisfy(\.isFinite))
    }

    func testADrumTrackPlaysTheKitAndOnlyKitNotes() throws {
        // Kick on the downbeat; middle C is not in the drum map and must stay silent.
        var s = try song([[Note(pitch: 36, start: 0, length: 240), Note(pitch: 60, start: bar, length: 240)]])
        try Command.setInstrumentDevice(s.tracks[0], .drums).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        engine.play()
        let beat = Int(rate / 2)
        let out = render(engine, frames: 8 * beat)
        XCTAssertEqual(firstSound(out.left), 0, "the kick starts on its sample")
        let kick = out.left[0..<beat].reduce(Float(0)) { Swift.max($0, Swift.abs($1)) }
        XCTAssertGreaterThan(kick, 0.05)
        // The kick has died away (−60 dB) by 2.3 s; bar 2 from 2 s holds only a C.
        let afterKickTail = out.left[(5 * beat)...].reduce(Float(0)) { Swift.max($0, Swift.abs($1)) }
        XCTAssertEqual(afterKickTail, 0, "the kit ignores a note outside the drum map")
    }

    /// MIDI panic (controller 120, all sound off) stops a drum track at once (ultra-audit A8) —
    /// a kick is still ringing a few milliseconds after it was hit, so silence here is the panic.
    func testAPanicSilencesADrumTrackAtOnce() throws {
        var s = try song([[]])
        try Command.setInstrumentDevice(s.tracks[0], .drums).apply(to: &s.project)
        let engine = core()
        publish(s.project, to: engine)
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0x99, 36, 120)
        XCTAssertNotNil(firstSound(render(engine, frames: 256).left), "the kick sounds")
        engine.playLive(slot: 0, status: 0xB9, 120, 0)
        XCTAssertNil(firstSound(render(engine, frames: 1_024).left), "all sound off silences the kit")
    }

    func testSwitchingTheInstrumentChangesTheSoundOfTheSameNotes() throws {
        var s = try song([[Note(pitch: 38, start: 0, length: 960)]])
        let synth = core()
        publish(s.project, to: synth)
        synth.play()
        let synthOut = render(synth, frames: 9_600).left
        try Command.setInstrumentDevice(s.tracks[0], .drums).apply(to: &s.project)
        let drums = core()
        publish(s.project, to: drums)
        drums.play()
        let drumOut = render(drums, frames: 9_600).left
        XCTAssertNotNil(firstSound(drumOut))
        XCTAssertNotEqual(synthOut, drumOut)
    }

    func testASamplerTrackPlaysItsLoadedSampleAndIsSilentWithoutOne() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 960)]])
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 4_800, sampleRate: rate)
        try Command.addMedia(media).apply(to: &s.project)
        try Command.setInstrumentDevice(s.tracks[0], .sampler).apply(to: &s.project)
        try Command.setInstrumentSample(s.tracks[0], media.id).apply(to: &s.project)
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 4_800), sampleRate: rate, rootPitch: 60))

        var slots = SlotAssigner(capacity: 32)
        slots.update(for: s.project)
        let plan = PlaybackPlan(compiling: s.project)

        let loaded = core()
        loaded.publish(EngineSnapshot(plan: plan, project: s.project, slots: slots.slots, sampleRate: rate,
                                      generation: 1, samples: [media.id: buffer]))
        loaded.play()
        let out = render(loaded, frames: 9_600).left
        XCTAssertEqual(firstSound(out), 0)
        XCTAssertGreaterThan(out[2_000], 0.05, "the sample sounds while the note is held")
        XCTAssertEqual(out[6_000], 0, "a 0.1 s sample ends after 0.1 s")

        let missing = core()
        missing.publish(EngineSnapshot(plan: plan, project: s.project, slots: slots.slots, sampleRate: rate, generation: 1))
        missing.play()
        XCTAssertNil(firstSound(render(missing, frames: 4_800).left), "a file that is not loaded stays silent")
    }

    /// The song's sampler values reach the kernel: a root key an octave up plays C4 an octave down,
    /// at half speed, so a 0.1 s sample lasts 0.2 s; a level of zero is silence.
    func testASamplerTrackPlaysTheRootKeyAndLevelTheSongStores() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 960)]])
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 4_800, sampleRate: rate)
        try Command.addMedia(media).apply(to: &s.project)
        try Command.setInstrumentDevice(s.tracks[0], .sampler).apply(to: &s.project)
        try Command.setInstrumentSample(s.tracks[0], media.id).apply(to: &s.project)
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 4_800), sampleRate: rate, rootPitch: 60))
        func played(_ project: Project) -> [Float] {
            var slots = SlotAssigner(capacity: 32)
            slots.update(for: project)
            let engine = core()
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                          sampleRate: rate, generation: 1, samples: [media.id: buffer]))
            engine.play()
            return render(engine, frames: 14_400).left
        }
        let own = played(s.project)
        XCTAssertEqual(own[6_000], 0, "at its own root the sample ends after 0.1 s")

        try Command.setInstrumentParameter(s.tracks[0], key: SynthParameter.samplerRoot.key.rawValue, value: 72).apply(to: &s.project)
        let lower = played(s.project)
        XCTAssertGreaterThan(lower[6_000], 0.05, "an octave down it still sounds at 0.125 s")
        XCTAssertEqual(lower[12_000], 0, "and ends after 0.2 s")

        try Command.setInstrumentParameter(s.tracks[0], key: SynthParameter.samplerLevel.key.rawValue, value: 0).apply(to: &s.project)
        XCTAssertNil(firstSound(played(s.project)), "a level of zero is silence")
    }

    /// A lane on a sampler value plays over the value the track stores: a level lane brings back a
    /// track set to silence, a root-key lane an octave up plays the sample at half speed. The same
    /// lanes on the track as a synth play nothing of the sampler.
    func testASamplerLanePlaysOverTheStoredValue() throws {
        var s = try song([[Note(pitch: 60, start: 0, length: 960)]])
        let track = s.tracks[0]
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 4_800, sampleRate: rate)
        try Command.addMedia(media).apply(to: &s.project)
        try Command.setInstrumentDevice(track, .sampler).apply(to: &s.project)
        try Command.setInstrumentSample(track, media.id).apply(to: &s.project)
        try Command.setInstrumentParameter(track, key: SynthParameter.samplerLevel.key.rawValue, value: 0).apply(to: &s.project)
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.5, count: 4_800), sampleRate: rate, rootPitch: 60))
        func played(_ project: Project) -> [Float] {
            var slots = SlotAssigner(capacity: 32)
            slots.update(for: project)
            let engine = core()
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                          sampleRate: rate, generation: 1, samples: [media.id: buffer]))
            engine.play()
            return render(engine, frames: 14_400).left
        }
        XCTAssertNil(firstSound(played(s.project)), "the stored level is silence")

        try Command.setAutomation(ParameterAddress(.track(track), SynthParameter.samplerLevel.key),
                                  points: [AutomationPoint(tick: 0, value: 1)]).apply(to: &s.project)
        let level = played(s.project)
        XCTAssertNotNil(firstSound(level), "the level lane plays over it")
        XCTAssertEqual(level[6_000], 0, "at its own root the sample ends after 0.1 s")

        try Command.setAutomation(ParameterAddress(.track(track), SynthParameter.samplerRoot.key),
                                  points: [AutomationPoint(tick: 0, value: 72)]).apply(to: &s.project)
        let lower = played(s.project)
        XCTAssertGreaterThan(lower[6_000], 0.05, "the root-key lane an octave up still sounds at 0.125 s")
        XCTAssertEqual(lower[12_000], 0, "and ends after 0.2 s")

        try Command.setInstrumentDevice(track, .synth).apply(to: &s.project)
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project,
                                      slots: { var a = SlotAssigner(capacity: 32); a.update(for: s.project); return a.slots }(),
                                      sampleRate: rate, generation: 1)
        XCTAssertEqual(snapshot.lanes.first?.patchLanes.count, 0, "the sampler's lanes wait in the song while the synth plays")
    }

    /// A key played the moment the transport starts hears the root-key lane, not the stored root
    /// the snapshot just put back: the sampler fixes a note's pitch when the note starts.
    func testALiveNoteHearsTheRootKeyLaneFromTheFirstBlock() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: (0..<4_800).map { (index: Int) -> Float in
            Float(sin(2 * Double.pi * 220 * Double(index) / 48_000))
        }, sampleRate: rate, rootPitch: 60))
        func heard(root: Double, lane: Double?) throws -> [Float] {
            var s = try song([[]])
            let track = s.tracks[0]
            let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: 4_800, sampleRate: rate)
            try Command.addMedia(media).apply(to: &s.project)
            try Command.setInstrumentDevice(track, .sampler).apply(to: &s.project)
            try Command.setInstrumentSample(track, media.id).apply(to: &s.project)
            try Command.setInstrumentParameter(track, key: SynthParameter.samplerRoot.key.rawValue, value: root).apply(to: &s.project)
            if let lane {
                try Command.setAutomation(ParameterAddress(.track(track), SynthParameter.samplerRoot.key),
                                          points: [AutomationPoint(tick: 0, value: lane)]).apply(to: &s.project)
            }
            var slots = SlotAssigner(capacity: 32)
            slots.update(for: s.project)
            let slot = try XCTUnwrap(slots.slots[track])
            let engine = core()
            engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: s.project), project: s.project, slots: slots.slots,
                                          sampleRate: rate, generation: 1, samples: [media.id: buffer]))
            engine.play()
            engine.playLive(slot: slot, status: 0x90, 60, 100)
            return render(engine, frames: 4_800).left
        }
        let expected = try heard(root: 72, lane: nil)
        XCTAssertGreaterThan(expected.map { Swift.abs($0) }.max() ?? 0, 0.01, "the reference sounds")
        XCTAssertEqual(try heard(root: 60, lane: 72), expected, "the live note plays at the lane's root key")
    }
}

final class InstrumentPatchTests: XCTestCase {
    func testAWaveformLaneSwitchesAtItsPointsAndACutoffLaneGlides() {
        let lane = AutomationLane(target: .masterVolume, points: [AutomationPoint(tick: 0, value: 0),
                                                                  AutomationPoint(tick: 1_000, value: 3)])
        let waveform = EngineSnapshot.PatchAutomation(SynthParameter.waveform, lane: lane)
        var patch = SynthPatch(InstrumentSettings())
        if let value = waveform.value(atPosition: 999) { PatchField.waveform.apply(value, to: &patch) }
        XCTAssertEqual(patch.waveform, .sine, "sine up to the point, not saw and square on the way to triangle")
        if let value = waveform.value(atPosition: 1_000) { PatchField.waveform.apply(value, to: &patch) }
        XCTAssertEqual(patch.waveform, .triangle)
        let cutoff = EngineSnapshot.PatchAutomation(SynthParameter.cutoff, lane: lane)
        XCTAssertFalse(cutoff.holds)
        XCTAssertEqual(cutoff.value(atPosition: 500) ?? 0, 1.5, accuracy: 1e-9, "a number glides between points")
    }

    func testTheDefaultSettingsGiveTheDefaultSoundAndAPresetChangesIt() throws {
        let initial = SynthPatch(InstrumentSettings())
        XCTAssertEqual(initial.waveform, .saw)
        XCTAssertEqual(initial.cutoff, 800)
        let preset = try XCTUnwrap(InstrumentPreset.named("Sub Bass"))
        let bass = SynthPatch(InstrumentSettings(preset: preset.name, values: preset.values))
        XCTAssertEqual(bass.waveform, .sine)
        XCTAssertEqual(bass.cutoff, 300)
        XCTAssertNotEqual(bass, initial)
    }

    func testEachTrackPlaysItsOwnSound() throws {
        var project = Project()
        let a = TrackID(), b = TrackID()
        for (id, preset) in [(a, "Sub Bass"), (b, "Square Lead")] {
            let clip = ClipID()
            try Command.addTrack(id: id, name: preset, kind: .instrument, index: nil).apply(to: &project)
            try Command.loadInstrumentPreset(id, name: preset).apply(to: &project)
            try Command.createClip(track: id, id: clip, name: "C", length: 3_840).apply(to: &project)
            try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 960)]).apply(to: &project)
            try Command.placeClip(track: id, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                      slots: { var s = SlotAssigner(capacity: 4); s.update(for: project); return s.slots }(),
                                      sampleRate: 48_000, generation: 1)
        // The waveform's address in the synth kernel: 0 is sine, 2 square.
        let synth = try XCTUnwrap(InstrumentDevice.builtIn.firstIndex(of: .synth))
        let waveform = try XCTUnwrap(SynthParameter.all.firstIndex { $0.key == SynthParameter.waveform.key })
        XCTAssertEqual(snapshot.lanes.map { $0.values[synth][waveform] }, [0, 2])
    }

    /// A choice is an index: an automation point just below a half plays the choice below, as the
    /// track's own value would, and a number is never rounded.
    func testAChoicePointJustBelowAHalfPlaysTheChoiceBelow() throws {
        let track = TrackID()
        func automation(_ parameter: InstrumentParameter, _ value: Double) -> EngineSnapshot.PatchAutomation {
            EngineSnapshot.PatchAutomation(parameter, lane: AutomationLane(target: ParameterAddress(.track(track), parameter.key),
                                                                           points: [AutomationPoint(tick: 0, value: value)]))
        }
        let below: Double = 0.49999999
        XCTAssertEqual(Float(below), 0.5, "the trap: as a Float the point is already a half")
        XCTAssertEqual(automation(SynthParameter.waveform, below).value(atPosition: 10), 0)
        XCTAssertEqual(automation(SynthParameter.waveform, 1.5).value(atPosition: 10), 2)
        XCTAssertEqual(automation(SynthParameter.cutoff, 1_234.56).value(atPosition: 10), 1_234.56,
                       "a number is not rounded")
        XCTAssertEqual(automation(.samplerRoot, 71.5).value(atPosition: 10), 72, "the root key is a whole key")
    }
}
