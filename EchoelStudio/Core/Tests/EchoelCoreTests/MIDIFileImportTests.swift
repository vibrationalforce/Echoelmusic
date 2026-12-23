import Foundation
import XCTest
@testable import EchoelCore

final class MIDIFileImportTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    // MARK: Building files

    private func vlq(_ value: UInt32) -> [UInt8] { MIDIFile.variableLength(value) }

    /// Byte runs joined in order; one long `+` chain of literals times out the type checker.
    private func join(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    private func chunk(_ tag: String, _ body: [UInt8]) -> [UInt8] {
        let n = UInt32(body.count)
        let length: [UInt8] = [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
        return Array(tag.utf8) + length + body
    }

    private func file(format: UInt16, division: UInt16, tracks: [[UInt8]], endDelta: UInt32 = 0) -> Data {
        let count = UInt16(tracks.count)
        var bytes = chunk("MThd", [UInt8(format >> 8), UInt8(format & 0xFF), UInt8(count >> 8), UInt8(count & 0xFF),
                                   UInt8(division >> 8), UInt8(division & 0xFF)])
        for track in tracks { bytes += chunk("MTrk", join(track, vlq(endDelta), [0xFF, 0x2F, 0x00])) }
        return Data(bytes)
    }

    private func notes(_ track: MIDIFileImport.ImportedTrack) -> [String] {
        track.notes.map { "\($0.start)+\($0.length) p\($0.pitch) v\($0.velocity)" }
    }

    // MARK: Reading

    func testWhatTheExportWritesReadsBackNoteForNote() throws {
        var project = Project(tempo: 120)
        let keys = TrackID(), drums = TrackID(), keyClip = ClipID(), drumClip = ClipID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: drums, name: "Drums", kind: .instrument, index: nil).apply(to: &project)
        try Command.setInstrumentDevice(drums, .drums).apply(to: &project)
        try Command.createClip(track: keys, id: keyClip, name: "C", length: bar).apply(to: &project)
        try Command.addNotes(keyClip, [Note(pitch: 60, velocity: 90, start: 480, length: 240),
                                       Note(pitch: 64, velocity: 70, start: 480, length: 960)]).apply(to: &project)
        try Command.placeClip(track: keys, id: PlacementID(), clip: keyClip, start: bar).apply(to: &project)
        try Command.createClip(track: drums, id: drumClip, name: "D", length: bar).apply(to: &project)
        try Command.addNotes(drumClip, [Note(pitch: 36, velocity: 100, start: 0, length: 120)]).apply(to: &project)
        try Command.placeClip(track: drums, id: PlacementID(), clip: drumClip, start: 0).apply(to: &project)
        try Command.setTimeSignature(TimeSignature(3, 4)).apply(to: &project)
        try Command.setTempoChange(at: 2 * bar, bpm: 90).apply(to: &project)

        let content = try MIDIFileImport.read(MIDIFile.data(for: project))
        XCTAssertEqual(content.tracks.map(\.name), ["Keys", "Drums"])
        XCTAssertEqual(content.tracks.map(\.isDrums), [false, true])
        XCTAssertEqual(notes(content.tracks[0]), ["\(bar + 480)+240 p60 v90", "\(bar + 480)+960 p64 v70"])
        XCTAssertEqual(notes(content.tracks[1]), ["0+120 p36 v100"])
        XCTAssertEqual(content.tempo ?? 0, 120, accuracy: 0.001)
        XCTAssertEqual(content.tempoChanges.map(\.tick), [2 * bar])
        XCTAssertEqual(content.tempoChanges.first?.bpm ?? 0, 90, accuracy: 0.001)
        XCTAssertEqual(content.timeSignature, TimeSignature(3, 4))
    }

    @MainActor
    func testImportedMarkerMapSurvivesASecondExportAndSingleUndo() async throws {
        let start: [UInt8] = [0, 0xFF, 6, 3, 0x49, 0x6E, 0x74]
        let drop = Array("Übergang 🌀".utf8)
        let cues = join(start, vlq(960), [0xFF, 6, UInt8(drop.count)], drop)
        let keys: [UInt8] = [0, 0x90, 60, 120, 120, 0x80, 60, 0]
        let bytes = file(format: 1, division: 480, tracks: [cues, keys])
        let content = try MIDIFileImport.read(bytes)
        let expected = [Marker(tick: 0, name: "Int"), Marker(tick: 1920, name: "Übergang 🌀")]
        let empty = Project(tempo: 120)
        let store = ProjectStore(project: empty)
        try store.perform(MIDIFileImport.commands(for: content, fileName: "Live", in: empty), title: "Import MIDI")
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
        XCTAssertEqual(reopened.markers, expected)
        let second = try MIDIFileImport.read(MIDIFile.data(for: reopened))
        var copy = empty
        for command in try MIDIFileImport.commands(for: second, fileName: "Copy", in: copy) {
            try command.apply(to: &copy)
        }
        XCTAssertEqual(copy.markers, expected)
        store.undo()
        XCTAssertEqual(store.project, empty)
        store.redo()
        XCTAssertEqual(store.project, reopened)
    }

    func testMarkerImportPreservesExistingCuesAndSkipsDuplicateOrBlankLabels() throws {
        let events: [UInt8] = [0, 0xFF, 6, 1, 65, 0, 0xFF, 6, 1, 66, 1, 0xFF, 6, 1, 32,
                               1, 0xFF, 6, 1, 67, 0, 0x90, 60, 100, 120, 0x80, 60, 0]
        let parsed = try MIDIFileImport.read(file(format: 0, division: 960, tracks: [events]))
        for existing in [false, true] {
            var project = Project(tempo: 120)
            if existing { try Command.addMarker(at: 0, name: "My cue").apply(to: &project) }
            for command in try MIDIFileImport.commands(for: parsed, fileName: "Live", in: project) {
                try command.apply(to: &project)
            }
            XCTAssertEqual(project.markers, [Marker(tick: 0, name: existing ? "My cue" : "A"),
                                             Marker(tick: 2, name: "C")])
            let before = project.markers
            for command in try MIDIFileImport.commands(for: parsed, fileName: "Layer", in: project) {
                try command.apply(to: &project)
            }
            XCTAssertEqual(project.markers, before)
        }
    }

    func testConductorMarkerBudgetIsSharedAndLayeringKeepsTheRuler() throws {
        var cues: [UInt8] = []
        for _ in 0..<Marker.maximumCount { cues += [1, 0xFF, 6, 1, 65] }
        let notes: [UInt8] = [0, 0xFF, 6, 1, 66, 0, 0x90, 60, 120, 120, 0x80, 60, 0]
        let all = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [cues, notes]))
        XCTAssertEqual(all.markers.count, Marker.maximumCount)
        XCTAssertEqual(all.markers.first?.tick, 1)
        let layer = try MIDIFileImport.read(file(format: 0, division: 960, tracks: [notes]))
        var project = Project(tempo: 120)
        for command in try MIDIFileImport.commands(for: layer, fileName: "Lead", in: project) {
            try command.apply(to: &project)
        }
        let first = project.markers
        for command in try MIDIFileImport.commands(for: all, fileName: "Pad", in: project) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.markers, first)
    }

    func testSharedSessionLoopKeepsItsSilentTailThroughReopenAndUndo() async throws {
        for length: Tick in [1_440, 4 * bar] {
            let clip = Clip(name: "Pickup", length: length, notes: [Note(pitch: 60, start: 120, length: 240)])
            let source = Project(tracks: [Track(name: "Keys", kind: .instrument, clips: [clip])])
            let data = try XCTUnwrap(MIDIFile.data(forClip: clip.id, in: source))
            let content = try MIDIFileImport.read(data)
            try await MainActor.run {
                let empty = Project()
                let store = ProjectStore(project: empty)
                try store.perform(MIDIFileImport.commands(for: content, fileName: "Pickup", in: empty), title: "Import MIDI")
                let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
                let imported = try XCTUnwrap(reopened.tracks.first?.clips.first)
                XCTAssertEqual(imported.length, length)
                XCTAssertEqual(imported.notes.first?.length, 240)
                XCTAssertEqual(MIDIFile.data(forClip: imported.id, in: reopened), data)
                store.undo()
                XCTAssertEqual(store.project, empty)
            }
        }
    }

    func testExplicitRestScalesAcrossChannelsAndKeepsEarlyPedalRelease() throws {
        let pedal: [UInt8] = [0, 0xB0, 64, 127, 24, 0xB0, 64, 0]
        let keys: [UInt8] = [0, 0x92, 60, 100, 24, 0x82, 60, 0]
        for format: UInt16 in [0, 1] {
            let tracks = format == 0 ? [join(pedal, keys)] : [pedal, keys]
            let content = try MIDIFileImport.read(file(format: format, division: 96, tracks: tracks, endDelta: 96))
            var song = Project()
            for command in try MIDIFileImport.commands(for: content, fileName: "Rest", in: song) {
                try command.apply(to: &song)
            }
            let clips = song.tracks.compactMap { $0.clips.first }
            XCTAssertEqual(clips.map(\.length), format == 0 ? [1440, 1440] : [1200, 1200])
            XCTAssertEqual(clips.first?.controls.map(\.start), [0, 240])
            XCTAssertEqual(clips.first?.controls.map(\.value), [127, 0])
        }
    }

    func testOnlyUsableTailTimeOverridesNormalBarRounding() throws {
        let keys: [UInt8] = [0, 0x90, 60, 100, 24, 0x80, 60, 0]
        let invalid = join(keys, [24, 0xFF, 0x2F, 1, 0])
        for data in [file(format: 0, division: 96, tracks: [keys], endDelta: 0x0FFF_FFFF),
                     file(format: 0, division: 3_840, tracks: [keys], endDelta: 1),
                     file(format: 0, division: 96, tracks: [invalid])] {
            let content = try MIDIFileImport.read(data)
            var song = Project()
            for command in try MIDIFileImport.commands(for: content, fileName: "Short", in: song) {
                try command.apply(to: &song)
            }
            XCTAssertEqual(song.tracks.first?.clips.first?.length, bar)
        }
    }

    func testTicksAreScaledToTheDocumentResolution() throws {
        // 96 per quarter: a quarter note at the second beat lands on 960, one quarter long.
        let track = join(vlq(96), [0x90, 60, 100], vlq(96), [0x80, 60, 0])
        let content = try MIDIFileImport.read(file(format: 1, division: 96, tracks: [track]))
        XCTAssertEqual(notes(content.tracks[0]), ["960+960 p60 v100"])
        XCTAssertNil(content.tempo, "a file without a tempo leaves the song's")
    }

    func testLateFirstConductorEventsPreserveTheOpeningThroughImportAndExport() throws {
        // 96 PPQ: the first bar is implicitly 4/4 at 120 BPM, followed by 3/4 at 100 BPM.
        let conductor = join(vlq(384), [0xFF, 0x58, 4, 3, 2, 24, 8],
                             [0, 0xFF, 0x51, 3, 0x09, 0x27, 0xC0])
        let notes: [UInt8] = [0, 0x93, 60, 90, 96, 0x83, 60, 0]
        let content = try MIDIFileImport.read(file(format: 1, division: 96, tracks: [conductor, notes]))
        var song = Project(tempo: 75, timeSignature: TimeSignature(5, 4))
        for command in try MIDIFileImport.commands(for: content, fileName: "Verse", in: song) {
            try command.apply(to: &song)
        }
        XCTAssertEqual(song.tempo, 120)
        XCTAssertEqual(song.timeSignature, .common)
        XCTAssertEqual(song.timeSignatureChanges, [TimeSignatureChange(tick: bar, signature: TimeSignature(3, 4))])
        let reread = try MIDIFileImport.read(MIDIFile.data(for: song))
        XCTAssertEqual(reread.tempo, 120)
        XCTAssertEqual(reread.tempoChanges, [TempoChange(tick: bar, bpm: 100)])
        XCTAssertEqual(reread.timeSignature, .common)
        XCTAssertEqual(reread.timeSignatureChanges, song.timeSignatureChanges)
        XCTAssertEqual(reread.tracks.first?.channel, 3)
    }

    func testRunningStatusAndANoteOnAtVelocityZeroEndANote() throws {
        // One status byte, then data only; the second "on" at velocity 0 is the off.
        let track = join([0x00, 0x91, 62, 80], vlq(480), [62, 0], [0x00, 64, 70], vlq(240), [64, 0])
        let content = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [track]))
        XCTAssertEqual(notes(content.tracks[0]), ["0+480 p62 v80", "480+240 p64 v70"])
    }

    func testFormatZeroIsSplitByChannelAndChannelTenIsTheDrumKit() throws {
        let track = join([0x00, 0xFF, 0x03, 0x04], Array("Song".utf8), [0x00, 0x90, 60, 100, 0x00, 0x99, 36, 110],
                         vlq(480), [0x80, 60, 0, 0x00, 0x89, 36, 0])
        let content = try MIDIFileImport.read(file(format: 0, division: 960, tracks: [track]))
        XCTAssertEqual(content.tracks.count, 2)
        XCTAssertEqual(content.tracks.map(\.isDrums), [false, true])
        XCTAssertEqual(content.tracks.map(\.name), ["Song Ch 1", "Song Ch 10"])
    }

    func testControllersAndBendsAreReadAroundProgramsPressureAndSystemExclusive() throws {
        let head: [UInt8] = [0x00, 0xC0, 5, 0x00, 0xB0, 7, 100, 0x00, 0xF0, 0x03, 0x7E, 0x00, 0xF7,
                             0x00, 0xE0, 0x00, 0x40, 0x00, 0xD0, 50, 0x00, 0x90, 67, 90]
        let track = join(head, vlq(960), [0x80, 67, 0])
        let content = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [track]))
        XCTAssertEqual(notes(content.tracks[0]), ["0+960 p67 v90"])
        XCTAssertEqual(content.tracks[0].controls.map(\.kind), [.controller(number: 7), .pitchBend])
        XCTAssertEqual(content.tracks[0].controls.map(\.value), [100, 8192])
    }

    func testExpressiveChannelsSurviveImportUndoReopenAndRepeatedExport() async throws {
        // 96 PPQ, running-status CC on channel 4, opposing full-resolution bends on channel 12.
        // The pedal release and centred bend are the exact returns a placement writes at its end.
        let keys: [UInt8] = [0, 0x93, 60, 90, 0, 0xBB, 74, 32, 0, 0x9B, 64, 80]
        let expression: [UInt8] = [24, 0xB3, 64, 127, 0, 7, 103, 0, 7, 101,
                                   0, 0xEB, 0x25, 0x7F, 12, 0x63, 0x01]
        let ends: [UInt8] = [12, 0x83, 60, 0, 0, 0x8B, 64, 0, 48, 0xB3, 64, 0, 0, 0xEB, 0, 64]
        let bytes = join(keys, expression, ends)
        for format: UInt16 in [0, 1] {
            let original = try MIDIFileImport.read(file(format: format, division: 96, tracks: [bytes]))
            XCTAssertEqual(original.tracks.map(\.channel), [3, 11])
            let exported = try await MainActor.run {
                let empty = Project()
                let store = ProjectStore(project: empty)
                try store.perform(MIDIFileImport.commands(for: original, fileName: "Two channels", in: empty), title: "Import MIDI")
                let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
                store.undo()
                XCTAssertEqual(store.project, empty)
                return MIDIFile.data(for: reopened)
            }
            let readBack = try MIDIFileImport.read(exported)
            XCTAssertEqual(readBack.tracks.map(\.channel), [3, 11])
            XCTAssertEqual(readBack.tracks.map(notes), [["0+480 p60 v90"], ["0+480 p64 v80"]])
            let left = readBack.tracks[0].controls
            XCTAssertEqual(left.map(\.start), [240, 240, 240, 960])
            XCTAssertEqual(left.map(\.kind), [.controller(number: 64), .controller(number: 7),
                                               .controller(number: 7), .controller(number: 64)])
            XCTAssertEqual(left.map(\.value), [127, 103, 101, 0])
            let right = readBack.tracks[1].controls
            XCTAssertEqual(right.map(\.start), [0, 240, 360, 960])
            XCTAssertEqual(right.map(\.kind), [.controller(number: 74), .pitchBend, .pitchBend, .pitchBend])
            XCTAssertEqual(right.map(\.value), [32, 16293, 227, 8192])
            var again = Project()
            for command in try MIDIFileImport.commands(for: readBack, fileName: "Two channels", in: again) {
                try command.apply(to: &again)
            }
            XCTAssertEqual(MIDIFile.data(for: again), exported, "a second import must not lengthen the clip or append another reset")
        }
    }

    func testControlOnlyChannelKeepsLateKnobMovesAndNativeTracksUseAnAvailableChannel() throws {
        let track = join([0, 0xBA, 119, 63, 0, 120, 0], vlq(UInt32(bar)), [119, 95])
        let read = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [track]))
        var project = Project()
        for command in try MIDIFileImport.commands(for: read, fileName: "Automation", in: project) {
            try command.apply(to: &project)
        }
        let controls = try XCTUnwrap(project.tracks.first?.clips.first?.controls)
        XCTAssertEqual(controls.map(\.start), [0, bar])
        XCTAssertEqual(controls.map(\.kind), [.controller(number: 119), .controller(number: 119)])
        XCTAssertEqual(controls.map(\.value), [63, 95])
        XCTAssertEqual(project.tracks.first?.clips.first?.length, bar * 2)

        let native = TrackID(), clip = ClipID()
        try Command.addTrack(id: native, name: "Native", kind: .instrument, index: 0).apply(to: &project)
        try Command.createClip(track: native, id: clip, name: "A", length: bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 120)]).apply(to: &project)
        try Command.placeClip(track: native, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        // Reserve channel 1 for a file track even when an older native track precedes it.
        let reserve = try MIDIFileImport.read(file(format: 0, division: 960, tracks: [[0, 0xB0, 1, 15]]))
        for command in try MIDIFileImport.commands(for: reserve, fileName: "Other", in: project) {
            try command.apply(to: &project)
        }
        let roundTrip = try MIDIFileImport.read(MIDIFile.data(for: ProjectCodec.decode(ProjectCodec.encode(project))))
        XCTAssertEqual(roundTrip.tracks.map(\.channel), [1, 10, 0])
    }

    func testExpressionBudgetIsSharedAcrossChunksAndInvalidChannelsCannotEnterSong() throws {
        // Running status keeps the fixture small. Each file track alone fits the bound.
        let event: [UInt8] = [0, 1, 63]
        let repeated = Array(repeating: event, count: MIDIFileImport.maximumControls / 2).flatMap { $0 }
        let track = join([0, 0xB0, 1, 63], repeated)
        XCTAssertThrowsError(try MIDIFileImport.read(file(format: 1, division: 960, tracks: [track, track]))) {
            XCTAssertEqual($0 as? MIDIFileImport.ReadError, .tooManyControls)
        }
        var project = Project()
        for (kind, channel): (TrackKind, UInt8) in [(.instrument, 16), (.audio, 1)] {
            XCTAssertThrowsError(try Command.addTrack(id: TrackID(), name: "Invalid", kind: kind, index: nil,
                                                       midiFileChannel: channel).apply(to: &project))
        }
        XCTAssertTrue(project.tracks.isEmpty)
    }

    func testANoteNeverEndedStopsWhereItsTrackDoes() throws {
        let track = join([0x00, 0x90, 60, 100], vlq(1_920), [0xFF, 0x01, 0x00])
        let content = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [track]))
        XCTAssertEqual(notes(content.tracks[0]), ["0+1920 p60 v100"])
    }

    func testWhatIsNotAReadableFileIsRefusedWithItsReason() {
        func refusal(_ data: Data) -> MIDIFileImport.ReadError? {
            do {
                _ = try MIDIFileImport.read(data)
                return nil
            } catch let error as MIDIFileImport.ReadError {
                return error
            } catch {
                return nil
            }
        }
        let note: [UInt8] = [0x00, 0x90, 60, 100, 0x10, 0x80, 60, 0]
        XCTAssertEqual(refusal(Data("not midi at all".utf8)), .notAMIDIFile)
        XCTAssertEqual(refusal(file(format: 2, division: 960, tracks: [note])), .unsupportedFormat(2))
        XCTAssertEqual(refusal(file(format: 1, division: 0xE728, tracks: [note])), .timecodeDivision)
        XCTAssertEqual(refusal(file(format: 1, division: 960, tracks: [[0x00, 0xFF, 0x03, 0x00]])), .noNotes)
        XCTAssertEqual(refusal(file(format: 1, division: 960, tracks: [[0x00, 60, 100]])), .damaged,
                       "a data byte with no status before it")
        var cut = [UInt8](file(format: 1, division: 960, tracks: [note]))
        cut.removeLast(6)
        XCTAssertEqual(refusal(Data(cut)), .damaged, "a chunk that runs past the end of the file")
        XCTAssertEqual(refusal(Data(count: MIDIFileImport.maximumBytes + 1)), .tooLarge)
        for each in [MIDIFileImport.ReadError.notAMIDIFile, .tooLarge, .unsupportedFormat(2), .timecodeDivision,
                     .damaged, .tooManyNotes, .noNotes, .tooManyTracks(needed: 3, free: 1)] {
            XCTAssertFalse(each.explanation.isEmpty)
        }
    }

    // MARK: Commands

    private func twoTrackContent() throws -> MIDIFileImport.Content {
        let lead = join([0x00, 0xFF, 0x03, 0x04], Array("Lead".utf8), [0x00, 0x90, 72, 100], vlq(4_000), [0x80, 72, 0])
        let beat = join([0x00, 0x99, 36, 100], vlq(240), [0x89, 36, 0])
        let start: [UInt8] = [0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20,   // 500 000 µs = 120 BPM
                              0x00, 0xFF, 0x58, 0x04, 0x06, 0x03, 24, 8]   // 6/8
        let conductor = join(start, vlq(4 * 960), [0xFF, 0x51, 0x03, 0x09, 0x27, 0xC0])   // 600 000 µs = 100 BPM
        return try MIDIFileImport.read(file(format: 1, division: 960, tracks: [conductor, lead, beat]))
    }

    func testAnEmptySongTakesTheFilesTracksTempoAndMeterInOneStep() async throws {
        let content = try twoTrackContent()
        try await MainActor.run {
            let store = ProjectStore(project: Project(tempo: 90))
            let commands = try MIDIFileImport.commands(for: content, fileName: "Groove", in: store.project)
            try store.perform(commands, title: "Import MIDI")
            let project = store.project
            XCTAssertEqual(project.tracks.map(\.name), ["Lead", "Groove 2"])
            XCTAssertEqual(project.tracks.last?.instrument.device, InstrumentDevice.drums)
            XCTAssertEqual(project.timeSignature, TimeSignature(6, 8))
            XCTAssertEqual(project.tempo, 120, accuracy: 0.001)
            XCTAssertEqual(project.tempoChanges.map(\.tick), [4 * 960])
            let sixEight = MusicalTime.ticksPerBar(TimeSignature(6, 8))
            XCTAssertEqual(project.tracks[0].clips.first?.length, 2 * sixEight, "the clip ends on the bar after its last note")
            XCTAssertEqual(project.tracks[0].placements.map(\.start), [0])
            XCTAssertTrue(project.arrangementHasEvents)
            store.undo()
            XCTAssertTrue(store.project.tracks.isEmpty, "one undo takes the whole import back")
            XCTAssertEqual(store.project.tempo, 90, accuracy: 0.001)
        }
    }

    /// Two tracks of one name in a file come in under two names, and a name the song already
    /// carries is numbered: "Drums" and "Drums 2", then "Drums 3" and "Drums 4" — never two
    /// tracks called alike in the mixer.
    func testTwoTracksCalledDrumsComeInAsDrumsAndDrumsTwo() throws {
        let named = join([0x00, 0xFF, 0x03, 0x05], Array("Drums".utf8), [0x00, 0x99, 36, 100], vlq(240), [0x89, 36, 0])
        let content = try MIDIFileImport.read(file(format: 1, division: 960, tracks: [named, named]))
        XCTAssertEqual(content.tracks.map(\.name), ["Drums", "Drums"])
        var project = Project()
        for command in try MIDIFileImport.commands(for: content, fileName: "Beats", in: project) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.tracks.map(\.name), ["Drums", "Drums 2"])
        for command in try MIDIFileImport.commands(for: content, fileName: "Beats", in: project) {
            try command.apply(to: &project)
        }
        XCTAssertEqual(project.tracks.map(\.name), ["Drums", "Drums 2", "Drums 3", "Drums 4"])
    }

    func testASongThatPlaysKeepsItsTempoAndMeter() throws {
        var project = Project(tempo: 100)
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Bass", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "B", length: bar).apply(to: &project)
        try Command.addNotes(clip, [Note(pitch: 40, start: 0, length: 240)]).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        let commands = try MIDIFileImport.commands(for: try twoTrackContent(), fileName: "Groove", in: project)
        for command in commands { try command.apply(to: &project) }
        XCTAssertEqual(project.tempo, 100, accuracy: 0.001)
        XCTAssertEqual(project.timeSignature, .common)
        XCTAssertTrue(project.tempoChanges.isEmpty)
        XCTAssertEqual(project.tracks.count, 3)
    }

    func testAFileWithMoreTracksThanTheSongHasRoomForIsRefused() throws {
        var project = Project()
        for i in 0..<(Track.limit(for: .instrument) - 1) {
            try Command.addTrack(id: TrackID(), name: "T\(i)", kind: .instrument, index: nil).apply(to: &project)
        }
        XCTAssertThrowsError(try MIDIFileImport.commands(for: try twoTrackContent(), fileName: "Groove", in: project)) {
            XCTAssertEqual($0 as? MIDIFileImport.ReadError, .tooManyTracks(needed: 2, free: 1))
        }
    }
}
