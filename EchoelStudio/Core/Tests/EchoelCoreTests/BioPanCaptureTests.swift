import XCTest
@testable import EchoelCore

final class BioPanCaptureTests: XCTestCase {
    func testPrintRoundTripWithoutSensorAndUndo() async throws {
        try await MainActor.run {
            let track = Track(name: "Sensor gesture", kind: .audio)
            let target = ParameterAddress.pan(track.id)
            let route = ModulationRoute(source: .breath, target: target, depth: 0.6, curve: .square, polarity: .bipolar)
            var song = Project(tracks: [track])
            try Command.setModRoute(route).apply(to: &song)
            let store = ProjectStore(project: song)
            var capture = try XCTUnwrap(BioPanCapture(track: track.id, in: song))
            XCTAssertTrue(capture.sample(0.125, at: 100))
            XCTAssertTrue(capture.sample(0.825, at: 180))
            XCTAssertFalse(capture.sample(0.9, at: 179))
            XCTAssertFalse(capture.sample(.nan, at: 181))
            try store.perform(capture.commands(), title: "Record Bio Pan")
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertTrue(reopened.bodyTakes.isEmpty)
            XCTAssertFalse(try XCTUnwrap(reopened.modRoutes.first).enabled)
            let lane = try XCTUnwrap(reopened.automation(for: target))
            XCTAssertEqual(try XCTUnwrap(lane.value(at: 100)), -0.675, accuracy: 1e-12)
            XCTAssertEqual(try XCTUnwrap(lane.value(at: 180)), 0.507, accuracy: 1e-12)
            XCTAssertEqual(lane.value(at: 99), 0)
            XCTAssertEqual(lane.value(at: 181), 0)
            store.undo()
            XCTAssertEqual(store.project, song)
        }
    }

    func testExistingLaneAndMultipleAuthorsProtected() throws {
        let track = Track(name: "Existing lane", kind: .audio)
        let target = ParameterAddress.pan(track.id)
        var song = Project(tracks: [track])
        try Command.setModRoute(.init(source: .heartRate, target: target, depth: 0.4)).apply(to: &song)
        let capture = try XCTUnwrap(BioPanCapture(track: track.id, in: song))
        XCTAssertTrue(capture.commands().isEmpty)
        var automated = song
        try Command.setAutomation(target, points: [.init(tick: 0, value: 0.3)]).apply(to: &automated)
        XCTAssertFalse(capture.matches(track: track.id, in: automated))
        try Command.setModRoute(.init(source: .lfo1, target: target, depth: 0.4)).apply(to: &song)
        XCTAssertNil(BioPanCapture(track: track.id, in: song))
    }
}
