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

    func testZetaCharacterAutomationReopensInStereoAndOnTheHeadphoneStage() throws {
        let rate = 48_000.0
        let frames = 18_432
        func export(_ project: Project, spatial: Bool) -> OfflineRender.Result {
            OfflineRender.render(project, sampleRate: rate, tailSeconds: 0, ringOutSeconds: 0,
                                 frameCount: frames, headphoneSpatial: spatial)
        }
        func peakDifference(_ a: [Float], _ b: [Float], from start: Int = 0) -> Float {
            zip(a.dropFirst(start), b.dropFirst(start)).reduce(0) { max($0, abs($1.0 - $1.1)) }
        }
        var project = Project(tempo: 120)
        let id = TrackID(), clip = ClipID()
        let bar = MusicalTime.ticksPerBar(.common)
        try Command.addTrack(id: id, name: "Zeta", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: id, id: clip, name: "Chord", length: bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: bar),
                                    Note(pitch: 67, start: 480, length: bar / 2)]).apply(to: &project)
        try Command.placeClip(track: id, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        try Command.loadInstrumentPreset(id, name: InstrumentPreset.zeta.name).apply(to: &project)
        let pose = SpatialPosition(azimuth: 70, elevation: 25, distance: 0.8)
        try Command.setSpatialPosition(track: id, position: pose).apply(to: &project)
        let still = export(project, spatial: false)
        let character = ParameterAddress(.track(id), SynthParameter.character.key)
        try Command.setAutomation(character, points: [
            AutomationPoint(tick: 0, value: 1), AutomationPoint(tick: 120, value: 1),
            AutomationPoint(tick: 480, value: 0)
        ]).apply(to: &project)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        let stereo = export(reopened, spatial: false)
        XCTAssertEqual(stereo.frameCount, frames)
        XCTAssertGreaterThan(peakDifference(stereo.left, stereo.right), 0.001)
        XCTAssertTrue(stereo.left.prefix(2_000).elementsEqual(still.left.prefix(2_000)))
        XCTAssertGreaterThan(peakDifference(stereo.left, still.left, from: 6_000), 0.001)
        let headphones = export(reopened, spatial: true)
        XCTAssertGreaterThan(peakDifference(headphones.right, stereo.right, from: 1_024), 0.001)
        for (spatial, mix) in [(false, stereo), (true, headphones)] {
            let core = EngineCore(sampleRate: rate, slotCapacity: 1)
            core.setClickEnabled(false)
            core.setHeadphoneSpatial(spatial)
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: reopened), project: reopened,
                                        slots: [id: 0], sampleRate: rate, generation: 1))
            core.play()
            var left = [Float](repeating: 0, count: frames), right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return XCTFail("Missing output") }
                    for i in stride(from: 0, to: frames, by: 137) {
                        core.render(frameCount: min(137, frames - i), left: a + i, right: b + i)
                    }
                }
            }
            XCTAssertTrue(mix.left.allSatisfy(\.isFinite) && mix.right.allSatisfy(\.isFinite))
            XCTAssertGreaterThan(mix.peak, 0.001)
            XCTAssertLessThan(mix.peak, 1)
            XCTAssertLessThan(peakDifference(left, mix.left), 0.000002)
            XCTAssertLessThan(peakDifference(right, mix.right), 0.000002)
        }
    }
}
