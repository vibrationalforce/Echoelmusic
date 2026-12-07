import Foundation
import XCTest
@testable import EchoelCore

final class RecordedPanAutomationTests: XCTestCase {
    private static func fixture() throws -> (Project, TrackID, ModulationRoute) {
        let track = Track(name: "Gesture", kind: .audio)
        let target = ParameterAddress.pan(track.id)
        let route = ModulationRoute(source: .motionTiltX, target: target, depth: -0.75, polarity: .bipolar)
        let take = BodyTake(source: route.source, runs: [
            .init(points: [.init(tick: 10, value: 0), .init(tick: 100, value: 1)]),
            .init(points: [.init(tick: 400, value: 0.5), .init(tick: 500, value: 0.5)])
        ])
        var song = Project(tracks: [track])
        try Command.setPan(.track(track.id), pan: 0.25).apply(to: &song)
        try Command.setBodyTake(take).apply(to: &song)
        try Command.setModRoute(route).apply(to: &song)
        try Command.setModRoute(.init(source: route.source, target: .masterPan, depth: 0.25)).apply(to: &song)
        try Command.setAutomation(.masterPan, points: [.init(tick: 300, value: 0.15)]).apply(to: &song)
        return (song, track.id, route)
    }

    func testPreviewPrintsPanAndOnlyMutesItsRouteInOneUndo() async throws {
        let (song, id, route) = try Self.fixture()
        try await MainActor.run {
            let store = ProjectStore(project: song)
            let preview = try RecordedPanAutomation.preview(in: store, track: id)
            XCTAssertEqual(store.project, song)
            XCTAssertFalse(store.canUndo)
            try preview.edit.apply(to: store)
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(saved.bodyTakes, song.bodyTakes)
            XCTAssertEqual(saved.modRoutes.last, song.modRoutes.last)
            var muted = route
            muted.enabled = false
            XCTAssertEqual(saved.modRoutes.first, muted)
            XCTAssertEqual(saved.automation(for: .masterPan), song.automation(for: .masterPan))
            let lane = try XCTUnwrap(saved.automation(for: .pan(id)))
            XCTAssertEqual(lane, preview.lane)
            for position in [0.0, 9.75, 10, 100, 100.25, 200.5, 350.75, 400, 600] {
                XCTAssertEqual(lane.value(atPosition: position), 0.25)
            }
            for tick in 11...99 {
                let value = try XCTUnwrap(song.bodyTake(of: route.source)?.value(atPosition: Double(tick)))
                let expected = min(1, max(-1, 0.25 - 1.5 * (2 * value - 1)))
                XCTAssertEqual(try XCTUnwrap(lane.value(at: Tick(tick))), expected, accuracy: 1e-12)
            }
            let expected = try XCTUnwrap(lane.value(atPosition: 50.25))
            let object = try XCTUnwrap(ADMObject.tracks(in: saved, atPosition: 50.25) { _ in 1 }.first)
            XCTAssertEqual(object.azimuth, Float(-90 * expected), accuracy: 1e-5)
            store.undo()
            XCTAssertEqual(store.project, song)
            XCTAssertFalse(store.canUndo)
            store.redo()
            XCTAssertEqual(store.project, saved)
        }
    }

    func testProtectsOtherPanAuthorsAndRejectsStalePreview() async throws {
        let (song, id, route) = try Self.fixture()
        try await MainActor.run {
            let store = ProjectStore(project: song)
            let preview = try RecordedPanAutomation.preview(in: store, track: id)
            try store.perform(.setPan(.track(id), pan: -0.2))
            let edited = store.project
            XCTAssertThrowsError(try preview.edit.apply(to: store))
            XCTAssertEqual(store.project, edited)
            try store.perform(.setAutomation(.pan(id), points: [.init(tick: 0, value: 0.2)]))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id))
            store.undo()
            try store.perform(.setModRoute(.init(source: .lfo1, target: route.target, depth: 0.25)))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id))
            store.undo()
            var disabled = try XCTUnwrap(song.bodyTake(of: route.source))
            disabled.enabled = false
            try store.perform(.setBodyTake(disabled))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id))
        }
    }

    func testRefusesSensitiveSourcesExplicitObjectsAndUnrepresentableRecordings() async throws {
        let (song, id, original) = try Self.fixture()
        try await MainActor.run {
            let store = ProjectStore(project: song)
            func isFailure(_ error: Error, _ expected: RecordedPanAutomation.Failure) {
                XCTAssertEqual(error as? RecordedPanAutomation.Failure, expected)
            }
            try store.perform(.setSpatialPosition(track: id, position: .init(azimuth: 45, elevation: 30, distance: 0.5)))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id)) { isFailure($0, .spatial) }
            store.undo()
            var route = original
            route.source = .heartRate
            try store.perform(.setModRoute(route))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id)) { isFailure($0, .route) }
            store.undo()
            route = original
            route.curve = .square
            try store.perform(.setModRoute(route))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id)) { isFailure($0, .route) }
            store.undo()
            let short = BodyTake(source: original.source, runs: [.init(points: [.init(tick: 10, value: 0), .init(tick: 11, value: 1)])])
            try store.perform(.setBodyTake(short))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id)) { isFailure($0, .length) }
            store.undo()
            let dense = BodyTake(source: original.source, runs: [.init(points: (0...AutomationLane.maximumPoints).map {
                BodyTake.Point(tick: Tick($0), value: $0.isMultiple(of: 2) ? 0 : 1)
            })])
            try store.perform(.setBodyTake(dense))
            XCTAssertThrowsError(try RecordedPanAutomation.preview(in: store, track: id)) { isFailure($0, .capacity) }
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }
}
