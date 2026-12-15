import EchoelCore
import XCTest
@testable import EchoelEngine

final class BioPanPlaybackTests: XCTestCase {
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
