import EchoelCore
import XCTest
@testable import EchoelEngine

final class BioPanPlaybackTests: XCTestCase {
    func testEditedPulsePanReopensWithNoSensorRouteOrBodyTake() throws {
        let track = Track(name: "Stereo movement", kind: .audio)
        let target = ParameterAddress.pan(track.id)
        let route = ModulationRoute(source: .heartRate, target: target, depth: 0.4, polarity: .bipolar)
        var song = Project(tracks: [track])
        try Command.setModRoute(route).apply(to: &song)
        var capture = try XCTUnwrap(BioPanCapture(track: track.id, in: song, outputGeneration: 3))
        XCTAssertTrue(capture.sample(0.25, at: 100, outputGeneration: 3))
        XCTAssertTrue(capture.sample(0.75, at: 200, outputGeneration: 3))
        XCTAssertFalse(capture.sample(0.90, at: 300, outputGeneration: 4))
        for edit in capture.commands() { try edit.apply(to: &song) }
        let original = try XCTUnwrap(song.automation(for: target))
        let descriptor = try XCTUnwrap(song.descriptor(for: target))
        let edited = try XCTUnwrap(original.pointsNudging(near: 100, up: true, in: descriptor, reach: 0))
        try Command.setAutomation(target, points: edited).apply(to: &song)
        try Command.removeModRoute(route.id).apply(to: &song)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        XCTAssertTrue(reopened.modRoutes.isEmpty)
        XCTAssertTrue(reopened.bodyTakes.isEmpty)
        let lane = try XCTUnwrap(reopened.automation(for: target))
        XCTAssertEqual(lane.points.map(\.tick), [99, 100, 200, 201])
        XCTAssertNotEqual(lane.value(at: 100), original.value(at: 100))
        XCTAssertEqual(lane.value(at: 200), original.value(at: 200))
        let playback = EngineSnapshot.MovingMix(strip: track.mixer, volume: nil, pan: lane, master: nil)
        var expected = track.mixer
        expected.pan = try XCTUnwrap(original.value(at: 100)) + 0.1
        let reference = EngineSnapshot.gains(track: expected, master: MixerStrip())
        let actual = playback.gains(at: 100)
        XCTAssertEqual(actual.0, reference.0, accuracy: 1e-6)
        XCTAssertEqual(actual.1, reference.1, accuracy: 1e-6)
    }

    func testReopenedLaneMatchesLiveStereoGainsAtCapturedTicks() throws {
        let track = Track(name: "Stereo movement", kind: .audio)
        let target = ParameterAddress.pan(track.id)
        let route = ModulationRoute(source: .heartRate, target: target, depth: 0.6, curve: .square, polarity: .bipolar)
        var song = Project(tracks: [track])
        try Command.setModRoute(route).apply(to: &song)
        var capture = try XCTUnwrap(BioPanCapture(track: track.id, in: song))
        let inputs = ModulationInputs()
        var live = EngineSnapshot.MovingMix(strip: track.mixer, volume: nil, pan: nil, master: nil)
        live.panRoutes = try XCTUnwrap(MixModulation(target, in: song, inputs: inputs))
        var expected: [(Tick, Float, Float)] = []
        for (tick, level): (Tick, Double) in [(100, 0.125), (130, 0.52), (180, 0.99)] {
            inputs.set(.heartRate, level)
            XCTAssertTrue(capture.sample(try XCTUnwrap(inputs.shareableValue(.heartRate)), at: tick))
            let gains = live.gains(at: Double(tick))
            expected.append((tick, gains.0, gains.1))
        }
        inputs.set(.heartRate, 0.6, mayLeaveDevice: false)
        XCTAssertEqual(inputs.value(.heartRate), 0.6)
        XCTAssertNil(inputs.shareableValue(.heartRate))
        for command in capture.commands() { try command.apply(to: &song) }
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(song))
        XCTAssertNil(MixModulation(target, in: reopened, inputs: nil))
        let playback = EngineSnapshot.MovingMix(strip: track.mixer, volume: nil,
                                                 pan: try XCTUnwrap(reopened.automation(for: target)), master: nil)
        for (tick, left, right) in expected {
            let gains = playback.gains(at: Double(tick))
            XCTAssertEqual(gains.0, left, accuracy: 1e-6)
            XCTAssertEqual(gains.1, right, accuracy: 1e-6)
        }
    }
}
