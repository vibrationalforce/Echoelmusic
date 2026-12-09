import EchoelCore
import EchoelEngine
import XCTest

/// A synthetic sensor fixture, real project commands and the Studio renderer.
/// No camera, device motion hardware, speech model, external AU or network.
final class TiltSoundTests: XCTestCase {
    let rate = 48_000.0

    func testMovingThePhoneOpensTheFilterInRenderedPCMAndLossRestoresTheBase() throws {
        let project = try Self.fixture()
        let base = render(project, tilt: nil)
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
        XCTAssertEqual(centred, base, "Neutral bipolar input must leave the sound untouched.")
        XCTAssertEqual(lost, base, "An expired reading must leave the new note at its original timbre.")
        XCTAssertGreaterThan(zip(open, base).reduce(0.0) { $0 + abs(Double($1.0 - $1.1)) }, 0.1)
    }

    func testTheHandStaysLocalAndNeverReachesTheSharedMotionInput() throws {
        let input = ModulationInputs()
        let index = try XCTUnwrap(ModulationInputs.index(.motionTiltX))
        let binding = HandFilterBinding(track: TrackID())
        var control = TiltFilterControl()
        let run = control.begin(range: .standard)
        control.take(roll: 0.1, stamp: 1, now: 1, run: run)
        control.take(roll: 0.7, stamp: 1.1, now: 1.1, run: run)
        let value = try XCTUnwrap(control.value)
        binding.update(control.value)
        XCTAssertEqual(binding.value, value)
        XCTAssertNil(input.value(at: index), "The hand never writes the shared motion cell.")
        XCTAssertNil(input.shareableValue(.motionTiltX))
        control.stop()
        binding.update(control.value)
        XCTAssertNil(binding.value)
    }

    func testMusicianCanUndoTheMappingWithoutChangingTheNotes() async throws {
        try await MainActor.run {
            let project = try Self.fixture()
            let track = try XCTUnwrap(project.tracks.first)
            let store = ProjectStore(project: project)
            let route = try XCTUnwrap(project.modRoutes.first)
            try store.perform(.removeModRoute(route.id))
            XCTAssertTrue(store.project.modRoutes.isEmpty)
            store.undo()
            XCTAssertEqual(store.project, project)
            XCTAssertEqual(store.project.tracks.first?.id, track.id)
        }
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
        XCTAssertNil(MixModulation(ParameterAddress(.track(other), cutoff), in: project, inputs: inputs, handFilter: binding))
        try Command.setInstrumentDevice(selected, .drums).apply(to: &project)
        XCTAssertNil(MixModulation(own, in: project, inputs: inputs, handFilter: binding))
    }


    private static func fixture() throws -> Project {
        var song = Project()
        let track = TrackID(), clip = ClipID()
        let cutoff = SynthParameter.cutoff.key
        let route = ModulationRoute(source: .motionTiltX, target: ParameterAddress(.track(track), cutoff),
                                    depth: 0.25, polarity: .bipolar)
        let commands: [Command] = [
            .addTrack(id: track, name: "Test", kind: .instrument, index: nil),
            .setInstrumentParameter(track, key: cutoff.rawValue, value: 400),
            .createClip(track: track, id: clip, name: "Test note", length: 3_840),
            .addNotes(clip, [Note(pitch: 48, velocity: 78, start: 0, length: 960)]),
            .placeClip(track: track, id: PlacementID(), clip: clip, start: 0),
            .setModRoute(route)
        ]
        for command in commands { try command.apply(to: &song) }
        return song
    }

    private func render(_ project: Project, tilt: Double?, previous: Double? = nil) -> [Float] {
        guard let track = project.tracks.first else { return [] }
        let binding = HandFilterBinding(track: track.id)
        binding.update(previous)
        binding.update(tilt)
        return block(makeEngine(project, binding: binding), frames: 8_192)
    }

    private func makeEngine(_ project: Project, binding: HandFilterBinding) -> EngineCore {
        let engine = EngineCore(sampleRate: rate, slotCapacity: 1)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: project)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project,
                                      slots: slots.slots, sampleRate: rate, generation: 1, handFilter: binding))
        engine.play()
        return engine
    }

    // Render in the same fixed-size blocks as the audio callback.
    private func block(_ engine: EngineCore, frames: Int) -> [Float] {
        var result: [Float] = []
        var left = [Float](repeating: 0, count: 256)
        var right = left
        for start in stride(from: 0, to: frames, by: 256) {
            let count = min(256, frames - start)
            engine.render(frameCount: count, left: &left, right: &right)
            result.append(contentsOf: left.prefix(count))
        }
        return result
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
