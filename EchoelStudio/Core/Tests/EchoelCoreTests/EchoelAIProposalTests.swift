import XCTest
@testable import EchoelCore

final class EchoelAIProposalTests: XCTestCase {
    @MainActor
    func testLocalAdaptersShareResourceChecksAndCannotCommit() async throws {
        let store = ProjectStore()
        let song = store.project
        let request = try EchoelAIRequest(request: "Tempo 125", store: store)
        let expected = request.prompt
        let result = try await request.localResponse(in: store, check: { .available }) { input in
            XCTAssertEqual(input, expected)
            return #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"125"}]}"#
        }
        let detail = try request.prepare(response: result, in: store).preview.detail
        XCTAssertTrue(detail.contains("125"))
        let cue = try VoiceCue.parse("4 bars disco chords, bass, 122 BPM", hasHum: false)
        let proposal = try cue.preview(in: store, selected: nil, bar: 1, tones: [], snap: false)
        XCTAssertFalse(proposal.edit.detail.isEmpty)
        XCTAssertEqual(store.project, song)
        XCTAssertFalse(store.canUndo)
        do {
            _ = try await request.localResponse(in: store, check: { .memoryLimit }) { _ in
                XCTFail("Blocked model was called")
                return result
            }
            XCTFail("Memory pressure was ignored")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .memoryLimit) }
    }

    @MainActor
    func testChangingDocumentInvalidatesTheAdapterResponseBeforeDecoding() async throws {
        let store = ProjectStore()
        let request = try EchoelAIRequest(request: "Tempo 125", store: store)
        do {
            _ = try await request.localResponse(in: store, check: { .available }) { _ in
                store.open(store.project)
                return "stale"
            }
            XCTFail("Stale response reached a decoder")
        } catch EchoelAIWire.Failure.staleProject {}
        do {
            _ = try await request.localResponse(in: store, check: { .available }) { _ in
                XCTFail("A stale request reached the adapter")
                return "stale"
            }
            XCTFail("A stale request delivered a reply")
        } catch EchoelAIWire.Failure.staleProject {}
        XCTAssertFalse(store.canUndo)
    }

    func testFormAndLanguagePlanShareTheSameConfirmationRule() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let preview = try CreativeSongTool.tempo.preview([.bpm: "120"], in: store)
            for tool in [CreativeSongTool.removeTrack, .removeEffect, .automate, .percussion] {
                XCTAssertTrue(tool.requiresConfirmation(for: preview, entries: [:]))
            }
            XCTAssertTrue(CreativeSongTool.notes.requiresConfirmation(for: preview, entries: [.replace: " on "]))
            XCTAssertFalse(CreativeSongTool.notes.requiresConfirmation(for: preview, entries: [.replace: "off"]))
            XCTAssertFalse(CreativeSongTool.tempo.requiresConfirmation(for: preview, entries: [.bpm: "120"]))
            XCTAssertFalse(store.canUndo)
        }
    }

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

    func testDependentSongPlanPreviewsEveryStepAndUndoesAsOneEdit() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let request = try EchoelAIRequest(request: "Create drums, write a bass line and automate its level", store: store)
            let response = #"""
            {"steps":[
              {"operation":"Add Track","arguments":[{"field":"Name","value":"Kit"},{"field":"Track type","value":"drums"}]},
              {"operation":"Add Track","arguments":[{"field":"Name","value":"Bass"},{"field":"Track type","value":"instrument"}]},
              {"operation":"Write Notes","arguments":[{"field":"Track","value":"2"},{"field":"Start bar","value":"1"},{"field":"Bars","value":"1"},{"field":"Pitch, beat and length","value":"D2 1 1"}]},
              {"operation":"Draw Automation","arguments":[{"field":"Track","value":"2"},{"field":"Parameter","value":"volume"},{"field":"Start bar","value":"1"},{"field":"End bar","value":"2"},{"field":"Start value","value":"-10"},{"field":"End value","value":"-6"},{"field":"Curve","value":"0"}]}]}
            """#
            let plan = try request.prepare(response: response, in: store)
            for detail in ["1. Add Track", "2. Add Track", "3. Write Notes", "4. Draw Automation"] {
                XCTAssertTrue(plan.preview.detail.contains(detail))
            }
            XCTAssertTrue(plan.requiresDestructiveConfirmation)
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
            try plan.preview.apply(to: store)
            XCTAssertEqual(store.project.tracks.map(\.name), ["Kit", "Bass"])
            XCTAssertEqual(store.project.tracks.last?.clips.first?.notes.count, 1)
            XCTAssertEqual(store.project.automation.first?.points.map(\.value), [-10, -6])
            XCTAssertEqual(store.undoStack.count, 1)
            XCTAssertThrowsError(try plan.preview.apply(to: store))
            store.undo()
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testInvalidLaterStepNeverAppliesEarlierSteps() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            let request = try EchoelAIRequest(request: "Set tempo and mix a track", store: store)
            let response = #"{"steps":[{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"150"}]},{"operation":"Mix Track","arguments":[{"field":"Track","value":"9"},{"field":"Pan","value":"0.2"}]}]}"#
            XCTAssertThrowsError(try request.prepare(response: response, in: store))
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
        }
    }

    func testPlanCannotAddressATrackHiddenByTheContextLimitAfterDeletion() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            for number in 1...(EchoelAIWire.maximumTracks + 1) {
                try store.perform(.addTrack(id: TrackID(), name: String(number), kind: .audio, index: nil))
            }
            let before = store.project
            let request = try EchoelAIRequest(request: "Remove the first track, then rename another track", store: store)
            let plan = #"{"steps":[{"operation":"Remove Track","arguments":[{"field":"Track","value":"1"}]},{"operation":"Rename Track","arguments":[{"field":"Track","value":"32"},{"field":"Name","value":"Changed"}]}]}"#
            XCTAssertThrowsError(try request.prepare(response: plan, in: store)) {
                XCTAssertEqual($0 as? EchoelAIWire.Failure, .invalidTrack)
            }
            XCTAssertEqual(store.project, before)
        }
    }

    func testSwitchingSongsInvalidatesPreviewsAndUndoRestoresTheSavedPackage() async throws {
        try await MainActor.run {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let library = ProjectLibrary(directory: directory)
            let store = ProjectStore(project: Project(name: "Take A"))
            try store.perform(.addTrack(id: TrackID(), name: "Keys", kind: .instrument, index: nil))
            let before = store.project
            let songURL = library.newURL(for: before.name)
            try library.write(before, to: songURL)
            let response = #"{"operation":"Set Tempo","arguments":[{"field":"BPM","value":"150"}]}"#
            let request = try EchoelAIRequest(request: "Set tempo to 150", store: store)
            let preparedInA = try request.prepare(response: response, in: store)
            let other = Project(name: "Take B")
            store.open(other)
            XCTAssertThrowsError(try preparedInA.preview.apply(to: store))
            XCTAssertThrowsError(try request.prepare(response: response, in: store))
            XCTAssertEqual(store.project, other)
            XCTAssertFalse(store.canUndo)
            store.open(try library.read(songURL))
            XCTAssertThrowsError(try preparedInA.preview.apply(to: store), "reopening the same value is a new document generation")
            let fresh = try EchoelAIRequest(request: "Set tempo to 150", store: store).prepare(response: response, in: store)
            try fresh.preview.apply(to: store)
            XCTAssertEqual(store.project.tempo, 150)
            store.undo()
            try library.write(store.project, to: songURL)
            XCTAssertEqual(try library.read(songURL), before)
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
