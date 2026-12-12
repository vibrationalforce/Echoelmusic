import XCTest
@testable import EchoelCore

final class CreativeSketchTests: XCTestCase {
    func testPreviewIsUnchangedAndApplyAddsAlignedTracksWithOneUndo() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let existing = TrackID(), clip = ClipID()
            let bar = MusicalTime.ticksPerBar(store.project.timeSignature)
            try store.perform([.addTrack(id: existing, name: "Existing", kind: .instrument, index: nil),
                               .createClip(track: existing, id: clip, name: "Keep", length: bar),
                               .addNotes(clip, [Note(pitch: 60, start: 0, length: 240)]),
                               .placeClip(track: existing, id: PlacementID(), clip: clip, start: 0)], title: "Existing")
            let before = store.project
            let preview = try CreativeSketch.preview(in: store, bars: 4, seed: 42, feel: .driving, fallback: .minor)
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(preview.isolatedSong.tracks.count, 4)
            XCTAssertTrue(preview.isolatedSong.masterInserts.isEmpty)
            try preview.apply(to: store)
            XCTAssertEqual(store.project.tracks.count, before.tracks.count + 4)
            XCTAssertEqual(store.project.track(existing), before.track(existing))
            XCTAssertEqual(store.project.context, before.context)
            XCTAssertEqual(store.project.tempo, before.tempo)
            let added = Array(store.project.tracks.suffix(4))
            XCTAssertEqual(added.map { $0.instrument.device }, [.synth, .synth, .synth, .drums])
            for track in added {
                let made = try XCTUnwrap(track.clips.first)
                XCTAssertEqual(made.length, 4 * bar)
                XCTAssertFalse(made.notes.isEmpty)
                XCTAssertEqual(track.placements.map(\.start), [bar])
            }
            for (isolated, committed) in zip(preview.isolatedSong.tracks, added) {
                XCTAssertEqual(isolated.clips, committed.clips)
                XCTAssertEqual(isolated.instrument, committed.instrument)
                XCTAssertEqual(isolated.placements.map(\.start), [0])
            }
            let bass = try XCTUnwrap(added[1].clips.first)
            let drums = try XCTUnwrap(added[3].clips.first)
            XCTAssertEqual(bass.notes.map(\.start), drums.notes.filter { $0.pitch == 36 }.map(\.start))
            XCTAssertEqual(store.undoTitle, "Four-Track Sketch")
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testStalePreviewAndInsufficientCapacityCannotChangeSong() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let preview = try CreativeSketch.preview(in: store, bars: 2, seed: 0, feel: .sparse, fallback: .major)
            try store.perform(.addTrack(id: TrackID(), name: "New", kind: .instrument, index: nil))
            let changed = store.project
            XCTAssertThrowsError(try preview.apply(to: store)) { error in
                XCTAssertEqual(error.localizedDescription, "The song changed. Create a new preview.")
            }
            XCTAssertEqual(store.project, changed)
            for index in 1..<29 {
                try store.perform(.addTrack(id: TrackID(), name: "Track \(index)", kind: .instrument, index: nil))
            }
            let full = store.project
            XCTAssertThrowsError(try CreativeSketch.preview(in: store, bars: 4, seed: 0, feel: .balanced, fallback: .major))
            XCTAssertEqual(store.project, full)
        }
    }
}
