import EchoelCore
import Foundation
import XCTest

final class CompositionPlanTests: XCTestCase {
    private var plan: CompositionPlan {
        .init(bpm: 150, root: 2, scale: .minor, startBar: 2,
              sections: [.init("Intro", bars: 2), .init("Theme", bars: 4)],
              parts: [.init("Bass", kind: .synth), .init("Percussion", kind: .drums), .init("Raum", kind: .audio)])
    }

    @MainActor func testWholePlanPreviewsWithoutEffectsAppliesAndUndoesOnce() async throws {
        let store = ProjectStore(project: Project())
        try CreativeSongTool.examplePhrase(in: store).apply(to: store)
        let before = store.project, count = store.undoStack.count
        let p = try plan.preview(in: store)
        XCTAssertEqual(store.project, before)
        XCTAssertEqual(store.undoStack.count, count)
        XCTAssertTrue(p.detail.contains("Bars 4–7 · Theme"))
        XCTAssertTrue(p.detail.contains("Raum"))
        try p.apply(to: store)
        XCTAssertEqual(store.project.tempo, 150)
        XCTAssertEqual(store.project.context.root, 2)
        XCTAssertEqual(store.project.context.scale, .minor)
        XCTAssertEqual(store.project.markers.map(\.name), ["Intro", "Theme", "End of form"])
        XCTAssertEqual(store.project.markers.map(\.tick), [1, 3, 7].map { store.project.meterMap.tick(ofBar: Int64($0)) })
        XCTAssertEqual(store.project.tracks.prefix(before.tracks.count).map { $0 }, before.tracks)
        XCTAssertEqual(store.project.tracks.suffix(3).map(\.name), ["Bass", "Percussion", "Raum"])
        XCTAssertEqual(store.project.tracks.suffix(3).map { $0.clips.count }, [0, 0, 0])
        XCTAssertEqual(store.project.tracks.suffix(2).first?.instrument.device, .drums)
        XCTAssertEqual(store.project.tracks.last?.kind, .audio)
        XCTAssertEqual(store.undoStack.count, count + 1)
        XCTAssertThrowsError(try p.apply(to: store))
        store.undo()
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testDifferentExistingMarkerBlocksEveryEditAndMatchingMarkerIsReused() async throws {
        let store = ProjectStore(project: Project())
        let tick = store.project.meterMap.tick(ofBar: 1)
        try store.perform(.addMarker(at: tick, name: "Mein Cue"))
        let before = store.project
        XCTAssertThrowsError(try plan.preview(in: store))
        XCTAssertEqual(store.project, before)
        XCTAssertEqual(store.undoStack.count, 1)
        try store.perform(.renameMarker(at: tick, name: "Intro"))
        try plan.preview(in: store).apply(to: store)
        XCTAssertEqual(store.project.markers.filter { $0.tick == tick }.count, 1)
    }

    @MainActor func testEarlierEndMarkerIsReusedWithoutRenamingTheSong() async throws {
        let store = ProjectStore()
        let endTick = store.project.meterMap.tick(ofBar: 7)
        try store.perform(.addMarker(at: endTick, name: "Formende"))
        let before = store.project
        let draft = try plan.preview(in: store)
        XCTAssertTrue(draft.detail.contains("Bar 8 · Formende"))
        try draft.apply(to: store)
        XCTAssertEqual(store.project.marker(at: endTick)?.name, "Formende")
        store.undo()
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testRosterAndFormLimitsDoNotPartiallyWrite() async throws {
        let store = ProjectStore(project: Project()), before = store.project
        var inputs: [CompositionPlan] = []
        var bad = plan; bad.bpm = .nan; inputs.append(bad)
        bad = plan; bad.root = 12; inputs.append(bad)
        bad = plan; bad.startBar = .max; inputs.append(bad)
        bad = plan; bad.sections[0].bars = .max; inputs.append(bad)
        bad = plan; bad.sections = []; inputs.append(bad)
        bad = plan; bad.sections[1].name = " "; inputs.append(bad)
        bad = plan; bad.parts[2].name = ""; inputs.append(bad)
        bad = plan; bad.startBar = 9_999; inputs.append(bad)
        for bad in inputs { XCTAssertThrowsError(try bad.preview(in: store)) }
        XCTAssertEqual(store.project, before)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testFormRespectsMeterChangesAndPreservesTempoMapAcrossCodecRoundtrip() async throws {
        let store = ProjectStore(project: Project())
        let firstBar = MusicalTime.ticksPerBar(TimeSignature(4, 4))
        try store.perform(.setTimeSignatureChange(at: firstBar, TimeSignature(7, 8)))
        try store.perform(.setTempoChange(at: firstBar, bpm: 95))
        let before = store.project
        try plan.preview(in: store).apply(to: store)
        let bar78 = MusicalTime.ticksPerBar(TimeSignature(7, 8))
        XCTAssertEqual(store.project.markers.map(\.tick), [firstBar, firstBar + 2 * bar78, firstBar + 6 * bar78])
        XCTAssertEqual(store.project.tempoChanges, before.tempoChanges)
        XCTAssertEqual(store.project.timeSignatureChanges, before.timeSignatureChanges)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(store.project)), store.project)
        store.undo()
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testRepeatUsesMatchingTracksAndRejectsAmbiguousOrDifferentKinds() async throws {
        let store = ProjectStore(project: Project())
        try plan.preview(in: store).apply(to: store)
        let before = store.project
        let repeated = try plan.preview(in: store)
        XCTAssertFalse(repeated.changesSong)
        XCTAssertTrue(repeated.detail.contains("Existing track · Bass"))
        try repeated.apply(to: store)
        XCTAssertEqual(store.undoStack.count, 1)
        var wrong = plan
        wrong.parts[0].kind = .audio
        XCTAssertThrowsError(try wrong.preview(in: store))
        var ambiguous = plan
        ambiguous.parts.append(.init("bAss", kind: .synth))
        XCTAssertThrowsError(try ambiguous.preview(in: store))
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testSerializableIntentCannotBeAppliedAfterEditOrReopen() async throws {
        let store = ProjectStore(project: Project())
        let intent = try JSONDecoder().decode(CompositionPlan.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(intent, plan)
        let first = try intent.preview(in: store)
        try store.perform(.setTempo(bpm: 111))
        XCTAssertThrowsError(try first.apply(to: store))
        let second = try intent.preview(in: store)
        store.open(store.project)
        XCTAssertThrowsError(try second.apply(to: store))
        XCTAssertEqual(store.project.tempo, 111)
        XCTAssertFalse(store.canUndo)
    }
}
