import EchoelCore
import EchoelDSP
import EchoelEngine
import XCTest

final class CameraPulseFilterRecoveryTests: XCTestCase {
    // Re-render one identical note at each checkpoint. The baseline uses the same
    // instrument and route, with the camera absent. Compare the actual audio.
    private func render(_ project: Project, inputs: ModulationInputs) -> [Float] {
        let engine = EngineCore(sampleRate: 48_000)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.setClickEnabled(false)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                      slots: slots.slots, sampleRate: 48_000, generation: 1, modulation: inputs))
        engine.play()
        var left = [Float](repeating: 0, count: 16_384)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else {
                    XCTFail("The audio probe needs both output buffers")
                    return
                }
                for offset in stride(from: 0, to: l.count, by: 256) {
                    engine.render(frameCount: 256, left: lp + offset, right: rp + offset)
                }
            }
        }
        return left
    }

    func testFilterReturnsToBaseThrough43359msOfMissingFramesAndFollowsANewPulse() throws {
        var song = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Pulse", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "Tone", length: 1_920).apply(to: &song)
        try Command.addNotes(clip, [Note(pitch: 69, start: 0, length: 1_900)]).apply(to: &song)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        for (parameter, value): (SynthParameter, Double) in [(.cutoff, 140), (.filterAmount, 0), (.resonance, 0.05)] {
            try Command.setInstrumentParameter(track, key: parameter.key.rawValue, value: value).apply(to: &song)
        }
        try Command.setModRoute(ModulationRoute(source: .heartRate, target: ParameterAddress(.track(track), SynthParameter.cutoff.key),
                                                depth: 1)).apply(to: &song)

        var analyzer = PulseAnalyzer()
        analyzer.start()
        var channel = BodyChannel(maximumAgeMilliseconds: Int64(PulseAnalyzer.maximumCaptureGapSeconds * 1_000),
                                  minimumQuality: PulseTrust.displayThreshold)
        _ = try channel.step(.start(.camera, .granted), at: 0)
        let inputs = ModulationInputs()
        let base = render(song, inputs: inputs)
        XCTAssertGreaterThan(base.map(abs).max() ?? 0, 0.0001)
        var sequence: Int64 = 0
        var modulation = CameraPulseModulation()
        let history = CameraBeatHistory(maximumAgeSeconds: PulseAnalyzer.maximumCaptureGapSeconds)

        func poll(_ seconds: Double) throws {
            let time = Int64(seconds * 1_000)
            _ = try channel.step(.tick, at: time)
            sequence += 1
            if let sample = analyzer.cameraSample(at: seconds, epoch: channel.epoch, sequence: sequence) {
                _ = try channel.step(.sample(sample), at: time)
            }
            modulation.update(pulse: channel, at: time, history: history, output: inputs)
        }
        func frames(from start: Double, hz: Double) throws {
            for i in 0..<451 {
                let t = Double(i) / 15
                let red = Float(0.45 + 0.012 * sin(2 * .pi * hz * t))
                analyzer.process(red: red, green: 0.15, blue: 0.1, at: start + t)
                let seconds = start + t
                if i.isMultiple(of: 15) { try poll(seconds) }
                // The device runs the glide twice between these 15 Hz camera frames.
                for offset in [0.0, CameraPulseModulation.stepSeconds] {
                    modulation.update(pulse: channel, at: Int64((seconds + offset) * 1_000), history: history, output: inputs)
                }
            }
        }
        func audioDifference(_ a: [Float], _ b: [Float]) -> Double {
            sqrt(zip(a, b).reduce(0.0) { $0 + pow(Double($1.0 - $1.1), 2) } / Double(a.count))
        }

        try frames(from: 0, hz: 1.1)
        XCTAssertEqual(analyzer.estimatedBPM, 66, accuracy: 5)
        let first = render(song, inputs: inputs)
        XCTAssertGreaterThan(audioDifference(first, base), 0.001)
        for i in 1...433 {
            try poll(30 + Double(i) / 10)
            if i > 30 {
                XCTAssertNil(channel.value)
                XCTAssertNil(inputs.value(.heartRate))
            }
            if [31, 220, 433].contains(i) {
                XCTAssertEqual(audioDifference(render(song, inputs: inputs), base), 0, accuracy: 1e-7)
            }
        }
        let restart = 73.359
        analyzer.process(red: 0.45, green: 0.15, blue: 0.1, at: restart)
        try poll(restart)
        XCTAssertNil(channel.value)
        try frames(from: restart + 1.0 / 15, hz: 1.6)
        XCTAssertEqual(analyzer.estimatedBPM, 96, accuracy: 5)
        let recovered = render(song, inputs: inputs)
        XCTAssertGreaterThan(audioDifference(recovered, base), 0.001)
        XCTAssertGreaterThan(audioDifference(recovered, first), 0.0001)
    }
}
