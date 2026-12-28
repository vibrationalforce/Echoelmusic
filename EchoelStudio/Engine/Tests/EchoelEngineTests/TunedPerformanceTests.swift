import EchoelCore
import Foundation
import XCTest
@testable import EchoelEngine

final class TunedPerformanceTests: XCTestCase {
    func testMemberBendPrecedesTheNoteAndTwoKeysSharingAWirePitchReleaseSeparately() {
        var zone = MPEZone(members: 2, memberBendRange: 2)
        // A quarter semitone at ±2 is exactly 1024 bend units from centre.
        let a = zone.noteOn(pitch: 60, velocity: 96, tunedPitch: 64.25)
        let b = zone.noteOn(pitch: 61, velocity: 91, tunedPitch: 63.75)
        XCTAssertEqual(a.first?.bytes, [0xE1, 0, 72])
        XCTAssertEqual(a.last?.bytes, [0x91, 64, 96])
        XCTAssertEqual(b.first?.bytes, [0xE2, 0, 56])
        XCTAssertEqual(b.last?.bytes, [0x92, 64, 91])
        XCTAssertEqual(zone.bend(pitch: 60, semitones: 0.25).first?.bytes, [0xE1, 0, 80])
        XCTAssertEqual(zone.bend(pitch: 60, semitones: 0).first, a.first)
        XCTAssertEqual(zone.bend(pitch: 61, semitones: 0).first, b.first)
        XCTAssertEqual(zone.noteOff(pitch: 60).map(\.bytes), [[0x81, 64, 0]])
        XCTAssertEqual(zone.noteOn(pitch: 61, velocity: 0).map(\.bytes), [[0x82, 64, 0]])
        XCTAssertEqual(zone.soundingCount, 0)
        for invalid: Float in [.nan, .infinity, -3, 130] {
            XCTAssertTrue(zone.noteOn(pitch: 68, velocity: 99, tunedPitch: invalid).isEmpty)
        }
        let ordinary = zone.noteOn(pitch: 62, velocity: 92)
        XCTAssertEqual(ordinary.first?.bytes, [0xE1, 0, 64])
        XCTAssertEqual(ordinary.last?.bytes, [0x91, 62, 92])
    }

    func testAdaptiveAnchorFollowsLiveAndSequencedKeysAcrossBothMasks() {
        let held = SoundingNotes(slots: 2)
        held.remember(65.25, for: 64, slot: 0)
        held.sequencedOn(0, 64)
        held.remember(62.5, for: 63, slot: 0)
        held.liveDown(0, 63)
        XCTAssertEqual(held.anchor(0, excluding: 127), 62.5)
        XCTAssertEqual(held.anchor(0, excluding: 63), 65.25)
        XCTAssertNil(held.anchor(1, excluding: 63))
        held.liveUp(0, 63)
        XCTAssertNil(held.anchor(0, excluding: 64))
        XCTAssertEqual(held.anchor(0, excluding: 0), 65.25)
        held.sequencedOff(0, 64)
        XCTAssertNil(held.anchor(0, excluding: 0))
        held.remember(96.5, for: 127, slot: 0)
        held.liveDown(0, 127)
        XCTAssertEqual(held.anchor(0, excluding: 64), 96.5)
        held.swept(0)
        XCTAssertNil(held.anchor(0, excluding: 64))
    }

    private let rate = 48_000.0
    private let q = MusicalTime.ticksPerQuarter

    private func session(_ tuning: PerformanceTuning?, notes: [Note] = [],
                         device: InstrumentDevice = .synth) throws -> EngineCore {
        var song = Project(tempo: 120)
        let id = TrackID(), clip = ClipID()
        try Command.addTrack(id: id, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.setInstrumentDevice(id, device).apply(to: &song)
        try Command.setConcertPitch(hertz: 432).apply(to: &song)
        if device == .synth {
            for (row, value) in [(SynthParameter.waveform, 0.0), (.cutoff, 18_000), (.filterAmount, 0)] {
                try Command.setInstrumentParameter(id, key: row.key.rawValue, value: value).apply(to: &song)
            }
        }
        if !notes.isEmpty {
            try Command.createClip(track: id, id: clip, name: "Line", length: 4 * q).apply(to: &song)
            try Command.addNotes(clip, notes).apply(to: &song)
            try Command.placeClip(track: id, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
            try Command.setTempoChange(at: q, bpm: 60).apply(to: &song)
        }
        let engine = EngineCore(sampleRate: rate)
        engine.setClickEnabled(false)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: [id: 0],
                                      sampleRate: rate, generation: 1, performanceTuning: tuning))
        engine.setNoteOut(slot: 0)
        _ = render(engine, 256)
        return engine
    }

    private func render(_ engine: EngineCore, _ frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = left
        engine.render(frameCount: frames, left: &left, right: &right)
        XCTAssertTrue(left.allSatisfy(\.isFinite))
        return left
    }

    private func notes(_ engine: EngineCore) -> [TimedMIDIMessage] {
        var heard = [TimedMIDIMessage]()
        while let event = engine.noteOut.pop() {
            if event.status == 0x90 || event.status == 0x80 { heard.append(event) }
        }
        return heard
    }

    /// Read the actual oscillator after attack so forwarding metadata alone cannot pass.
    private func frequency(_ audio: [Float]) throws -> Double {
        var rising = [Double]()
        for i in (audio.count / 2)..<audio.count where audio[i - 1] <= 0 && audio[i] > 0 {
            rising.append(Double(i - 1) - Double(audio[i - 1]) / Double(audio[i] - audio[i - 1]))
        }
        let duration = try XCTUnwrap(rising.last) - XCTUnwrap(rising.first)
        return Double(rising.count - 1) * rate / duration
    }

    func testLiveTuningReplacesTheSongPitchOnlyWhenEnabled() throws {
        let plain = try session(nil)
        plain.playLive(slot: 0, status: 0x90, 69, 100)
        XCTAssertEqual(try frequency(render(plain, 24_000)), 432, accuracy: 0.2)
        let original = try XCTUnwrap(notes(plain).first)
        XCTAssertNil(original.tunedPitch)
        let tuning = try PerformanceTuning(TuningRequest(tuning: "edo24", concertPitch: 440))
        let live = try session(tuning)
        // 25 degrees above A4 is 12.5 semitones, even though the physical key is 94.
        live.playLive(slot: 0, status: 0x90, 94, 100)
        XCTAssertEqual(try frequency(render(live, 24_000)), 440 * exp2(25.0 / 24), accuracy: 0.2)
        let event = try XCTUnwrap(notes(live).first)
        XCTAssertEqual(event.bytes, [0x90, 94, 100])
        XCTAssertEqual(event.tunedPitch, 81.5)
        live.playLive(slot: 0, status: 0x80, 94, 0)
        _ = render(live, 64)
        XCTAssertEqual(notes(live).first?.bytes, [0x80, 94, 0])
    }

    func testSequencedDegreesPreserveTheTempoChangeAndReleaseTimes() throws {
        let tuning = try PerformanceTuning(TuningRequest(tuning: "edo24", concertPitch: 440))
        let engine = try session(tuning, notes: [Note(pitch: 70, start: q / 2, length: q / 4),
                                                  Note(pitch: 72, start: q + q / 2, length: q / 4)])
        engine.play()
        _ = render(engine, 60_256)
        let heard = notes(engine)
        XCTAssertEqual(heard.map(\.frame), [12_000, 18_000, 48_000, 60_000])
        XCTAssertEqual(heard.map(\.status), [0x90, 0x80, 0x90, 0x80])
        XCTAssertEqual(heard.map(\.data1), [70, 70, 72, 72])
        XCTAssertEqual(heard.map(\.tunedPitch), [69.5, nil, 70.5, nil])
    }

    func testAdaptiveThirdUsesTheHeldKeyAndResetsWhenReleased() throws {
        let tuning = try PerformanceTuning(TuningRequest(tuning: "edo12", concertPitch: 440, adaptive: true))
        let engine = try session(tuning)
        engine.playLive(slot: 0, status: 0x90, 60, 100)
        engine.playLive(slot: 0, status: 0x90, 64, 100)
        _ = render(engine, 256)
        let third = try XCTUnwrap(notes(engine).last?.tunedPitch)
        XCTAssertEqual(Double(third), 60 + 12 * log2(5.0 / 4), accuracy: 0.00001)
        engine.playLive(slot: 0, status: 0x80, 60, 0)
        engine.playLive(slot: 0, status: 0x80, 64, 0)
        engine.playLive(slot: 0, status: 0x90, 64, 100)
        _ = render(engine, 256)
        XCTAssertEqual(notes(engine).last?.tunedPitch, 64)
    }

    func testKeyboardGapMutesMelodyButTheSameKeyStillTriggersDrums() throws {
        let file = try TuningFile(scl: "Steps\n1\n2/1", kbm: "2\n0\n127\n69\n69\n440\n1\n0\nx")
        let tuning = try PerformanceTuning(importing: file)
        let synth = try session(tuning)
        synth.playLive(slot: 0, status: 0x90, 36, 100)
        XCTAssertTrue(render(synth, 1_024).allSatisfy { abs($0) < 1e-6 })
        XCTAssertTrue(notes(synth).isEmpty)
        let drums = try session(tuning, device: .drums)
        drums.playLive(slot: 0, status: 0x90, 36, 100)
        XCTAssertTrue(render(drums, 1_024).contains { abs($0) > 1e-4 })
        let kick = try XCTUnwrap(notes(drums).first)
        XCTAssertEqual(kick.bytes, [0x90, 36, 100])
        XCTAssertNil(kick.tunedPitch)
    }
}
