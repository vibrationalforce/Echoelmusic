import EchoelCore
import XCTest

final class FilterModeTests: XCTestCase {
    @MainActor private func fixture() throws -> (ProjectStore, TrackID, CreativeFilterMode) {
        let track = TrackID()
        var song = Project()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.setInstrumentParameter(track, key: SynthParameter.cutoff.key.rawValue, value: 500).apply(to: &song)
        let store = ProjectStore(project: song)
        return (store, track, CreativeFilterMode(store: store, track: track))
    }

    @MainActor func testChoiceAndDiscardNeverWriteAndAcceptUndoesInOneStep() async throws {
        let (store, _, mode) = try fixture()
        let original = store.project
        try mode.propose(.darker)
        XCTAssertEqual(mode.proposal?.fromHz, 500)
        XCTAssertEqual(mode.proposal?.toHz, 250)
        mode.discard()
        XCTAssertNil(mode.proposal)
        XCTAssertThrowsError(try mode.apply())
        try mode.propose(.brighter)
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
        try mode.apply()
        XCTAssertEqual(mode.cutoff, 1000)
        XCTAssertNil(mode.proposal)
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertThrowsError(try mode.apply())
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    @MainActor func testReopenedDocumentWithTheSameIDsCannotReceiveAnOldProposal() async throws {
        let (store, _, mode) = try fixture()
        try mode.propose(.brighter)
        store.open(store.project)
        XCTAssertNil(mode.proposal)
        XCTAssertThrowsError(try mode.apply()) { XCTAssertEqual($0 as? CreativeFilterMode.Problem, .outdated) }
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testRenamingAndReorderingDoNotRedirectTheCommandToAnotherSynth() async throws {
        let (store, target, mode) = try fixture()
        let other = TrackID()
        try mode.propose(.brighter)
        try store.perform(.addTrack(id: other, name: "Keys", kind: .instrument, index: 0))
        try store.perform(.renameTrack(target, name: "Bass"))
        let before = store.project
        try mode.apply()
        XCTAssertEqual(mode.trackName, "Bass")
        XCTAssertEqual(mode.cutoff, 1000)
        XCTAssertEqual(store.project.tracks.first, before.tracks.first)
        store.undo()
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testParameterEditedElsewhereInvalidatesOnlyTheOldProposal() async throws {
        let (store, track, mode) = try fixture()
        try mode.propose(.darker)
        try store.perform(.setInstrumentParameter(track, key: SynthParameter.cutoff.key.rawValue, value: 700))
        XCTAssertNil(mode.proposal)
        XCTAssertThrowsError(try mode.apply()) { XCTAssertEqual($0 as? CreativeFilterMode.Problem, .outdated) }
        XCTAssertEqual(mode.cutoff, 700)
        XCTAssertEqual(store.undoStack.count, 1)
        try mode.propose(.darker)
        XCTAssertEqual(mode.proposal?.toHz, 350)
    }

    @MainActor func testClampsToCatalogAndRejectsMovesAtEitherBoundary() async throws {
        let (store, track, mode) = try fixture()
        let parameter = SynthParameter.cutoff
        for (start, end, direction): (Double, Double, CreativeFilterMode.Direction) in [
            (parameter.range.lowerBound * 1.5, parameter.range.lowerBound, .darker),
            (parameter.range.upperBound * 0.75, parameter.range.upperBound, .brighter)
        ] {
            try store.perform(.setInstrumentParameter(track, key: parameter.key.rawValue, value: start))
            try mode.propose(direction)
            XCTAssertEqual(mode.proposal?.toHz, end)
            try mode.apply()
            let count = store.undoStack.count
            XCTAssertThrowsError(try mode.propose(direction)) { XCTAssertEqual($0 as? CreativeFilterMode.Problem, .atLimit) }
            XCTAssertNil(mode.proposal)
            XCTAssertEqual(store.undoStack.count, count)
        }
    }

    @MainActor func testUnsupportedAndRemovedTracksRejectAnEdit() async throws {
        let (store, track, mode) = try fixture()
        try mode.propose(.brighter)
        try store.perform(.setInstrumentDevice(track, .drums))
        XCTAssertNil(mode.proposal)
        XCTAssertThrowsError(try mode.apply()) { XCTAssertEqual($0 as? CreativeFilterMode.Problem, .outdated) }
        XCTAssertThrowsError(try mode.propose(.darker)) { XCTAssertEqual($0 as? CreativeFilterMode.Problem, .noSynth) }
        try store.perform(.removeTrack(track))
        XCTAssertNil(mode.cutoff)
        XCTAssertThrowsError(try mode.propose(.brighter))
        XCTAssertEqual(store.undoStack.count, 2)
    }
}
