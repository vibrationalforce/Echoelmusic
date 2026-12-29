import XCTest
@testable import EchoelCore

final class PlaybackPlanTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    private func makeProject(notes: [Note], clipLength: Tick? = nil, placementsAt starts: [Tick]) throws -> (Project, TrackID) {
        var project = Project()
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: clipLength ?? bar).apply(to: &project)
        try Command.addNotes(clip, notes).apply(to: &project)
        for start in starts {
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: start).apply(to: &project)
        }
        return (project, track)
    }

    private func events(_ plan: PlaybackPlan) -> [String] {
        plan.tracks.flatMap(\.events).map { event -> String in
            switch event.kind {
            case .noteOn(let velocity): "\(event.tick) on \(event.pitch) v\(velocity)"
            case .noteOff: "\(event.tick) off \(event.pitch)"
            case let .control(number, value): "\(event.tick) cc\(number) \(value)"
            case .notePitchBend(let value): "\(event.tick) bend \(event.pitch) \(value)"
            case .pitchBend(let value): "\(event.tick) bend \(value)"
            }
        }
    }

    func testANotePlaysAtItsPlacementInSongTime() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, velocity: 90, start: 480, length: 240)],
                                       placementsAt: [2 * bar])
        let plan = PlaybackPlan(compiling: project)
        XCTAssertEqual(events(plan), ["\(2 * bar + 480) on 60 v90", "\(2 * bar + 720) off 60"])
        XCTAssertEqual(plan.songEnd, 2 * bar + 720)
    }

    func testEveryClipCompilesAsALoopInClipTimeEvenUnplaced() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, start: 480, length: 240),
                                                   Note(pitch: 62, start: bar - 240, length: 960)],
                                           placementsAt: [])
        let loop = try XCTUnwrap(PlaybackPlan(compiling: project).tracks.first?.clips.first)
        XCTAssertEqual(loop.length, bar)
        XCTAssertEqual(loop.events.map(\.tick), [480, 720, bar - 240, bar], "the long note ends at the loop's end")
    }

    func testANoteIsCutAtTheEndOfItsClip() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 48, start: 3 * 960, length: 4 * 960)],
                                       placementsAt: [0])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)), ["2880 on 48 v100", "3840 off 48"])
    }

    func testControllersPlayInSongTimeAndReturnToRestWhereThePlacementEnds() throws {
        var (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 960)], placementsAt: [bar])
        let clip = try XCTUnwrap(project.tracks.first?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 480, value: 10_000),
                                       ControlChange(kind: .controller(number: 64), start: 0, value: 127),
                                       ControlChange(kind: .controller(number: 1), start: 240, value: 90)]).apply(to: &project)
        XCTAssertEqual(events(PlaybackPlan(compiling: project)), [
            "\(bar) cc64 127", "\(bar) on 60 v100", "\(bar + 240) cc1 90", "\(bar + 480) bend 10000", "\(bar + 960) off 60",
            "\(2 * bar) cc64 0", "\(2 * bar) bend 8192",
        ], "the pedal is down before the note at its tick; the mod wheel keeps its value")
    }

    func testANewValueOnTheTickAPlacementEndsWinsOverTheReturnToRest() throws {
        var (project, _) = try makeProject(notes: [], placementsAt: [0, bar])
        let clip = try XCTUnwrap(project.tracks.first?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 0, value: 0)]).apply(to: &project)
        let bends = PlaybackPlan(compiling: project).tracks[0].events.filter { $0.tick == bar }.map(\.kind)
        XCTAssertEqual(bends, [.pitchBend(8192), .pitchBend(0)], "the second pass starts bent as written")
    }

    func testALoopStartsEveryPassFromRest() throws {
        var (project, _) = try makeProject(notes: [], placementsAt: [])
        let clip = try XCTUnwrap(project.tracks.first?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .controller(number: 64), start: 960, value: 127),
                                       ControlChange(kind: .controller(number: 7), start: 0, value: 50)]).apply(to: &project)
        let loop = try XCTUnwrap(PlaybackPlan(compiling: project).tracks.first?.clips.first)
        XCTAssertEqual(loop.events.map(\.kind), [.control(number: 64, value: 0), .control(number: 7, value: 50),
                                                 .control(number: 64, value: 127)])
    }

    /// What a start or a loop in the middle needs: the last value of each, and only of those that came.
    func testTheIndexNamesTheLastValueOfEveryControllerBeforeAnEvent() throws {
        var (project, track) = try makeProject(notes: [Note(pitch: 60, start: 1_920, length: 480)], placementsAt: [0, bar])
        let clip = try XCTUnwrap(project.track(track)?.clips.first?.id)
        try Command.setControls(clip, [ControlChange(kind: .controller(number: 7), start: 0, value: 50),
                                       ControlChange(kind: .controller(number: 7), start: 240, value: 60),
                                       ControlChange(kind: .pitchBend, start: 480, value: 100)]).apply(to: &project)
        let plan = try XCTUnwrap(PlaybackPlan(compiling: project).tracks.first)
        func standing(at tick: Tick) -> [PlaybackPlan.NoteEvent.Kind] {
            var found: [PlaybackPlan.NoteEvent.Kind] = []
            plan.heldNotes.visitControls(before: PlaybackPlan.firstIndex(in: plan.events, atOrAfter: tick)) {
                found.append(plan.events[$0].kind)
            }
            return found
        }
        XCTAssertEqual(standing(at: 0), [])
        XCTAssertEqual(standing(at: 240), [.control(number: 7, value: 50)], "the value on the tick itself is still to come")
        XCTAssertEqual(standing(at: 1_000), [.pitchBend(100), .control(number: 7, value: 60)])
        XCTAssertEqual(standing(at: bar + 1), [.pitchBend(8_192), .control(number: 7, value: 50)],
                       "the wheel is back at rest where the first placement ended")
    }

    func testControllerChangesAreValidatedAtTheDoor() throws {
        var (project, _) = try makeProject(notes: [], placementsAt: [])
        let clip = try XCTUnwrap(project.tracks.first?.clips.first?.id)
        let before = project
        for bad in [ControlChange(kind: .pitchBend, start: 0, value: 16_384),
                    ControlChange(kind: .controller(number: 120), start: 0, value: 0),
                    ControlChange(kind: .controller(number: 1), start: 0, value: 128),
                    ControlChange(kind: .controller(number: 1), start: bar, value: 1),
                    ControlChange(kind: .controller(number: 1), start: -1, value: 1)] {
            XCTAssertThrowsError(try Command.setControls(clip, [bad]).apply(to: &project))
        }
        let twin = ControlChange(kind: .pitchBend, start: 0, value: 1)
        XCTAssertThrowsError(try Command.setControls(clip, [twin, twin]).apply(to: &project))
        XCTAssertEqual(project, before)
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 100, value: 1),
                                       ControlChange(kind: .pitchBend, start: 50, value: 2)]).apply(to: &project)
        XCTAssertEqual(project.tracks[0].clips[0].controls.map(\.start), [50, 100], "kept in order")
        try Command.setControls(clip, []).apply(to: &project)
        XCTAssertTrue(project.tracks[0].clips[0].controls.isEmpty)
    }

    func testAnUnplacedClipPlaysNothing() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 960)], placementsAt: [])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)), [])
        XCTAssertEqual(PlaybackPlan(compiling: project).songEnd, 0)
    }

    func testBackToBackNotesOfOnePitchEndBeforeTheyRestart() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 960),
                                               Note(pitch: 60, start: 960, length: 960)],
                                       placementsAt: [0])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)),
                       ["0 on 60 v100", "960 off 60", "960 on 60 v100", "1920 off 60"])
    }

    func testOverlappingPlacementsCutTheEarlierNoteOfTheSamePitch() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 3_000)],
                                       placementsAt: [0, 960])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)),
                       ["0 on 60 v100", "960 off 60", "960 on 60 v100", "3960 off 60"])
    }

    /// Of two notes of one pitch that start together the longer plays: a one-tick remnant a take
    /// left beside a held note before 2026-10-22 no longer replaces it with a click.
    func testOfTwoSameStartNotesOfOnePitchTheLongerPlays() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 1),
                                               Note(pitch: 60, velocity: 90, start: 0, length: 480)],
                                       placementsAt: [0])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)), ["0 on 60 v90", "480 off 60"])
    }

    func testChordNotesStayIndependent() throws {
        let (project, _) = try makeProject(notes: [Note(pitch: 64, start: 0, length: 960),
                                               Note(pitch: 60, start: 0, length: 1_920)],
                                       placementsAt: [0])
        XCTAssertEqual(events(PlaybackPlan(compiling: project)),
                       ["0 on 60 v100", "0 on 64 v100", "960 off 64", "1920 off 60"])
    }

    func testOnlyInstrumentTracksArePlanned() throws {
        var (project, track) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 960)], placementsAt: [0])
        try Command.addTrack(id: TrackID(), name: "Vox", kind: .audio, index: nil).apply(to: &project)
        let plan = PlaybackPlan(compiling: project)
        XCTAssertEqual(plan.tracks.map(\.track), [track])
    }

    func testMuteDoesNotChangeTheNotes() throws {
        var (project, track) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 960)], placementsAt: [0])
        let before = PlaybackPlan(compiling: project)
        try Command.setMute(track, true).apply(to: &project)
        XCTAssertEqual(PlaybackPlan(compiling: project), before)
    }

    // MARK: - Reusing a plan (ultra-audit E6)

    /// Two instrument tracks, an audio track and a return, with a placed clip holding one note.
    private struct Song {
        var project = Project()
        let keys = TrackID(), bass = TrackID(), vox = TrackID(), room = TrackID()
        let clip = ClipID(), placement = PlacementID()
        let note = Note(pitch: 60, start: 0, length: 480)
    }

    private func makeSong() throws -> Song {
        var song = Song()
        let commands: [Command] = [
            .addTrack(id: song.keys, name: "Keys", kind: .instrument, index: nil),
            .addTrack(id: song.bass, name: "Bass", kind: .instrument, index: nil),
            .addTrack(id: song.vox, name: "Vox", kind: .audio, index: nil),
            .addTrack(id: song.room, name: "Room", kind: .returnTrack, index: nil),
            .createClip(track: song.keys, id: song.clip, name: "A", length: bar),
            .addNotes(song.clip, [song.note]),
            .placeClip(track: song.keys, id: song.placement, clip: song.clip, start: 0),
        ]
        for command in commands { try command.apply(to: &song.project) }
        return song
    }

    /// A fader, a mute, a send or a sound parameter leaves the source equal, so the engine keeps
    /// the plan it has — and that is only right because the plan compiled again is the same.
    func testAMixOrSoundChangeLeavesTheSourceAndThePlanAsTheyWere() throws {
        let song = try makeSong()
        let source = PlaybackPlan.Source(song.project)
        let plan = PlaybackPlan(compiling: song.project)
        let changes: [Command] = [
            .setVolume(.track(song.keys), db: -12),
            .setVolume(.master, db: -3),
            .setPan(.track(song.bass), pan: 0.4),
            .setMute(song.keys, true),
            .setSolo(song.bass, true),
            .setSend(track: song.keys, to: song.room, db: -6),
            .renameTrack(song.keys, name: "Piano"),
            .setTrackColor(song.bass, colorIndex: 3),
            .renameProject(name: "Other"),
            .setInstrumentParameter(song.keys, key: SynthParameter.level.key.rawValue, value: 0.5),
            .setTimeSignature(TimeSignature(3, 4)),
            .setKeyRoot(2),
            .mapMIDI(MIDIControl(channel: 0, number: 7), .volume(song.keys)),
            .setAutomation(.volume(song.keys), points: [AutomationPoint(tick: 0, value: -6),
                                                        AutomationPoint(tick: bar, value: 0)]),
        ]
        for command in changes {
            var changed = song.project
            try command.apply(to: &changed)
            XCTAssertEqual(PlaybackPlan.Source(changed), source, "\(command)")
            XCTAssertEqual(PlaybackPlan(compiling: changed), plan, "\(command)")
        }
    }

    /// Every change to what plays — tempo, notes, controllers, a clip's length, placements, the
    /// instrument tracks and their order — changes the source, so the engine compiles again.
    func testEveryChangeToWhatPlaysChangesTheSourceAndThePlan() throws {
        let song = try makeSong()
        let source = PlaybackPlan.Source(song.project)
        let plan = PlaybackPlan(compiling: song.project)
        let changes: [Command] = [
            .setTempo(bpm: 90),
            .setTempoChange(at: bar, bpm: 100),
            .addNotes(song.clip, [Note(pitch: 64, start: 480, length: 240)]),
            .removeNotes(song.clip, [song.note.id]),
            .setControls(song.clip, [ControlChange(kind: .controller(number: 1), start: 0, value: 64)]),
            .setClipLength(song.clip, length: bar / 2),
            .placeClip(track: song.keys, id: PlacementID(), clip: song.clip, start: bar),
            .movePlacement(track: song.keys, song.placement, start: bar),
            .removePlacement(track: song.keys, song.placement),
            .moveTrack(song.bass, toIndex: 0),
            .addTrack(id: TrackID(), name: "Lead", kind: .instrument, index: nil),
            .removeTrack(song.bass),
            .createClip(track: song.bass, id: ClipID(), name: "B", length: bar),
            .deleteClip(song.clip),
        ]
        for command in changes {
            var changed = song.project
            try command.apply(to: &changed)
            XCTAssertNotEqual(PlaybackPlan.Source(changed), source, "\(command)")
            XCTAssertNotEqual(PlaybackPlan(compiling: changed), plan, "\(command)")
        }
    }

    /// Swing moves what plays, so a new amount compiles again; a note on the eighth stays put.
    func testSwingChangesTheSourceAndMovesOnlyTheOffbeatSixteenths() throws {
        var (project, _) = try makeProject(notes: [Note(pitch: 60, start: 0, length: 240),
                                                   Note(pitch: 62, start: 240, length: 240),
                                                   Note(pitch: 64, start: 480, length: 120)],
                                           placementsAt: [0])
        let straight = PlaybackPlan(compiling: project)
        let source = PlaybackPlan.Source(project)
        try Command.setSwing(1).apply(to: &project)
        XCTAssertNotEqual(PlaybackPlan.Source(project), source)
        let swung = PlaybackPlan(compiling: project)
        XCTAssertNotEqual(swung, straight)
        XCTAssertEqual(events(swung), ["0 on 60 v100", "320 off 60", "320 on 62 v100", "480 off 62",
                                       "480 on 64 v100", "640 off 64"])
        XCTAssertTrue(swung.tracks.flatMap(\.events).allSatisfy { $0.nudge == 0 }, "full swing lands on whole ticks")
        XCTAssertEqual(swung.songEnd, 640)
    }

    /// Between the grid points every tick moves in proportion; what is finer than a tick is the
    /// nudge, and the order never changes.
    func testSwingIsMonotonicAndKeepsTheFractionOfATick() {
        let swing = Swing(0.5)
        XCTAssertEqual(swing.position(of: 0), 0)
        XCTAssertEqual(swing.position(of: 240), 280, accuracy: 1e-9, "half swing: a sixth of a sixteenth late")
        XCTAssertEqual(swing.position(of: 480), 480)
        XCTAssertEqual(swing.position(of: -240), -200, accuracy: 1e-9, "the grid continues before zero")
        XCTAssertEqual(Swing(.nan).position(of: 240), 240)
        XCTAssertEqual(Swing(7).amount, 1)
        var last = -Double.infinity
        for tick in Tick(0)...Tick(1_920) {
            let position = swing.position(of: tick)
            XCTAssertGreaterThanOrEqual(position, last)
            last = position
        }
        let (whole, nudge) = Swing(0.3).split(1)
        XCTAssertEqual(Double(whole) + nudge, Swing(0.3).position(of: 1), accuracy: 1e-12)
        XCTAssertTrue((0..<1).contains(nudge))
    }

    /// A nudge is the fraction of a tick, on the sample it falls on; without one, as before.
    func testAnEventsNudgeFallsOnItsOwnSample() {
        let time = TimeConversion(bpm: 120, sampleRate: 48_000)
        XCTAssertEqual(time.sample(at: 960, nudge: 0), time.sample(at: 960))
        XCTAssertEqual(time.sample(at: 960, nudge: 0.5), 24_012, "half a tick of 25 samples")
        XCTAssertEqual(time.sample(at: 960, nudge: .nan), time.sample(at: 960))
    }

    func testFirstIndexFindsThePlayheadPosition() {
        let events = [0, 960, 960, 1_920].map {
            PlaybackPlan.NoteEvent(tick: Tick($0), pitch: 60, kind: .noteOff)
        }
        XCTAssertEqual(PlaybackPlan.firstIndex(in: events, atOrAfter: 0), 0)
        XCTAssertEqual(PlaybackPlan.firstIndex(in: events, atOrAfter: 1), 1)
        XCTAssertEqual(PlaybackPlan.firstIndex(in: events, atOrAfter: 960), 1)
        XCTAssertEqual(PlaybackPlan.firstIndex(in: events, atOrAfter: 1_921), 4)
        XCTAssertEqual(PlaybackPlan.firstIndex(in: [], atOrAfter: 0), 0)
    }

    /// A transport put on a line and not played since stands on that line. Its sample, rounded
    /// down, read back falls just before it at most tempos: a cut "at the playhead" left the tick
    /// before the line behind, and a jam that starts "from this bar" started a bar early.
    func testATransportThatHasPlayedNothingStandsOnTheTickItWasPutAt() {
        let sixteenth = MusicalTime.ticksPerQuarter / 4
        for rate in [44_100.0, 48_000, 96_000] {
            var early = 0
            for bpm in [60.0, 90, 100, 110, 120, 128, 140, 173.5] {
                let time = TimeConversion(bpm: bpm, sampleRate: rate)
                for line in 0..<512 {
                    let tick = Tick(line) * sixteenth
                    let sample = time.sample(at: tick)
                    XCTAssertEqual(time.tick(atSample: sample, restingAt: tick), tick, "\(bpm) BPM at \(rate) Hz")
                    if time.tick(atSample: sample) != tick { early += 1 }
                }
            }
            XCTAssertGreaterThan(early, 1_000, "the plain reading is a tick early on most of these lines")
        }
    }

    /// Played on, or read from anywhere else, the playhead is what sounds at its sample.
    func testATransportThatPlayedOnIsReadFromItsSample() {
        let time = TimeConversion(bpm: 110, sampleRate: 48_000)
        let rest: Tick = 3_840, sample = time.sample(at: rest)
        XCTAssertEqual(time.tick(atSample: sample - 1, restingAt: rest), rest - 1)
        XCTAssertEqual(time.tick(atSample: sample + 1, restingAt: rest), time.tick(atSample: sample + 1))
        XCTAssertEqual(time.tick(atSample: 96_000, restingAt: rest), time.tick(atSample: 96_000))
        XCTAssertEqual(time.tick(atSample: 0, restingAt: rest), 0)
    }

    func testTimeConversionAt120BPM() {
        let time = TimeConversion(bpm: 120, sampleRate: 48_000)
        // One quarter note at 120 BPM is half a second.
        XCTAssertEqual(time.seconds(at: 960), 0.5, accuracy: 1e-12)
        XCTAssertEqual(time.sample(at: 960), 24_000)
        XCTAssertEqual(time.sample(at: MusicalTime.ticksPerBar(.common)), 96_000)
        XCTAssertEqual(time.tick(atSample: 24_000), 960)
        XCTAssertEqual(time.samplesPerTick(at: 0), 25, accuracy: 1e-12)
    }

    /// A song longer than 2³² samples converts like any other: positions are 64-bit all the way
    /// (review 2026-10-28, 2.3). The last bar of the longest song at 32 BPM — a tick is exactly
    /// 1/512 s there — lies twenty-one hours in: 7.2 billion samples at 96 kHz.
    func testPositionsPastTwoToThe32SamplesConvertBothWays() {
        let time = TimeConversion(bpm: 32, sampleRate: 96_000)
        let lastBar = MusicalTime.maximumTick - MusicalTime.ticksPerBar(.common)
        let sample = time.sample(at: lastBar)
        XCTAssertGreaterThan(sample, Int64(UInt32.max))
        XCTAssertEqual(sample, 7_198_560_000)
        XCTAssertEqual(time.tick(atSample: sample), lastBar)
        XCTAssertEqual(time.position(atSample: sample), Double(lastBar), accuracy: 1e-6)
        XCTAssertEqual(time.sample(atPosition: Double(lastBar)), sample)
    }

    /// Where `Int64(_:)` would stop the app, the conversions saturate or read as 0: a rate that is
    /// no number, a tick or a time past anything a song holds.
    func testConversionsNeverTrapOnNumbersNoSongCanHold() {
        XCTAssertEqual(TimeConversion(bpm: 120, sampleRate: .nan).sampleRate, 48_000)
        XCTAssertEqual(TimeConversion(bpm: 120, sampleRate: 0).sampleRate, 48_000)
        XCTAssertEqual(TimeConversion(bpm: 120, sampleRate: -1).sampleRate, 48_000)
        XCTAssertEqual(TimeConversion(bpm: 120, sampleRate: 0).tick(atSample: 24_000), 960, "no division by zero")

        let time = TimeConversion(bpm: 120, sampleRate: 48_000)
        XCTAssertEqual(time.sample(at: .max), .max)
        XCTAssertEqual(time.sample(at: .min), .min)
        XCTAssertEqual(time.sample(atPosition: .infinity), 0)
        XCTAssertEqual(time.sample(atPosition: 1e300), .max)
        XCTAssertEqual(time.tempoMap.tick(atSeconds: 1e300), .max)
        XCTAssertEqual(time.tempoMap.tick(atSeconds: -1e300), .min)
        XCTAssertGreaterThan(time.tick(atSample: .max), MusicalTime.maximumTick)

        XCTAssertEqual(MusicalTime.integer(.nan), 0)
        XCTAssertEqual(MusicalTime.integer(.infinity), .max)
        XCTAssertEqual(MusicalTime.integer(-Double.infinity), .min)
        XCTAssertEqual(MusicalTime.integer(1e30), .max)
        XCTAssertEqual(MusicalTime.integer(-1e30), .min)
        XCTAssertEqual(MusicalTime.integer(24_000), 24_000)
    }
}
