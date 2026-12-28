import XCTest
@testable import EchoelCore

final class StepMotionTests: XCTestCase {
    @MainActor private func fixture() -> (ProjectStore, TrackID) {
        let track = Track(name: "Keys", kind: .instrument)
        return (ProjectStore(project: Project(tracks: [track])), track.id)
    }

    @MainActor func testFifteenAndSevenAgainstSixteensRecallAndUndoAsOneEdit() async throws {
        let (store, id) = fixture()
        let before = store.project
        let pan = ParameterAddress.pan(id)
        let cutoff = ParameterAddress(.track(id), SynthParameter.cutoff.key)
        let row = try XCTUnwrap(before.descriptor(for: cutoff))
        let lanes = [
            StepMotion.Lane(target: pan, values: (0..<7).map { Double($0 + 1) / 10 }, hold: true),
            StepMotion.Lane(target: cutoff, values: (0..<15).map { Double($0 + 1) / 16 })
        ]
        let cycle: Tick = 240 * 16 * 7 * 15
        let preview = try StepMotion.preview(in: store, track: id, range: 0..<cycle, step: 240, lanes: lanes)
        XCTAssertEqual(store.project, before)
        try preview.apply(to: store)
        XCTAssertEqual(store.undoStack.count, 1)
        let song = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(song, store.project)
        let p = try XCTUnwrap(song.automation(for: pan))
        let f = try XCTUnwrap(song.automation(for: cutoff))
        for index in 0..<(16 * 7 * 15) {
            let at = Tick(index) * 240
            let expected = Double((index % 7) + 1) / 5 - 1
            XCTAssertEqual(try XCTUnwrap(p.value(at: at + 239)), expected, accuracy: 1e-10)
            XCTAssertEqual(f.value(at: at), row.movedValue(forNormalized: lanes[1].values[index % 15]))
        }
        XCTAssertEqual(p.value(at: cycle), before.value(of: pan))
        XCTAssertEqual(f.value(at: cycle), before.value(of: cutoff))
        let repeatEdit = try StepMotion.preview(in: store, track: id, range: 0..<cycle, step: 240, lanes: lanes)
        XCTAssertFalse(repeatEdit.changesSong)
        try repeatEdit.apply(to: store)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, before)
        store.redo()
        XCTAssertEqual(store.project, song)
    }

    @MainActor func testCurvedMaterialSurvivesOnBothSidesEvenAtFractionalTicks() async throws {
        let (store, id) = fixture()
        let a = ParameterAddress.pan(id)
        let old = AutomationLane(target: a, points: [
            .init(tick: 0, value: -0.85, curve: -0.9),
            .init(tick: 900, value: 0.94, curve: 0.7),
            .init(tick: 1450, value: -0.42, curve: -0.3)
        ])
        for range: Range<Tick> in [101..<852, 170..<1200, 900..<1450, 1520..<1550, 1..<4] {
            let session = ProjectStore(project: store.project)
            try session.perform(.setAutomation(a, points: old.points))
            let cycle = StepMotion.Lane(target: a, values: [0.2, 0.9, 0.6])
            let preview = try StepMotion.preview(in: session, track: id, range: range, step: 67, lanes: [cycle])
            try preview.apply(to: session)
            let edited = try XCTUnwrap(session.project.automation(for: a))
            XCTAssertEqual(edited.value(at: range.lowerBound + 1), -0.6)
            for x in stride(from: 0.0, through: 1700.0, by: 0.5)
                where x <= Double(range.lowerBound) || x >= Double(range.upperBound) {
                XCTAssertEqual(try XCTUnwrap(edited.value(atPosition: x)),
                               try XCTUnwrap(old.value(atPosition: x)), accuracy: 1e-10)
            }
            let again = try StepMotion.preview(in: session, track: id, range: range, step: 67, lanes: [cycle])
            XCTAssertFalse(again.changesSong)
        }
    }

    @MainActor func testEditingALaterStepKeepsTheFirstStepAfterReopening() async throws {
        let (store, id) = fixture()
        let address = ParameterAddress.pan(id)
        let row = try XCTUnwrap(store.project.descriptor(for: address))
        let range: Range<Tick> = 3840..<7680
        let original = StepMotion.Lane(target: address, values: [0.2, 0.8, 0.4])
        try StepMotion.preview(in: store, track: id, range: range, step: 240, lanes: [original]).apply(to: store)
        var lane = StepMotion.read(row, from: store.project.automation(for: address), base: 0,
                                   start: range.lowerBound, step: 240, count: 3)
        lane.draw(at: 2, position: 0.1)
        try StepMotion.preview(in: store, track: id, range: range, step: 240, lanes: [lane]).apply(to: store)
        let result = try XCTUnwrap(store.project.automation(for: address))
        XCTAssertEqual(result.value(at: 3840), 0)
        XCTAssertEqual(result.value(at: 3841), -0.6)
        XCTAssertEqual(result.value(at: 4080), 0.6)
        XCTAssertEqual(result.value(at: 4320), -0.8)
    }

    @MainActor func testProtectDraftAcrossOtherDocumentsAndInterveningEdits() async throws {
        let (store, id) = fixture()
        let before = store.project
        let draft = try StepMotion.preview(in: store, track: id, range: 0..<480, step: 120,
                                           lanes: [.init(target: .pan(id), values: [0, 1])])
        XCTAssertThrowsError(try draft.apply(to: ProjectStore(project: before)))
        try store.perform(.setTempo(bpm: 142))
        XCTAssertThrowsError(try draft.apply(to: store))
        store.open(before)
        XCTAssertThrowsError(try draft.apply(to: store))
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testBadSecondTargetOrFullLaneCannotCausePartialWrite() async throws {
        let (store, id) = fixture()
        let original = store.project
        let valid = StepMotion.Lane(target: .pan(id), values: [0.1, 0.8])
        for bad in [
            valid, .init(target: .masterPan, values: [0]), .init(target: .pan(TrackID()), values: [0.5]),
            .init(target: .send(id, to: TrackID()), values: [0.4]),
            .init(target: .init(.track(id), SynthParameter.Name.waveform.parameter.key), values: [1]),
            .init(target: .volume(id), values: []), .init(target: .volume(id), values: [1.01]),
            .init(target: .volume(id), values: [.nan]), .init(target: .volume(id), values: [-0.01]),
            .init(target: .volume(id), values: [.infinity]),
            .init(target: .volume(id), values: Array(repeating: 0.1, count: 65))
        ] {
            XCTAssertThrowsError(try StepMotion.preview(in: store, track: id, range: 0..<64, step: 32, lanes: [valid, bad]))
        }
        for step: Tick in [.min, 0, 1, 2, .max] {
            XCTAssertThrowsError(try StepMotion.preview(in: store, track: id, range: 0..<5, step: step, lanes: [valid]))
        }
        for range: Range<Tick> in [Tick.min..<Tick.max, 0..<Tick.max, 0..<2, 3..<3, 0..<MusicalTime.maximumTick] {
            XCTAssertThrowsError(try StepMotion.preview(in: store, track: id, range: range, step: 3, lanes: [valid]))
        }
        XCTAssertThrowsError(try StepMotion.preview(in: store, track: id, range: 0..<15001, step: 3, lanes: [
            valid, .init(target: .volume(id), values: [0.2, 0.8], hold: true)
        ]))
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testFXRequiresARealInsertAndRestoresItsNormalizedPosition() async throws {
        let (store, id) = fixture()
        let insert = InsertID()
        try store.perform(.addInsert(track: id, id: insert, plugin: StandardEffect.delay.component, index: nil))
        let target = ParameterAddress.plugin(id, PluginParameter(.insert(insert), address: 2))
        let lane = StepMotion.Lane(target: target, values: [0.2, 0.7])
        XCTAssertThrowsError(try StepMotion.preview(in: store, track: id, range: 30..<777, step: 123, lanes: [lane]))
        let edit = try StepMotion.preview(in: store, track: id, range: 30..<777, step: 123,
                                         lanes: [lane], insertPositions: [target: 0.45])
        try edit.apply(to: store)
        let fx = try XCTUnwrap(store.project.automation(for: target))
        XCTAssertEqual(fx.value(at: 0), 0.45)
        XCTAssertEqual(fx.value(at: 31), 0.2)
        XCTAssertEqual(fx.value(at: 153), 0.7)
        XCTAssertEqual(fx.value(at: 777), 0.45)
    }

    func testFastTouchAcrossStepsAndLiveWrapDoNotWriteThroughASeek() {
        var lane = StepMotion.Lane(target: .masterPan, values: [0, 0, 0, 0, 0])
        lane.draw(at: 4, position: 1, from: 0)
        XCTAssertEqual(lane.values, [0, 0.25, 0.5, 0.75, 1])
        lane.draw(at: 2, position: 0, from: 4)
        XCTAssertEqual(lane.values, [0, 0.25, 0, 0.5, 1])
        lane.draw(at: 6, position: 0, from: 4, live: true)
        XCTAssertEqual(lane.values, [0.5, 0, 0, 0.5, 1])
        lane.draw(at: 0, position: 0.4, from: 6, live: true)
        lane.draw(at: .max, position: 0.5)
        lane.draw(at: .min, position: 0.5, live: true)
        lane.draw(at: 3, position: .nan)
        XCTAssertEqual(lane.values, [0.4, 0, 0, 0.5, 1])
        lane.resize(to: 3)
        lane.resize(to: 7)
        XCTAssertEqual(lane.values, [0.4, 0, 0, 0.4, 0, 0, 0.4])
    }
}
