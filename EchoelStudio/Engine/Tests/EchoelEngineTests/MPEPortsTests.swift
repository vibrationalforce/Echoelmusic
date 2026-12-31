import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// A keyboard that announces an MPE zone plays one finger per channel. Each finger moves its own note.
final class MPEPortsTests: XCTestCase {
    private func announce(_ ports: inout MPEPorts, source: UInt8 = 1, manager: UInt8 = 0, members: UInt8) {
        for (number, value) in [(101, 0), (100, 6), (6, members), (101, 127), (100, 127)] as [(UInt8, UInt8)] {
            XCTAssertEqual(ports.receive(source: source, status: 0xB0 | manager, number, value), .parameter)
        }
    }

    private func semitones(_ reading: MPEPorts.Reading) -> Float? {
        if case .finger(let change) = reading, case .bend(let semitones) = change.voice { return semitones }
        return nil
    }

    func testWithoutAnAnnouncementEveryMessageStaysOrdinary() {
        var ports = MPEPorts()
        for channel: UInt8 in 0..<16 {
            XCTAssertEqual(ports.owner(source: 1, channel: channel), 0)
            for (status, number, value) in [(0xE0, 0, 96), (0xD0, 100, 0), (0xB0, 74, 20), (0xB0, 121, 0),
                                            (0xB0, 6, 12), (0xB0, 38, 1), (0x90, 60, 90), (0xA0, 60, 9)] as [(UInt8, UInt8, UInt8)] {
                XCTAssertEqual(ports.receive(source: 1, status: status | channel, number, value), .ordinary)
            }
        }
    }

    func testEachMemberChannelIsAFingerOfItsOwnAndChannelTenIsOne() {
        var ports = MPEPorts()
        announce(&ports, members: 15)
        XCTAssertEqual(ports.owner(source: 1, channel: 0), 0, "the manager moves the whole instrument")
        let owners = (1...15).map { ports.owner(source: 1, channel: UInt8($0)) }
        XCTAssertEqual(Set(owners).count, 15)
        XCTAssertTrue(owners.allSatisfy { $0 != 0 && $0 != 2 })
        XCTAssertEqual(ports.owner(source: 2, channel: 1), 0, "another keyboard announced nothing")
        XCTAssertEqual(ports.receive(source: 1, status: 0xE0, 0, 96), .ordinary)
        // Channel 10 is a finger: half the wheel at ±48 is two octaves.
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE9, 0, 96)), 24)
        // 8363 is one semitone up at ±48.
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE9, 0x2B, 0x41)) ?? 0, 1.002, accuracy: 0.001)
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE1, 0, 0)), -48)
    }

    func testABendRangeCountsForTheWholeZoneAndANewZoneStartsOver() {
        var ports = MPEPorts()
        announce(&ports, members: 5)
        func range(_ semitones: UInt8, _ cents: UInt8, on channel: UInt8) {
            for (number, value) in [(101, 0), (100, 0), (6, semitones), (38, cents), (101, 127), (100, 127)] as [(UInt8, UInt8)] {
                _ = ports.receive(source: 1, status: 0xB0 | channel, number, value)
            }
        }
        range(24, 0, on: 1)
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE3, 0, 96)), 12)
        range(12, 50, on: 4)
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE1, 0, 96)) ?? 0, 6.25, accuracy: 0.0001)
        range(7, 0, on: 0)
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE1, 0, 96)) ?? 0, 6.25, accuracy: 0.0001,
                       "the manager's own range is not the fingers'")
        announce(&ports, members: 5)
        XCTAssertEqual(semitones(ports.receive(source: 1, status: 0xE1, 0, 96)), 24)
        XCTAssertEqual(ports.receive(source: 1, status: 0xE6, 0, 96), .ordinary, "channel 7 is outside five members")
        announce(&ports, members: 0)
        XCTAssertEqual(ports.receive(source: 1, status: 0xE1, 0, 96), .ordinary)
    }

    func testANoteStartsWhereItsFingerAlreadyIsAndADisconnectForgetsIt() {
        var ports = MPEPorts()
        announce(&ports, manager: 15, members: 3)
        func onset(_ channel: UInt8) -> [EngineCore.NoteExpression] {
            var found: [EngineCore.NoteExpression] = []
            ports.onset(source: 1, channel: channel) { found.append($0.voice) }
            return found
        }
        XCTAssertEqual(onset(13), [])
        _ = ports.receive(source: 1, status: 0xED, 0, 72)
        _ = ports.receive(source: 1, status: 0xDD, 127, 0)
        _ = ports.receive(source: 1, status: 0xBD, 74, 0)
        XCTAssertEqual(onset(13), [.bend(semitones: 6), .pressure(.max), .brightness(0)])
        XCTAssertEqual(onset(14), [], "the next finger is untouched")
        XCTAssertEqual(ports.receive(source: 1, status: 0xBD, 121, 0),
                       .finger(.init(voice: .reset, take: .bend(0x8000_0000))))
        XCTAssertEqual(onset(13), [])
        _ = ports.receive(source: 1, status: 0xED, 0, 72)
        ports.disconnect(1)
        XCTAssertEqual(onset(13), [])
        XCTAssertEqual(ports.owner(source: 1, channel: 13), 0)
    }

    /// Two fingers on the built-in synth: the second one bends, the first stays in tune, and the
    /// first can leave without the second.
    func testABendOnOneChannelLeavesTheOtherFingerInTune() {
        var ports = MPEPorts()
        announce(&ports, members: 15)
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.05)
        var synth = PolySynth(patch: patch, sampleRate: 48_000)
        func frequency(alone pitch: UInt8) -> Float {
            var copy = synth
            for other: UInt8 in [57, 69] where other != pitch { copy.noteOff(pitch: other) }
            var samples = [Float](repeating: 0, count: 48_000)
            samples.withUnsafeMutableBufferPointer { copy.render(into: $0) }
            let late = samples[24_000...]
            return 2 * Float(zip(late, late.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count)
        }
        synth.noteOn(pitch: 57, velocity: 100, owner: ports.owner(source: 1, channel: 1))
        synth.noteOn(pitch: 69, velocity: 100, owner: ports.owner(source: 1, channel: 9))
        if case .finger(let change) = ports.receive(source: 1, status: 0xE9, 0, 80) { // 12 semitones up
            for pitch: UInt8 in [57, 69] {
                synth.applyNoteExpression(change.voice, pitch: pitch, owner: ports.owner(source: 1, channel: 9))
            }
        } else {
            XCTFail("a member's wheel is a finger")
        }
        XCTAssertEqual(frequency(alone: 57), 220, accuracy: 4)
        XCTAssertEqual(frequency(alone: 69), 880, accuracy: 4)
    }

    /// What the finger did is in the take, in semitones, note by note.
    func testATakeKeepsEachFingersBendAndRelease() throws {
        var ports = MPEPorts()
        announce(&ports, members: 15)
        func note(_ frame: Int64, _ channel: UInt8, _ pitch: UInt8, on: Bool) -> LoopRecording.Event {
            .init(moment: .init(sample: frame, played: frame), status: (on ? 0x90 : 0x80) | channel, data1: pitch, data2: on ? 90 : 0,
                  owner: on ? ports.owner(source: 1, channel: channel) : 0, source: 1)
        }
        func bend(_ frame: Int64, _ channel: UInt8, _ pitch: UInt8, _ high: UInt8) throws -> LoopRecording.Event {
            guard case .finger(let change) = ports.receive(source: 1, status: 0xE0 | channel, 0, high) else {
                throw CocoaError(.coderInvalidValue)
            }
            return .init(moment: .init(sample: frame, played: frame), status: 0, data1: pitch, data2: 0,
                         owner: ports.owner(source: 1, channel: channel), noteControl: change.take, source: 1)
        }
        let events = try [note(0, 1, 60, on: true), note(0, 9, 64, on: true), bend(6_000, 9, 64, 68), bend(12_000, 1, 60, 62),
                          note(12_000, 9, 64, on: false), note(24_000, 1, 60, on: false)]
        let time = TimeConversion(bpm: 120, sampleRate: 48_000)
        let pass = try XCTUnwrap(LoopRecording.midiPasses(events, from: .init(sample: 0, played: 0),
                                                          to: .init(sample: 48_000, played: 48_000), wraps: [], loop: nil,
                                                          latency: 0, time: time, meter: Project(tempo: 120).meterMap,
                                                          builtInSynth: true).first)
        XCTAssertEqual(pass.notes.map(\.pitch), [60, 64])
        XCTAssertEqual(pass.notes.map(\.length), [960, 480])
        XCTAssertEqual(pass.notes.map { $0.pitchBends?.map(\.offset) }, [[480], [240]])
        XCTAssertEqual(pass.notes.map { $0.pitchBends?.map { $0.semitones(own: 2) } }, [[-1.5], [3]])
        XCTAssertEqual(pass.controls, [], "a finger's bend is not the clip's wheel")
    }
}
