import Foundation
import XCTest
@testable import EchoelCore

final class VoiceSceneTests: XCTestCase {
    func testNewInstrumentWithBothSensorsAndSpaceIsOneReversibleProposal() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let start = store.project
            let id = TrackID()
            let setup: [Command] = [.setTempo(bpm: 150), .addTrack(id: id, name: "Hum", kind: .instrument, index: nil)]
            let scene = VoiceScene(heartFilter: true, breathFilter: true, azimuth: -60, elevation: 25,
                                   distance: 0.75, visuals: true)
            let additions = try scene.commands(in: start, track: id, after: setup)
            XCTAssertEqual(additions.count, 3)
            let preview = try CreativeSongTool.Preview(setup + additions, title: "Voice", detail: scene.detail, store: store)
            XCTAssertEqual(store.project, start)
            XCTAssertFalse(store.canUndo)
            try preview.apply(to: store)
            let song = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let position = SpatialPosition(azimuth: -60, elevation: 25, distance: 0.75)
            XCTAssertEqual(song.track(id)?.spatialObject?.position, position)
            XCTAssertEqual(song.modRoutes.map(\.source), [.heartRate, .breath])
            XCTAssertTrue(song.bodyTakes.isEmpty)
            let filter = ParameterAddress(.track(id), SynthParameter.cutoff.key)
            XCTAssertEqual(song.modRoutes.map(\.target), [filter, filter])
            XCTAssertEqual(try Modulation.value(of: filter, base: 0.4, routes: song.modRoutes,
                                                 sources: [:], targets: [filter]), 0.4)
            XCTAssertEqual(try Modulation.value(of: filter, base: 0.4, routes: song.modRoutes,
                                                 sources: [.heartRate: 0.5, .breath: 1], targets: [filter]),
                           0.65, accuracy: 1e-12)
            store.undo()
            XCTAssertEqual(store.project, start)
            XCTAssertFalse(store.canUndo)
            try store.perform(.setTempo(bpm: 133))
            XCTAssertThrowsError(try preview.apply(to: store))
            XCTAssertNil(store.project.track(id))
        }
    }

    func testPositionRespectsOtherAxesAndCannotShadowAutomation() throws {
        var song = Project()
        let id = TrackID()
        try Command.addTrack(id: id, name: "Voice", kind: .audio, index: nil).apply(to: &song)
        try Command.setPan(.track(id), pan: -0.5).apply(to: &song)
        let lift = try VoiceScene(elevation: 17.5, distance: 0.4).commands(in: song, track: id)
        for edit in lift { try edit.apply(to: &song) }
        XCTAssertEqual(song.track(id)?.spatialObject?.position, SpatialPosition(azimuth: 45, elevation: 17.5, distance: 0.4))
        let elevation = ParameterAddress(.track(id), SpatialAxis.elevation.key)
        try Command.setAutomation(elevation, points: [AutomationPoint(tick: 0, value: 30)]).apply(to: &song)
        XCTAssertThrowsError(try VoiceScene(elevation: -20).commands(in: song, track: id)) {
            XCTAssertEqual($0 as? VoiceScene.Failure, .automatedAxis)
        }
        let pan = try VoiceScene(azimuth: 135).commands(in: song, track: id)
        for edit in pan { try edit.apply(to: &song) }
        let track = try XCTUnwrap(song.track(id))
        XCTAssertEqual(song.spatialPosition(of: track, at: 0), SpatialPosition(azimuth: 135, elevation: 30, distance: 0.4))
        XCTAssertEqual(track.mixer.pan, -0.5)
    }

    func testUnavailableTrackInvalidCoordinateAndDirectOutputAreRejected() throws {
        let id = TrackID()
        var song = Project()
        XCTAssertThrowsError(try VoiceScene(heartFilter: true).commands(in: song, track: id))
        try Command.addTrack(id: id, name: "Voice", kind: .audio, index: nil).apply(to: &song)
        for scene in [VoiceScene(azimuth: .nan), VoiceScene(distance: 1.01), VoiceScene(elevation: -91),
                      VoiceScene(azimuth: 181), VoiceScene(heartFilter: true, azimuth: 20)] {
            XCTAssertThrowsError(try scene.commands(in: song, track: id))
        }
        XCTAssertThrowsError(try VoiceScene(azimuth: -60).commands(in: song, track: id,
                                                                   after: [.setOutput(id, channel: 2)])) {
            XCTAssertEqual($0 as? VoiceScene.Failure, .directOutput)
        }
        XCTAssertNil(song.track(id)?.spatialObject)
        XCTAssertNil(song.track(id)?.output)
    }

    func testDuplicateMappingAndLastSlotRejectWholeCombinedPlan() throws {
        let id = TrackID()
        var song = Project()
        try Command.addTrack(id: id, name: "Lead", kind: .instrument, index: nil).apply(to: &song)
        let requested = VoiceScene(heartFilter: true, breathFilter: true, azimuth: 30)
        let filter = ParameterAddress(.track(id), SynthParameter.cutoff.key)
        let disabled = ModulationRoute(source: .breath, target: filter, depth: 0.3, enabled: false)
        XCTAssertThrowsError(try requested.commands(in: song, track: id, after: [.setModRoute(disabled)])) {
            XCTAssertEqual($0 as? VoiceScene.Failure, .existingRoute)
        }
        for _ in 0..<(Modulation.routeLimit - 1) {
            let route = ModulationRoute(source: .lfo1, target: .pan(id), depth: 0.1)
            try Command.setModRoute(route).apply(to: &song)
        }
        XCTAssertThrowsError(try requested.commands(in: song, track: id)) {
            XCTAssertEqual($0 as? VoiceScene.Failure, .routeLimit)
        }
        XCTAssertEqual(song.modRoutes.count, Modulation.routeLimit - 1)
        XCTAssertNil(song.track(id)?.spatialObject)
    }

    func testLocalFieldNeedsNoTrackAndAddsNothingToTheSong() throws {
        let scene = VoiceScene(visuals: true)
        XCTAssertFalse(scene.isEmpty)
        XCTAssertFalse(scene.needsTrack)
        XCTAssertTrue(try scene.commands(in: Project(), track: nil).isEmpty)
        XCTAssertThrowsError(try scene.commands(in: Project(), track: nil, after: [.setTempo(bpm: .infinity)]))
    }
}
