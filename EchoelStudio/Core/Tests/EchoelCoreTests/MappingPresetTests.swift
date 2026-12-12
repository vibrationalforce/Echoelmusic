import Foundation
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

    func testEnvelopeFilterSuggestionNeedsALoadedActiveFollowerEvenWhenItIsSilent() throws {
        var project = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
        func suggestion(at level: Double?) -> MappingPreset? {
            let sources = MappingPreset.availableSources(measuring: [], followerLevel: level)
            return MappingPreset.suggested(in: project, track: id, available: sources)
        }
        XCTAssertEqual(suggestion(at: nil), .lfoPan)
        XCTAssertEqual(suggestion(at: 0), .envelopeFilter)
        XCTAssertEqual(suggestion(at: 0.7), .envelopeFilter)
        XCTAssertEqual(MappingPreset.availableSources(measuring: [.heartRate], followerLevel: nil),
                       [.heartRate, .lfo1, .weave1])
    }

    func testSuggestedPresetPreviewsCanBeDiscardedAppliedAndUndoneAfterASourceChange() async throws {
        try await MainActor.run {
            var project = Project()
            let id = TrackID()
            try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
            let store = ProjectStore(project: project)
            let filter = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            let xy = MappingPreset.availableSources(measuring: [.motionTiltX, .motionTiltY], followerLevel: nil)
            let xOnly = MappingPreset.availableSources(measuring: [.motionTiltX], followerLevel: nil)
            let yOnly = MappingPreset.availableSources(measuring: [.motionTiltY], followerLevel: nil)
            XCTAssertEqual(MappingPreset.suggested(in: store.project, track: id, available: xOnly), .tiltPan)
            XCTAssertEqual(MappingPreset.suggested(in: store.project, track: id, available: yOnly), .tiltFilter)
            let follower = MappingPreset.availableSources(measuring: [], followerLevel: 0)
            for (available, expected) in [(xy, MappingPreset.motionXY), (follower, .envelopeFilter)] {
                let preset = try XCTUnwrap(MappingPreset.suggested(in: store.project, track: id, available: available))
                XCTAssertEqual(preset, expected)
                _ = try preset.preview(in: store, track: id)
                XCTAssertEqual(store.project, project)
                XCTAssertFalse(store.canUndo)
                let accepted = try preset.preview(in: store, track: id)
                try accepted.apply(to: store)
                let routes = store.project.modRoutes
                if expected == .motionXY {
                    XCTAssertEqual(routes.map(\.source), [.motionTiltX, .motionTiltY])
                    XCTAssertEqual(routes.map(\.target), [.pan(id), filter])
                } else {
                    XCTAssertEqual(routes.map(\.source), [.envelope1])
                    XCTAssertEqual(routes.map(\.target), [filter])
                }
                XCTAssertEqual(store.undoStack.count, 1)
                store.undo()
                XCTAssertEqual(store.project, project)
                XCTAssertFalse(store.canUndo)
            }
        }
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

    func testFutureCurveOnSecondXYRouteProtectsWholePreset() async throws {
        try await MainActor.run {
            var project = Project()
            let id = TrackID()
            try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &project)
            let cutoff = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            let route = ModulationRoute(source: .motionTiltY, target: cutoff, depth: 0.3)
            try Command.setModRoute(route).apply(to: &project)

            let data = try ProjectCodec.encode(project)
            var document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let routes = try XCTUnwrap(document["modRoutes"] as? [[String: Any]])
            XCTAssertEqual(routes.count, 1)
            var futureRoute = try XCTUnwrap(routes.first)
            futureRoute["curve"] = "futureCurve"
            document["modRoutes"] = [futureRoute]
            let future = try JSONSerialization.data(withJSONObject: document)
            let store = ProjectStore(project: try ProjectCodec.decode(future))
            let before = try ProjectCodec.encode(store.project)
            XCTAssertTrue(store.project.modRoutes.isEmpty)
            XCTAssertEqual(store.project.keptRouteCount, 1)
            XCTAssertEqual(Modulation.pair(.motionTiltY, to: cutoff, in: store.project), .preserved)
            XCTAssertNil(Modulation.newRoute(.motionTiltY, to: cutoff, in: store, generation: store.documentGeneration))
            XCTAssertNoThrow(try MappingPreset.tiltPan.plan(in: store.project, track: id))

            XCTAssertThrowsError(try MappingPreset.motionXY.preview(in: store, track: id)) {
                XCTAssertEqual($0 as? MappingPreset.Failure, .existingPair)
            }
            XCTAssertFalse(store.canUndo)
            XCTAssertEqual(try ProjectCodec.encode(store.project), before)
            for _ in 1..<Modulation.routeLimit {
                try store.perform(.setModRoute(ModulationRoute(source: .breath, target: .masterPan,
                                                              depth: 0.25, enabled: false)))
            }
            XCTAssertEqual(Modulation.pair(.heartRate, to: cutoff, in: store.project), .full)
            XCTAssertEqual(Modulation.pair(.breath, to: .masterPan, in: store.project), .existing(store.project.modRoutes))
            XCTAssertNil(Modulation.newRoute(.heartRate, to: cutoff, in: store, generation: store.documentGeneration))
        }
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
