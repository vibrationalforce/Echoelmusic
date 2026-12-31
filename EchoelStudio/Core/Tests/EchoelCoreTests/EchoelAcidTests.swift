import XCTest
@testable import EchoelCore

final class EchoelAcidTests: XCTestCase {
    func testAcidReplacesThePreviousEngineAndMoodInOneUndoableChoice() async throws {
        try await MainActor.run {
            let preset = try XCTUnwrap(InstrumentPreset.named("Echoel Acid"))
            XCTAssertEqual(preset.family, .bass)
            let id = TrackID()
            var before = Project()
            try Command.addTrack(id: id, name: "Bass", kind: .instrument, index: nil).apply(to: &before)
            let mood = try XCTUnwrap(InstrumentMood.all.first { $0.name == "Bright" })
            for command in InstrumentSound.choosing(engine: 2, on: id) + mood.commands(for: id) {
                try command.apply(to: &before)
            }
            let track = try XCTUnwrap(before.track(id))
            XCTAssertEqual(InstrumentMood.current(of: track.instrument), mood)
            let store = ProjectStore(project: before)
            try store.perform(InstrumentSound.choosing(preset: preset.name, on: track), title: preset.name)
            let acid = try XCTUnwrap(store.project.track(id)?.instrument)
            XCTAssertEqual(acid.preset, preset.name)
            XCTAssertFalse(acid.isEditedFromPreset)
            XCTAssertEqual(acid.value(.engine), 11)
            XCTAssertEqual(acid.value(.filter), 1)
            XCTAssertGreaterThan(acid.value(.accent), 0)
            XCTAssertGreaterThan(acid.value(.slide), 0)
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(reopened.track(id)?.instrument, acid)
            store.undo()
            XCTAssertEqual(store.project, before)
            XCTAssertFalse(store.canUndo)
            store.redo()
            XCTAssertEqual(store.project.track(id)?.instrument, acid)
        }
    }

    func testAcidBreathFilterRequiresApplyAndCannotBeAddedTwice() async throws {
        try await MainActor.run {
            let id = TrackID()
            var project = Project()
            try Command.addTrack(id: id, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
            try Command.loadInstrumentPreset(id, name: "Echoel Acid").apply(to: &project)
            XCTAssertTrue(project.modRoutes.isEmpty)
            let store = ProjectStore(project: project)
            let preview = try MappingPreset.breathFilter.preview(in: store, track: id)
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
            try preview.apply(to: store)
            let mapped = store.project
            XCTAssertEqual(mapped.modRoutes.map(\.source), [.breath])
            XCTAssertEqual(mapped.modRoutes.map(\.target), [ParameterAddress(.track(id), SynthParameter.cutoff.key)])
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(mapped))
            XCTAssertEqual(reopened.modRoutes, mapped.modRoutes)
            XCTAssertThrowsError(try MappingPreset.breathFilter.preview(in: store, track: id)) {
                XCTAssertEqual($0 as? MappingPreset.Failure, .existingPair)
            }
            XCTAssertEqual(store.project, mapped)
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }
}
