import EchoelCore
import XCTest
@testable import EchoelEngine

/// The Session page's "1/4" launch quantum (`SessionView.choices`: `MusicalTime.ticksPerQuarter`):
/// a clip launched or stopped while the song plays waits for the next quarter-note line, not for
/// the bar. 120 BPM at 48 kHz: a quarter is 24 000 samples, a bar 96 000.
final class SessionQuarterQuantumTests: XCTestCase {
    private let rate = 48_000.0
    private let bar = MusicalTime.ticksPerBar(.common)
    private let quarter = MusicalTime.ticksPerQuarter

    /// One instrument track whose session clip is one bar with a short note on its first tick; nothing
    /// is placed in the arrangement, so every sound comes from the launched clip.
    private func song() throws -> (project: Project, clip: ClipID) {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "T", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "L", length: bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 240)]).apply(to: &project)
        return (project, clip)
    }

    private func engine(for project: Project) -> EngineCore {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                    slots: slots.slots, sampleRate: rate, generation: 1))
        return core
    }

    /// Renders `frames` in blocks of 256 and returns the left channel.
    private func render(_ core: EngineCore, frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let count = Swift.min(256, frames - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: count, left: lp + start, right: rp + start)
                }
            }
            start += count
        }
        return left
    }

    private func firstSound(_ samples: [Float]) -> Int? {
        samples.firstIndex { Swift.abs($0) > 1e-6 }
    }

    private func reports(_ core: EngineCore) -> [LaunchReport] {
        Array(sequence(state: core.launchReports) { $0.pop() })
    }

    /// Reposition in the silent tail, then keep the session clip running over three passes.
    /// The chord and the last-tick note exercise coincident note-offs/ons and non-aligned buffers.
    func testSeekIntoSilentTailKeepsEveryNoteOfLaterLoops() throws {
        let s = try song()
        var project = s.project
        try Command.addNotes(s.clip, [Note(pitch: 64, start: 0, length: 240),
                                      Note(pitch: 67, start: quarter, length: 1)]).apply(to: &project)
        let core = engine(for: project)
        _ = render(core, frames: 256)
        core.setNoteOut(slot: 0)
        core.launch(slot: 0, .launch(s.clip))
        _ = render(core, frames: 256)
        core.play()
        _ = render(core, frames: 200)
        while core.noteOut.pop() != nil {}
        core.seek(toSample: 48_001)
        _ = render(core, frames: 3 * 96_000)
        var heard: [UInt8] = []
        while let event = core.noteOut.pop() {
            if event.status == 0x90 && event.data2 > 0 { heard.append(event.data1) }
        }
        XCTAssertEqual(heard, [60, 64, 67, 60, 64, 67, 60, 64, 67])
    }

    func testArrangementLoopPlaysFirstAndFinalTickOnEveryPass() throws {
        let s = try song()
        var project = s.project
        let track = try XCTUnwrap(project.tracks.first?.id)
        try Command.addNotes(s.clip, [Note(pitch: 65, start: 0, length: 240),
                                      Note(pitch: 71, start: bar - 1, length: 1)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: s.clip, start: 0).apply(to: &project)
        let core = engine(for: project)
        _ = render(core, frames: 256)
        core.setNoteOut(slot: 0)
        core.setLoop(0..<bar)
        core.play()
        // Vary the host block partition; the final note sits 25 samples before the wrap.
        for _ in 0..<3 {
            _ = render(core, frames: 95_981)
            _ = render(core, frames: 19)
        }
        var heard: [UInt8] = []
        while let event = core.noteOut.pop() {
            if event.status == 0x90 && event.data2 > 0 { heard.append(event.data1) }
        }
        XCTAssertEqual(heard, [60, 65, 71, 60, 65, 71, 60, 65, 71])
    }

    /// The loop starts one tick after the recorded attack. The song reaches that attack on
    /// its first pass, then jumps past it on every wrap. Notes ending on the line stay off.
    func testOpeningChordCrossingLoopStartSoundsEveryPass() throws {
        for launched in [false, true] {
            let s = try song()
            var project = s.project
            let notes = [60, 64, 67].map { Note(pitch: $0, velocity: 83, start: quarter - 1, length: 240) }
            try Command.addNotes(s.clip, notes + [Note(pitch: 49, start: quarter - 12, length: 12),
                                                  Note(pitch: 72, start: quarter, length: 240)]).apply(to: &project)
            if !launched {
                let track = try XCTUnwrap(project.tracks.first?.id)
                try Command.placeClip(track: track, id: PlacementID(), clip: s.clip, start: 0).apply(to: &project)
            }
            let core = engine(for: project)
            _ = render(core, frames: 256)
            core.setNoteOut(slot: 0)
            if launched {
                core.launch(slot: 0, .launch(s.clip))
                _ = render(core, frames: 256)
            }
            core.setLoop(quarter..<(3 * quarter))
            core.play()
            _ = render(core, frames: 72_000)
            while core.noteOut.pop() != nil {}
            for _ in 0..<3 {
                let sound = render(core, frames: 48_000)
                var attacks: [UInt8] = [], releases: [UInt8] = []
                while let event = core.noteOut.pop() {
                    if event.status == 0x90 && event.data2 > 0 {
                        attacks.append(event.data1)
                        if event.data1 != 72 { XCTAssertEqual(event.data2, 83) }
                    } else if event.status == 0x80 && event.data1 != 49 { releases.append(event.data1) }
                }
                XCTAssertEqual(attacks.sorted(), [60, 64, 67, 72], "Session launched: \(launched)")
                XCTAssertEqual(releases.sorted(), [60, 64, 67, 72])
                XCTAssertTrue(sound[100..<4000].contains { abs($0) > 0.001 })
            }
        }
    }

    func testBeatOneTriadRetriggersAtFourWrapsAndStopsInArrangeAndSession() throws {
        for launched in [false, true] {
            var (project, clip) = try song()  // already has middle C on beat one
            let track = try XCTUnwrap(project.tracks.first?.id)
            let otherVoices = [64, 67].map { Note(pitch: $0, start: 0, length: 240) }
            try Command.addNotes(clip, otherVoices).apply(to: &project)
            if !launched {
                try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
            }
            let core = engine(for: project)
            _ = render(core, frames: 256)
            core.setNoteOut(slot: 0)
            if launched {
                // With no arrangement placement or transport loop, only the Session clip can repeat.
                core.launch(slot: 0, .launch(clip))
                _ = render(core, frames: 256)
            } else {
                core.setLoop(0..<bar)
            }
            core.play()
            let barFrames = 96_000
            let lead = 37  // each wrap lands inside a render call
            for pass in 0...4 {
                let offset = pass == 0 ? 0 : lead
                let block = render(core, frames: 256)
                let events = Array(sequence(state: core.noteOut) { $0.pop() })
                let attacks = events.filter { $0.status == 0x90 && $0.data2 > 0 }
                let context = "\(launched ? "Session" : "Arrange"), pass \(pass + 1)"
                XCTAssertEqual(attacks.map(\.data1).sorted(), [60, 64, 67], context)
                XCTAssertTrue(attacks.allSatisfy { Int($0.frame) == offset }, context)
                XCTAssertTrue(block.prefix(offset).allSatisfy { abs($0) < 1e-6 }, context)
                XCTAssertTrue(block.dropFirst(offset).contains { abs($0) > 0.001 }, context)
                if pass < 4 {
                    let rest = render(core, frames: barFrames - (block.count - offset) - lead)
                    XCTAssertTrue(rest.suffix(512).allSatisfy { abs($0) < 1e-6 }, context)
                }
            }

            // Stop during the final chord. Allow the synth's release, then check past the
            // next downbeat as well, so an accidentally running clip cannot pass in its rest.
            core.stop()
            let stopped = render(core, frames: barFrames + 4_096)
            XCTAssertTrue(stopped.dropFirst(barFrames / 4).allSatisfy { abs($0) < 1e-6 })
            let afterStop = Array(sequence(state: core.noteOut) { $0.pop() })
            XCTAssertFalse(afterStop.contains { $0.status == 0x90 && $0.data2 > 0 })
        }
    }

    func testOpeningTriadRendersAudioAfterEveryWrap() throws {
        let s = try song()
        var project = s.project
        let track = try XCTUnwrap(project.tracks.first?.id)
        let chord = [60, 64, 67].map { Note(pitch: $0, start: quarter - 1, length: 240) }
        try Command.addNotes(s.clip, chord).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: s.clip, start: 0).apply(to: &project)
        let core = engine(for: project)
        core.setLoop(quarter..<(3 * quarter))
        core.play()
        _ = render(core, frames: 72_000)
        for _ in 0..<3 {
            let pass = render(core, frames: 48_000)
            let attack = pass[512..<4096].map { abs($0) }.max() ?? 0
            let tail = pass.suffix(2048).map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(attack, 0.01)
            XCTAssertLessThan(tail, 0.001)
        }
    }

    func testAClipLaunchedOnTheQuarterQuantumStartsOnTheNextQuarterNotTheNextBar() throws {
        let s = try song()
        let core = engine(for: s.project)
        core.setLaunchQuantum(quarter)
        core.play()
        _ = render(core, frames: 30_000)                 // past beat 2's line (24 000), before beat 3's (48 000)

        core.launch(slot: 0, .launch(s.clip))
        let wait = render(core, frames: 30_000)          // samples 30 000 ..< 60 000
        let start = try XCTUnwrap(firstSound(wait), "the clip starts within the next quarter")
        XCTAssertTrue((18_000...18_002).contains(start), "on beat 3 at sample 48 000, not on bar 2 at 96 000: \(start + 30_000)")

        let launched = reports(core)
        XCTAssertEqual(launched.map(\.state), [.queued, .playing])
        XCTAssertEqual(launched.first?.tick, 2 * quarter, "queued for the tick of beat 3")
        XCTAssertEqual(launched.last?.tick, 2 * quarter, "played from that tick, even if the UI reads it late")
    }

    func testAStopOnTheQuarterQuantumEndsTheClipOnTheNextQuarter() throws {
        let s = try song()
        let core = engine(for: s.project)
        core.setLaunchQuantum(quarter)
        core.play()
        _ = render(core, frames: 256)
        core.launch(slot: 0, .launch(s.clip))
        _ = render(core, frames: 60_000 - 256)           // the clip started at 24 000
        XCTAssertEqual(reports(core).map(\.state), [.queued, .playing])

        core.launch(slot: 0, .stop)
        _ = render(core, frames: 71_936 - 60_000)
        XCTAssertEqual(reports(core).map(\.state), [], "the stop waits for beat 4's line at 72 000")
        _ = render(core, frames: 512)
        XCTAssertEqual(reports(core).map(\.state), [.stopped], "and takes effect on it, not on bar 2 at 96 000")
        // Launched at 24 000, the one-bar clip would begin again at 120 000.
        XCTAssertNil(firstSound(render(core, frames: 72_000)), "no second pass after the stop")
    }

    func testBarLaunchAndStopAtExcludedLoopEndReachTheNextPassExactlyOnce() throws {
        let s = try song()
        let core = engine(for: s.project)
        core.setLoop(bar..<(2 * bar))
        core.seek(toSample: 96_000)
        core.play()
        _ = render(core, frames: 257)
        core.launch(slot: 0, .launch(s.clip))
        let sound = render(core, frames: 96_000)
        XCTAssertEqual(reports(core).map(\.tick), [2 * bar, bar])
        let first = try XCTUnwrap(firstSound(sound))
        XCTAssertTrue((95_743...95_745).contains(first))
        core.launch(slot: 0, .stop)
        _ = render(core, frames: 96_000)
        XCTAssertEqual(reports(core).map(\.state), [.stopped])
        XCTAssertNil(firstSound(render(core, frames: 96_000)))
        XCTAssertEqual(core.wrapCount, 3)
    }

    func testReturningBeforeLaunchDoesNotReleaseHeldArrangementNotes() throws {
        let s = try song()
        var project = s.project
        let track = try XCTUnwrap(project.tracks.first?.id)
        try Command.addNotes(s.clip, [Note(pitch: 67, start: 0, length: bar - 1)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: s.clip, start: 0).apply(to: &project)
        let core = engine(for: project)
        core.setNoteOut(slot: 0)
        core.play()
        _ = render(core, frames: 512)
        core.launch(slot: 0, .launch(s.clip))
        _ = render(core, frames: 512)
        while core.noteOut.pop() != nil {}
        core.launch(slot: 0, .backToArrangement)
        _ = render(core, frames: 4_096)
        XCTAssertNil(core.noteOut.pop(), "No CC 123 and no new attacks in the held chord")
        _ = render(core, frames: 96_000)
        XCTAssertEqual(reports(core).map(\.state), [.queued, .arrangement])
    }

    func testCancellingTheReplacementOrRelaunchLeavesOriginalPlaying() throws {
        for same in [false, true] {
            let s = try song()
            let core = engine(for: s.project)
            let next = same ? s.clip : ClipID()
            core.launch(slot: 0, .launch(s.clip))
            core.play()
            _ = render(core, frames: 500)
            _ = reports(core)
            core.launch(slot: 0, .launch(next))
            _ = render(core, frames: 500)
            core.launch(slot: 0, .cancelLaunch(next, at: bar + 1))
            core.launch(slot: 0, .cancelLaunch(ClipID(), at: bar))
            _ = render(core, frames: 500)
            XCTAssertEqual(reports(core).map(\.state), [.queued])
            core.launch(slot: 0, .cancelLaunch(next, at: bar))
            _ = render(core, frames: 96_000 - 1_500)
            XCTAssertNotNil(firstSound(render(core, frames: 1_024)))
            XCTAssertEqual(reports(core).map(\.state), [.cancelled])
        }
    }

    func testUnavailableReplacementLeavesOriginalAtItsNextDownbeat() throws {
        let s = try song()
        let core = engine(for: s.project)
        core.launch(slot: 0, .launch(s.clip))
        core.play()
        _ = render(core, frames: 500)
        core.launch(slot: 0, .launch(ClipID()))
        _ = render(core, frames: 96_000 - 500)
        XCTAssertNotNil(firstSound(render(core, frames: 1_024)))
        XCTAssertEqual(reports(core).map(\.state), [.queued, .playing, .queued, .stopped])
    }

    func testDeletingAQueuedClipLeavesThePlayingClipsHeldNoteAlone() throws {
        let track = TrackID(), pad = ClipID(), other = ClipID()
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: pad, name: "Pad", length: 4 * bar).apply(to: &project)
        try Command.addNotes(pad, [Note(pitch: 60, start: 0, length: 4 * bar)]).apply(to: &project)
        try Command.createClip(track: track, id: other, name: "Other", length: bar).apply(to: &project)
        try Command.addNotes(other, [Note(pitch: 67, start: 0, length: 240)]).apply(to: &project)
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        var revisions = EventRevisions()                    // as AudioEngine.send numbers them
        var generation: UInt64 = 0
        func publish(_ song: Project) {
            slots.update(for: song)
            let plan = PlaybackPlan(compiling: song)
            generation += 1
            core.publish(EngineSnapshot(plan: plan, project: song, slots: slots.slots, sampleRate: rate,
                                        generation: generation, revisions: revisions.update(for: plan)))
        }
        publish(project)
        core.setNoteOut(slot: 0)
        core.launch(slot: 0, .launch(pad))
        core.play()
        _ = render(core, frames: 4_096)                     // the pad sounds
        core.launch(slot: 0, .launch(other))                // waits for bar 2
        _ = render(core, frames: 512)
        while core.noteOut.pop() != nil {}
        try Command.deleteClip(other).apply(to: &project)   // Delete Clip Everywhere on the queued clip
        publish(project)
        _ = render(core, frames: 4_096)
        XCTAssertNil(core.noteOut.pop(), "only the queued clip went: the pad that plays is held on")
    }

    func testReturningATrackThatIsAlreadyInTheArrangementLeavesItsHeldNotesAlone() throws {
        let s = try song()
        var project = s.project
        let track = try XCTUnwrap(project.tracks.first?.id)
        try Command.addNotes(s.clip, [Note(pitch: 67, start: 0, length: bar - 1)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: s.clip, start: 0).apply(to: &project)
        let core = engine(for: project)
        core.setNoteOut(slot: 0)
        core.play()
        _ = render(core, frames: 512)                       // nothing is launched; the long note is held
        while core.noteOut.pop() != nil {}
        core.launch(slot: 0, .backToArrangement)            // Return to Arrange in the layer's Clips menu
        _ = render(core, frames: 4_096)
        XCTAssertNil(core.noteOut.pop(), "the track already plays the arrangement: nothing is cut")
    }

    func testLocatingPastAQueuedLaunchPlaysNoneOfTheSkippedPasses() throws {
        let s = try song()
        let core = engine(for: s.project)
        core.setNoteOut(slot: 0)
        core.play()
        _ = render(core, frames: 512)
        core.launch(slot: 0, .launch(s.clip))               // waits for bar 2, sample 96 000
        _ = render(core, frames: 512)
        XCTAssertEqual(reports(core).map(\.tick), [bar])
        while core.noteOut.pop() != nil {}
        core.seek(toSample: 5 * 96_000)                     // the ruler's tap on bar 6
        _ = render(core, frames: 256)
        let events = Array(sequence(state: core.noteOut) { $0.pop() })
        let attacks = events.filter { $0.status == 0x90 && $0.data2 > 0 }
        XCTAssertLessThanOrEqual(attacks.count, 1, "one launch is one attack, not one per skipped bar")
    }

    func testAFourBarSessionClipPlaysAllItsBarsWhileAnEmptySongLoops() throws {
        let track = TrackID(), clip = ClipID()
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Four Bars", length: 4 * bar).apply(to: &project)
        let notes = (0..<4).map { Note(pitch: 60 + $0, start: Tick($0) * bar, length: 240) }
        try Command.addNotes(clip, notes).apply(to: &project)
        // The loop as AudioEngine.send sets it while Loop is on, its default.
        let songEnd = Swift.max(PlaybackPlan(compiling: project).songEnd, Arranging.placedEnd(of: project))
        let core = engine(for: project)
        core.setNoteOut(slot: 0)
        core.setLoop(Arranging.songLoop(songEnd: songEnd, meter: project.meterMap), wholeSong: true)
        core.launch(slot: 0, .launch(clip))
        core.play()
        _ = render(core, frames: 4 * 96_000)
        let events = Array(sequence(state: core.noteOut) { $0.pop() })
        let heard = events.filter { $0.status == 0x90 && $0.data2 > 0 }.map(\.data1)
        XCTAssertEqual(heard, [60, 61, 62, 63], "each bar of the clip once")
        XCTAssertEqual(reports(core).filter { $0.state == .playing }.map(\.tick), [0, -bar, -2 * bar, -3 * bar], "and the session view knows where it stands")
    }

    /// The song's own loop never restarts a clip; a region the musician chose does, as before.
    func testAClipOfThreeBarsKeepsItsPlaceAcrossTheSongsLoop() throws {
        let track = TrackID(), clip = ClipID()
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Three Bars", length: 3 * bar).apply(to: &project)
        try Command.addNotes(clip, (0..<3).map { Note(pitch: 60 + $0, start: Tick($0) * bar, length: bar + 0) }).apply(to: &project)
        for (whole, expected) in [(true, [60, 61, 62, 60, 61, 62, 60, 61]), (false, [60, 61, 60, 61, 60, 61, 60, 61])] as [(Bool, [UInt8])] {
            for frames in [512, 96_000, 1_024 * 7 + 3] {
                let core = engine(for: project)
                core.setNoteOut(slot: 0)
                core.setLoop(0..<2 * bar, wholeSong: whole)
                core.launch(slot: 0, .launch(clip))
                core.play()
                var left = 8 * 96_000
                while left > 0 { let now = Swift.min(left, frames); _ = render(core, frames: now); left -= now }
                let events = Array(sequence(state: core.noteOut) { $0.pop() })
                XCTAssertEqual(events.filter { $0.status == 0x90 && $0.data2 > 0 }.map(\.data1), expected, "\(whole), \(frames)")
            }
        }
    }

    func testASwungClipOfAnOddNumberOfSixteenthsStartsItsNextPassOnTime() throws {
        let track = TrackID(), clip = ClipID()
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Three Sixteenths", length: 720).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 720)]).apply(to: &project)
        try Command.setSwing(1).apply(to: &project)
        let core = engine(for: project)
        core.setNoteOut(slot: 0)
        core.launch(slot: 0, .launch(clip))
        core.play()
        _ = render(core, frames: 18_000 - 100)
        while core.noteOut.pop() != nil {}
        _ = render(core, frames: 256)                       // the second pass begins 100 frames in
        let events = Array(sequence(state: core.noteOut) { $0.pop() })
        let attacks = events.filter { $0.status == 0x90 && $0.data2 > 0 }
        XCTAssertEqual(attacks.map { Int($0.frame) }, [100])
    }
}
