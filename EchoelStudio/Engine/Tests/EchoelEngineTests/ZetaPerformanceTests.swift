import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

final class ZetaPerformanceTests: XCTestCase {
    /// One held member in the stopped transport. Follow what the screen would see
    /// after a body change, a finger overriding the slide and an absent reading.
    func testZetaReadingFollowsTheRenderedVoiceWithBreathSlideAndPitch() throws {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            var song = Project(tempo: 150)
            let id = TrackID()
            try Command.addTrack(id: id, name: "Test", kind: .instrument, index: nil).apply(to: &song)
            try Command.loadInstrumentPreset(id, name: InstrumentPreset.zeta.name).apply(to: &song)
            let target = ParameterAddress(.track(id), SynthParameter.character.key)
            try Command.setModRoute(ModulationRoute(source: .breath, target: target, depth: -0.25,
                                                    polarity: .unipolar)).apply(to: &song)
            let inputs = ModulationInputs()
            let core = EngineCore(sampleRate: rate, slotCapacity: 1)
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song,
                                        slots: [id: 0], sampleRate: rate, generation: 1, modulation: inputs))
            var zone = ZetaMPEInput()
            func send(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
                zone.receive(.init(status, a, b), mappedPitch: a) { $0.send(to: core, slot: 0) }
            }
            func advance() {
                var l = [Float](repeating: 0, count: 137), r = l
                for _ in 0..<Int(rate / 800) {
                    core.render(frameCount: 137, left: &l, right: &r)
                }
                XCTAssertTrue(l.allSatisfy(\.isFinite) && r.allSatisfy(\.isFinite))
                XCTAssertNil(core.zetaReading(slot: -1))
                XCTAssertNil(core.zetaReading(slot: 1))
            }
            advance()
            XCTAssertNil(core.zetaReading(slot: 0))
            send(0x91, 45, 98)
            inputs.set(.breath, 1)
            advance()
            let breathed = try XCTUnwrap(core.zetaReading(slot: 0))
            XCTAssertEqual(breathed.frequency, 110, accuracy: 0.001)
            XCTAssertEqual(breathed.morph, 0.75, accuracy: 0.0001)
            send(0xb1, 74, 0)
            send(0xe1, 0, 48)
            advance()
            let touched = try XCTUnwrap(core.zetaReading(slot: 0))
            XCTAssertEqual(touched.frequency, 55, accuracy: 0.01)
            XCTAssertEqual(touched.morph, 0, accuracy: 0.0001)
            send(0xb1, 121, 0)
            inputs.set(.breath, nil)
            advance()
            let restored = try XCTUnwrap(core.zetaReading(slot: 0))
            XCTAssertEqual(restored.morph, 1, accuracy: 0.0001)
            XCTAssertEqual(restored.frequency, 110, accuracy: 0.01)
            send(0x81, 45, 0)
            for _ in 0..<5 { advance() }
            XCTAssertNil(core.zetaReading(slot: 0))
        }
    }
}
