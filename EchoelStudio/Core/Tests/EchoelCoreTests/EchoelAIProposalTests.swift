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

    func testEuclideanRhythmMarksReplacementOfExistingHits() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try CreativeSongTool.addTrack.preview([.name: "Kit", .kind: "drums"], in: store).apply(to: store)
            func response(hits: Int) -> String {
                #"""
                {"operation":"Set Euclidean Rhythm","arguments":[
                    {"field":"Track","value":"1"},{"field":"Drum","value":"kick"},
                    {"field":"Hits","value":"\#(hits)"},{"field":"Steps","value":"8"},{"field":"Rotation","value":"0"},
                    {"field":"Start bar","value":"1"},{"field":"Bars","value":"1"}]}
                """#
            }
            let first = try EchoelAIRequest(request: "Add a kick rhythm", store: store)
                .prepare(response: response(hits: 3), in: store)
            XCTAssertFalse(first.requiresDestructiveConfirmation)
            try first.preview.apply(to: store)
            let before = store.project
            let steps = store.undoStack.count
            XCTAssertEqual(try XCTUnwrap(before.tracks.first?.clips.first).notes.count, 6)

            let next = try EchoelAIRequest(request: "Replace the kick rhythm", store: store)
                .prepare(response: response(hits: 2), in: store)
            XCTAssertTrue(next.requiresDestructiveConfirmation)
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(store.undoStack.count, steps)
            try next.preview.apply(to: store)
            XCTAssertEqual(store.undoStack.count, steps + 1)
            XCTAssertEqual(try XCTUnwrap(store.project.tracks.first?.clips.first).notes.count, 4)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }

    func testWriteNotesMarksReplacementWithPaddedFlag() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try CreativeSongTool.examplePhrase(in: store).apply(to: store)
            let before = store.project
            let response = #"""
            {"operation":"Write Notes","arguments":[
                {"field":"Track","value":"1"},{"field":"Pitch, beat and length","value":"D4 1 1"},
                {"field":"Start bar","value":"1"},{"field":"Bars","value":"1"},
                {"field":"Replace existing notes","value":" on "}]}
            """#
            let next = try EchoelAIRequest(request: "Replace the first bar with D4", store: store)
                .prepare(response: response, in: store)
            XCTAssertTrue(next.requiresDestructiveConfirmation)
            XCTAssertEqual(store.project, before)
            try next.preview.apply(to: store)
            XCTAssertEqual(try XCTUnwrap(store.project.tracks.first?.clips.first).notes.map(\.pitch), [62])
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
