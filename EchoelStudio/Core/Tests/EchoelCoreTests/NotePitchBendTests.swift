import XCTest
@testable import EchoelCore

final class NotePitchBendTests: XCTestCase {
    func testMovingSplittingAndUndoKeepTheCurveWithItsNote() async throws {
        try await MainActor.run {
            let clip = ClipID(), track = TrackID()
            let store = ProjectStore(project: Project())
            try store.perform([.addTrack(id: track, name: "Keys", kind: .instrument, index: nil),
                               .createClip(track: track, id: clip, name: "Take", length: 960)], title: "Prepare")
            let before = try ProjectCodec.encode(store.project)
            var note = Note(pitch: 60, start: 48, length: 480,
                            pitchBends: [.init(offset: 12, value: 0xDEAD_1234), .init(offset: 300, value: .max)])
            try store.perform(.addNotes(clip, [note]))
            XCTAssertEqual(store.project.formatVersion, 7)
            let encoded = try ProjectCodec.encode(store.project)
            XCTAssertEqual(try ProjectCodec.decode(encoded), store.project)
            let text = String(decoding: encoded, as: UTF8.self)
            XCTAssertThrowsError(try ProjectCodec.decode(Data(text.replacingOccurrences(
                of: "\"formatVersion\" : 7", with: "\"formatVersion\" : 6").utf8)))
            note.pitch = 67
            note.start = 72
            try store.perform(.updateNotes(clip, [note]))
            let held = try XCTUnwrap(store.project.track(track)?.clips.first)
            let (head, tail) = Command.split(held, at: 200, head: ClipID(), tail: ClipID())
            XCTAssertEqual(head.notes.first?.pitchBends, [.init(offset: 12, value: 0xDEAD_1234)])
            XCTAssertEqual(tail.notes.first?.pitchBends, [.init(offset: 0, value: 0xDEAD_1234), .init(offset: 172, value: .max)])
            let plan = try XCTUnwrap(PlaybackPlan(compiling: store.project).tracks.first?.clips.first)
            let indices = plan.events.indices.filter { if case .notePitchBend = plan.events[$0].kind { true } else { false } }
            XCTAssertEqual(indices.map { plan.events[$0].pitch }, [67, 67])
            XCTAssertEqual(indices.map { plan.events[$0].tick }, [84, 372])
            var restored: [Int] = []
            plan.heldNotes.visit(before: indices[1], releasingAfter: { _ in true }, attack: { restored.append($0) },
                                 bend: { restored.append($0) })
            XCTAssertEqual(restored, [0, indices[0]])
            store.undo()
            XCTAssertEqual(try ProjectCodec.encode(store.project), encoded)
            store.undo()
            XCTAssertEqual(try ProjectCodec.encode(store.project), before)
        }
    }

    func testRejectsOutOfRangeOrUnorderedPointsBeforeChangingTheClip() throws {
        let clip = Clip(id: ClipID(), name: "Take", length: 960)
        for offsets: [Tick] in [[], [-1], [240], [20, 20], [20, 19]] {
            let note = Note(pitch: 60, start: 0, length: 240,
                            pitchBends: offsets.map { .init(offset: $0, value: 0xABCD_0001) })
            XCTAssertThrowsError(try Command.validate(note, in: clip))
        }
    }

    func testARangeOutsideOneToNinetySixIsRefused() throws {
        var song = Project()
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "A", length: 3_840).apply(to: &song)
        for range in [0, -1, 97, Int.max] {
            let note = Note(pitch: 60, start: 0, length: 480, pitchBends: [.init(offset: 0, value: 1, range: range)])
            XCTAssertThrowsError(try Command.addNotes(clip, [note]).apply(to: &song))
        }
    }

    /// Format 9: a curve that states its own range. Without one the song keeps the older number.
    func testACurveWithItsOwnRangeNeedsTheReaderThatKnowsIt() throws {
        var song = Project()
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "A", length: 3_840).apply(to: &song)
        var note = Note(pitch: 60, start: 0, length: 480, pitchBends: [.init(offset: 0, value: 0xC000_0000)])
        try Command.addNotes(clip, [note]).apply(to: &song)
        XCTAssertEqual(song.formatVersion, 7)
        note.pitchBends = [.init(offset: 0, value: 0xC000_0000, range: 24), .init(offset: 240, value: 0x8000_0000, range: 24)]
        try Command.updateNotes(clip, [note]).apply(to: &song)
        XCTAssertEqual(song.formatVersion, 9)
        let data = try ProjectCodec.encode(song)
        XCTAssertEqual(try ProjectCodec.decode(data), song)
        let claimed = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\"formatVersion\" : 9", with: "\"formatVersion\" : 8")
        XCTAssertThrowsError(try ProjectCodec.decode(Data(claimed.utf8)), "it must not pass for a song an older build can read")
        // Cutting the note keeps the range with the value that holds over the cut.
        let held = try XCTUnwrap(song.track(track)?.clips.first)
        let (_, tail) = Command.split(held, at: 120, head: ClipID(), tail: ClipID())
        XCTAssertEqual(tail.notes.first?.pitchBends?.first, .init(offset: 0, value: 0xC000_0000, range: 24))
        XCTAssertEqual(tail.notes.first?.pitchBends?.first?.semitones(own: 2), 12)
        // The plan hands it to the instrument.
        let events = try XCTUnwrap(PlaybackPlan(compiling: try placed(song, track, clip)).tracks.first?.clips.first).events
        XCTAssertTrue(events.contains { $0.kind == .notePitchBend(0xC000_0000, range: 24) })
    }

    private func placed(_ song: Project, _ track: TrackID, _ clip: ClipID) throws -> Project {
        var song = song
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        return song
    }

    func testSemitonesAndValuesAgreeToTheEndsOfTheRange() {
        for range in [1, 24, 48, 96] {
            for semitones in [-Double(range), -0.37, 0, 0.5, Double(range)] {
                let point = Note.PitchBend(offset: 0, semitones: semitones, range: range)
                XCTAssertEqual(point.semitones(own: 2), semitones, accuracy: 0.000_001)
            }
        }
        XCTAssertEqual(Note.PitchBend(offset: 0, semitones: .nan, range: 24).value, 0x8000_0000)
        XCTAssertEqual(Note.PitchBend(offset: 0, value: .max).semitones(own: 2), 2, accuracy: 0.000_001)
    }
}
