import EchoelCore
import EchoelDSP
import EchoelKernels
import XCTest
@testable import EchoelEngine

/// The app's echo with repeats a quarter of a second apart, on an insert chain.
private final class EchoInsert: HostedProcessor, @unchecked Sendable {
    private let kernel: EffectKernel
    let isBypassed = false
    let insert: InsertID? = nil
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var sampleRate: Double { kernel.sampleRate }

    init(sampleRate: Double) {
        kernel = EffectKernel(effect: .delay, sampleRate: sampleRate)
        kernel.setParameter(0, 0.25)    // time, seconds
        kernel.setParameter(1, 0.9)     // feedback
        kernel.setParameter(2, 0.5)     // mix
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        kernel.process(left: left, right: right, frames: frames)
    }
}

/// Whether the engine makes sound now (`EngineCore.soundsNow`), read from the peak meters. The keys
/// cannot answer that: a latched arpeggio, the pedal and a one-shot sample sound with every key up,
/// and a key still down after Stop sounds nothing.
final class SoundingTests: XCTestCase {
    private let rate = 48_000.0
    private var generation: UInt64 = 0

    /// One engine, the song it plays and the readings its tracks have, as the app keeps them.
    private struct Stage {
        let core: EngineCore
        var outputs = 2
        var assigner: SlotAssigner
        var readings: [TrackID: Int] = [:]

        var sounds: Bool { core.soundsNow(readings.values) }
    }

    private func song(tracks: Int = 1, notes: [Note] = []) throws -> (Project, [TrackID]) {
        var project = Project(tempo: 120)
        var ids: [TrackID] = []
        for n in 0..<tracks {
            let track = TrackID()
            try Command.addTrack(id: track, name: "T\(n)", kind: .instrument, index: nil).apply(to: &project)
            ids.append(track)
        }
        if let first = ids.first, !notes.isEmpty {
            let clip = ClipID(), bar = MusicalTime.ticksPerBar(.common)
            try Command.createClip(track: first, id: clip, name: "C", length: bar).apply(to: &project)
            try Command.addNotes(clip, notes).apply(to: &project)
            try Command.placeClip(track: first, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        return (project, ids)
    }

    private func stage() -> Stage {
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        return Stage(core: core, assigner: SlotAssigner(capacity: core.slotCapacity))
    }

    /// Sends the song the way the app does: a track keeps its slot, and the readings are asked for
    /// anew with every snapshot.
    private func publish(_ project: Project, to stage: inout Stage, samples: [MediaID: SampleBuffer] = [:],
                         effects: [TrackID: [any HostedProcessor]] = [:], masterEffects: [any HostedProcessor] = []) {
        stage.assigner.update(for: project)
        generation += 1
        let snapshot = EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: stage.assigner.slots,
                                      sampleRate: rate, generation: generation, samples: samples, effects: effects,
                                      outputChannels: stage.outputs, masterEffects: masterEffects)
        stage.readings = stage.core.meterIndices(for: snapshot)
        stage.core.publish(snapshot)
    }

    private func render(_ stage: Stage, seconds: Double) {
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: 256 * stage.outputs)
        defer { samples.deallocate() }
        let channels = (0..<stage.outputs).map { samples + 256 * $0 }
        for _ in 0..<Int((seconds * rate / 256).rounded(.up)) {
            channels.withUnsafeBufferPointer { base in
                guard let first = base.baseAddress else { return }
                stage.core.render(frameCount: 256, channels: first, channelCount: stage.outputs)
            }
        }
    }

    /// The looks of `seconds`, one every 100 ms.
    private func looks(_ stage: Stage, seconds: Double) -> [Bool] {
        (0..<Int((seconds * 10).rounded())).map { _ in
            render(stage, seconds: 0.1)
            return stage.sounds
        }
    }

    func testNothingSoundsBeforeTheFirstNoteNorWhileAnEmptySongPlays() throws {
        var stage = stage()
        XCTAssertFalse(stage.sounds)
        publish(try song().0, to: &stage)
        stage.core.play()
        XCTAssertFalse(looks(stage, seconds: 1).contains(true))
    }

    func testALatchedArpeggioSoundsWithEveryKeyUp() throws {
        var (project, tracks) = try song()
        var arpeggio = Arpeggio(rate: .sixteenth, latch: true)
        try Command.setArpeggio(tracks[0], arpeggio).apply(to: &project)
        var stage = stage()
        publish(project, to: &stage)
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.1)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        XCTAssertFalse(looks(stage, seconds: 4).contains(false), "the latch goes on playing")
        arpeggio.isOn = false
        try Command.setArpeggio(tracks[0], arpeggio).apply(to: &project)
        publish(project, to: &stage)
        render(stage, seconds: 5)
        XCTAssertFalse(stage.sounds, "switched off, it has rung out")
    }

    func testThePedalHoldsTheSoundWithEveryKeyUp() throws {
        let (project, tracks) = try song()
        var stage = stage()
        publish(project, to: &stage)
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0xB0, 64, 127)
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.1)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        XCTAssertFalse(looks(stage, seconds: 4).contains(false), "the pedal holds the note")
        stage.core.playLive(slot: slot, status: 0xB0, 64, 0)
        render(stage, seconds: 5)
        XCTAssertFalse(stage.sounds, "the pedal is up and the note has rung out")
    }

    func testAOneShotSampleSoundsToItsEndWithTheKeyUp() throws {
        var (project, tracks) = try song()
        let tone: [Float] = (0..<144_000).map { Float(sin(2 * Double.pi * 220 * Double($0) / 48_000)) * 0.5 }
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: tone.count, sampleRate: rate)
        try Command.setInstrumentDevice(tracks[0], .sampler).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.setInstrumentSample(tracks[0], media.id).apply(to: &project)
        try Command.setInstrumentParameter(tracks[0], key: SynthParameter.samplerMode.key.rawValue, value: 1).apply(to: &project)
        var stage = stage()
        publish(project, to: &stage, samples: [media.id: try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: rate, rootPitch: 60))])
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0x90, 60, 127)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        XCTAssertFalse(looks(stage, seconds: 3).contains(false), "three seconds of sample, whatever the key does")
        render(stage, seconds: 4)
        XCTAssertFalse(stage.sounds)
    }

    func testAKeyStillDownAfterStopIsSilence() throws {
        let (project, tracks) = try song(notes: [Note(pitch: 64, start: 0, length: 960)])
        var stage = stage()
        publish(project, to: &stage)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.play()
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.5)
        XCTAssertTrue(stage.sounds)
        stage.core.stop()
        render(stage, seconds: 5)
        XCTAssertFalse(stage.sounds, "Stop let go of every note, and nobody lifts the key")
    }

    func testATrackOnOutputsOfItsOwnSoundsPastTheMaster() throws {
        var (project, tracks) = try song(tracks: 2, notes: [Note(pitch: 60, start: 0, length: 960)])
        try Command.setOutput(tracks[0], channel: 2).apply(to: &project)
        var stage = stage()
        stage.outputs = 4
        publish(project, to: &stage)
        stage.core.play()
        render(stage, seconds: 0.2)
        XCTAssertEqual(stage.core.meters.level(stage.core.masterMeter), .silent)
        XCTAssertTrue(stage.sounds, "outputs 3/4 are heard as well")
    }

    func testAnAudioTrackOnOutputsOfItsOwnSoundsPastTheMaster() throws {
        var project = Project(tempo: 120)
        let track = TrackID()
        let tone: [Float] = (0..<48_000).map { Float(sin(2 * Double.pi * 220 * Double($0) / 48_000)) * 0.5 }
        let media = MediaFile(name: "Tone", path: "Media/tone.wav", frameCount: tone.count, sampleRate: rate)
        try Command.addTrack(id: track, name: "Vocal", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(media).apply(to: &project)
        try Command.placeAudio(track: track, id: RegionID(), media: media.id, start: 0).apply(to: &project)
        try Command.setOutput(track, channel: 2).apply(to: &project)
        var stage = stage()
        stage.outputs = 4
        publish(project, to: &stage, samples: [media.id: try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: rate))])
        stage.core.play()
        render(stage, seconds: 0.2)
        XCTAssertEqual(stage.core.meters.level(stage.core.masterMeter), .silent)
        XCTAssertTrue(stage.sounds, "outputs 3/4 are heard as well")
    }

    func testAReturnOnOutputsOfItsOwnSoundsPastTheMaster() throws {
        var (project, tracks) = try song()
        let echo = TrackID()
        try Command.addTrack(id: echo, name: "Echo", kind: .returnTrack, index: nil).apply(to: &project)
        try Command.setSend(track: tracks[0], to: echo, db: 0).apply(to: &project)
        try Command.setOutput(echo, channel: 2).apply(to: &project)
        var stage = stage()
        stage.outputs = 4
        publish(project, to: &stage, effects: [echo: [EchoInsert(sampleRate: rate)]])
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.1)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        render(stage, seconds: 5)
        let dry = try XCTUnwrap(stage.readings[tracks[0]])
        XCTAssertFalse(stage.core.meters.sounds([dry, stage.core.masterMeter]), "the track itself has rung out")
        XCTAssertTrue(stage.sounds, "its echo on outputs 3/4 has not")
    }

    func testAnEchoOnTheMasterSoundsWhenEveryTrackIsSilent() throws {
        let (project, tracks) = try song()
        var stage = stage()
        publish(project, to: &stage, masterEffects: [EchoInsert(sampleRate: rate)])
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.1)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        render(stage, seconds: 5)
        XCTAssertFalse(stage.core.meters.sounds(stage.readings.values), "the track itself has rung out")
        XCTAssertTrue(stage.sounds)
    }

    func testTheReadingATrackLeavesBehindDoesNotCount() throws {
        var (project, tracks) = try song(tracks: 2, notes: [Note(pitch: 60, start: 0, length: 960)])
        var stage = stage()
        publish(project, to: &stage)
        stage.core.play()
        render(stage, seconds: 0.2)
        let left = try XCTUnwrap(stage.readings[tracks[0]])
        stage.core.pause()
        try Command.removeTrack(tracks[0]).apply(to: &project)
        publish(project, to: &stage)
        render(stage, seconds: 5)
        XCTAssertGreaterThan(stage.core.meters.level(left).left, MeterBank.soundLevel, "nobody writes this reading any more")
        XCTAssertFalse(stage.sounds)
    }

    func testAShortSoundIsStillThereAtTheNextLook() throws {
        let (project, tracks) = try song()
        var stage = stage()
        publish(project, to: &stage)
        render(stage, seconds: 0.1)
        let slot = try XCTUnwrap(stage.assigner.slots[tracks[0]])
        stage.core.playLive(slot: slot, status: 0x90, 60, 100)
        render(stage, seconds: 0.02)
        stage.core.playLive(slot: slot, status: 0x80, 60, 0)
        stage.core.playLive(slot: slot, status: 0xB0, 120, 0)
        render(stage, seconds: 0.25)
        XCTAssertTrue(stage.sounds, "over for a quarter of a second, and still seen")
    }

    func testAReadingSoundsFromMinusSixtyDecibelsOnEitherSide() {
        let bank = MeterBank(count: 3)
        XCTAssertFalse(bank.sounds([0, 1, 2]))
        bank.record(1, left: 0, right: -0.001, fall: 1)
        XCTAssertTrue(bank.sounds([0, 1, 2]))
        XCTAssertFalse(bank.sounds([0, 2]), "only the readings asked for")
        bank.record(2, left: 0.001, right: 0, fall: 1)
        XCTAssertTrue(bank.sounds([2]))
        bank.record(0, left: 0.00099, right: 0.00099, fall: 1)
        XCTAssertFalse(bank.sounds([0]))
        XCTAssertFalse(bank.sounds([9, -1]), "an unknown reading is silent")
        XCTAssertFalse(bank.sounds([]))
    }
}
