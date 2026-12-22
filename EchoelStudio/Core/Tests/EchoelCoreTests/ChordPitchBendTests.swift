import XCTest
@testable import EchoelCore

final class ChordPitchBendTests: XCTestCase {
    private static let center = UInt32(0x8000_0000)
    private static let fixture: [Note] = [
        .init(pitch: 60, velocity: 75, start: 48, length: 480),
        .init(pitch: 64, velocity: 88, start: 48, length: 480),
        .init(pitch: 67, velocity: 70, start: 48, length: 480),
    ]

    private static func curves(_ notes: [Note]) -> [ChordPitchBend.Voice] {
        let values: [UInt32] = [0xA000_0000, 0x6000_0000]
        return zip(notes, values).map { note, value in
            ChordPitchBend.Voice(noteID: note.id, points: [.init(offset: 96, value: value),
                                                           .init(offset: 192, value: center)])
        }
    }

    func testIndependentOppositeBendsPersistCompileAndUndoTogether() async throws {
        try await MainActor.run {
            let store = ProjectStore(project: Project()), track = TrackID(), clipID = ClipID()
            let originalNotes = Self.fixture
            try store.perform([.addTrack(id: track, name: "Chord", kind: .instrument, index: nil),
                               .createClip(track: track, id: clipID, name: "Held triad", length: 960),
                               .addNotes(clipID, originalNotes)], title: "Fixture")
            let clip = try XCTUnwrap(store.project.track(track)?.clips.first)
            let before = try ProjectCodec.encode(store.project)
            let edit = try ChordPitchBend(source: clip, voices: Self.curves(originalNotes))
            XCTAssertEqual(try ProjectCodec.encode(store.project), before)
            try edit.apply(to: track, in: store)
            let updated = try XCTUnwrap(store.project.track(track)?.clips.first)
            XCTAssertEqual(updated.notes.map(\.id), originalNotes.map(\.id))
            XCTAssertEqual(updated.notes.map(\.velocity), originalNotes.map(\.velocity))
            XCTAssertEqual(updated.notes[2], originalNotes[2])
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(reopened, store.project)
            let plan = try XCTUnwrap(PlaybackPlan(compiling: reopened).tracks.first?.clips.first)
            var output: [UInt32] = [], pitches: [Int] = [], ticks: [Tick] = []
            for event in plan.events {
                if case .notePitchBend(let value) = event.kind {
                    output.append(value); pitches.append(Int(event.pitch)); ticks.append(event.tick)
                }
            }
            XCTAssertEqual(output, [0xA000_0000, 0x6000_0000, Self.center, Self.center])
            XCTAssertEqual(pitches, [60, 64, 60, 64])
            XCTAssertEqual(ticks, [144, 144, 240, 240])
            XCTAssertThrowsError(try edit.apply(to: track, in: store)) { error in
                XCTAssertEqual(error as? ChordPitchBend.Rejection, .staleClip)
            }
            store.undo()
            XCTAssertEqual(try ProjectCodec.encode(store.project), before)
        }
    }

    func testRejectsOverlapAtSamePitchAndInvalidPointsBeforeMutation() throws {
        let notes = Self.fixture
        let overlapping = Clip(id: ClipID(), name: "Unison", length: 960,
                               notes: notes + [.init(pitch: 60, start: 80, length: 100)])
        XCTAssertThrowsError(try ChordPitchBend(source: overlapping, voices: Self.curves(notes))) { error in
            XCTAssertEqual(error as? ChordPitchBend.Rejection, .ambiguousUnison)
        }
        let clip = Clip(id: ClipID(), name: "Triad", length: 960, notes: notes)
        let first = try XCTUnwrap(Self.curves(notes).first)
        XCTAssertThrowsError(try ChordPitchBend(source: clip, voices: [first, first]))
        let invalid = ChordPitchBend.Voice(noteID: notes[1].id, points: [.init(offset: 480, value: .max)])
        XCTAssertThrowsError(try ChordPitchBend(source: clip, voices: [first, invalid]))
    }
}
