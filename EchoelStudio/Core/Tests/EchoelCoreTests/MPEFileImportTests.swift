import Foundation
import XCTest
@testable import EchoelCore

/// A file that announces an MPE zone holds one performance: each finger on a channel of its own.
final class MPEFileImportTests: XCTestCase {
    private func vlq(_ value: UInt32) -> [UInt8] { MIDIFile.variableLength(value) }
    private func join(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    private func chunk(_ tag: String, _ body: [UInt8]) -> [UInt8] {
        let n = UInt32(body.count)
        return Array(tag.utf8) + [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + body
    }

    private func file(_ tracks: [[UInt8]]) -> Data {
        var bytes = chunk("MThd", [0, tracks.count == 1 ? 0 : 1, 0, UInt8(tracks.count), 0x03, 0xC0])
        for track in tracks { bytes += chunk("MTrk", join(track, [0, 0xFF, 0x2F, 0])) }
        return Data(bytes)
    }

    /// Registered parameter `number` on `channel` (0…15), all at the current tick.
    private func parameter(_ number: UInt8, _ value: UInt8, on channel: UInt8) -> [UInt8] {
        let status = 0xB0 | channel
        return [0, status, 101, 0, 0, status, 100, number, 0, status, 6, value, 0, status, 101, 127, 0, status, 100, 127]
    }

    private func zone(_ members: UInt8, on manager: UInt8 = 0) -> [UInt8] { parameter(6, members, on: manager) }

    private func bends(_ note: Note) -> [String] {
        (note.pitchBends ?? []).map { "\($0.offset):\(String(format: "%.3f", $0.semitones(own: 2)))" }
    }

    // MARK: Channel 10

    func testChannelTenInsideAnAnnouncedZoneIsAMelodyNote() throws {
        // Three fingers on channels 2, 10 and 11 of a full lower zone.
        let track = join(zone(15), [0, 0x91, 60, 90, 0, 0x99, 64, 91, 0, 0x9A, 67, 92],
                         vlq(960), [0x81, 60, 0, 0, 0x89, 64, 0, 0, 0x8A, 67, 0])
        let content = try MIDIFileImport.read(file([track]))
        XCTAssertEqual(content.tracks.count, 1)
        XCTAssertEqual(content.tracks.first?.isDrums, false)
        XCTAssertEqual(content.tracks.first?.notes.map(\.pitch), [60, 64, 67])
        XCTAssertNil(content.notice)

        var song = Project()
        for command in try MIDIFileImport.commands(for: content, fileName: "Take", in: song) { try command.apply(to: &song) }
        XCTAssertEqual(song.tracks.map(\.instrument.device), [.synth])
    }

    func testChannelTenOutsideTheZoneStaysTheDrumKit() throws {
        // Five members are channels 2 … 6; channel 10 is General MIDI percussion beside them.
        let track = join(zone(5), [0, 0x91, 60, 90, 0, 0x99, 36, 110], vlq(960), [0x81, 60, 0, 0, 0x89, 36, 0])
        let content = try MIDIFileImport.read(file([track]))
        XCTAssertEqual(content.tracks.map(\.isDrums), [false, true])
        XCTAssertEqual(content.tracks.map { $0.notes.map(\.pitch) }, [[60], [36]])
        // A zone that is closed again before the first note is none.
        let closed = join(zone(15), zone(0), [0, 0x99, 36, 110], vlq(960), [0x89, 36, 0])
        let played = try MIDIFileImport.read(file([closed])).tracks.filter { !$0.notes.isEmpty }
        XCTAssertEqual(played.map(\.isDrums), [true])
    }

    // MARK: One finger, one bend

    func testEachNoteKeepsItsOwnBendInSemitones() throws {
        // At ±48, 8192 + 8192 / 48 ≈ 8363 is one semitone up: 171 / 8192 × 48 = 1.002.
        let track = join(zone(15), parameter(0, 48, on: 1),
                         [0, 0xE1, 0, 64, 0, 0x91, 60, 90, 0, 0xE2, 0, 64, 0, 0x92, 60, 80],
                         vlq(192), [0xE1, 0x2B, 0x41], vlq(192), [0xE2, 0x55, 0x3E],
                         vlq(192), [0x81, 60, 0], vlq(192), [0x82, 60, 0])
        let content = try MIDIFileImport.read(file([track]))
        let notes = try XCTUnwrap(content.tracks.first).notes
        XCTAssertEqual(content.tracks.count, 1)
        XCTAssertEqual(notes.map(\.pitch), [60, 60], "two fingers on one key are two notes")
        XCTAssertEqual(notes.map(\.length).sorted(), [576, 768])
        XCTAssertEqual(notes.first { $0.velocity == 90 }.map(bends), ["192:1.002"])
        XCTAssertEqual(notes.first { $0.velocity == 80 }.map(bends), ["384:-1.002"])
        XCTAssertEqual(content.tracks.first?.controls, [])
    }

    func testANoteStartsWithTheBendItsChannelAlreadyHas() throws {
        // The finger lands beside the key, leaves, and the channel is given to the next note.
        let track = join(zone(1), [0, 0xE1, 0, 72, 0, 0x91, 60, 90], vlq(480), [0x81, 60, 0],
                         [0, 0xE1, 0, 64, 0, 0x91, 62, 90], vlq(480), [0x81, 62, 0])
        let notes = try XCTUnwrap(MIDIFileImport.read(file([track])).tracks.first).notes
        XCTAssertEqual(notes.map(bends), [["0:6.000"], []])
    }

    func testAStatedRangeCountsForEveryMemberAndAPartOfASemitoneIsKept() throws {
        let fine: [UInt8] = [0, 0xB1, 101, 0, 0, 0xB1, 100, 0, 0, 0xB1, 6, 12, 0, 0xB1, 38, 50]
        for (range, expected) in [(parameter(0, 24, on: 1), "0:12.000"), (fine, "0:6.250"), (parameter(0, 96, on: 1), "0:48.000")] {
            let track = join(zone(2), range, [0, 0xE2, 0, 96, 0, 0x92, 60, 90], vlq(480), [0x82, 60, 0])
            let content = try MIDIFileImport.read(file([track]))
            XCTAssertEqual(content.tracks.first?.notes.first.map(bends), [expected])
        }
    }

    func testTheManagerChannelBendsAndPedalsTheWholeClip() throws {
        let track = join(zone(15), parameter(0, 1, on: 0), [0, 0x91, 60, 90, 0, 0xB0, 64, 127, 0, 0xE0, 0, 96],
                         vlq(480), [0x81, 60, 0, 0, 0xB0, 64, 0, 0, 0xE0, 0, 64])
        let content = try MIDIFileImport.read(file([track]))
        let controls = try XCTUnwrap(content.tracks.first).controls
        // Half of one semitone is a quarter of the clip's two.
        XCTAssertEqual(controls.map(\.kind), [.controller(number: 64), .pitchBend, .controller(number: 64), .pitchBend])
        XCTAssertEqual(controls.map(\.value), [127, 10_240, 0, 8_192])
        XCTAssertNil(content.tracks.first?.notes.first?.pitchBends)
    }

    func testWhatAClipCannotHoldPerNoteIsSaid() throws {
        for (expression, says) in [([0, 0xD1, 90], "The pressure of single notes is"), ([0, 0xB1, 74, 20], "The slide of single notes is"),
                                   ([0, 0xA1, 60, 90], "The pressure of single notes is"), ([0, 0xB1, 64, 127], "The pedal of single notes is"),
                                   ([0, 0xD1, 90, 0, 0xB1, 74, 20, 0, 0xB1, 64, 127], "The pressure, slide and pedal of single notes are")] as [([UInt8], String)] {
            let track = join(zone(15), [0, 0x91, 60, 90], expression, vlq(480), [0x81, 60, 0])
            let content = try MIDIFileImport.read(file([track]))
            XCTAssertEqual(content.tracks.first?.controls, [], "one finger's slide must not move every note")
            XCTAssertEqual(content.notice, "Imported as MPE with the pitch bends of its notes. \(says) not in the clip.")
        }
    }

    func testAZoneBendWiderThanAClipReachesIsSaid() throws {
        for (range, high, said) in [(12, 80, true), (12, 70, false), (2, 127, false), (12, 48, true)] as [(UInt8, UInt8, Bool)] {
            let track = join(zone(15), parameter(0, range, on: 0), [0, 0x91, 60, 90, 0, 0xE0, 0, high], vlq(480), [0x81, 60, 0])
            XCTAssertEqual(try MIDIFileImport.read(file([track])).notice != nil, said, "\(range), \(high)")
        }
        let top = join(zone(15), [0, 0x91, 60, 90, 0, 0xE0, 127, 127], vlq(480), [0x81, 60, 0])
        XCTAssertNil(try MIDIFileImport.read(file([top])).notice)
    }

    // MARK: Files with several chunks

    func testAPerformanceSplitIntoOneChunkPerChannelIsOneTrack() throws {
        let content = try MIDIFileImport.read(file([
            zone(15),
            join([0, 0x91, 60, 90], vlq(480), [0x81, 60, 0]),
            join(vlq(480), [0x99, 62, 90], vlq(480), [0x89, 62, 0])
        ]))
        XCTAssertEqual(content.tracks.map { $0.notes.map(\.pitch) }, [[60, 62]])
        XCTAssertEqual(content.tracks.map(\.isDrums), [false])
    }

    func testAnMPETrackBesideOrdinaryTracksLeavesThemAlone() throws {
        let content = try MIDIFileImport.read(file([
            join(zone(15), [0, 0x99, 60, 90], vlq(480), [0x89, 60, 0]),
            join([0, 0x99, 36, 110], vlq(480), [0x89, 36, 0]),
            join([0, 0xE1, 0, 96, 0, 0x91, 50, 90], vlq(480), [0x81, 50, 0])
        ]))
        XCTAssertEqual(content.tracks.map(\.isDrums), [false, true, false])
        XCTAssertEqual(content.tracks.last?.controls.map(\.value), [12_288])
        XCTAssertNil(content.tracks.last?.notes.first?.pitchBends)
    }

    func testTwoZonesAreTwoTracks() throws {
        let track = join(zone(7), zone(7, on: 15), [0, 0x91, 60, 90, 0, 0x9E, 72, 90, 0, 0x98, 74, 90],
                         vlq(480), [0x81, 60, 0, 0, 0x8E, 72, 0, 0, 0x88, 74, 0])
        let content = try MIDIFileImport.read(file([track]))
        XCTAssertEqual(content.tracks.map { $0.notes.map(\.pitch) }, [[60], [72, 74]])
        XCTAssertEqual(content.tracks.map(\.name), ["Lower Zone", "Upper Zone"])
        // The later announcement wins: a full lower zone leaves no upper one.
        let full = join(zone(7, on: 15), zone(15), [0, 0x91, 60, 90, 0, 0x9E, 72, 90], vlq(480), [0x81, 60, 0, 0, 0x8E, 72, 0])
        XCTAssertEqual(try MIDIFileImport.read(file([full])).tracks.count, 1)
    }

    // MARK: The song that comes out

    func testAnImportedPerformanceKeepsItsBendsThroughSavingAndOlderBuildsRefuseIt() throws {
        let track = join(zone(15), [0, 0x91, 60, 90], vlq(240), [0xE1, 0, 96], vlq(240), [0x81, 60, 0])
        let content = try MIDIFileImport.read(file([track]))
        var song = Project()
        XCTAssertEqual(song.formatVersion, 5)
        for command in try MIDIFileImport.commands(for: content, fileName: "Take", in: song) { try command.apply(to: &song) }
        XCTAssertEqual(song.formatVersion, 9)
        let data = try ProjectCodec.encode(song)
        XCTAssertEqual(try ProjectCodec.decode(data), song)
        XCTAssertEqual(song.tracks.first?.clips.first?.notes.first.map(bends), ["240:24.000"])
        // A song that claims an older format while it holds such a curve is refused.
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\" : 9", with: "\"formatVersion\" : 8")
        XCTAssertThrowsError(try ProjectCodec.decode(Data(text.utf8)))
        // The curve hidden behind a shortened clip still needs the reader that knows it.
        song.tracks[0].clips[0].notes[0].start = 1_920
        song.tracks[0].clips[0].setPlaybackLength(960)
        XCTAssertEqual(song.tracks[0].clips[0].notes, [])
        XCTAssertEqual(song.formatVersion, 9)
    }

    func testChannelTenIsLeftWhenAnImportedDrumTrackBecomesASynth() throws {
        let content = try MIDIFileImport.read(file([[0, 0x99, 36, 110, 96, 0x89, 36, 0]]))
        var song = Project()
        for command in try MIDIFileImport.commands(for: content, fileName: "Beat", in: song) { try command.apply(to: &song) }
        XCTAssertEqual(try MIDIFileImport.read(MIDIFile.data(for: song)).tracks.map(\.channel), [9])
        let track = try XCTUnwrap(song.tracks.first).id
        try Command.setInstrumentDevice(track, .synth).apply(to: &song)
        XCTAssertEqual(try MIDIFileImport.read(MIDIFile.data(for: song)).tracks.map(\.channel), [0])
        try Command.setInstrumentDevice(track, .sampler).apply(to: &song)
        XCTAssertEqual(try MIDIFileImport.read(MIDIFile.data(for: song)).tracks.map(\.channel), [9])
    }
}
