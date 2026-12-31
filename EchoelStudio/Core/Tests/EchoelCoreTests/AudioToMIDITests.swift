import XCTest
@testable import EchoelCore

/// Convert to MIDI (A2M): notes heard in an audio region become a clip at the region's place,
/// on the grid and in the key when asked, through the one door as one step.
final class AudioToMIDITests: XCTestCase {
    private let rate = 48_000.0
    private let quarter = MusicalTime.ticksPerQuarter

    /// A song at 120 BPM with an audio track holding a two-and-a-half-second region at bar 2.
    private func song() throws -> (project: Project, track: TrackID, region: RegionID) {
        var project = Project(tempo: 120)
        let track = TrackID(), region = RegionID()
        let file = MediaFile(name: "Melody", path: "Media/melody.wav", frameCount: 120_000, sampleRate: rate)
        try Command.addTrack(id: track, name: "Voice", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.placeAudio(track: track, id: region, media: file.id, start: 4 * quarter).apply(to: &project)
        return (project, track, region)
    }

    /// C4, E4 and G4, half a second each, a quarter second apart.
    private let melody = [
        HeardNote(start: 0.25, length: 0.5, hertz: 261.63, velocity: 90),
        HeardNote(start: 1.0, length: 0.5, hertz: 329.63, velocity: 100),
        HeardNote(start: 1.75, length: 0.5, hertz: 392.0, velocity: 110),
    ]

    private func region(_ project: Project, _ track: TrackID, _ id: RegionID) throws -> AudioRegion {
        try XCTUnwrap(project.track(track)?.regions.first { $0.id == id })
    }

    func testOnlyNotesThatOverlapTheRegionCanTakeItsFirstTick() throws {
        let (project, track, id) = try song()
        let notes = [HeardNote(start: -1, length: 0.3, hertz: 220, velocity: 80),
                     HeardNote(start: -0.5, length: 0.5, hertz: 330, velocity: 85),
                     HeardNote(start: -0.1, length: 0.6, hertz: 440, velocity: 90)]
        let result = try XCTUnwrap(AudioToMIDI.clip(heard: notes, region: try region(project, track, id), in: project))
        XCTAssertEqual(result.notes.map(\.pitch), [69])
        XCTAssertEqual(result.notes.map(\.start), [0])
        XCTAssertEqual(result.notes.map(\.length), [quarter])
    }

    func testTheHeardNotesBecomeTicksFromTheRegionsStart() throws {
        let (project, track, id) = try song()
        let made = try XCTUnwrap(AudioToMIDI.clip(heard: melody, region: try region(project, track, id), in: project))
        // At 120 BPM a second is two quarters.
        XCTAssertEqual(made.notes.map(\.pitch), [60, 64, 67])
        XCTAssertEqual(made.notes.map(\.start), [quarter / 2, 2 * quarter, 7 * quarter / 2])
        XCTAssertEqual(made.notes.map(\.length), [quarter, quarter, quarter])
        XCTAssertEqual(made.notes.map(\.velocity), [90, 100, 110])
        XCTAssertEqual(made.length, 5 * quarter, "the clip spans the region")
    }

    func testTheGridMovesTheNotesOntoItsLines() throws {
        let (project, track, id) = try song()
        let late = [HeardNote(start: 0.27, length: 0.46, hertz: 261.63, velocity: 90)]
        let free = try XCTUnwrap(AudioToMIDI.clip(heard: late, region: try region(project, track, id), in: project))
        XCTAssertNotEqual(free.notes.first?.start, quarter / 2, "off keeps the note where it was heard")
        let snapped = try XCTUnwrap(AudioToMIDI.clip(heard: late, region: try region(project, track, id), in: project,
                                                     options: .init(snap: .eighth)))
        XCTAssertEqual(snapped.notes.first?.start, quarter / 2)
        XCTAssertEqual(snapped.notes.first?.length, quarter)
    }

    func testTheKeyMovesAPitchIntoTheScale() throws {
        var (project, track, id) = try song()
        try Command.setScale(.major).apply(to: &project)
        let sharp = [HeardNote(start: 0, length: 0.5, hertz: 369.99, velocity: 90)] // F♯4
        let free = try XCTUnwrap(AudioToMIDI.clip(heard: sharp, region: try region(project, track, id), in: project))
        XCTAssertEqual(free.notes.first?.pitch, 66)
        let keyed = try XCTUnwrap(AudioToMIDI.clip(heard: sharp, region: try region(project, track, id), in: project,
                                                   options: .init(snapsToKey: true)))
        XCTAssertEqual(keyed.notes.first?.pitch, 65, "between F and G, the lower one")
    }

    func testTheClipStaysOneVoice() throws {
        let (project, track, id) = try song()
        let overlapping = [
            HeardNote(start: 0, length: 1, hertz: 261.63, velocity: 90),
            HeardNote(start: 0.5, length: 0.5, hertz: 293.66, velocity: 90),
            HeardNote(start: 0.5, length: 0.5, hertz: 440, velocity: 90),
            HeardNote(start: .nan, length: 0.5, hertz: 440, velocity: 90),
            HeardNote(start: 2, length: 0.2, hertz: 0, velocity: 90),
            HeardNote(start: 9, length: 0.2, hertz: 440, velocity: 90),
        ]
        let made = try XCTUnwrap(AudioToMIDI.clip(heard: overlapping, region: try region(project, track, id), in: project))
        XCTAssertEqual(made.notes.map(\.pitch), [60, 62])
        XCTAssertEqual(made.notes.first?.length, quarter, "it ends where the next note begins")
    }

    func testConvertIsOneUndoStepOnANewTrackAfterTheRegionsTrack() async throws {
        let (project, track, id) = try song()
        let newTrack = TrackID()
        let commands = try XCTUnwrap(AudioToMIDI.commands(heard: melody, region: id, on: track, in: project,
                                                          destination: .newTrack(newTrack)))
        let place = 4 * quarter
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(commands, title: AudioToMIDI.title)
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertEqual(store.project.tracks.map(\.id), [track, newTrack])
            let made = try XCTUnwrap(store.project.track(newTrack))
            XCTAssertEqual(made.kind, .instrument)
            XCTAssertEqual(made.clips.first?.notes.map(\.pitch), [60, 64, 67])
            XCTAssertEqual(made.placements.first?.start, place, "at the region's place")
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }

    /// Converting one region twice onto new tracks gives two names: "Melody MIDI", then
    /// "Melody MIDI 2".
    func testASecondConversionOntoANewTrackIsNumbered() throws {
        let fixture = try song()
        var project = fixture.project
        let first = TrackID(), second = TrackID()
        for target in [first, second] {
            let commands = try XCTUnwrap(AudioToMIDI.commands(heard: melody, region: fixture.region, on: fixture.track,
                                                              in: project, destination: .newTrack(target)))
            for command in commands { try command.apply(to: &project) }
        }
        XCTAssertEqual(project.track(first)?.name, "Melody MIDI")
        XCTAssertEqual(project.track(second)?.name, "Melody MIDI 2")
    }

    func testConvertOntoAChosenInstrumentTrack() throws {
        var (project, track, id) = try song()
        let keys = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        let commands = try XCTUnwrap(AudioToMIDI.commands(heard: melody, region: id, on: track, in: project,
                                                          destination: .track(keys)))
        for command in commands { try command.apply(to: &project) }
        XCTAssertEqual(project.track(keys)?.clips.first?.name, "Melody")
        XCTAssertEqual(project.tracks.count, 2)
    }

    func testNothingHeardOrNoInstrumentTrackGivesNoCommands() throws {
        let (project, track, id) = try song()
        XCTAssertNil(AudioToMIDI.commands(heard: [], region: id, on: track, in: project, destination: .newTrack(TrackID())))
        XCTAssertNil(AudioToMIDI.commands(heard: melody, region: id, on: track, in: project, destination: .track(track)),
                     "an audio track holds no MIDI clip")
        XCTAssertNil(AudioToMIDI.commands(heard: melody, region: RegionID(), on: track, in: project,
                                          destination: .newTrack(TrackID())))
    }

    func testThePitchOfAFrequency() {
        XCTAssertEqual(AudioToMIDI.pitch(ofHertz: 440), 69)
        XCTAssertEqual(AudioToMIDI.pitch(ofHertz: 442, concertPitch: 442), 69)
        XCTAssertEqual(AudioToMIDI.pitch(ofHertz: 261.63), 60)
        XCTAssertNil(AudioToMIDI.pitch(ofHertz: 0))
        XCTAssertNil(AudioToMIDI.pitch(ofHertz: .nan))
        XCTAssertEqual(AudioToMIDI.pitch(ofHertz: 1e9), 127)
    }

    // MARK: the clip sounds with the region

    private func made(_ heard: [HeardNote], _ project: Project, _ track: TrackID, _ id: RegionID,
                      _ options: AudioToMIDI.Options = .init()) throws -> [Note] {
        try XCTUnwrap(AudioToMIDI.clip(heard: heard, region: try region(project, track, id), in: project, options: options)).notes
    }

    func testATransposedOrRePitchedRegionGivesTheNoteThatSounds() throws {
        var (project, track, id) = try song()
        let sung = [HeardNote(start: 0.25, length: 0.5, hertz: 261.63, velocity: 90)]
        try Command.setRegionTranspose(track: track, id, cents: 300).apply(to: &project)
        XCTAssertEqual(try made(sung, project, track, id).map(\.pitch), [63])
        try Command.setRegionTranspose(track: track, id, cents: 0).apply(to: &project)
        try Command.setRegionWarp(track: track, id, nativeBPM: 120, followsTempo: true).apply(to: &project)
        try Command.setTempo(bpm: 60).apply(to: &project)
        XCTAssertEqual(try made(sung, project, track, id).map(\.pitch), [60], "Tones keeps the pitch")
        try Command.setRegionWarpMode(track: track, id, mode: .rePitch).apply(to: &project)
        XCTAssertEqual(try made(sung, project, track, id).map(\.pitch), [48], "half the speed is an octave down")
        XCTAssertEqual(try made(sung, project, track, id).map(\.start), [quarter / 2], "over its native tempo")
    }

    func testTheRegionsGainMovesTheVelocity() throws {
        var (project, track, id) = try song()
        let sung = [HeardNote(start: 0, length: 0.5, hertz: 440, velocity: 90)]
        try Command.setRegionGain(track: track, id, gainDB: -12).apply(to: &project)
        XCTAssertEqual(try made(sung, project, track, id).map(\.velocity), [90 - 32])
        try Command.setRegionGain(track: track, id, gainDB: 24).apply(to: &project)
        XCTAssertEqual(try made(sung, project, track, id).map(\.velocity), [127])
    }

    /// With the grid off the note sounds where it was heard, whatever the song's swing.
    func testSwingIsTakenBackSoTheNoteSoundsWhereItWasHeard() throws {
        for amount in [0, 0.3, 1] {
            let swing = Swing(amount)
            for tick in Tick(-700)...1_500 { XCTAssertEqual(swing.written(at: swing.position(of: tick)), Double(tick), accuracy: 1e-6) }
        }
        var (project, track, id) = try song()
        project.context.swing = 1
        for heardAt: Tick in [0, 100, 240, 320, 400, 479, 480, 960] {
            // 120 BPM: 1,920 ticks a second.
            let heard = [HeardNote(start: Double(heardAt) / 1_920, length: 0.25, hertz: 440, velocity: 90)]
            let written = try XCTUnwrap(try made(heard, project, track, id).first?.start)
            XCTAssertEqual(Swing(1).position(of: 4 * quarter + written), Double(4 * quarter + heardAt), accuracy: 1)
        }
        // Sung with the swing: the second sixteenth is written on its line.
        let sung = [HeardNote(start: 320.0 / 1_920, length: 0.08, hertz: 440, velocity: 90)]
        XCTAssertEqual(try made(sung, project, track, id, .init(snap: .sixteenth)).first?.start, 240)
        XCTAssertEqual(try made(sung, project, track, id).first?.start, 240)
    }

    /// Recorded from a sixteenth on, the clip starts where that sixteenth is written.
    func testARegionOffTheEighthsKeepsItsFirstNotesWithSwing() throws {
        for (start, amount) in [(Tick(240), 1.0), (240, 0.4), (3_000, 1), (300, 0.7), (240, 0)] {
            var (project, track, id) = try song()
            project.context.swing = amount
            let index = try XCTUnwrap(project.trackIndex(track))
            project.tracks[index].regions[0].start = start
            for later: Tick in [0, 40, 80, 240, 700] {
                let heard = [HeardNote(start: Double(later) / 1_920, length: 0.25, hertz: 440, velocity: 90)]
                let commands = try XCTUnwrap(AudioToMIDI.commands(heard: heard, region: id, on: track, in: project, destination: .newTrack(TrackID())))
                var song = project
                for command in commands { try command.apply(to: &song) }
                let new = try XCTUnwrap(song.tracks.first { $0.kind == .instrument && !$0.placements.isEmpty })
                let written = new.placements[0].start + new.clips[0].notes[0].start
                XCTAssertEqual(Swing(amount).position(of: written), Double(start + later), accuracy: 1, "\(later) after \(start), swing \(amount)")
            }
        }
    }

    func testWithSwingAGridHoldsInsideTheClipAndRegionsStillMeet() throws {
        var (project, track, id) = try song()
        project.context.swing = 1
        let index = try XCTUnwrap(project.trackIndex(track))
        project.tracks[index].regions[0].start = 240
        let heard = [HeardNote(start: 0, length: 0.25, hertz: 440, velocity: 90)]
        let commands = try XCTUnwrap(AudioToMIDI.commands(heard: heard, region: id, on: track, in: project, destination: .newTrack(TrackID()),
                                                         options: .init(snap: .sixteenth)))
        for command in commands { try command.apply(to: &project) }
        let new = try XCTUnwrap(project.tracks.first { $0.kind == .instrument && !$0.placements.isEmpty })
        XCTAssertEqual(new.placements[0].start % 240, 0, "the clip counts its lines from a line of the song")
        XCTAssertEqual(new.clips[0].notes[0].start % 240, 0)

        for amount in [0, 0.4, 1] {
            var (pair, track, id) = try song()
            pair.context.swing = amount
            let index = try XCTUnwrap(pair.trackIndex(track))
            pair.tracks[index].regions[0].start = 0
            pair.tracks[index].regions[0].length = 6_000 // 240 ticks at 120 BPM and 48 kHz
            var next = pair.tracks[index].regions[0]
            next.id = RegionID()
            next.start = 240
            pair.tracks[index].regions.append(next)
            for (first, second) in [(id, next.id), (next.id, id)] {
                var song = pair
                let target = TrackID()
                for command in try XCTUnwrap(AudioToMIDI.commands(heard: heard, region: first, on: track, in: song, destination: .newTrack(target))) {
                    try command.apply(to: &song)
                }
                let other = try XCTUnwrap(song.tracks[index].regions.first { $0.id == second })
                XCTAssertFalse(AudioToMIDI.overlaps(target, region: other, in: song), "swing \(amount)")
                XCTAssertTrue(AudioToMIDI.overlaps(target, region: try XCTUnwrap(song.tracks[index].regions.first { $0.id == first }), in: song))
            }
        }
    }

    func testThePitchCurveIsKeptWhenAsked() throws {
        var (project, track, id) = try song()
        let curve = (0..<90).map { step -> HeardNote.Point in
            let time = Double(step) * 0.005
            return .init(time: time, hertz: 440 * Foundation.pow(2, 0.5 * Foundation.sin(2 * Double.pi * 5 * time) / 12))
        }
        let sung = [HeardNote(start: 0.5, length: 0.5, hertz: 440, velocity: 90, contour: curve)]
        XCTAssertNil(try made(sung, project, track, id).first?.pitchBends, "off by default")
        let note = try XCTUnwrap(try made(sung, project, track, id, .init(keepsPitchCurve: true)).first)
        let bends = try XCTUnwrap(note.pitchBends)
        XCTAssertEqual(bends.map { $0.semitones(own: 2) }.max() ?? 0, 0.5, accuracy: 0.04)
        XCTAssertEqual(bends.map { $0.semitones(own: 2) }.min() ?? 0, -0.5, accuracy: 0.04)
        for bend in bends {
            XCTAssertEqual(bend.semitones(own: 2), 0.5 * Foundation.sin(2 * Double.pi * 5 * Double(bend.offset) / 1_920), accuracy: 0.03)
        }
        // It goes through the door, and every offset rises inside the note.
        for command in try XCTUnwrap(AudioToMIDI.commands(heard: sung, region: id, on: track, in: project,
                                                          destination: .newTrack(TrackID()), options: .init(keepsPitchCurve: true))) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.tracks.last?.clips.first?.notes.first?.pitchBends, bends)
        // In another tuning the curve still ends on what was sung.
        project.context.concertPitch = 432
        let lower = try XCTUnwrap(try made([HeardNote(start: 0, length: 0.5, hertz: 440, velocity: 90, contour: [.init(time: 0, hertz: 440)])],
                                           project, track, id, .init(keepsPitchCurve: true)).first)
        XCTAssertEqual(lower.pitch, 69)
        XCTAssertEqual(try XCTUnwrap(lower.pitchBends?.first).semitones(own: 2), 12 * Foundation.log2(440 / 432.0), accuracy: 0.001)
        XCTAssertEqual(lower.pitchBends?.first?.offset, 0)
    }

    // MARK: the preview before the song changes

    func testANoteCanBeLeftOutOrMovedBeforeItIsAdded() throws {
        let (project, track, id) = try song()
        var heard = melody
        heard[1].isTaken = false
        heard[2].semitones = -12
        let result = try XCTUnwrap(AudioToMIDI.made(from: heard, region: try region(project, track, id), in: project))
        XCTAssertEqual(result.notes.map(\.heard), [0, 2])
        XCTAssertEqual(result.notes.map(\.note.pitch), [60, 55])
        for index in heard.indices { heard[index].isTaken = false }
        XCTAssertNil(AudioToMIDI.commands(heard: heard, region: id, on: track, in: project, destination: .newTrack(TrackID())))
    }

    func testThePreviewPlaysTheWrittenNotesAlone() throws {
        var (project, track, id) = try song()
        project.context.swing = 0.5
        try Command.setTempoChange(at: 6 * quarter, bpm: 90).apply(to: &project)
        let place = try region(project, track, id)
        let result = try XCTUnwrap(AudioToMIDI.made(from: melody, region: place, in: project))
        let all = try XCTUnwrap(AudioToMIDI.audition(result.notes, region: place, in: project))
        XCTAssertEqual(all.song.tracks.count, 1)
        XCTAssertTrue(all.song.media.isEmpty)
        XCTAssertEqual(all.song.tracks.first?.clips.first?.notes.map(\.pitch), [60, 64, 67])
        XCTAssertEqual(all.song.tracks.first?.clips.first?.notes.first?.start, 0, "no waiting for the first note")
        let later = try XCTUnwrap(AudioToMIDI.audition(result.notes, from: 1, region: place, in: project))
        XCTAssertEqual(later.song.tracks.first?.clips.first?.notes.map(\.pitch), [64, 67])
        XCTAssertEqual(later.swingOrigin, place.start + result.notes[1].note.start)
        // The seconds between two notes are the song's.
        let notes = try XCTUnwrap(later.song.tracks.first?.clips.first?.notes)
        XCTAssertEqual(later.song.tempoMap.seconds(at: notes[1].start),
                       project.tempoMap.seconds(at: place.start + result.notes[2].note.start)
                           - project.tempoMap.seconds(at: place.start + result.notes[1].note.start), accuracy: 0.002)
        XCTAssertNil(AudioToMIDI.audition([], region: place, in: project))
    }

    /// The notes belong to one stretch of one file. A trim while the song is being heard, or an
    /// earlier version of the song, ends that; moving the region or a new tempo does not.
    func testAHearingHoldsOnlyForTheStretchItHeard() throws {
        var (project, track, id) = try song()
        let basis = try XCTUnwrap(AudioToMIDI.Basis(track: track, region: id, in: project))
        try Command.setTempo(bpm: 90).apply(to: &project)
        XCTAssertTrue(basis.holds(in: project))
        var trimmed = project
        try Command.trimRegion(track: track, id, offset: 24_000, length: 96_000).apply(to: &trimmed)
        XCTAssertFalse(basis.holds(in: trimmed))
        XCTAssertFalse(basis.holds(in: Project()))
        XCTAssertNil(AudioToMIDI.Basis(track: track, region: RegionID(), in: project))
    }

    func testAClipAlreadyThereIsNamed() throws {
        var (project, track, id) = try song()
        let keys = TrackID(), clip = ClipID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        let place = try region(project, track, id)
        XCTAssertFalse(AudioToMIDI.overlaps(keys, region: place, in: project))
        try Command.createClip(track: keys, id: clip, name: "Bar", length: 4 * quarter).apply(to: &project)
        try Command.placeClip(track: keys, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        XCTAssertFalse(AudioToMIDI.overlaps(keys, region: place, in: project), "it ends where the region starts")
        try Command.placeClip(track: keys, id: PlacementID(), clip: clip, start: 8 * quarter).apply(to: &project)
        XCTAssertTrue(AudioToMIDI.overlaps(keys, region: place, in: project))
    }
}
