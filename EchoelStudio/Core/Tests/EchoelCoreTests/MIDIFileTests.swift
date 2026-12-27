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

    /// A note bent on its own has no message in a file with one channel per track. The file is written without the bend,
    /// and the musician is told how many notes that concerns: those the arrangement plays bent, no others.
    func testBendsOfSingleNotesAreNamedBecauseTheFileCannotHoldThem() throws {
        var project = Project(tempo: 120)
        let track = TrackID(), clip = ClipID(), waiting = ClipID()
        let bend = [Note.PitchBend(offset: 0, value: 0x9000_0000)], rest = [Note.PitchBend(offset: 0, value: 0x8000_0000)]
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Bent", length: bar).apply(to: &project)
        try Command.createClip(track: track, id: waiting, name: "Unplaced", length: bar).apply(to: &project)
        try Command.addNotes(waiting, [Note(pitch: 60, start: 0, length: 480, pitchBends: bend)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 480),
                                    Note(pitch: 62, start: 480, length: 480, pitchBends: rest)]).apply(to: &project)
        try Command.setControls(clip, [ControlChange(kind: .pitchBend, start: 0, value: 12_000)]).apply(to: &project)
        XCTAssertNil(MIDIFile.leftOut(of: project), "the wheel bends the whole channel and is in the file")
        try Command.addNotes(clip, [Note(pitch: 64, start: 960, length: 480, pitchBends: bend)]).apply(to: &project)
        XCTAssertEqual(MIDIFile.leftOut(of: project)?.contains("one note"), true)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: bar).apply(to: &project)
        XCTAssertEqual(MIDIFile.leftOut(of: project)?.contains("2 notes"), true, "played twice, missing twice")
    }

    /// A track's arpeggiator turns a held chord into single steps, in the song and in the audio export alike. The file
    /// promises "the same notes the engine plays", so it holds those steps, not the held chord. In 7/8 the steps count
    /// in the song's own bars, and a pattern over several octaves and a latched one are written as they sound.
    func testTheFileHoldsTheStepsATracksArpeggiatorPlays() throws {
        let quarter = MusicalTime.ticksPerQuarter
        let patterns = [Arpeggio(rate: .sixteenth, order: .up, gate: 0.5),
                        Arpeggio(rate: .eighth, order: .down, gate: 1, latch: true),
                        Arpeggio(rate: .sixteenth, order: .up, octaves: 3, gate: 0.25)]
        for (number, arpeggio) in patterns.enumerated() {
            for signature in [TimeSignature.common, TimeSignature(7, 8)] {
                var project = Project(tempo: 120, timeSignature: signature)
                let track = TrackID(), clip = ClipID()
                try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
                try Command.createClip(track: track, id: clip, name: "Chord", length: bar).apply(to: &project)
                try Command.addNotes(clip, [60, 64, 67].map { Note(pitch: $0, start: 0, length: quarter) }).apply(to: &project)
                try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
                try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 2 * bar).apply(to: &project)
                try Command.setArpeggio(track, arpeggio).apply(to: &project)
                let played = try XCTUnwrap(PlaybackPlan(compiling: project).tracks.first).events.compactMap { event -> String? in
                    switch event.kind {
                    case .noteOn(let velocity): "\(event.tick) on \(event.pitch) \(velocity)"
                    case .noteOff: "\(event.tick) off \(event.pitch)"
                    default: nil
                    }
                }
                let written = try read(MIDIFile.data(for: project)).tracks[1].events.compactMap { event -> String? in
                    switch event.bytes[0] & 0xF0 {
                    case 0x90: "\(event.tick) on \(event.bytes[1]) \(event.bytes[2])"
                    case 0x80: "\(event.tick) off \(event.bytes[1])"
                    default: nil
                    }
                }
                XCTAssertEqual(written, played, "pattern \(number) in \(signature)")
                if number == 0, signature == .common {
                    XCTAssertEqual(played.filter { $0.contains("on") }.prefix(4), ["0 on 60 100", "240 on 64 100", "480 on 67 100", "720 on 60 100"])
                }
                // One clip on its own keeps the chord: read back onto its track it is not played twice through the arpeggiator.
                let alone = try read(XCTUnwrap(MIDIFile.data(forClip: clip, in: project))).tracks[0].events
                XCTAssertEqual(alone.filter { $0.bytes[0] & 0xF0 == 0x90 }.map { $0.bytes[1] }, [60, 64, 67])
            }
        }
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

/// A track is as long as what the arrangement plays on it. The silence behind its last note is in the
/// file, in the song an import makes of it, and in the file that song writes.
extension MIDIFileTests {
    private func phrase(_ length: Tick, pitch: Int = 60, controls: [ControlChange] = []) -> Clip {
        Clip(name: "Phrase", length: length, notes: [Note(pitch: pitch, start: 120, length: 240)], controls: controls)
    }

    /// A track with every clip of `placed` at its tick, and `waiting` in the session only.
    private func track(_ name: String, _ placed: [(clip: Clip, start: Tick)], waiting: [Clip] = []) -> Track {
        Track(name: name, kind: .instrument, clips: waiting + placed.map(\.clip),
              placements: placed.map { Placement(clip: $0.clip.id, start: $0.start) })
    }

    /// The tick of each track's one End of Track, the tempo track's first.
    private func ends(_ data: Data) throws -> [Int] {
        try read(data).tracks.map { track in
            XCTAssertEqual(track.meta(0x2F).count, 1)
            XCTAssertEqual(track.events.last?.bytes, [0xFF, 0x2F, 0x00])
            return track.events.last?.tick ?? -1
        }
    }

    /// What an empty song becomes when it reads the file, saved and opened again.
    private func reopened(_ data: Data) throws -> Project {
        var song = Project(tempo: 120)
        for command in try MIDIFileImport.commands(for: MIDIFileImport.read(data), fileName: "Copy", in: song) {
            try command.apply(to: &song)
        }
        return try ProjectCodec.decode(ProjectCodec.encode(song))
    }

    func testAPlacedClipKeepsItsSilentTailThroughImportReopeningAndASecondExport() throws {
        for length: Tick in [1_440, 15_360] {
            for start: Tick in [0, 960, 2 * bar] {
                let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", [(phrase(length), start)])]))
                let file = try read(data)
                XCTAssertEqual(file.format, 1)
                XCTAssertEqual(file.tracks[1].notes, ["\(start + 120) on ch1 60 v100", "\(start + 360) off ch1 60"])
                XCTAssertEqual(try ends(data), [0, Int(start + length)], "to the tick, and the tempo track as it was")
                XCTAssertEqual(try MIDIFileImport.read(data).tracks.map(\.paddedEnd), [start + length])
                let copy = try reopened(data)
                let clip = try XCTUnwrap(copy.tracks.first?.clips.first)
                XCTAssertEqual(clip.length, start + length)
                XCTAssertEqual(clip.notes.map(\.start), [start + 120])
                XCTAssertEqual(clip.notes.map(\.length), [240])
                XCTAssertEqual(MIDIFile.data(for: copy), data, "a second export writes the same file")
            }
        }
    }

    func testEachTrackEndsWithItsOwnLastPlacedClipAndAnUnplacedOneNeverStretchesIt() throws {
        let song = Project(tempo: 120, tracks: [
            track("Keys", [(phrase(15_360), 0), (phrase(1_440, pitch: 67), 960)]),
            track("Bass", [(phrase(1_440, pitch: 36), 0), (phrase(1_440, pitch: 38), bar)], waiting: [phrase(15_360, pitch: 40)]),
            track("Lead", [(phrase(1_440, pitch: 72), 960)]),
            track("Idea", [], waiting: [phrase(15_360, pitch: 80)]),
        ])
        let data = MIDIFile.data(for: song)
        XCTAssertEqual(try ends(data), [0, 15_360, Int(bar) + 1_440, 2_400, 0], "what only waits in the session plays nowhere")
        let copy = try reopened(data)
        XCTAssertEqual(copy.tracks.map { $0.clips.map(\.length) }, [[15_360], [bar + 1_440], [2_400]])
        let again = MIDIFile.data(for: copy)
        XCTAssertEqual(try ends(again), [0, 15_360, Int(bar) + 1_440, 2_400])
        XCTAssertEqual(try read(again).tracks.map(\.notes), try read(data).tracks.dropLast().map(\.notes))
    }

    /// Where the meter changes, a clip read back ends on a bar line (`MeterMapTests`). A silent tail up to
    /// one is kept to the tick there too; one that ends inside a bar stays the import's to round up.
    func testASilentTailUpToABarLineSurvivesAChangeOfMeter() throws {
        let seven = MusicalTime.ticksPerBar(TimeSignature(7, 8)), end = 2 * bar + 2 * seven
        var song = Project(tempo: 120, tracks: [track("Keys", [(phrase(end), 0)]), track("Bass", [(phrase(bar), bar)])])
        try Command.setTimeSignatureChange(at: 2 * bar, TimeSignature(7, 8)).apply(to: &song)
        let data = MIDIFile.data(for: song)
        XCTAssertEqual(try ends(data), [Int(2 * bar), Int(end), Int(2 * bar)])
        let copy = try reopened(data)
        XCTAssertEqual(copy.meterMap, song.meterMap)
        XCTAssertEqual(copy.tracks.map { $0.clips.map(\.length) }, [[end], [2 * bar]])
        XCTAssertEqual(MIDIFile.data(for: copy), data, "a second export writes the same file")
        song.tracks = [track("Keys", [(phrase(480), 2 * bar + seven)])]
        let inside = try reopened(MIDIFile.data(for: song))
        XCTAssertEqual(inside.tracks.map { $0.clips.map(\.length) }, [[end]], "one beat into the last bar")
    }

    /// Of a take folder only what its comp plays counts, and of that only what the take still covers.
    func testATakeReachesOnlyAsFarAsItsChosenStretches() throws {
        var song = Project(tempo: 120)
        let track = TrackID(), old = ClipID(), new = ClipID(), first = PlacementID(), second = PlacementID(), folder = TakeGroupID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        for (clip, take, pitch) in [(old, first, 60), (new, second, 72)] {
            try Command.createClip(track: track, id: clip, name: "Take", length: bar).apply(to: &song)
            try Command.addNotes(clip, [Note(pitch: pitch, start: 120, length: 240)]).apply(to: &song)
            try Command.placeClip(track: track, id: take, clip: clip, start: 0).apply(to: &song)
        }
        try Command.foldTake(track: track, take: second.rawValue, group: folder).apply(to: &song)
        func check(_ pitch: Int, endsAt end: Tick, _ message: String) throws {
            let data = MIDIFile.data(for: song)
            XCTAssertEqual(try read(data).tracks[1].notes, ["120 on ch1 \(pitch) v100", "360 off ch1 \(pitch)"], message)
            XCTAssertEqual(try ends(data), [0, Int(end)], message)
            XCTAssertEqual(MIDIFile.data(for: try reopened(data)), data, message)
        }
        try check(72, endsAt: bar, "the new take is chosen for the whole bar")
        try Command.setClipLength(new, length: 1_440).apply(to: &song)
        try check(72, endsAt: 1_440, "it was cut shorter, and the longer take under it is hidden")
        try Command.compTake(track: track, group: folder, take: first.rawValue, start: 1_920, end: 2_400).apply(to: &song)
        try check(72, endsAt: 2_400, "the old take is chosen for half a beat, where it is silent")
        try Command.setClipLength(new, length: bar).apply(to: &song)
        try check(72, endsAt: bar, "the new take is whole again and comes back after that half beat")
        try Command.compTake(track: track, group: folder, take: first.rawValue, start: 0, end: 2_400).apply(to: &song)
        try Command.setClipLength(old, length: 960).apply(to: &song)
        try Command.setClipLength(new, length: 1_440).apply(to: &song)
        try check(60, endsAt: 960, "the new take is chosen only behind its own end")
    }

    /// The silence behind a return to rest is written like any other. An import keeps that return as played, and
    /// its one longer clip adds no other to the file, on no way through it.
    func testSilenceBehindAReturnToRestNeverAddsAnotherReturn() throws {
        let silence = Clip(name: "Silence", length: 480)
        for kind in [ControlChange.Kind.pitchBend, .controller(number: 64)] {
            let played = phrase(960, controls: [ControlChange(kind: kind, start: 480, value: 100)])
            let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", [(played, 0), (silence, 960)])]))
            XCTAssertEqual(try ends(data), [0, 1_440], "\(kind)")
            XCTAssertEqual(try reopened(data).tracks.first?.clips.first?.length, 1_440, "\(kind)")
            XCTAssertEqual(MIDIFile.data(for: try reopened(data)), data, "\(kind)")
        }
        // The modulation wheel stays where it was left, so its track keeps the silence.
        let moved = phrase(960, controls: [ControlChange(kind: .controller(number: 1), start: 480, value: 100)])
        let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", [(moved, 0), (silence, 960)])]))
        XCTAssertEqual(try ends(data), [0, 1_440])
        XCTAssertEqual(MIDIFile.data(for: try reopened(data)), data)
    }

    func testANoteAfterAReturnToRestKeepsTheSilenceBehindIt() throws {
        for kind in [ControlChange.Kind.pitchBend, .controller(number: 64)] {
            let played = phrase(960, controls: [ControlChange(kind: kind, start: 480, value: 100)])
            let last = Clip(name: "Last", length: 480, notes: [Note(pitch: 64, start: 0, length: 120)])
            let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", [(played, 0), (last, 960)])]))
            XCTAssertEqual(try ends(data), [0, 1_440], "\(kind)")
            let copy = try reopened(data)
            XCTAssertEqual(copy.tracks.first?.clips.first?.length, 1_440)
            XCTAssertEqual(copy.tracks.first?.clips.first?.controls.map(\.start), [480, 960])
            let again = MIDIFile.data(for: copy)
            XCTAssertEqual(try ends(again), [0, 1_440])
            XCTAssertEqual(try read(again).tracks[1].notes, try read(data).tracks[1].notes)
            XCTAssertEqual(MIDIFile.data(for: try reopened(again)), again, "nothing more is added from then on")
        }
    }

    /// The wheel and pedal messages of a file's first instrument track, as "tick kind value".
    private func moves(_ data: Data) throws -> [String] {
        try read(data).tracks[1].events.compactMap { event -> String? in
            switch event.bytes[0] & 0xF0 {
            case 0xE0: "\(event.tick) wheel \(Int(event.bytes[1]) | Int(event.bytes[2]) << 7)"
            case 0xB0: "\(event.tick) cc\(event.bytes[1]) \(event.bytes[2])"
            default: nil
            }
        }
    }

    /// The first file holds every wheel and pedal message the song plays, no other, and ends where the song ends.
    /// Only a return on the track's end that finds everything at rest is left to the silence.
    func testTheFirstFileHoldsWhatTheSongPlaysAndAddsNoReturn() throws {
        func bend(_ start: Tick, _ value: Int = 100) -> ControlChange { ControlChange(kind: .pitchBend, start: start, value: value) }
        func pedal(_ start: Tick, _ value: Int = 100) -> ControlChange {
            ControlChange(kind: .controller(number: 64), start: start, value: value)
        }
        let silence = Clip(name: "Silence", length: 480)
        let last = Clip(name: "Last", length: 480, notes: [Note(pitch: 64, start: 0, length: 120)])
        let held = Clip(name: "Held", length: 480, notes: [Note(pitch: 64, start: 0, length: 480)], controls: [pedal(0), pedal(240, 0)])
        let cases: [(name: String, placed: [(clip: Clip, start: Tick)], moves: [String], end: Tick)] = [
            ("silence behind the wheel", [(phrase(960, controls: [bend(480)]), 0), (silence, 960)], ["480 wheel 100", "960 wheel 8192"], 1_440),
            ("silence behind the pedal", [(phrase(960, controls: [pedal(480)]), 0), (silence, 960)], ["480 cc64 100", "960 cc64 0"], 1_440),
            ("a note behind both", [(phrase(960, controls: [pedal(240), bend(480)]), 0), (last, 960)],
             ["240 cc64 100", "480 wheel 100", "960 cc64 0", "960 wheel 8192"], 1_440),
            ("still moved at the end", [(phrase(1_440, controls: [bend(480)]), 0)], ["480 wheel 100", "1440 wheel 8192"], 1_440),
            ("taken back by hand", [(phrase(1_440, controls: [pedal(240), pedal(960, 0)]), 0)], ["240 cc64 100", "960 cc64 0"], 1_440),
            ("one taken back, one not", [(phrase(1_440, controls: [pedal(240), bend(480), pedal(960, 0)]), 0)],
             ["240 cc64 100", "480 wheel 100", "960 cc64 0", "1440 cc64 0", "1440 wheel 8192"], 1_440),
            ("taken back under a held note", [(held, 0)], ["0 cc64 100", "240 cc64 0", "480 cc64 0"], 480),
            ("two clips end together", [(phrase(960, controls: [pedal(480)]), 480), (phrase(1_440, pitch: 67, controls: [bend(240)]), 0)],
             ["240 wheel 100", "960 cc64 100", "1440 wheel 8192", "1440 cc64 0"], 1_440),
            ("two pedals end together", [(phrase(1_440, controls: [pedal(240)]), 0), (phrase(960, pitch: 67, controls: [pedal(480)]), 480)],
             ["240 cc64 100", "960 cc64 100", "1440 cc64 0"], 1_440),
        ]
        for one in cases {
            let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", one.placed)]))
            XCTAssertEqual(try moves(data), one.moves, one.name)
            XCTAssertEqual(try ends(data), [0, Int(one.end)], one.name)
            let copy = try reopened(data)
            XCTAssertEqual(copy.tracks.first?.clips.first?.length, one.end, one.name)
            XCTAssertEqual(MIDIFile.data(for: copy), data, "\(one.name): a second export writes the same file")
        }
    }

    /// Open in the format as it is: a last clip that returns only the pedal while the wheel moved too. The file holds
    /// what the song plays and ends where it ends, but an import knows an end by both returning there.
    func testALastClipThatReturnsOnlyThePedalAddsNoReturnOfTheWheel() throws {
        let bent = phrase(1_440, controls: [ControlChange(kind: .pitchBend, start: 480, value: 100)])
        let pedalled = phrase(1_440, pitch: 67, controls: [ControlChange(kind: .controller(number: 64), start: 480, value: 100)])
        let data = MIDIFile.data(for: Project(tempo: 120, tracks: [track("Keys", [(bent, 0), (pedalled, 960)])]))
        XCTAssertEqual(try moves(data), ["480 wheel 100", "1440 wheel 8192", "1440 cc64 100", "2400 cc64 0"])
        XCTAssertEqual(try ends(data), [0, 2_400])
        XCTAssertEqual(try read(MIDIFile.data(for: try reopened(data))).tracks[1].notes, try read(data).tracks[1].notes)
        XCTAssertEqual(try moves(MIDIFile.data(for: try reopened(data))), try moves(data), "and none is added on the way back")
    }

    /// Two tracks on one channel, as both hands of a piano in many files: where one hand ends, or rests already,
    /// nothing lifts the pedal the other holds.
    func testTheEndOfOneTrackLeavesThePedalOfAnotherOnItsChannelAlone() throws {
        func pedal(_ start: Tick, _ value: Int) -> ControlChange {
            ControlChange(kind: .controller(number: 64), start: start, value: value)
        }
        let left = Clip(name: "Left", length: 4 * bar, notes: [Note(pitch: 48, start: 5_760, length: 120)],
                        controls: [pedal(5_760, 127), pedal(9_600, 0)])
        let pedalled = phrase(bar, controls: [pedal(0, 127), pedal(960, 0)]), down = phrase(bar, controls: [pedal(0, 127)])
        let rights: [[(clip: Clip, start: Tick)]] = [[(pedalled, 0), (phrase(bar), bar)], [(pedalled, bar)], [(down, 0), (phrase(bar), bar)]]
        for placed in rights {
            var song = Project(tempo: 120, tracks: [track("Right", placed), track("Left", [(left, 0)])])
            song.tracks[0].midiFileChannel = 0
            song.tracks[1].midiFileChannel = 0
            let first = MIDIFile.data(for: song), copy = try reopened(first)
            XCTAssertEqual(MIDIFile.data(for: copy), first, "a second export writes the same file")
            XCTAssertEqual(try ends(first), [0, Int(2 * bar), Int(4 * bar)])
            XCTAssertEqual(copy.tracks.map { $0.clips.map(\.length) }, [[2 * bar], [4 * bar]])
            let lifted = try read(first).tracks.flatMap(\.events).filter { $0.bytes.starts(with: [0xB0, 64]) && 5_760..<9_600 ~= $0.tick }
            XCTAssertEqual(lifted.map(\.tick), [5_760], "the left hand holds its pedal down to 9,600")
        }
    }

    /// Open in the format as it is: an end inside a bar of a changing meter is not written, no pad and no message
    /// stands in for it, and a clip read back is rounded up to the bar line (`MeterMapTests`).
    func testAnEndInsideABarOfAChangingMeterIsNeitherPaddedNorWritten() throws {
        let line = 2 * bar + MusicalTime.ticksPerBar(TimeSignature(7, 8)), length = line + 100
        for (clip, last) in [(phrase(length), 360), (phrase(length, controls: [ControlChange(kind: .pitchBend, start: 240, value: 100)]), Int(length))] {
            var song = Project(tempo: 120, tracks: [track("Keys", [(clip, 0)])])
            try Command.setTimeSignatureChange(at: 2 * bar, TimeSignature(7, 8)).apply(to: &song)
            try Command.setTimeSignatureChange(at: line, TimeSignature(3, 4)).apply(to: &song)
            let data = MIDIFile.data(for: song)
            XCTAssertEqual(try ends(data), [Int(line), last])
            XCTAssertEqual(try moves(data).count, clip.controls.isEmpty ? 0 : 2)
        }
        // The same signature written twice is no change, and the end is kept.
        var song = Project(tempo: 120, tracks: [track("Keys", [(phrase(1_440), 0)])])
        try Command.setTimeSignatureChange(at: 2 * bar, .common).apply(to: &song)
        XCTAssertEqual(try ends(MIDIFile.data(for: song)), [Int(2 * bar), 1_440])
        XCTAssertEqual(try reopened(MIDIFile.data(for: song)).tracks.first?.clips.first?.length, 1_440)
    }
}
