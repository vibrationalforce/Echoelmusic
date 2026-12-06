import XCTest
@testable import EchoelCore

final class MappingPresetTests: XCTestCase {
    func testFactoryPlanIsDeterministicAndCentered() throws {
        var project = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
        XCTAssertEqual(MappingPreset.allCases.count, 12)
        for preset in MappingPreset.allCases {
            let plan = try preset.plan(in: project, track: id)
            XCTAssertEqual(plan, try preset.plan(in: project, track: id))
            XCTAssertFalse(plan.isEmpty)
            for spec in plan {
                XCTAssertNotNil(project.descriptor(for: spec.target))
                XCTAssertEqual(Modulation.contribution(of: nil, depth: spec.depth, curve: spec.curve,
                                                       polarity: spec.polarity), 0)
            }
        }
        let pan = try XCTUnwrap(MappingPreset.tiltPan.plan(in: project, track: id).first)
        XCTAssertEqual(pan.depth, 0.25)
        XCTAssertEqual(pan.polarity, .bipolar)
        XCTAssertEqual(Modulation.contribution(of: 0.5, depth: pan.depth, curve: pan.curve,
                                               polarity: pan.polarity), 0)
        XCTAssertEqual(Modulation.contribution(of: 0, depth: pan.depth, curve: pan.curve,
                                               polarity: pan.polarity), -0.25)
        XCTAssertEqual(Modulation.contribution(of: 1, depth: pan.depth, curve: pan.curve,
                                               polarity: pan.polarity), 0.25)
    }

    func testSuggestionRespectsSourcesAndActiveDevice() throws {
        var project = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Audio", kind: .audio, index: nil).apply(to: &project)
        XCTAssertNil(MappingPreset.suggested(in: project, track: id, available: []))
        XCTAssertEqual(MappingPreset.suggested(in: project, track: id, available: [.lfo1, .motionTiltX]), .tiltPan)
        XCTAssertEqual(MappingPreset.suggested(in: project, track: id, available: [.lfo1]), .lfoPan)
        XCTAssertThrowsError(try MappingPreset.motionXY.plan(in: project, track: id))
    }

    func testExistingDisabledRouteCannotBeOverwritten() throws {
        var project = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
        let route = ModulationRoute(source: .motionTiltX, target: .pan(id), depth: 0.7, enabled: false)
        try Command.setModRoute(route).apply(to: &project)
        XCTAssertThrowsError(try MappingPreset.tiltPan.plan(in: project, track: id)) {
            XCTAssertEqual($0 as? MappingPreset.Failure, .existingPair)
        }
        XCTAssertThrowsError(try MappingPreset.motionXY.plan(in: project, track: id))
        XCTAssertEqual(project.modRoutes, [route])
    }

    func testPreviewApplyAndUndoAreAtomic() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let id = TrackID()
            try store.perform(.addTrack(id: id, name: "Lead", kind: .instrument, index: nil))
            let before = store.project
            let steps = store.undoStack.count
            let preview = try MappingPreset.motionXY.preview(in: store, track: id)
            XCTAssertEqual(store.project, before)
            try preview.apply(to: store)
            XCTAssertEqual(store.project.modRoutes.count, 2)
            XCTAssertEqual(store.undoStack.count, steps + 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            let stale = try MappingPreset.tiltPan.preview(in: store, track: id)
            try store.perform(.setTempo(bpm: 139))
            XCTAssertThrowsError(try stale.apply(to: store))
            XCTAssertTrue(store.project.modRoutes.isEmpty)
        }
    }

    func testCapacityIncludesAllRoutesAndRefusesWholePreset() throws {
        var project = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
        for _ in 0..<(Modulation.routeLimit - 1) {
            try Command.setModRoute(ModulationRoute(source: .lfo1, target: .pan(id), depth: 0.1)).apply(to: &project)
        }
        XCTAssertThrowsError(try MappingPreset.motionXY.plan(in: project, track: id)) {
            XCTAssertEqual($0 as? MappingPreset.Failure, .capacity)
        }
        XCTAssertEqual(project.modRoutes.count, Modulation.routeLimit - 1)
    }
}
