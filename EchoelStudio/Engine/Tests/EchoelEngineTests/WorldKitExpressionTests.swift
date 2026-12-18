import EchoelCore
import EchoelDSP
import EchoelEngine
import XCTest

final class WorldKitExpressionTests: XCTestCase {
    // All eight pads are the same alternating signal. A bend of one octave reads
    // every other frame and ends after 2048 output frames instead of 4096.
    private func player(identified: Bool = true, note: Note? = nil) throws -> EngineCore {
        var song = Project(tempo: 120)
        let track = TrackID(), id = MediaID()
        let path = identified ? WorldKit.path(audio: id) : "Media/import.wav"
        let samples: [Float] = (0..<(8 * 4_096)).map { $0.isMultiple(of: 2) ? 0.125 : -0.125 }
        let audio = MediaFile(id: id, name: "Kit", path: path, frameCount: samples.count, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Performance", kind: .instrument, index: nil).apply(to: &song)
        try Command.setInstrumentDevice(track, .sampler).apply(to: &song)
        try Command.addMedia(audio).apply(to: &song)
        try Command.setInstrumentSample(track, id).apply(to: &song)
        let slices = (0..<8).map { SampleSlice(start: $0 * 4_096) }
        try Command.setSamplerSlices(track, slices).apply(to: &song)
        if let note {
            let clip = ClipID()
            try Command.createClip(track: track, id: clip, name: "Phrase", length: 3_840).apply(to: &song)
            try Command.addNotes(clip, [note]).apply(to: &song)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        }
        let buffer = try XCTUnwrap(SampleBuffer(samples: samples, sampleRate: 48_000))
        let core = EngineCore(sampleRate: 48_000, slotCapacity: 1)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: [track: 0],
                                    sampleRate: 48_000, generation: 1, samples: [id: buffer]))
        _ = render(core)
        return core
    }

    private func render(_ core: EngineCore, count: Int = 64) -> [Float] {
        var left = [Float](repeating: 0, count: count)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let a = l.baseAddress, let b = r.baseAddress else { return }
                core.render(frameCount: count, left: a, right: b)
            }
        }
        XCTAssertTrue(left.allSatisfy(\.isFinite))
        XCTAssertNil(core.videoPadPosition(slot: 0))
        return left
    }

    private func level(_ core: EngineCore) -> Float {
        render(core, count: 3_072).suffix(128).reduce(Float(0)) { $0 + abs($1) }
    }

    func testMemberBendIsIsolatedAndClearedOnDisconnectOnlyForGeneratedPads() throws {
        for identified in [true, false] {
            let core = try player(identified: identified)
            core.playLive(slot: 0, status: 0xE1, 0, 80, source: 2)
            core.playLive(slot: 0, status: 0x91, 40, 100, source: 2)
            _ = render(core, count: 512)
            XCTAssertEqual(level(core) < 0.001, identified)
        }
        let disconnected = try player()
        disconnected.playLive(slot: 0, status: 0xE1, 0, 80, source: 2)
        disconnected.resetVideoPadSource(source: 2)
        disconnected.playLive(slot: 0, status: 0x91, 40, 100, source: 2)
        XCTAssertGreaterThan(level(disconnected), 0.1)
    }

    func testPressureAndSlideAffectOnlyTheAddressedMember() throws {
        func strike(_ status: UInt8, _ a: UInt8, _ b: UInt8) throws -> Float {
            let core = try player()
            core.playLive(slot: 0, status: 0x91, 39, 100)
            core.playLive(slot: 0, status: status, a, b)
            return level(core)
        }
        let neutral = try strike(0xD1, 0, 0)
        XCTAssertGreaterThan(neutral, 0)
        XCTAssertEqual(try strike(0xD2, 127, 0), neutral)
        XCTAssertGreaterThan(try strike(0xD1, 127, 0), neutral * 1.3)
        XCTAssertLessThan(try strike(0xB1, 74, 0), neutral * 0.15)
    }

    func testLiveBreathMovesOnlyTheLevelAndAnAbsentReadingRestoresTheWrittenHits() throws {
        let kit = try WorldKit(samples: WorldKit.voices.map { WorldPercussion.bakeSample(note: $0) })
        let id = MediaID(), track = TrackID()
        let audio = MediaFile(id: id, name: "Kit", path: WorldKit.path(audio: id),
                              frameCount: kit.samples.count, sampleRate: WorldKit.sampleRate)
        let sample = try XCTUnwrap(SampleBuffer(samples: kit.samples, sampleRate: WorldKit.sampleRate))
        let notes = (0..<4).map { Note(pitch: 60, velocity: 110, start: Tick($0) * 960, length: 480) }
        let clip = Clip(name: "Four strokes", length: 3_840, notes: notes)
        func playerWithHits(_ expression: Bool, inputs: ModulationInputs?) throws -> EngineCore {
            var song = Project(tempo: 150)
            let commands = try WorldKit.commands(file: audio, slices: kit.slices, clip: clip, at: 0,
                                                 track: track, body: true, spatial: false, expression: expression)
            for command in commands { try command.apply(to: &song) }
            let core = EngineCore(sampleRate: 48_000, slotCapacity: 1)
            core.setClickEnabled(false)
            core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: [track: 0],
                                        sampleRate: 48_000, generation: 1, samples: [id: sample], modulation: inputs))
            core.play()
            return core
        }

        let inputs = ModulationInputs()
        let played = try playerWithHits(true, inputs: inputs)
        let straight = try playerWithHits(false, inputs: nil)
        let reference = try playerWithHits(true, inputs: nil)
        let beat = 19_200 // one quarter note at 150 BPM
        let accented = render(played, count: beat)
        let dry = render(straight, count: beat)
        XCTAssertGreaterThan(zip(accented, dry).map { abs($0 - $1) }.max() ?? 0, 0.001)
        XCTAssertEqual(accented, render(reference, count: beat))
        inputs.set(.breath, 1, mayLeaveDevice: false)
        XCTAssertNil(inputs.shareableValue(.breath))
        let lifted = render(played, count: beat)
        let written = render(reference, count: beat)
        func energy(_ samples: [Float]) -> Double {
            samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        }
        XCTAssertGreaterThan(energy(lifted), energy(written) * 1.01)
        inputs.set(.breath, nil)
        _ = render(played, count: beat)
        _ = render(reference, count: beat)
        // The fourth stroke is after the fader's return ramp. Its samples must match,
        // including the pitch envelope and exact start time.
        XCTAssertEqual(render(played, count: beat), render(reference, count: beat))
        XCTAssertEqual(played.positionSample, reference.positionSample)
    }

    func testStoredBendAndAddressedLiveBendChangePadSpeedWithoutVideo() throws {
        let bend: UInt32 = 0xA000_0000
        for bent in [false, true] {
            let note = Note(pitch: 43, start: 0, length: 960,
                            pitchBends: bent ? [.init(offset: 0, value: bend)] : nil)
            let score = try player(note: note)
            score.play()
            XCTAssertEqual(level(score) < 0.001, bent)

            let live = try player()
            live.playLive(slot: 0, status: 0x92, 43, 100, noteOwner: 13, source: 2)
            live.applyLiveNoteExpression(.pitchBend(bend), slot: 0, pitch: 43, owner: bent ? 13 : 11)
            XCTAssertEqual(level(live) < 0.001, bent)
        }
    }
}
