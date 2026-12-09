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
}
