import EchoelCore
import EchoelEngine
import XCTest

/// A synthetic sensor fixture, real project commands and the Studio renderer.
/// No camera, device motion hardware, speech model, external AU or network.
final class TiltSoundTests: XCTestCase {
    let rate = 48_000.0

    func testMovingThePhoneOpensTheFilterInRenderedPCMAndLossRestoresTheBase() throws {
        let project = try Self.fixture()
        let base = render(project, tilt: nil, bound: false)
        var control = TiltFilterControl()
        let run = control.begin(range: .standard)
        control.take(roll: -0.2, stamp: 1, now: 1, run: run)
        let centred = render(project, tilt: control.value)
        for i in 1...60 {
            let time = 1 + Double(i) / 60
            control.take(roll: 0.6, stamp: time, now: time, run: run)
        }
        let last = try XCTUnwrap(control.value)
        let open = render(project, tilt: last)
        control.expire(at: 2.5, run: run)
        let lost = render(project, tilt: control.value, previous: last)
        XCTAssertTrue(base.allSatisfy(\.isFinite))
        XCTAssertTrue(open.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(energy(base), 1e-8, "An empty render would also pass an equality check.")
        XCTAssertEqual(centred, base, "The neutral pose must sound exactly as the song without a hand.")
        XCTAssertEqual(lost, base, "An expired reading must sound exactly as the song without a hand.")
        XCTAssertGreaterThan(zip(open, base).reduce(0.0) { $0 + abs(Double($1.0 - $1.1)) }, 0.1)
    }

    func testTheBindingTakesOnlyReadingsInItsRangeAndCloseAlwaysWins() throws {
        let binding = HandFilterBinding(track: TrackID())
        XCTAssertNil(binding.value, "A new binding holds no reading.")
        binding.update(0.25)
        XCTAssertEqual(binding.value, 0.25)
        for bad in [Double.nan, .infinity, -.infinity, -0.01, 1.01] {
            binding.update(0.25)
            binding.update(bad)
            XCTAssertNil(binding.value, "\(bad) must read as no reading, never as a tilt.")
        }
        binding.update(1)
        XCTAssertEqual(binding.value, 1)
        binding.close()
        XCTAssertNil(binding.value)
        binding.update(0.5)
        XCTAssertNil(binding.value, "A reading after close never re-arms the binding.")
    }


    func testHandBindingOnlyCompilesForSelectedInternalCutoff() throws {
        var project = Project()
        let selected = TrackID(), other = TrackID()
        for track in [selected, other] {
            try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &project)
        }
        let cutoff = SynthParameter.cutoff.key
        let own = ParameterAddress(.track(selected), cutoff)
        let binding = HandFilterBinding(track: selected), inputs = ModulationInputs()
        XCTAssertNil(MixModulation(own, in: project, inputs: inputs), "Without the hand nothing moves the cutoff.")
        XCTAssertNotNil(MixModulation(own, in: project, inputs: inputs, handFilter: binding))
        XCTAssertNil(MixModulation(.volume(selected), in: project, inputs: inputs, handFilter: binding))
        XCTAssertNil(MixModulation(ParameterAddress(.track(selected), SynthParameter.resonance.key), in: project,
                                   inputs: inputs, handFilter: binding), "The hand moves the cutoff only.")
        XCTAssertNil(MixModulation(ParameterAddress(.track(other), cutoff), in: project, inputs: inputs, handFilter: binding))
        try Command.setInstrumentDevice(selected, .drums).apply(to: &project)
        XCTAssertNil(MixModulation(own, in: project, inputs: inputs, handFilter: binding))
    }

    func testASongMotionRouteOnTheCutoffKeepsTheHandOut() throws {
        let project = try Self.fixture()
        let track = try XCTUnwrap(project.tracks.first).id
        let cutoff = ParameterAddress(.track(track), SynthParameter.cutoff.key)
        let binding = HandFilterBinding(track: track)
        binding.update(0.9)
        for source in PhoneMotion.sources {
            var song = project
            let route = ModulationRoute(source: source, target: cutoff, depth: 0.25, polarity: .bipolar)
            try Command.setModRoute(route).apply(to: &song)
            // No live motion arrives, so the route adds nothing: what is left is the hand alone.
            XCTAssertEqual(render(song, tilt: 0.9), render(song, tilt: nil, bound: false),
                           "With a song route from \(source) on the cutoff the hand must not move it.")
            var off = route
            off.enabled = false
            try Command.setModRoute(off).apply(to: &song)
            XCTAssertNotNil(MixModulation(cutoff, in: song, inputs: ModulationInputs(), handFilter: binding),
                            "A switched-off route leaves the cutoff to the hand.")
        }
    }


    private static func fixture() throws -> Project {
        var song = Project()
        let track = TrackID(), clip = ClipID()
        let cutoff = SynthParameter.cutoff.key
        let commands: [Command] = [
            .addTrack(id: track, name: "Test", kind: .instrument, index: nil),
            .setInstrumentParameter(track, key: cutoff.rawValue, value: 400),
            .createClip(track: track, id: clip, name: "Test note", length: 3_840),
            .addNotes(clip, [Note(pitch: 48, velocity: 78, start: 0, length: 960)]),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0)
        ]
        for command in commands { try command.apply(to: &song) }
        return song
    }

    /// `bound: false` renders with no binding at all: the song as it plays without a hand.
    private func render(_ project: Project, tilt: Double?, previous: Double? = nil, bound: Bool = true) -> [Float] {
        guard let track = project.tracks.first else { return [] }
        let binding = HandFilterBinding(track: track.id)
        binding.update(previous)
        binding.update(tilt)
        return block(makeEngine(project, binding: bound ? binding : nil), frames: 8_192)
    }

    private func makeEngine(_ project: Project, binding: HandFilterBinding?, inputs: ModulationInputs? = nil) -> EngineCore {
        let engine = EngineCore(sampleRate: rate, slotCapacity: 1)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                      slots: slots.slots, sampleRate: rate, generation: 1,
                                      modulation: inputs, handFilter: binding))
        engine.play()
        return engine
    }

    // Render in the same fixed-size blocks as the audio callback.
    private func block(_ engine: EngineCore, frames: Int, includeRight: Bool = false) -> [Float] {
        var result: [Float] = []
        var left = [Float](repeating: 0, count: 256)
        var right = left
        for start in stride(from: 0, to: frames, by: 256) {
            let count = min(256, frames - start)
            engine.render(frameCount: count, left: &left, right: &right)
            result.append(contentsOf: left.prefix(count))
            if includeRight { result.append(contentsOf: right.prefix(count)) }
        }
        return result
    }

    func testDirectBodyMappingMovesTheSoundAndRecoversDuringOneHeldNote() async throws {
        let song = try Self.fixture()
        let track = try XCTUnwrap(song.tracks.first).id
        let cutoff = ParameterAddress(.track(track), SynthParameter.cutoff.key)
        for source in [ModulationSource.heartRate, .hrv, .coherence, .breath] {
            let mapped = try await MainActor.run {
                let store = ProjectStore(project: song)
                let route = try XCTUnwrap(Modulation.newRoute(source, to: cutoff, in: store,
                                                               generation: store.documentGeneration))
                try store.perform([.setModRoute(route)], title: "Modulate")
                return store.project
            }
            let inputs = ModulationInputs()
            let baseline = makeEngine(song, binding: nil)
            let engine = makeEngine(mapped, binding: nil, inputs: inputs)
            func difference(_ reading: Double?, frames: Int) -> Double {
                inputs.set(source, reading)
                let reference = block(baseline, frames: frames)
                let actual = block(engine, frames: frames)
                XCTAssertGreaterThan(energy(reference), 1e-8)
                XCTAssertTrue(actual.allSatisfy(\.isFinite))
                return zip(reference, actual).reduce(0.0) { $0 + abs(Double($1.0 - $1.1)) }
            }
            XCTAssertEqual(difference(nil, frames: 2048), 0)
            let moved = difference(0.8, frames: 4096)
            XCTAssertGreaterThan(moved, 0.1)
            _ = difference(nil, frames: 8192) // Let the filter settle after signal loss.
            XCTAssertLessThan(difference(nil, frames: 4096), moved * 0.01)
            XCTAssertGreaterThan(difference(0.6, frames: 4096), 0.1)
        }
    }

    func testTypedBreathDepthMatchesStaticPanSampleForSampleAfterReopen() async throws {
        let song = try Self.fixture()
        let track = try XCTUnwrap(song.tracks.first).id
        let reopened = try await MainActor.run {
            let store = ProjectStore(project: song)
            let route = try XCTUnwrap(Modulation.newRoute(.breath, to: .pan(track), in: store,
                                                           generation: store.documentGeneration))
            try store.perform(.setModRoute(route))
            let format = ModulationRouteSelection.depthFormat
            var entry = format.entry(for: -1...1)
            entry.setNegative(true)
            entry.type(3)
            entry.type(7)
            entry.typeDecimal()
            entry.type(5)
            let selection = ModulationRouteSelection(route, generation: store.documentGeneration)
            try selection.edit(in: store) { $0.depth = format.parameter(fromDisplay: entry.value(else: 25)) }
            return try ProjectCodec.decode(ProjectCodec.encode(store.project))
        }
        func stereo(_ project: Project, inputs: ModulationInputs? = nil) -> [Float] {
            block(makeEngine(project, binding: nil, inputs: inputs), frames: 8_192, includeRight: true)
        }

        // Starting from centre, −37.5% of the full pan travel lands at −0.75.
        var reference = song
        try Command.setPan(.track(track), pan: -0.75).apply(to: &reference)
        let centered = stereo(song)
        let expected = stereo(reference)
        XCTAssertGreaterThan(energy(expected), 1e-8)
        XCTAssertNotEqual(expected, centered)
        let inputs = ModulationInputs()
        inputs.set(.breath, 1)
        XCTAssertEqual(stereo(reopened, inputs: inputs), expected)
        inputs.set(.breath, nil)
        XCTAssertEqual(stereo(reopened, inputs: inputs), centered)
    }

    func testLosingMotionDuringAHeldNoteReturnsToTheBaseTimbre() throws {
        let song = try Self.fixture()
        func held(engaged: Bool, release: Bool) -> [Float] {
            guard let track = song.tracks.first else { return [] }
            let binding = HandFilterBinding(track: track.id)
            binding.update(engaged ? 0.9 : nil)
            let engine = makeEngine(song, binding: binding)
            _ = block(engine, frames: 4096)
            if release { binding.update(nil) }
            _ = block(engine, frames: 8192)
            return block(engine, frames: 1024)
        }
        let base = held(engaged: false, release: false)
        let active = held(engaged: true, release: false)
        let off = held(engaged: true, release: true)
        func difference(_ x: [Float], _ y: [Float]) -> Double {
            zip(x, y).reduce(0.0) { $0 + abs(Double($1.0 - $1.1)) }
        }
        XCTAssertGreaterThan(energy(base), 1e-8)
        XCTAssertGreaterThan(difference(active, base), 0.01)
        XCTAssertLessThan(difference(off, base), difference(active, base) * 0.01)
    }

    private func energy(_ samples: [Float]) -> Double {
        samples.reduce(0) { $0 + Double($1) * Double($1) }
    }
}
