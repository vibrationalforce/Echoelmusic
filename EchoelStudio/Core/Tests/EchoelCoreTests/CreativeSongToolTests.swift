import EchoelCore
import XCTest

final class CreativeSongToolTests: XCTestCase {
    @MainActor func testPreviewIsInertAndMultipleMixerChangesUndoTogether() async throws {
        let store = ProjectStore(project: Project())
        try CreativeSongTool.examplePhrase(in: store).apply(to: store)
        let track = try XCTUnwrap(store.project.tracks.first?.id)
        let original = store.project
        let count = store.undoStack.count
        let draft = try CreativeSongTool.mix.preview([.track: "1", .volume: "-12,5", .pan: "0.5", .mute: "on"], in: store)
        XCTAssertTrue(draft.changesSong)
        XCTAssertTrue(draft.detail.contains("Example Phrase"))
        XCTAssertEqual(store.project, original)
        try draft.apply(to: store)
        XCTAssertEqual(store.project.tracks.first?.id, track)
        XCTAssertEqual(store.undoStack.count, count + 1)
        XCTAssertThrowsError(try draft.apply(to: store))
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    @MainActor func testDraftExpiresOnReopenAndAfterAnotherEdit() async throws {
        let store = ProjectStore(project: Project())
        let draft = try CreativeSongTool.tempo.preview([.bpm: "141"], in: store)
        let otherWindow = ProjectStore(project: store.project)
        XCTAssertThrowsError(try draft.apply(to: otherWindow))
        XCTAssertFalse(otherWindow.canUndo)
        try store.perform(.setTempo(bpm: 123))
        XCTAssertThrowsError(try draft.apply(to: store))
        let second = try CreativeSongTool.tempo.preview([.bpm: "141"], in: store)
        store.open(store.project)
        XCTAssertThrowsError(try second.apply(to: store))
        XCTAssertEqual(store.project.tempo, 123)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testInvalidInputsAndReadOnlyChordsDoNotWrite() async throws {
        let store = ProjectStore(project: Project())
        try CreativeSongTool.examplePhrase(in: store).apply(to: store)
        let key = try CreativeSongTool.key.preview([.root: "C", .scale: "minor"], in: store)
        try key.apply(to: store)
        let original = store.project, count = store.undoStack.count
        for argument in ["NaN", "inf", "1e500", "0", ""] {
            XCTAssertThrowsError(try CreativeSongTool.tempo.preview([.bpm: argument], in: store))
        }
        XCTAssertThrowsError(try CreativeSongTool.repeatClip.preview([.track: "1", .bar: "1", .times: "9999999999999"], in: store))
        let chords = try CreativeSongTool.chords.preview([.track: "1", .bar: "1"], in: store)
        XCTAssertFalse(chords.changesSong)
        XCTAssertFalse(chords.detail.isEmpty)
        try chords.apply(to: store)
        XCTAssertEqual(store.project, original)
        XCTAssertEqual(store.undoStack.count, count)
    }

    @MainActor func testDrumPreviewDisclosesNoteReplacementAndEveryLinkedUse() async throws {
        let store = ProjectStore(project: try StarterProject.fourTracks.project())
        let track = try XCTUnwrap(store.project.tracks.first { $0.instrument.device == .drums })
        let clip = try XCTUnwrap(track.clips.first)
        let bar = MusicalTime.ticksPerBar(store.project.timeSignature)
        try store.perform(.placeClip(track: track.id, id: PlacementID(), clip: clip.id, start: bar))
        let fields: [CreativeSongTool.Field: String] = [
            .track: track.name, .drum: "kick", .pattern: "x...", .bar: "1", .bars: "1"
        ]
        let first = try CreativeSongTool.percussion.preview(fields, in: store)
        XCTAssertTrue(first.detail.contains("Arrangement placements · 2. Scene slots · 1."))
        try first.apply(to: store)
        let original = store.project
        var changed = fields
        changed[.pattern] = "x.x."
        let second = try CreativeSongTool.percussion.preview(changed, in: store)
        XCTAssertTrue(second.detail.contains("Notes removed · 4"))
        XCTAssertTrue(second.detail.contains("Notes added · 8"))
        XCTAssertEqual(store.project, original)
        try second.apply(to: store)
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    @MainActor func testExamplePreviewIsInertAndAddsOnlyAPlayableTrackInOneStep() async throws {
        let store = ProjectStore(project: Project())
        try store.perform(.setTempo(bpm: 150))
        let before = store.project
        let proposal = try CreativeSongTool.examplePhrase(in: store)
        XCTAssertEqual(before, store.project)
        try proposal.apply(to: store)
        let track = try XCTUnwrap(store.project.tracks.first)
        XCTAssertEqual(track.clips.first?.notes.count, 8)
        XCTAssertEqual(track.placements.first?.clip, track.clips.first?.id)
        XCTAssertEqual(store.project.scenes, before.scenes)
        XCTAssertEqual(store.project.tempo, 150)
        store.undo()
        XCTAssertEqual(store.project, before)
    }
}
