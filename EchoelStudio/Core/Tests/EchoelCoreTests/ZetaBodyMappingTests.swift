import Foundation
import XCTest
@testable import EchoelCore

final class ZetaBodyMappingTests: XCTestCase {
    private static func fixture() throws -> (Project, TrackID, TrackID) {
        var song = Project()
        let id = TrackID(), other = TrackID()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &song)
        try Command.addTrack(id: other, name: "Bass", kind: .instrument, index: nil).apply(to: &song)
        try Command.loadInstrumentPreset(id, name: InstrumentPreset.zeta.name).apply(to: &song)
        return (song, id, other)
    }

    func testMappingsAreSeparateUndoStepsAndMissingInputsReturnToTheAuthoredSound() async throws {
        try await MainActor.run {
            var (song, id, other) = try Self.fixture()
            let pan = ModulationRoute(source: .breath, target: .pan(other), depth: 0.1)
            try Command.setModRoute(pan).apply(to: &song)
            let store = ProjectStore(project: song)
            for mapping in ZetaBodyMapping.allCases {
                XCTAssertEqual(mapping.availability(in: store.project, track: id), .available)
                try mapping.add(in: store, track: id, generation: store.documentGeneration)
                XCTAssertEqual(mapping.availability(in: store.project, track: id), .mapped)
            }
            let routed = store.project
            let character = ParameterAddress(.track(id), SynthParameter.character.key)
            let cutoff = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            XCTAssertEqual(routed.modRoutes.map(\.target), [pan.target, character, cutoff])
            XCTAssertEqual(routed.modRoutes.first, pan)
            XCTAssertEqual(routed.tracks, song.tracks)
            XCTAssertEqual(routed.tempo, song.tempo)
            XCTAssertEqual(routed.tempoChanges, song.tempoChanges)
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(routed)), routed)
            let targets = Set(routed.modRoutes.map(\.target))
            let base = try XCTUnwrap(routed.value(of: character))
            let filter = try XCTUnwrap(routed.descriptor(for: cutoff))
            let start = filter.normalized(try XCTUnwrap(routed.value(of: cutoff)))
            let fresh: [ModulationSource: Double] = [.breath: 0.8, .heartRate: 0.5]
            XCTAssertEqual(try Modulation.value(of: character, base: base, routes: routed.modRoutes,
                                                sources: fresh, targets: targets), base - 0.2, accuracy: 1e-10)
            XCTAssertEqual(try Modulation.value(of: cutoff, base: start, routes: routed.modRoutes,
                                                sources: fresh, targets: targets), start + 0.03, accuracy: 1e-10)
            for absent: [ModulationSource: Double] in [[:], [.breath: .nan, .heartRate: 1.1]] {
                XCTAssertEqual(try Modulation.value(of: character, base: base, routes: routed.modRoutes,
                                                    sources: absent, targets: targets), base)
                XCTAssertEqual(try Modulation.value(of: cutoff, base: start, routes: routed.modRoutes,
                                                    sources: absent, targets: targets), start)
            }
            XCTAssertEqual(store.undoStack.count, 2)
            store.undo()
            XCTAssertEqual(store.project.modRoutes.map(\.target), [pan.target, character])
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testProtectsEditedMutedStackedAndStaleMappings() async throws {
        try await MainActor.run {
            let (song, id, other) = try Self.fixture()
            let store = ProjectStore(project: song)
            let generation = store.documentGeneration
            let mapping = ZetaBodyMapping.breath
            XCTAssertEqual(mapping.availability(in: song, track: other), .unavailable)
            XCTAssertThrowsError(try mapping.add(in: store, track: other, generation: generation))
            try mapping.add(in: store, track: id, generation: generation)
            let selection = try XCTUnwrap(mapping.removable(in: store, track: id))
            try selection.remove(from: store)
            XCTAssertEqual(store.project, song)
            store.undo()
            try selection.edit(in: store) { $0.depth = -0.07 }
            XCTAssertNil(mapping.removable(in: store, track: id))
            XCTAssertThrowsError(try selection.remove(from: store))
            store.undo()
            try selection.edit(in: store) { $0.enabled = false }
            XCTAssertEqual(mapping.availability(in: store.project, track: id), .muted)
            XCTAssertNil(mapping.removable(in: store, track: id))
            XCTAssertThrowsError(try mapping.add(in: store, track: id, generation: generation))
            store.undo()
            try store.perform(.setModRoute(ModulationRoute(source: .breath, target: selection.route.target, depth: 0.1)))
            XCTAssertNil(mapping.removable(in: store, track: id))
            XCTAssertEqual(store.project.modRoutes.count, 2)
            store.open(song)
            XCTAssertThrowsError(try mapping.add(in: store, track: id, generation: generation))
            XCTAssertFalse(store.canUndo)
        }
    }

    func testHeldFuturePairAndCapacityAreRespected() async throws {
        try await MainActor.run {
            var (song, id, _) = try Self.fixture()
            let address = ParameterAddress(.track(id), SynthParameter.character.key)
            let existing = ModulationRoute(source: .breath, target: address, depth: 0.5)
            try Command.setModRoute(existing).apply(to: &song)
            let data = try ProjectCodec.encode(song)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var routes = try XCTUnwrap(json["modRoutes"] as? [[String: Any]])
            routes[0]["curve"] = "futureCurve"
            json["modRoutes"] = routes
            let future = try ProjectCodec.decode(JSONSerialization.data(withJSONObject: json))
            let store = ProjectStore(project: future)
            let generation = store.documentGeneration
            XCTAssertEqual(ZetaBodyMapping.breath.availability(in: future, track: id), .preserved)
            XCTAssertThrowsError(try ZetaBodyMapping.breath.add(in: store, track: id, generation: generation))
            XCTAssertEqual(store.project, future)
            for _ in 1..<Modulation.routeLimit {
                try store.perform(.setModRoute(ModulationRoute(source: .lfo1, target: .masterPan, depth: 0.2)))
            }
            let filled = store.project
            XCTAssertEqual(ZetaBodyMapping.heartRate.availability(in: filled, track: id), .full)
            XCTAssertThrowsError(try ZetaBodyMapping.heartRate.add(in: store, track: id, generation: generation))
            XCTAssertEqual(store.project, filled)
        }
    }

    func testCustomSoundAtOppositeEndsStillResponds() async throws {
        try await MainActor.run {
            let (song, id, _) = try Self.fixture()
            let store = ProjectStore(project: song)
            try store.perform(.setInstrumentParameter(id, key: SynthParameter.character.key.rawValue, value: 0))
            try store.perform(.setInstrumentParameter(id, key: SynthParameter.cutoff.key.rawValue, value: 18_000))
            for mapping in ZetaBodyMapping.allCases {
                try mapping.add(in: store, track: id, generation: store.documentGeneration)
            }
            XCTAssertEqual(store.project.modRoutes.map(\.depth), [0.25, -0.06])
        }
    }
}
