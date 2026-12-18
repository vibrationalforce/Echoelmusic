import XCTest
@testable import EchoelCore

final class VideoPadGrooveTests: XCTestCase {
    private static func source(_ notes: [Note]) -> (Project, TrackID, ClipID) {
        let movie = MediaFile(name: "Room", path: "Media/room.mov", frameCount: 192_000,
                              sampleRate: 48_000, kind: .video)
        let id = MediaID()
        let audio = MediaFile(id: id, name: "Room", path: VideoPadPlan.path(source: movie.id, audio: id),
                              frameCount: 192_000, sampleRate: 48_000)
        var instrument = InstrumentSettings(device: .sampler, sample: id)
        instrument.slices = [0, 48_000, 96_000, 144_000].map { SampleSlice(start: $0) }
        let cc = ControlChange(kind: .controller(number: 74), start: 180, value: 100)
        let clip = Clip(name: "Take", length: 3840, notes: notes, controls: [cc])
        let track = Track(name: "Video pads", kind: .instrument, clips: [clip],
                          placements: [Placement(clip: clip.id, start: 960), Placement(clip: clip.id, start: 4800)],
                          instrument: instrument)
        let project = Project(tempo: 150, tracks: [track], media: [movie, audio])
        return (project, track.id, clip.id)
    }

    func testLockedPadsControllersAndNonPadNotesSurviveShuffleFilmSaveAndUndo() async throws {
        let locked = Note(pitch: 36, start: 0, length: 240)
        let stroke = Note(pitch: 37, start: 240, length: 480)
        let outside = Note(pitch: 52, start: 720, length: 240)
        let (source, id, clip) = Self.source([locked, stroke, outside])
        try await MainActor.run {
            let store = ProjectStore(project: source)
            var options = VideoPadGroove.Options()
            options.velocitySpread = 0
            options.locked = [0, 3]
            options.repeats = .sixteenth
            let draft = try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store)
            XCTAssertTrue(store.undoStack.isEmpty)
            XCTAssertEqual(store.project, source)
            XCTAssertEqual(draft.original.tracks[0].clips[0], source.tracks[0].clips[0])
            XCTAssertNotNil(VideoPadPlan.source(for: draft.original.tracks[0], in: draft.original))
            XCTAssertNotNil(VideoPadPlan.source(for: draft.variation.tracks[0], in: draft.variation))
            let varied = draft.variation.tracks[0].clips[0]
            XCTAssertEqual(varied.notes.map(\.pitch), [36, 38, 38, 52])
            XCTAssertEqual(varied.notes.map(\.start), [0, 240, 480, 720])
            XCTAssertEqual(varied.notes.first, locked)
            XCTAssertEqual(varied.notes.last, outside)
            XCTAssertEqual(varied.notes[1].id, stroke.id)
            XCTAssertEqual(varied.controls, source.tracks[0].clips[0].controls)
            try draft.edit.apply(to: store)
            XCTAssertEqual(store.undoStack.count, 1)
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(saved.tracks[0].clips[0], varied)
            let film = try VideoPadPerformance(track: id, in: saved)
            XCTAssertEqual(film.cutCount, 6)
            XCTAssertEqual(try XCTUnwrap(film.fileSeconds(atSongSeconds: 0.51)), 2.01, accuracy: 1e-8)
            store.undo()
            XCTAssertEqual(store.project, source)
            store.redo()
            XCTAssertEqual(store.project, saved)
        }
    }

    func testTripletRatchetsCarryPerNoteExpressionAndStopAtRetrigger() async throws {
        let bend: UInt32 = 0xa000_0000
        let hit = Note(pitch: 37, velocity: 9, start: 0, length: 1920,
                       pitchBends: [.init(offset: 150, value: bend), .init(offset: 700, value: 0x8000_0000)])
        let next = Note(pitch: 37, start: 960, length: 100)
        let (source, id, clip) = Self.source([hit, next])
        try await MainActor.run {
            let store = ProjectStore(project: source)
            var options = VideoPadGroove.Options()
            options.repeats = .triplet
            options.velocitySpread = 0
            options.shuffle = false
            let draft = try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store)
            let result = draft.variation.tracks[0].clips[0].notes
            XCTAssertEqual(result.map(\.start), [0, 320, 640, 960])
            XCTAssertEqual(result.map(\.length), [320, 320, 320, 100])
            XCTAssertEqual(result.map(\.velocity), [9, 1, 1, 100])
            XCTAssertEqual(result[0].pitchBends, [.init(offset: 150, value: bend)])
            XCTAssertEqual(result[1].pitchBends, [.init(offset: 0, value: bend)])
            XCTAssertEqual(result[2].pitchBends, [.init(offset: 0, value: bend), .init(offset: 60, value: 0x8000_0000)])
            XCTAssertEqual(result[3], next)
        }
    }

    func testSeededCycleKeepsChordsDistinctAndRebasesTempoRamp() async throws {
        let notes = (36...39).map { Note(pitch: $0, velocity: 127, start: 0, length: 480) }
        let (source, id, clip) = Self.source(notes)
        try await MainActor.run {
            var song = source
            song.tempoChanges = [TempoChange(tick: 1920, bpm: 130, curve: .linear)]
            let store = ProjectStore(project: song)
            var options = VideoPadGroove.Options()
            options.velocitySpread = 32
            let draft = try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store)
            let replay = try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store)
            let hits = draft.variation.tracks[0].clips[0].notes
            XCTAssertEqual(hits, replay.variation.tracks[0].clips[0].notes)
            XCTAssertEqual(Set(hits.map(\.pitch)), Set(notes.map(\.pitch)))
            for hit in hits {
                XCTAssertNotEqual(hit.pitch, notes.first { $0.id == hit.id }?.pitch)
                XCTAssertTrue((95...127).contains(hit.velocity))
            }
            XCTAssertEqual(draft.swingOrigin, 960)
            let duration = song.tempoMap.seconds(at: 1920) - song.tempoMap.seconds(at: 960)
            XCTAssertEqual(draft.variation.tempoMap.seconds(at: 960), duration, accuracy: 1e-8)
        }
    }

    func testRejectsStalePreviewInvalidLockAndNoOp() async throws {
        let (song, id, clip) = Self.source([Note(pitch: 36, start: 0, length: 240)])
        try await MainActor.run {
            let store = ProjectStore(project: song)
            var options = VideoPadGroove.Options()
            let preview = try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store)
            try store.perform(.renameProject(name: "Updated"))
            XCTAssertThrowsError(try preview.edit.apply(to: store))
            store.open(song)
            XCTAssertThrowsError(try preview.edit.apply(to: store))
            options.locked = [0]
            XCTAssertThrowsError(try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store))
            options.locked = [4]
            XCTAssertThrowsError(try VideoPadGroove.preview(track: id, clip: clip, options: options, in: store))
            XCTAssertTrue(store.undoStack.isEmpty)
            XCTAssertEqual(store.project, song)
        }
    }
}
