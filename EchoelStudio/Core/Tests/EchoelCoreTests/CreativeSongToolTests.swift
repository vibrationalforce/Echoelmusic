import EchoelCore
import XCTest

final class CreativeSongToolTests: XCTestCase {
    @MainActor func testPreviewIsInertAndMultipleMixerChangesUndoTogether() async throws {
        let store = ProjectStore(project: Project())
        let track = try CreativeFilterMode.addExample(to: store)
        let original = store.project
        let count = store.undoStack.count
        let draft = try CreativeSongTool.mix.preview([.track: "1", .volume: "-12,5", .pan: "0.5", .mute: "on"], in: store)
        XCTAssertTrue(draft.changesSong)
        XCTAssertTrue(draft.detail.contains("Handfilter"))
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
        _ = try CreativeFilterMode.addExample(to: store)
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

    @MainActor func testExampleIsAdditiveAndCanBeUndoneIncludingSceneAndSlot() async throws {
        let store = ProjectStore(project: Project())
        try store.perform(.setTempo(bpm: 150))
        let before = store.project
        let id = try CreativeFilterMode.addExample(to: store)
        let track = try XCTUnwrap(store.project.tracks.first { $0.id == id })
        XCTAssertEqual(track.clips.first?.notes.count, 4)
        XCTAssertEqual(track.placements.first?.clip, track.clips.first?.id)
        XCTAssertFalse(store.project.scenes.isEmpty)
        XCTAssertEqual(store.project.tempo, 150)
        store.undo()
        XCTAssertEqual(store.project, before)
    }
}
