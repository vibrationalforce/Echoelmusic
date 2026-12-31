import Foundation

/// Reads a Standard MIDI File (format 0 or 1) — the counterpart of `MIDIFile`, which writes one —
/// and imports notes, controller changes, pitch bend, markers, tempo and meter in one undo step.
/// Format 0 splits by channel. A format 1 track with channel-wide expression also splits when
/// needed so one instrument never receives another channel’s bend. Where the file announces an MPE
/// zone, the zone is one track and each note keeps its own bend. Programs, pressure, channel
/// modes and system exclusive are skipped. Ticks are scaled to the document’s 960 per quarter.
public enum MIDIFileImport {
    /// Larger files are refused before they are read: no song needs one.
    public static let maximumBytes = 16 * 1_024 * 1_024
    /// Notes over the whole file; a file with more is refused rather than cut.
    public static let maximumNotes = 200_000

    /// Bound UUID-backed expression events while parsing, including controller-only files.
    public static let maximumControls = 200_000

    public enum ReadError: Error, Equatable, Sendable {
        case notAMIDIFile
        case tooLarge
        case unsupportedFormat(Int)
        /// SMPTE timecode division: frames, not beats, so it has no bars to land on.
        case timecodeDivision
        /// A chunk or an event runs past the end of the file, or a data byte has no status.
        case damaged
        case tooManyNotes
        case tooManyControls
        case controlOutsideSong
        case noNotes
        /// The song holds no more instrument tracks than `free`; the file needs `needed`.
        case tooManyTracks(needed: Int, free: Int)

        public var explanation: String {
            switch self {
            case .notAMIDIFile: "The file is not a MIDI file."
            case .tooLarge: "The MIDI file is larger than Echoelmusic reads."
            case .unsupportedFormat(let format): "MIDI files of format \(format) are not read; formats 0 and 1 are."
            case .timecodeDivision: "The MIDI file counts in timecode frames, not beats."
            case .damaged: "The MIDI file is damaged."
            case .tooManyNotes: "The MIDI file holds more notes than Echoelmusic reads at once."
            case .tooManyControls: "The MIDI file holds more controller or bend events than Echoelmusic reads at once."
            case .controlOutsideSong: "A MIDI controller or bend lies beyond the longest song Echoelmusic can hold."
            case .noNotes: "The MIDI file contains no notes, controllers or pitch bends."
            case let .tooManyTracks(needed, free):
                "The file has \(needed) MIDI tracks; the song has room for \(free) more instrument tracks."
            }
        }
    }

    /// One instrument's notes and expression, in document ticks from the start of the file.
    public struct ImportedTrack: Equatable, Sendable {
        public var name: String?
        /// Every note is on MIDI channel 10 (index 9).
        public var isDrums: Bool
        public var notes: [Note]
        public var controls: [ControlChange] = []
        public var channel: UInt8? = nil
        /// Explicit trailing time in the source track, shared by its split channels.
        var paddedEnd: Tick? = nil
    }

    public struct Content: Equatable, Sendable {
        public var tracks: [ImportedTrack]
        /// The tempo at the start; nil when the file names none (MIDI then means 120).
        public var tempo: Double?
        /// Tempo changes after the start, in document ticks.
        public var tempoChanges: [TempoChange]
        public var timeSignature: TimeSignature?
        /// Later time signatures, each on a bar line of the one before it; a change the file puts
        /// off a bar line is dropped (a song cannot hold it).
        public var timeSignatureChanges: [TimeSignatureChange] = []
        /// Named FF 06 events. At a shared document tick the first usable label wins.
        public var markers: [Marker] = []
        /// What an MPE file did to single notes that a clip cannot hold.
        public var leftOut: NoteExpression = []

        public struct NoteExpression: OptionSet, Equatable, Sendable {
            public let rawValue: Int
            public init(rawValue: Int) { self.rawValue = rawValue }
            public static let pressure = NoteExpression(rawValue: 1)
            public static let slide = NoteExpression(rawValue: 2)
            public static let pedal = NoteExpression(rawValue: 4)
            public static let controllers = NoteExpression(rawValue: 8)
            /// A bend of the whole zone by more than the two semitones a clip's wheel reaches.
            public static let wideBend = NoteExpression(rawValue: 16)
        }

        public var notice: String? {
            let single = [(NoteExpression.pressure, "pressure"), (.slide, "slide"), (.pedal, "pedal"), (.controllers, "other controllers")]
                .filter { leftOut.contains($0.0) }.map(\.1)
            var lines: [String] = []
            if let last = single.last {
                let list = single.count == 1 ? last : single.dropLast().joined(separator: ", ") + " and " + last
                lines.append("Imported as MPE with the pitch bends of its notes. The \(list) of single notes \(single.count == 1 && last != "other controllers" ? "is" : "are") not in the clip.")
            }
            if leftOut.contains(.wideBend) { lines.append("A bend of all notes together reaches two semitones here and is wider in the file.") }
            return lines.isEmpty ? nil : lines.joined(separator: " ")
        }
    }

    // MARK: Reading

    public static func read(_ data: Data) throws -> Content {
        guard data.count <= maximumBytes else { throw ReadError.tooLarge }
        var reader = ByteReader(bytes: [UInt8](data))
        guard reader.remaining >= 14, reader.tag() == "MThd" else { throw ReadError.notAMIDIFile }
        let headerSize = try reader.u32()
        let headerLength = Int(headerSize)
        guard headerLength >= 6 else { throw ReadError.damaged }
        let formatField = try reader.u16()
        let format = Int(formatField)
        _ = try reader.u16()   // the track count; the chunks themselves are what is read
        let division = try reader.u16()
        try reader.skip(headerLength - 6)
        guard format == 0 || format == 1 else { throw ReadError.unsupportedFormat(format) }
        guard division & 0x8000 == 0 else { throw ReadError.timecodeDivision }
        guard division > 0 else { throw ReadError.damaged }

        var parsed: [ParsedTrack] = []
        var noteCount = 0
        var remainingControls = maximumControls
        // Bound all chunks together, including conductor tracks that hold no notes.
        var markers: [Tick: String] = [:]
        while reader.remaining >= 8 {
            let tag = reader.tag()
            let size = try reader.u32()
            let length = Int(size)
            guard length <= reader.remaining else { throw ReadError.damaged }
            if tag == "MTrk" {
                var track = ByteReader(bytes: reader.bytes, at: reader.at, end: reader.at + length)
                let one = try parseTrack(&track, division: Int64(division), remainingControls: &remainingControls, markers: &markers)
                noteCount += one.notes.count
                guard noteCount <= maximumNotes else { throw ReadError.tooManyNotes }
                parsed.append(one)
            }
            try reader.skip(length)
        }

        var tempos: [Tick: Double] = [:]
        var signatures: [(tick: Tick, signature: TimeSignature)] = []
        for track in parsed {
            for (tick, bpm) in track.tempos { tempos[tick] = bpm }
            if signatures.isEmpty { signatures = track.signatures }
        }
        // A conductor that starts after tick zero uses the MIDI defaults until its first event.
        // A file with no events of that kind leaves the importing song's setting alone.
        let tempo = tempos.isEmpty ? nil : (tempos[0] ?? Tempo.defaultBPM)
        let signature = signatures.first.map { $0.tick == 0 ? $0.signature : TimeSignature.common }
        var changes: [TimeSignatureChange] = []
        if let signature {
            var meter = MeterMap.Tail(signature: signature)
            for later in signatures where later.tick > 0 && later.tick <= MusicalTime.maximumTick {
                guard later.tick > (changes.last?.tick ?? 0), meter.isBarLine(later.tick),
                      later.signature != meter.signature else { continue }
                let change = TimeSignatureChange(tick: later.tick, signature: later.signature)
                changes.append(change)
                meter.append(change)
            }
        }
        let zones = try readingZones(parsed)
        let tracks = zones.zones + zones.rest.flatMap { track -> [ImportedTrack] in
            if format == 0 || !track.controls.isEmpty { return splitByChannel(track) }
            // Keep the established format-1 grouping for note-only files.
            guard let first = track.notes.first else { return [] }
            let channel = track.notes.allSatisfy { $0.channel == first.channel } ? UInt8(first.channel) : nil
            return [ImportedTrack(name: track.name, isDrums: channel == 9, notes: track.notes.map(\.note),
                                  channel: channel, paddedEnd: track.paddedEnd)]
        }
        guard !tracks.isEmpty else { throw ReadError.noNotes }
        return Content(tracks: tracks,
                       tempo: tempo,
                       tempoChanges: tempos.filter { $0.key > 0 }.sorted { $0.key < $1.key }
                           .map { TempoChange(tick: $0.key, bpm: $0.value) },
                       timeSignature: signature,
                       timeSignatureChanges: changes,
                       markers: markers.map { Marker(tick: $0.key, name: $0.value) }.sorted { $0.tick < $1.tick },
                       leftOut: zones.leftOut)
    }

    /// A note as read, with its channel, before the file's tracks become the song's.
    struct ChannelNote: Equatable {
        var channel: Int
        var note: Note
    }

    struct ParsedTrack {
        var name: String?
        var paddedEnd: Tick?
        var notes: [ChannelNote] = []
        var controls: [Int: [ControlChange]] = [:]
        var announcements = MPEAnnouncements()
        /// The channels that sent pressure.
        var pressed: Set<Int> = []
        var tempos: [(Tick, Double)] = []
        var signatures: [(tick: Tick, signature: TimeSignature)] = []
    }

    static func parseTrack(_ reader: inout ByteReader, division: Int64, remainingControls: inout Int,
                           markers: inout [Tick: String]) throws -> ParsedTrack {
        var track = ParsedTrack()
        var raw: Int64 = 0
        var status: UInt8?
        /// Notes sounding, by channel and pitch: start ticks and velocities, first on, first off.
        var open: [Int: [(start: Tick, velocity: Int)]] = [:]
        func document(_ tick: Int64) -> Tick {
            Swift.min((tick * MusicalTime.ticksPerQuarter + division / 2) / division, MusicalTime.maximumTick + 1)
        }
        func close(_ key: Int, at end: Tick) {
            guard var waiting = open[key], !waiting.isEmpty else { return }
            let first = waiting.removeFirst()
            open[key] = waiting
            guard first.start <= MusicalTime.maximumTick else { return }
            let length = Swift.min(Swift.max(end - first.start, 1), MusicalTime.maximumTick)
            track.notes.append(ChannelNote(channel: key >> 7, note: Note(pitch: key & 0x7F, velocity: first.velocity,
                                                                         start: first.start, length: length)))
        }

        while reader.remaining > 0 {
            // Positions past what a song holds stop counting up; no overflow on a hostile delta.
            let delta = try reader.variableLength()
            raw = Swift.min(raw + Int64(delta), Int64(1) << 40)
            let tick = document(raw)
            var first = try reader.u8()
            if first == 0xFF {
                status = nil
                let type = try reader.u8()
                let size = try reader.variableLength()
                let payload = try reader.take(Int(size))
                switch type {
                case 0x2F:
                    // A shared Session clip can have several silent bars after the last note.
                    // Only a valid End of Track with extra time on the document grid supplies
                    // a length. A zero delta keeps the usual import-to-bar behaviour.
                    if payload.isEmpty, delta > 0, tick <= MusicalTime.maximumTick,
                       tick > document(raw - Int64(delta)) {
                        track.paddedEnd = tick
                    }
                    reader.at = reader.end
                case 0x03 where track.name == nil:
                    let name = String(decoding: payload, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { track.name = name }
                case 0x06 where markers.count < Marker.maximumCount && tick <= MusicalTime.maximumTick && markers[tick] == nil:
                    let text = String(decoding: payload, as: UTF8.self)
                    if let name = try? Names.validated(text, parameter: "name") { markers[tick] = name }
                case 0x51 where payload.count == 3:
                    let micros = Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2])
                    if micros > 0 {
                        let bpm = Swift.min(Swift.max(60_000_000 / Double(micros), Tempo.range.lowerBound), Tempo.range.upperBound)
                        track.tempos.append((tick, bpm))
                    }
                case 0x58 where payload.count >= 2 && payload[1] < 8:
                    let signature = TimeSignature(Int(payload[0]), 1 << Int(payload[1]))
                    // At one tick the last one counts.
                    if signature.isValid {
                        if track.signatures.last?.tick == tick { track.signatures.removeLast() }
                        track.signatures.append((tick, signature))
                    }
                default:
                    break
                }
                continue
            }
            if first == 0xF0 || first == 0xF7 {
                status = nil
                let size = try reader.variableLength()
                try reader.skip(Int(size))
                continue
            }
            var data1: UInt8
            if first & 0x80 != 0 {
                status = first
                data1 = try reader.u8()
            } else {
                guard let running = status else { throw ReadError.damaged }
                data1 = first
                first = running
            }
            let kind = first & 0xF0
            let channel = Int(first & 0x0F)
            // Program change and channel pressure carry one data byte, the others two.
            var data2: UInt8 = 0
            if kind != 0xC0 && kind != 0xD0 { data2 = try reader.u8() }
            data1 &= 0x7F
            data2 &= 0x7F
            let key = channel << 7 | Int(data1)
            if kind == 0x90 && data2 > 0 {
                open[key, default: []].append((tick, Int(data2)))
            } else if kind == 0x80 || kind == 0x90 {
                close(key, at: tick)
            } else if kind == 0xE0 || (kind == 0xB0 && ControlChange.controllerNumbers.contains(Int(data1))) {
                guard remainingControls > 0 else { throw ReadError.tooManyControls }
                guard tick <= MusicalTime.maximumTick else { throw ReadError.controlOutsideSong }
                remainingControls -= 1
                let control = kind == 0xE0
                    ? ControlChange(kind: .pitchBend, start: tick, value: Int(data1) | (Int(data2) << 7))
                    : ControlChange(kind: .controller(number: Int(data1)), start: tick, value: Int(data2))
                if kind == 0xB0 { track.announcements.controller(data1, data2, channel: channel, tick: tick) }
                track.controls[channel, default: []].append(control)
            } else if kind == 0xA0 || kind == 0xD0 {
                track.pressed.insert(channel)
            }
        }
        // A note the file never ends stops where its track does.
        let end = document(raw)
        for key in open.keys.sorted() {
            while !(open[key] ?? []).isEmpty { close(key, at: end) }
        }
        track.notes.sort { ($0.note.start, $0.note.pitch) < ($1.note.start, $1.note.pitch) }
        return track
    }

    static func splitByChannel(_ parsed: ParsedTrack) -> [ImportedTrack] {
        let channels = Set(parsed.notes.map(\.channel)).union(parsed.controls.keys).sorted()
        return channels.map { channel in
            let name = channels.count == 1 ? parsed.name : Names.derived(parsed.name ?? "", suffix: "Ch \(channel + 1)")
            return ImportedTrack(name: name, isDrums: channel == 9,
                                 notes: parsed.notes.filter { $0.channel == channel }.map(\.note),
                                 controls: parsed.controls[channel] ?? [], channel: UInt8(channel), paddedEnd: parsed.paddedEnd)
        }
    }

    // MARK: Commands

    /// What adds `content` to `project`: per track an instrument track (the drum kit for a drum
    /// track) with one clip of the notes, placed at bar 1. An empty arrangement takes the file's
    /// tempo map and time signature as well; a song that already plays something keeps its own,
    /// and the notes land on the same ticks. Perform them as one undo step.
    public static func commands(for content: Content, fileName: String, in project: Project) throws -> [Command] {
        let tracks = content.tracks.filter { !$0.notes.isEmpty || !$0.controls.isEmpty }
        guard !tracks.isEmpty else { throw ReadError.noNotes }
        let free = Track.limit(for: .instrument) - project.tracks.filter { $0.kind == .instrument }.count
        guard tracks.count <= free else { throw ReadError.tooManyTracks(needed: tracks.count, free: Swift.max(free, 0)) }

        var commands: [Command] = []
        var meter = project.meterMap
        if !project.arrangementHasEvents && !project.arrangementHasSound {
            // Accept timeline metadata with the conductor, never rewrite an existing cue
            // and never add markers when layering more MIDI over an arrangement.
            var occupied = Set(project.markers.map(\.tick))
            for marker in content.markers {
                guard occupied.count < Marker.maximumCount else { break }
                if occupied.insert(marker.tick).inserted {
                    commands.append(.addMarker(at: marker.tick, name: marker.name))
                }
            }
            if let fileSignature = content.timeSignature {
                // The file's meter replaces the song's: changes go last first, so each removal
                // and each addition leaves every later change on a bar line.
                commands += project.timeSignatureChanges.reversed().map { .removeTimeSignatureChange(at: $0.tick) }
                if fileSignature != project.timeSignature { commands.append(.setTimeSignature(fileSignature)) }
                commands += content.timeSignatureChanges.map { .setTimeSignatureChange(at: $0.tick, $0.signature) }
                meter = MeterMap(signature: fileSignature, changes: content.timeSignatureChanges)
            }
            if let tempo = content.tempo { commands.append(.setTempo(bpm: tempo)) }
            if content.tempo != nil || !content.tempoChanges.isEmpty {
                commands += project.tempoChanges.map { .removeTempoChange(at: $0.tick) }
                commands += content.tempoChanges.filter { $0.tick <= MusicalTime.maximumTick }
                    .map { .setTempoChange(at: $0.tick, bpm: $0.bpm) }
            }
        }

        let bar = meter.ticksPerBar(at: 0)
        let base = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        // A name the song or an earlier track of the file carries is numbered: a file with two
        // tracks called "Drums" comes in as "Drums" and "Drums 2".
        var taken = project.tracks.map(\.name)
        for (index, imported) in tracks.enumerated() {
            let track = TrackID(), clip = ClipID()
            let wanted = imported.name
                ?? Names.derived(base.isEmpty ? "MIDI" : base, suffix: tracks.count == 1 ? "" : "\(index + 1)")
            let name = Names.unique(wanted, taken: taken)
            taken.append(name)
            let length = try clipLength(of: imported, meter: meter, bar: bar)
            commands.append(.addTrack(id: track, name: name, kind: .instrument, index: nil, midiFileChannel: imported.channel))
            if imported.isDrums { commands.append(.setInstrumentDevice(track, .drums)) }
            commands.append(.createClip(track: track, id: clip, name: name, length: length))
            if !imported.notes.isEmpty { commands.append(.addNotes(clip, imported.notes.filter { $0.start < length })) }
            let controls = imported.controls.filter { $0.start < length }
            if !controls.isEmpty { commands.append(.setControls(clip, controls)) }
            commands.append(.placeClip(track: track, id: PlacementID(), clip: clip, start: 0))
        }
        return commands
    }

    /// An exported placement writes its automatic pedal-up and wheel-centre at its exclusive
    /// end. When the final group is exactly the returns this clip will generate, let its end
    /// reproduce them. Storing them inside a longer clip would add more resets on every import.
    private static func clipLength(of track: ImportedTrack, meter: MeterMap, bar: Tick) throws -> Tick {
        let noteEnd = track.notes.map { $0.start + $0.length }.max() ?? 0
        let lastControl = track.controls.map(\.start).max()
        // A release before an explicit rest is a played event, not an automatic reset.
        if let end = track.paddedEnd, end >= noteEnd, end > (lastControl ?? 0) { return end }
        if let end = lastControl, end > 0, end >= noteEnd {
            let terminal = track.controls.filter { $0.start == end }
            var previous: Set<ControlChange.Kind> = []
            var expected: [ControlChange.Kind] = []
            for change in track.controls where change.start < end && change.rest != nil {
                if previous.insert(change.kind).inserted { expected.append(change.kind) }
            }
            if terminal.map(\.kind) == expected && terminal.allSatisfy({ $0.value == $0.rest }) {
                return end
            }
        }
        if let lastControl, lastControl >= MusicalTime.maximumTick { throw ReadError.controlOutsideSong }
        let last = Swift.max(noteEnd, lastControl.map { $0 + 1 } ?? 0)
        return Swift.min(Swift.max(meter.nextBarLine(atOrAfter: last), bar), MusicalTime.maximumTick)
    }
}

/// Big-endian reading over a byte array with a hard end; every read past it is `damaged`.
struct ByteReader {
    let bytes: [UInt8]
    var at: Int
    let end: Int

    init(bytes: [UInt8], at: Int = 0, end: Int? = nil) {
        self.bytes = bytes
        self.at = at
        self.end = Swift.min(end ?? bytes.count, bytes.count)
    }

    var remaining: Int { Swift.max(end - at, 0) }

    mutating func u8() throws -> UInt8 {
        guard at < end else { throw MIDIFileImport.ReadError.damaged }
        defer { at += 1 }
        return bytes[at]
    }

    mutating func u16() throws -> UInt16 {
        let high = try u8()
        let low = try u8()
        return UInt16(high) << 8 | UInt16(low)
    }

    mutating func u32() throws -> UInt32 {
        let high = try u16()
        let low = try u16()
        return UInt32(high) << 16 | UInt32(low)
    }

    /// Four ASCII letters, or an empty tag when fewer remain.
    mutating func tag() -> String {
        guard remaining >= 4 else { return "" }
        defer { at += 4 }
        return String(decoding: bytes[at..<at + 4], as: UTF8.self)
    }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw MIDIFileImport.ReadError.damaged }
        defer { at += count }
        return Array(bytes[at..<at + count])
    }

    mutating func skip(_ count: Int) throws {
        guard count >= 0, count <= remaining else { throw MIDIFileImport.ReadError.damaged }
        at += count
    }

    /// A MIDI variable-length quantity: at most four bytes, 28 bits.
    mutating func variableLength() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = try u8()
            value = value << 7 | UInt32(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
        }
        throw MIDIFileImport.ReadError.damaged
    }
}
