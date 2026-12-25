import EchoelCore
import EchoelDSP
import Foundation
@testable import EchoelEngine
import XCTest

/// Exercise the live ring and the internal instrument, including ordering inside a block.
/// Render an unmodulated sine with a deliberately non-standard tuning.
final class LiveSynthDisconnectTests: XCTestCase {
    private let rate = 48_000.0
    private let tuning = 437.25

    private func makeEngine(controls: [ControlChange] = [], at sampleRate: Double = 48_000) throws -> EngineCore {
        var song = Project(tempo: 120)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Live", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "Test", length: 15_360).apply(to: &song)
        if !controls.isEmpty { try Command.setControls(clip, controls).apply(to: &song) }
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        try XCTUnwrap(Command.setParameter(.concertPitch, to: tuning)).apply(to: &song)
        let parameters: [(SynthParameter, Double)] = [
            (.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0), (.release, 0.01)
        ]
        for (parameter, value) in parameters {
            try Command.setInstrumentParameter(track, key: parameter.key.rawValue, value: value).apply(to: &song)
        }
        let engine = EngineCore(sampleRate: sampleRate)
        engine.setClickEnabled(false)
        var slots = SlotAssigner(capacity: engine.slotCapacity)
        slots.update(for: song)
        engine.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: slots.slots,
                                      sampleRate: sampleRate, generation: 1))
        _ = render(engine, frames: 256)
        return engine
    }

    private func render(_ engine: EngineCore, frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                for offset in stride(from: 0, to: frames, by: 256) {
                    engine.render(frameCount: min(256, frames - offset), left: lp + offset, right: rp + offset)
                }
            }
        }
        XCTAssertTrue(left.allSatisfy { $0.isFinite })
        return left
    }

    /// Interpolated positive zero crossings, matching the engine's custom-tuning test.
    /// Ignore the first quarter second for the envelope, filter and wheel glide to settle.
    private func frequency(_ engine: EngineCore) throws -> Double {
        _ = render(engine, frames: 12_000)
        let signal = render(engine, frames: 24_000)
        var rising: [Double] = []
        for i in 1..<signal.count where signal[i - 1] <= 0 && signal[i] > 0 {
            rising.append(Double(i - 1) - Double(signal[i - 1]) / Double(signal[i] - signal[i - 1]))
        }
        XCTAssertGreaterThan(rising.count, 100)
        let duration = try XCTUnwrap(rising.last) - XCTUnwrap(rising.first)
        return Double(rising.count - 1) * engine.sampleRate / duration
    }

    private func assertSilent(_ engine: EngineCore, file: StaticString = #filePath, line: UInt = #line) {
        let signal = render(engine, frames: 48_000)
        XCTAssertTrue(signal.suffix(4_096).allSatisfy { abs($0) < 0.0001 }, file: file, line: line)
    }

    func testDisconnectedSynthLiftsPedalAndRestoresSongTuningBeforeNextStrike() throws {
        let engine = try makeEngine()
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 5)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        engine.playLive(slot: 0, status: 0xE0, 0, 0, source: 5)
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 5)
        engine.resetVideoPadSource(source: 5)
        let sustained = try frequency(engine)
        XCTAssertEqual(sustained, tuning * 0.890898718, accuracy: 0.1, "Pedal holds and wheel bends down two semitones")
        engine.disconnectLiveSource(source: 5)
        engine.disconnectLiveSource(source: 5)
        assertSilent(engine)
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 6)
        XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 6)
        assertSilent(engine)
    }

    func testNoteOutMirrorsOnlyEffectiveControllerResets() throws {
        let engine = try makeEngine()
        engine.setNoteOut(slot: 0)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 6)
        engine.playLive(slot: 0, status: 0xE0, 0, 32, source: 5)
        engine.playLive(slot: 0, status: 0xB0, 1, 90, source: 6)
        _ = render(engine, frames: 256)
        while engine.noteOut.pop() != nil {}
        engine.playLive(slot: 0, status: 0xB0, 64, 0, source: 5)
        engine.disconnectLiveSource(source: 5)
        _ = render(engine, frames: 256)
        XCTAssertEqual(engine.noteOut.pop()?.bytes, [0xE0, 0, 64])
        XCTAssertNil(engine.noteOut.pop())
        engine.disconnectLiveSource(source: 6)
        engine.disconnectLiveSource(source: 6)
        _ = render(engine, frames: 256)
        XCTAssertEqual(engine.noteOut.pop()?.bytes, [0xB0, 64, 0])
        XCTAssertEqual(engine.noteOut.pop()?.bytes, [0xB0, 1, 0])
        XCTAssertNil(engine.noteOut.pop())
    }

    func testSurvivingKeyAndNewerWheelRemainAudible() throws {
        let engine = try makeEngine()
        engine.playLive(slot: 0, status: 0xE0, 0, 32, source: 5)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 6)
        engine.playLive(slot: 0, status: 0xE0, 0, 0, source: 6)
        _ = render(engine, frames: 1_024)
        engine.disconnectLiveSource(source: 5)
        XCTAssertEqual(try frequency(engine), tuning * 0.890898718, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 6)
        assertSilent(engine)
    }

    func testBothPedalsMustBeReleasedEvenWhenLatestPortDisconnectsFirst() throws {
        let engine = try makeEngine()
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 6)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 6)
        engine.playLive(slot: 0, status: 0xB0, 64, 80, source: 5)
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 6)
        engine.disconnectLiveSource(source: 5)
        engine.playLive(slot: 0, status: 0xB0, 64, 0, source: 7)
        XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0xB0, 64, 0, source: 6)
        assertSilent(engine)
    }

    /// Hann-windowed correlation separates a pedal tail from the other sounding voices.
    private func amplitude(_ signal: [Float], at hz: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        let phase = 2 * Double.pi * hz / rate
        let window = 2 * Double.pi / Double(signal.count)
        for (index, sample) in signal.enumerated() {
            let time = Double(index)
            let weighted = Double(sample) * (1 - cos(window * time))
            real += weighted * cos(phase * time)
            imaginary += weighted * sin(phase * time)
        }
        return 2 * hypot(real, imaginary) / Double(signal.count)
    }

    func testDisconnectReleasesOnlyTheLostPortsKeysAndPedalTails() throws {
        let engine = try makeEngine()
        for source: UInt8 in [5, 6] {
            engine.playLive(slot: 0, status: 0xB0, 64, 127, source: source)
        }
        engine.playLive(slot: 0, status: 0x90, 45, 100, source: 5)
        engine.playLive(slot: 0, status: 0x90, 57, 100, source: 5)
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 6)
        engine.playLive(slot: 0, status: 0x90, 81, 100, source: 6)
        _ = render(engine, frames: 1_024)
        engine.playLive(slot: 0, status: 0x80, 57, 0, source: 5)
        engine.playLive(slot: 0, status: 0x90, 81, 0, source: 6)
        _ = render(engine, frames: 12_000)
        let before = render(engine, frames: 24_000)
        for hz in [tuning / 4, tuning / 2, tuning, tuning * 2] {
            XCTAssertGreaterThan(amplitude(before, at: hz), 0.005)
        }

        // MIDIInput sends the last physical key-up before the disconnect in the same block.
        engine.playLive(slot: 0, status: 0x80, 45, 0, source: 5)
        engine.disconnectLiveSource(source: 5)
        _ = render(engine, frames: 12_000)
        let after = render(engine, frames: 24_000)
        XCTAssertLessThan(amplitude(after, at: tuning / 4), 0.001)
        XCTAssertLessThan(amplitude(after, at: tuning / 2), 0.001)
        XCTAssertGreaterThan(amplitude(after, at: tuning), 0.005)
        XCTAssertGreaterThan(amplitude(after, at: tuning * 2), 0.005)
        engine.playLive(slot: 0, status: 0xB0, 64, 0, source: 6)
        XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 6)
        assertSilent(engine)
    }

    func testStolenVoiceForgetsThePreviousPedalOwner() {
        var synth = PolySynth(voiceCount: 1)
        var samples = [Float](repeating: 0, count: 48_000)
        synth.sustain(true)
        synth.noteOn(pitch: 60, velocity: 100)
        synth.noteOff(pitch: 60, source: 5)
        synth.noteOn(pitch: 64, velocity: 100)
        samples.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        synth.noteOff(pitch: 64, source: 6)
        synth.releasePedalledSource(5)
        samples.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        XCTAssertEqual(synth.activeVoiceCount, 1)
        synth.releasePedalledSource(6)
        samples.withUnsafeMutableBufferPointer { synth.render(into: $0) }
        XCTAssertEqual(synth.activeVoiceCount, 0)
    }

    func testLaterSequencedControlsSurvivePortLoss() throws {
        let engine = try makeEngine(controls: [
            ControlChange(kind: .pitchBend, start: 60, value: 0),
            ControlChange(kind: .controller(number: 64), start: 80, value: 127)
        ])
        engine.play()
        _ = render(engine, frames: 256)
        engine.playLive(slot: 0, status: 0xE0, 0, 32, source: 5)
        engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 5)
        _ = render(engine, frames: 4_096)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 5)
        engine.disconnectLiveSource(source: 5)
        XCTAssertEqual(try frequency(engine), tuning * 0.890898718, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0xB0, 121, 0, source: 6)
        assertSilent(engine)
    }

    func testControllerResetAndSlotReuseForgetReleasedSources() {
        let state = SoundingNotes(slots: 2)
        for controller: UInt8 in [121, 123] {
            state.synthControl(0, number: 64, value: 127, source: 3)
            state.synthControl(0, number: 1, value: 127, source: 3)
            state.synthBend(0, source: 3)
            state.synthControl(0, number: controller, value: 0, source: 2)
            let reset = state.disconnectSynth(0, source: 3)
            XCTAssertFalse(reset.pedal || reset.wheel || reset.modulation)
        }
        state.synthControl(0, number: 1, value: 90, source: 3)
        state.synthControl(0, number: 120, value: 0, source: 2)
        XCTAssertTrue(state.disconnectSynth(0, source: 3).modulation, "CC120 silences voices only")
        state.synthBend(0, source: 3)
        state.synthBend(1, source: 3)
        state.swept(0)
        XCTAssertFalse(state.disconnectSynth(0, source: 3).wheel)
        XCTAssertTrue(state.disconnectSynth(1, source: 3).wheel)
    }

    func testCollidingEndpointTagsKeepSeparateKeysAndOriginalIDs() throws {
        var slots: [UInt8] = []
        for i in 0..<7 {
            let identifier = (UInt(1) << 40) | UInt(7 * i + 2)
            let tag = try XCTUnwrap(LiveKeys.PortTag(identifier: identifier, occupied: slots))
            let received = LiveKeys.PortTag(encoded: tag.encoded)
            XCTAssertEqual(received.identifier, identifier)
            XCTAssertNotEqual(received.source, LiveKeys.defaultSource)
            XCTAssertFalse(slots.contains(received.source))
            slots.append(received.source)
        }
        let lost = slots.removeFirst()
        let survivor = try XCTUnwrap(slots.first)
        var keys = LiveKeys()
        _ = keys.press(source: lost, channel: 0, key: 69, velocity: 127, slot: 0)
        _ = keys.press(source: survivor, channel: 0, key: 69, velocity: 100, slot: 0)
        let released = try XCTUnwrap(keys.releaseNext(source: lost))
        XCTAssertTrue(released.isEmpty)
        XCTAssertEqual(keys.release(source: survivor, channel: 0, key: 69).count, 1)
        let anonymous = (UInt(1) << 41) | UInt(UInt32.max)
        let replacement = try XCTUnwrap(LiveKeys.PortTag(identifier: anonymous, occupied: slots))
        XCTAssertEqual(replacement.identifier, anonymous)
        XCTAssertEqual(replacement.source, lost)
    }

    func testEighthPortCannotOwnTheScreenOrAnyHeldKeyAndRetriesOnlyInTheFreeSlot() throws {
        let flag = UInt(1) << 40
        var slots: [UInt8] = []
        var keys = LiveKeys()
        _ = keys.press(channel: 0, key: 69, velocity: 100, slot: 0)
        for index in 0..<7 {
            let id = flag | UInt(7 * index + 2)
            let port = try XCTUnwrap(LiveKeys.PortTag(identifier: id, occupied: slots))
            slots.append(port.source)
            _ = keys.press(source: port.source, channel: 0, key: 69, velocity: 99, slot: 0)
        }
        XCTAssertEqual(Set(slots), Set<UInt8>(1...7))
        let next = flag | 51
        XCTAssertNil(LiveKeys.PortTag(identifier: next, occupied: slots))
        XCTAssertNil(LiveKeys.PortTag(identifier: (UInt(1) << 41) | UInt(UInt32.max), occupied: slots))
        let freed = slots.removeFirst()
        XCTAssertTrue(try XCTUnwrap(keys.releaseNext(source: freed)).isEmpty)
        let replacement = try XCTUnwrap(LiveKeys.PortTag(identifier: next, occupied: slots))
        XCTAssertEqual(replacement.source, freed)
        XCTAssertEqual(replacement.identifier, next)
        XCTAssertNil(keys.releaseNext(source: replacement.source))
        for source in slots {
            XCTAssertNotNil(keys.held(source: source, channel: 0, key: 69))
            XCTAssertTrue(try XCTUnwrap(keys.releaseNext(source: source)).isEmpty)
        }
        XCTAssertEqual(keys.release(channel: 0, key: 69).count, 1)
    }

    func testCapacityWarningAndConnectionFailuresCoexistWithUnsavedWork() throws {
        let warning = try XCTUnwrap(LiveKeys.PortTag.warning(waiting: 2, failed: 1))
        XCTAssertTrue(warning.contains("2 inputs waiting"))
        XCTAssertTrue(warning.contains("1 MIDI input failed"))
        let strip = StatusStrip(saveError: "Unsaved", audioError: warning)
        let spoken = try XCTUnwrap(StatusStrip.announcement(from: StatusStrip(), to: strip))
        XCTAssertEqual(spoken.priority, .urgent)
        XCTAssertTrue(spoken.text.contains("Unsaved"))
        XCTAssertTrue(spoken.text.contains(warning))
        XCTAssertNil(StatusStrip.announcement(from: strip, to: strip))
        XCTAssertNil(LiveKeys.PortTag.warning(waiting: 0, failed: 0))
        XCTAssertNotNil(LiveKeys.PortTag.warning(waiting: 0, failed: 2))
        XCTAssertNotNil(LiveKeys.PortTag.warning(waiting: 1, failed: 0))
    }

    func testFullControllerBurstStillReleasesOnlyTheDisconnectedKeyboard() throws {
        for sampleRate in [44_100.0, 48_000.0] {
            let engine = try makeEngine(at: sampleRate)
            engine.playLive(slot: 0, status: 0x90, 69, 100, source: 7)
            engine.playLive(slot: 0, status: 0x95, 60, 100, source: 5)
            engine.playLive(slot: 0, status: 0x95, 61, 100, source: 5)
            engine.playLive(slot: 0, status: 0xB5, 64, 127, source: 5)
            _ = render(engine, frames: 1_024)

            for _ in 0..<1_024 { engine.playLive(slot: 0, status: 0xE5, 0, 0, source: 5) }
            // Both encodings of note-off must still fit before the port reset.
            engine.playLive(slot: 0, status: 0x95, 60, 0, source: 5)
            engine.playLive(slot: 0, status: 0x85, 61, 64, source: 5)
            engine.disconnectLiveSource(source: 5)

            // Losing the reset leaves the pedal and wheel engaged. A global panic
            // instead loses the sustained A on the surviving keyboard.
            XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
            engine.playLive(slot: 0, status: 0x80, 69, 0, source: 7)
            assertSilent(engine)
        }
    }

    func testAllExternalDisconnectsStillFitAfterFullKeyboardReleaseBurst() throws {
        let engine = try makeEngine()
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 0)
        _ = render(engine, frames: 1_024)
        for _ in 0..<1_024 { engine.playLive(slot: 0, status: 0xE0, 0, 0, source: 7) }
        // LiveKeys suppresses key-up for a pitch still held by another source.
        // Repeat a non-shared key-up to exercise the exact 128-message boundary.
        for pitch in 0..<128 where pitch != 69 {
            engine.playLive(slot: 0, status: 0x80, UInt8(pitch), 0, source: 7)
        }
        engine.playLive(slot: 0, status: 0x80, 61, 0, source: 7)
        for source in 1...7 { engine.disconnectLiveSource(source: UInt8(source)) }
        XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
        engine.playLive(slot: 0, status: 0x80, 69, 0, source: 0)
        assertSilent(engine)
    }

    func testLostKeyUpBeyondTheReleaseReserveStillStopsAllVoices() throws {
        let engine = try makeEngine()
        engine.playLive(slot: 0, status: 0x90, 69, 100, source: 7)
        engine.playLive(slot: 0, status: 0x90, 60, 100, source: 5)
        _ = render(engine, frames: 1_024)
        for _ in 0..<1_024 { engine.playLive(slot: 0, status: 0xE0, 0, 0, source: 5) }
        for _ in 0..<128 { engine.playLive(slot: 0, status: 0x80, 61, 0, source: 5) }
        engine.playLive(slot: 0, status: 0x80, 60, 0, source: 5)
        engine.disconnectLiveSource(source: 5)
        assertSilent(engine)
    }

    func testFullMonitorTablePreservesAnotherPedalAndBendAtBothRates() throws {
        let occupied = Array<UInt8>(1...7)
        let id = (UInt(1) << 40) | 51
        XCTAssertNil(LiveKeys.PortTag(identifier: id, occupied: occupied))
        for sampleRate in [44_100.0, 48_000.0] {
            let engine = try makeEngine(at: sampleRate)
            engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 5)
            engine.playLive(slot: 0, status: 0xE0, 0, 32, source: 5)
            engine.playLive(slot: 0, status: 0x90, 69, 100, source: 7)
            engine.playLive(slot: 0, status: 0xB0, 64, 127, source: 7)
            engine.playLive(slot: 0, status: 0xE0, 0, 0, source: 7)
            _ = render(engine, frames: 1_024)
            engine.playLive(slot: 0, status: 0x80, 69, 0, source: 7)
            engine.disconnectLiveSource(source: 5)
            let replacement = try XCTUnwrap(LiveKeys.PortTag(identifier: id, occupied: occupied.filter { $0 != 5 }))
            XCTAssertEqual(replacement.source, 5)
            engine.disconnectLiveSource(source: replacement.source)
            XCTAssertEqual(try frequency(engine), tuning * 0.890898718, accuracy: 0.1)
            engine.disconnectLiveSource(source: 7)
            assertSilent(engine)
            engine.playLive(slot: 0, status: 0x90, 69, 100, source: replacement.source)
            XCTAssertEqual(try frequency(engine), tuning, accuracy: 0.1)
            engine.playLive(slot: 0, status: 0x80, 69, 0, source: replacement.source)
            assertSilent(engine)
        }
    }
}
