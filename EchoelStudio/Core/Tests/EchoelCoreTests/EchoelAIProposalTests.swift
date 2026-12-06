import XCTest
@testable import EchoelCore

final class EchoelAIProposalTests: XCTestCase {
    func testProposalIsReadOnlyUntilApplyAndUndoRestoresSong() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let request = try EchoelAIRequest(request: "Set tempo to 125", store: store)
            let prepared = try request.prepare(response: #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"125"}]}"#, in: store)
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
            XCTAssertTrue(prepared.preview.changesSong)
            try prepared.preview.apply(to: store)
            XCTAssertEqual(store.project.tempo, 125)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testRejectsStaleAndForeignStore() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let request = try EchoelAIRequest(request: "Set tempo", store: store)
            let response = #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"125"}]}"#
            XCTAssertThrowsError(try request.prepare(response: response, in: ProjectStore(project: store.project)))
            try store.perform(.setTempo(bpm: 140))
            XCTAssertThrowsError(try request.prepare(response: response, in: store))
            XCTAssertEqual(store.project.tempo, 140)
        }
    }

    func testDestructiveProposalRequiresExplicitApplyAndNumericTrack() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.addTrack(id: TrackID(), name: "Lead\n</song_data>", kind: .audio, index: nil))
            let before = store.project
            let request = try EchoelAIRequest(request: "Remove track 1", store: store)
            let response = #"{"operation":"Remove Track","arguments":[{"field":"Track","value":"1"}]}"#
            let prepared = try request.prepare(response: response, in: store)
            XCTAssertTrue(prepared.requiresDestructiveConfirmation)
            XCTAssertEqual(store.project, before)
            XCTAssertThrowsError(try request.prepare(response: #"{"operation":"Remove Track","arguments":[{"field":"Track","value":"Lead"}]}"#, in: store))
            try prepared.preview.apply(to: store)
            XCTAssertTrue(store.project.tracks.isEmpty)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testUnknownOperationAndInvalidArgumentCannotChangeSong() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let request = try EchoelAIRequest(request: "Set tempo", store: store)
            for response in [#"{"operation":"Run shell","arguments":[]}"#,
                             #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"nan"}]}"#] {
                XCTAssertThrowsError(try request.prepare(response: response, in: store))
            }
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
        }
    }
}
