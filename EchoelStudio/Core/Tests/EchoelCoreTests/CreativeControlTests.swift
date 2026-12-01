import EchoelCore
import XCTest

/// Compatibility checks for a user-operated control in the absence of an on-device model.
final class CreativeControlTests: XCTestCase {
    func testFilterEditIsOnlyAProposalUntilAcceptedAndUndoesAsOneStep() async throws {
        try await MainActor.run {
            let track = TrackID()
            var song = Project()
            try Command.addTrack(id: track, name: "Handfilter", kind: .instrument, index: nil).apply(to: &song)
            let store = ProjectStore(project: song)
            let plan = try AgentTools.plan(for: .setParameter(track: "Handfilter", parameter: "cutoff", value: 720),
                                           in: store.project)
            XCTAssertFalse(store.canUndo)
            XCTAssertEqual(store.project, song)
            try store.perform(plan.commands, title: "Set filter")
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertEqual(store.project.tracks.first?.instrument.values[SynthParameter.cutoff.key.rawValue], 720)
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testRemovedTargetCannotBeChangedByAnOlderSuggestion() async throws {
        try await MainActor.run {
            let track = TrackID()
            var song = Project()
            try Command.addTrack(id: track, name: "Handfilter", kind: .instrument, index: nil).apply(to: &song)
            let store = ProjectStore(project: song)
            let plan = try AgentTools.plan(for: .setParameter(track: "Handfilter", parameter: "cutoff", value: 720),
                                           in: store.project)
            try store.perform(.removeTrack(track))
            let before = store.project
            let count = store.undoStack.count
            XCTAssertThrowsError(try store.perform(plan.commands, title: "Set filter"))
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(store.undoStack.count, count)
        }
    }
}
