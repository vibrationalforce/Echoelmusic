import Foundation
import XCTest
@testable import EchoelCore

final class MIDIFileTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    /// A track of the file read back: absolute ticks and each event's bytes after its delta.
    private struct ReadTrack {
        var events: [(tick: Int, bytes: [UInt8])] = []
        var notes: [String] {
            events.compactMap { event in
                guard let status = event.bytes.first, status & 0xF0 == 0x90 || status & 0xF0 == 0x80 else { return nil }
                let channel = Int(status & 0x0F) + 1
                let on = status & 0xF0 == 0x90
                return "\(event.tick) \(on ? "on" : "off") ch\(channel) \(event.bytes[1])" + (on ? " v\(event.bytes[2])" : "")
            }
        }
        func meta(_ type: UInt8) -> [(tick: Int, payload: [UInt8])] {
            events.compactMap { $0.bytes.count >= 2 && $0.bytes[0] == 0xFF && $0.bytes[1] == type
                ? ($0.tick, Array($0.bytes.dropFirst(3))) : nil }
        }
    }

    private func read(_ data: Data) throws -> (format: Int, division: Int, tracks: [ReadTrack]) {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) << 8 | Int(bytes[i + 1]) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        XCTAssertEqual(String(decoding: bytes[0..<4], as: UTF8.self), "MThd")
        XCTAssertEqual(u32(4), 6)
        var tracks: [ReadTrack] = []
        var at = 14
        while at < bytes.count {
            XCTAssertEqual(String(decoding: bytes[at..<at + 4], as: UTF8.self), "MTrk")
            let end = at + 8 + u32(at + 4)
            var i = at + 8, tick = 0
            var track = ReadTrack()
            func vlq() -> Int {
                var value = 0
                while true {
                    let b = bytes[i]; i += 1
                    value = value << 7 | Int(b & 0x7F)
                    if b & 0x80 == 0 { return value }
                }
            }
            while i < end {
                tick += vlq()
                let start = i
                if bytes[i] == 0xFF {
                    i += 2
                    let length = vlq()
                    i += length
                } else {
                    i += 3
                }
                track.events.append((tick, Array(bytes[start..<i])))
            }
            XCTAssertEqual(i, end, "events fill the chunk exactly")
            tracks.append(track)
            at = end
        }
        XCTAssertEqual(tracks.count, u16(10))
        return (u16(8), u16(12), tracks)
    }

    private func song() throws -> Project {
        var project = Project(tempo: 120)
        project.name = "Night"
        let keys = TrackID(), drums = TrackID(), keyClip = ClipID(), drumClip = ClipID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: TrackID(), name: "Vox", kind: .audio, index: nil).apply(to: &project)
        try Command.addTrack(id: drums, name: "Drums", kind: .instrument, index: nil).apply(to: &project)
        project.tracks[2].instrument.device = .drums
        try Command.createClip(track: keys, id: keyClip, name: "C", length: bar).apply(to: &project)
        try Command.addNotes(keyClip, [Note(pitch: 60, velocity: 90, start: 480, length: 240)]).apply(to: &project)
        try Command.placeClip(track: keys, id: PlacementID(), clip: keyClip, start: bar).apply(to: &project)
        try Command.createClip(track: drums, id: drumClip, name: "D", length: bar).apply(to: &project)
        try Command.addNotes(drumClip, [Note(pitch: 36, velocity: 100, start: 0, length: 120)]).apply(to: &project)
        try Command.placeClip(track: drums, id: PlacementID(), clip: drumClip, start: 0).apply(to: &project)
        project.tempoChanges = [TempoChange(tick: 2 * bar, bpm: 90)]
        return project
    }

    func testTheFileIsFormatOneAtTheDocumentResolution() throws {
        let file = try read(MIDIFile.data(for: try song()))
        XCTAssertEqual(file.format, 1)
        XCTAssertEqual(file.division, 960)
        XCTAssertEqual(file.tracks.count, 3, "conductor plus the two instrument tracks; the audio track has no notes")
    }

    func testTheConductorCarriesNameMeterAndEveryTempo() throws {
        let conductor = try read(MIDIFile.data(for: try song())).tracks[0]
        XCTAssertEqual(conductor.meta(0x03).first?.payload, Array("Night".utf8))
        XCTAssertEqual(conductor.meta(0x58).first?.payload, [4, 2, 24, 8])
        let tempos = conductor.meta(0x51).map { ($0.tick, Int($0.payload[0]) << 16 | Int($0.payload[1]) << 8 | Int($0.payload[2])) }
        XCTAssertEqual(tempos.map(\.0), [0, Int(2 * bar)])
        XCTAssertEqual(tempos.map(\.1), [500_000, 666_667])
    }

    func testTheSongsMarkersAreMarkerEventsInTheConductor() throws {
        var project = try song()
        try Command.addMarker(at: 4 * bar, name: "Chorus").apply(to: &project)
        try Command.addMarker(at: 0, name: "Intro").apply(to: &project)
        let conductor = try read(MIDIFile.data(for: project)).tracks[0]
        let markers = conductor.meta(0x06)
        XCTAssertEqual(markers.map(\.tick), [0, Int(4 * bar)])
        XCTAssertEqual(markers.map { String(decoding: $0.payload, as: UTF8.self) }, ["Intro", "Chorus"])
        XCTAssertTrue(try read(MIDIFile.data(for: try song())).tracks[0].meta(0x06).isEmpty, "no markers, no events")
    }

    /// A ramp is written as a tempo step on every sixteenth; each sixteenth then lasts as long in
    /// the file as in the song, so the file's clock meets the song's on every step.
    func testARampIsWrittenAsStepsThatKeepTheSongsTime() throws {
        var project = Project(tempo: 100)
        project.tempoChanges = [TempoChange(tick: 2 * bar, bpm: 160, curve: .linear), TempoChange(tick: 3 * bar, bpm: 80)]
        let conductor = try read(MIDIFile.data(for: project)).tracks[0]
        let tempos = conductor.meta(0x51).map { ($0.tick, Int($0.payload[0]) << 16 | Int($0.payload[1]) << 8 | Int($0.payload[2])) }
        XCTAssertEqual(tempos.map(\.0), Array(stride(from: 0, to: Int(2 * bar), by: 240)) + [Int(2 * bar), Int(3 * bar)])
        XCTAssertEqual(tempos.last?.1, 750_000)
        XCTAssertEqual(tempos[tempos.count - 2].1, 375_000, "the ramp arrives at 160")
        // Walk the file's clock and compare it with the song's on every step.
        let map = project.tempoMap
        var seconds = 0.0
        for (index, step) in tempos.enumerated() where index + 1 < tempos.count {
            seconds += Double(tempos[index + 1].0 - step.0) * Double(step.1) / 1e6 / 960
            XCTAssertEqual(seconds, map.seconds(at: Tick(tempos[index + 1].0)), accuracy: 1e-5)
        }
        let rising = tempos.dropLast(2).map(\.1)
        XCTAssertEqual(rising, rising.sorted(by: >), "an accelerando: every step shorter per quarter than the one before")
    }

    func testNotesLandWhereTheArrangementPlaysThem() throws {
        let tracks = try read(MIDIFile.data(for: try song())).tracks
        XCTAssertEqual(tracks[1].meta(0x03).first?.payload, Array("Keys".utf8))
        XCTAssertEqual(tracks[1].notes, ["\(bar + 480) on ch1 60 v90", "\(bar + 720) off ch1 60"])
        XCTAssertEqual(tracks[2].notes, ["0 on ch10 36 v100", "120 off ch10 36"], "drums play on the General MIDI drum channel")
    }

    func testBendsAndControllersAreWrittenOnTheTracksChannel() throws {
        var project = try song()
        let clip = project.tracks[0].clips[0].id
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 480, value: 0x2001),
                                       ControlChange(kind: .controller(number: 1), start: 240, value: 77)]).apply(to: &project)
        let keys = try read(MIDIFile.data(for: project)).tracks[1]
        let controls = keys.events.filter { [0xB0, 0xE0].contains($0.bytes[0] & 0xF0) }
        XCTAssertEqual(controls.map(\.tick), [bar + 240, bar + 480, 2 * bar].map { Int($0) })
        XCTAssertEqual(controls.map(\.bytes), [[0xB0, 1, 77], [0xE0, 0x01, 0x40], [0xE0, 0x00, 0x40]],
                       "14-bit bend, low seven bits first; the wheel returns to centre where the clip ends")
    }

    func testEveryTrackEndsWithEndOfTrack() throws {
        for track in try read(MIDIFile.data(for: try song())).tracks {
            XCTAssertEqual(track.events.last?.bytes, [0xFF, 0x2F, 0x00])
        }
    }

    func testMelodicTracksTakeEveryChannelButTheDrumOne() throws {
        var project = Project()
        for i in 0..<16 {
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: "T\(i)", kind: .instrument, index: nil).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: "C", length: bar).apply(to: &project)
            try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 120)]).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        let channels = try read(MIDIFile.data(for: project)).tracks.dropFirst().map { track -> Int in
            Int((track.events.first { $0.bytes.first.map { $0 & 0xF0 == 0x90 } ?? false }?.bytes[0] ?? 0) & 0x0F) + 1
        }
        XCTAssertEqual(channels, [1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 1],
                       "channel 10 is the drums'; the sixteenth melodic track wraps to channel 1")
    }

    func testVariableLengthQuantitiesMatchTheStandard() {
        XCTAssertEqual(MIDIFile.variableLength(0), [0x00])
        XCTAssertEqual(MIDIFile.variableLength(0x7F), [0x7F])
        XCTAssertEqual(MIDIFile.variableLength(0x80), [0x81, 0x00])
        XCTAssertEqual(MIDIFile.variableLength(0x2000), [0xC0, 0x00])
        XCTAssertEqual(MIDIFile.variableLength(0x0FFF_FFFF), [0xFF, 0xFF, 0xFF, 0x7F])
        XCTAssertEqual(MIDIFile.variableLength(.max), [0xFF, 0xFF, 0xFF, 0x7F], "clamped to the 28 bits the format holds")
    }
}

extension MIDIFileTests {
    func testSharingASessionClipKeepsItsChannelControllersAndTheWholeLoop() throws {
        let clip = Clip(name: "Kick phrase", length: 3840, notes: [Note(pitch: 36, velocity: 113, start: 96, length: 240)],
                        controls: [ControlChange(kind: .controller(number: 11), start: 96, value: 84)])
        var track = Track(name: "Kit", kind: .instrument, clips: [clip])
        track.instrument.device = .drums
        let project = Project(tempo: 150, tracks: [track], markers: [Marker(tick: 24, name: "Private marker")])
        let file = try read(XCTUnwrap(MIDIFile.data(forClip: clip.id, in: project)))
        XCTAssertEqual(file.format, 0)
        XCTAssertEqual(file.division, 960)
        let result = try XCTUnwrap(file.tracks.first)
        XCTAssertEqual(result.notes, ["96 on ch10 36 v113", "336 off ch10 36"])
        XCTAssertTrue(result.events.contains { $0.tick == 96 && $0.bytes == [0xb9, 11, 84] })
        XCTAssertEqual(result.meta(0x03).first?.payload, Array("Kick phrase".utf8))
        XCTAssertTrue(result.meta(0x06).isEmpty)
        XCTAssertEqual(result.meta(0x2f).first?.tick, 3840)
        XCTAssertNil(MIDIFile.data(forClip: ClipID(), in: project))
        XCTAssertNil(MIDIFile.data(forClip: clip.id, in: Project(tracks: [Track(name: "Audio", kind: .audio, clips: [clip])])))
    }

    func testASharedNativeClipUsesTheSameAssignedChannelAsTheFullArrangement() throws {
        let clip = Clip(name: "Keys", length: 960, notes: [Note(pitch: 60, start: 0, length: 90)])
        let source = Track(name: "Keys", kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        let song = Project(tracks: [Track(name: "Bass", kind: .instrument), source])
        let clipNotes = try read(XCTUnwrap(MIDIFile.data(forClip: clip.id, in: song))).tracks[0].notes
        XCTAssertEqual(clipNotes, try read(MIDIFile.data(for: song)).tracks[2].notes)
        XCTAssertEqual(clipNotes, ["0 on ch2 60 v100", "90 off ch2 60"])
    }

    func testSharedClipFollowsItsFirstPlacementAcrossMeterChangesAndTempoRamps() throws {
        let clip = Clip(name: "Horns", length: 3000, notes: [Note(pitch: 64, start: 128, length: 120)])
        let other = Clip(name: "Other", length: 960, notes: [Note(pitch: 20, start: 0, length: 960)])
        var track = Track(name: "Orchestra", kind: .instrument, clips: [clip, other],
                          placements: [Placement(clip: clip.id, start: 9000), Placement(clip: clip.id, start: 3000),
                                       Placement(clip: other.id, start: 3000)])
        track.midiFileChannel = 5
        let project = Project(tempo: 120, tempoChanges: [TempoChange(tick: 7680, bpm: 180, curve: .linear)],
                              tracks: [track], timeSignatureChanges: [TimeSignatureChange(tick: 3840, signature: TimeSignature(3, 4))])
        let parsed = try read(XCTUnwrap(MIDIFile.data(forClip: clip.id, in: project))).tracks[0]
        XCTAssertEqual(parsed.notes, ["128 on ch6 64 v100", "248 off ch6 64"])
        XCTAssertEqual(parsed.meta(0x58).map(\.tick), [0, 840])
        XCTAssertEqual(parsed.meta(0x58).last?.payload, [3, 2, 24, 8])
        let tempos = parsed.meta(0x51)
        var duration = 0.0
        for (i, event) in tempos.enumerated() {
            let b = event.payload, micros = Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2])
            let end = i + 1 < tempos.count ? tempos[i + 1].tick : 3000
            duration += Double(end - event.tick) * Double(micros) / 960_000_000
        }
        XCTAssertEqual(duration, project.tempoMap.seconds(at: 6000) - project.tempoMap.seconds(at: 3000), accuracy: 0.000004)
        XCTAssertEqual(parsed.meta(0x2f).first?.tick, 3000)
    }
}
