import EchoelCore
import Foundation

/// A MIDI take lives in memory until it is on the song, so an app that ended first — a crash, an empty
/// battery — took the whole take with it (audit F05). While it records, what was played goes to this
/// file in the song's Media folder every `interval`, and the song that finds one at its next opening
/// puts the take back.
///
/// The file only grows: a header of eight bytes, then blocks of a kind, a length, the content and its
/// checksum. The last block may be torn by the crash; reading stops there and keeps all before it.
/// The take's first clip carries the file's own id, so a song that already names it is not given it twice.
///
/// Never on the render or the MIDI thread: the app hands over copies, and the writer is an actor.
public enum MIDITakeJournal {
    public static let fileExtension = "miditake"
    /// What a crash can cost at most, beside the block being written.
    public static let interval = 0.25
    /// The file stops growing here, and a larger one is not read: an hour and a half of 500 messages a
    /// second. The take itself goes on in memory.
    static let maximumBytes = 128 * 1_024 * 1_024
    private static let magic = Array("ECHOMT01".utf8)

    /// The file's name for the take whose first clip is `clip`, and back.
    public static func fileName(for clip: ClipID) -> String { "\(clip).\(fileExtension)" }
    public static func clip(ofFile name: String) -> ClipID? {
        guard name.hasSuffix("." + fileExtension) else { return nil }
        return UUID(uuidString: String(name.dropLast(fileExtension.count + 1))).map { ClipID($0) }
    }

    /// How the take began: all that `LoopRecording.midiPasses` needs beside what was played.
    public struct Head: Equatable, Sendable {
        public var track: TrackID
        public var start: LoopRecording.Moment
        public var latency: Int64
        public var rest: Tick?
        public var sampleRate: Double
        public var loop: Range<Tick>?
        public var videoPads: Bool
        public var hostedInstrument: Bool
        public var builtInSynth: Bool
        public var tempo: TempoMap
        public var meter: MeterMap

        public init(track: TrackID, start: LoopRecording.Moment, latency: Int64, rest: Tick?, sampleRate: Double,
                    loop: Range<Tick>?, videoPads: Bool, hostedInstrument: Bool, builtInSynth: Bool,
                    tempo: TempoMap, meter: MeterMap) {
            self.track = track
            self.start = start
            self.latency = latency
            self.rest = rest
            self.sampleRate = sampleRate
            self.loop = loop
            self.videoPads = videoPads
            self.hostedInstrument = hostedInstrument
            self.builtInSynth = builtInSynth
            self.tempo = tempo
            self.meter = meter
        }
    }

    // MARK: - Writing

    /// The file of one take. Its header is on the disk when `init` returns.
    public actor Writer {
        private let file: FileHandle
        private var tempoEntries = 0
        private var bytes: Int
        private let limit: Int

        public init(url: URL, head: Head) throws { try self.init(url: url, head: head, limit: MIDITakeJournal.maximumBytes) }

        init(url: URL, head: Head, limit: Int) throws {
            self.limit = limit
            var data = Data(MIDITakeJournal.magic)
            data.append(MIDITakeJournal.block(.head, try JSONEncoder().encode(StoredHead(head))))
            try data.write(to: url, options: .atomic)
            file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            bytes = data.count
        }

        /// What was played since the last call, the loop's wraps since then, every tempo map so far, and
        /// where the song stands now. On the disk when it returns.
        public func append(_ events: [LoopRecording.Event], wraps: [Int64], history: LoopRecording.TempoHistory?,
                           upTo now: LoopRecording.Moment) throws {
            var data = Data()
            if !events.isEmpty { data.append(MIDITakeJournal.block(.events, MIDITakeJournal.packed(events))) }
            let entries = history?.entries ?? []
            let new = entries.dropFirst(tempoEntries).map { StoredTempo(generation: $0.generation, map: $0.time.tempoMap) }
            data.append(MIDITakeJournal.block(.progress, try JSONEncoder().encode(
                Progress(now: StoredMoment(now), wraps: wraps, tempo: new))))
            // Full is the end of the copy: what came later must not follow a hole.
            guard bytes + data.count <= limit else {
                bytes = limit
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try file.write(contentsOf: data)
            bytes += data.count
            try file.synchronize()
            tempoEntries = Swift.max(tempoEntries, entries.count)
        }

        public func close() { try? file.close() }
    }

    // MARK: - Reading

    public struct Take: Sendable {
        public let head: Head
        public let events: [LoopRecording.Event]
        let wraps: [Int64]
        let history: LoopRecording.TempoHistory
        let end: LoopRecording.Moment
        /// The last block was torn: what came before it is here.
        public let isTorn: Bool

        /// The take as one step on `project`, its first clip named `clip`; empty when nothing was played
        /// or the song holds the take already.
        public func commands(in project: Project, clip: ClipID) -> [Command] {
            guard !project.tracks.contains(where: { $0.clips.contains { $0.id == clip } }) else { return [] }
            let passes = LoopRecording.midiPasses(events, from: head.start, to: end, wraps: wraps, loop: head.loop,
                                                  latency: head.latency,
                                                  time: TimeConversion(tempoMap: head.tempo, sampleRate: head.sampleRate),
                                                  meter: head.meter, videoPads: head.videoPads,
                                                  hostedInstrument: head.hostedInstrument, builtInSynth: head.builtInSynth,
                                                  history: history.entries.isEmpty ? nil : history, rest: head.rest)
            return LoopRecording.midiCommands(passes, track: head.track, in: project, firstClip: clip)
        }
    }

    /// The take in `url`; nil when it is none, or its header does not hold.
    public static func read(_ url: URL) -> Take? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maximumBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return read(data)
    }

    static func read(_ data: Data) -> Take? {
        let bytes = [UInt8](data)
        guard bytes.count >= magic.count, Array(bytes[0..<magic.count]) == magic else { return nil }
        var at = magic.count
        var head: Head?
        var events: [LoopRecording.Event] = [], wraps: [Int64] = [], end: LoopRecording.Moment?
        var tempo: [(generation: UInt64, time: TimeConversion)] = []
        while let (kind, content, next) = nextBlock(bytes, at) {
            at = next
            switch kind {
            case .head:
                guard head == nil, let stored = try? JSONDecoder().decode(StoredHead.self, from: Data(content)),
                      let read = stored.head else { return nil }
                head = read
                end = read.start
            case .events:
                // Of a later build, or altered: what follows cannot be trusted to belong together.
                guard let read = unpacked(content) else { return finish(torn: true) }
                events += read
                if let last = read.last?.moment, last.played > end?.played ?? 0 { end = last }
            case .progress:
                guard let rate = head?.sampleRate, let read = try? JSONDecoder().decode(Progress.self, from: Data(content)),
                      let now = read.now.moment, read.wraps.allSatisfy(StoredMoment.holds) else { return finish(torn: true) }
                if now.played >= end?.played ?? 0 { end = now }
                wraps += read.wraps
                for entry in read.tempo {
                    guard let map = entry.tempoMap, entry.generation >= tempo.last?.generation ?? 0 else { return finish(torn: true) }
                    tempo.append((entry.generation, TimeConversion(tempoMap: map, sampleRate: rate)))
                }
            }
        }
        return finish(torn: at < bytes.count)

        func finish(torn: Bool) -> Take? {
            guard let head, let end else { return nil }
            return Take(head: head, events: events, wraps: wraps, history: .init(entries: tempo), end: end, isTorn: torn)
        }
    }

    // MARK: - Blocks

    private enum Kind: UInt8 { case head = 1, events = 2, progress = 3 }

    private static func block(_ kind: Kind, _ content: Data) -> Data {
        var data = Data([kind.rawValue])
        data.append(little: UInt32(content.count))
        data.append(content)
        var sum = ZipArchive.CRC32()
        sum.update(data)
        data.append(little: sum.checksum)
        return data
    }

    /// The whole, unbroken block at `at`; nil at the end, or where the crash tore it.
    private static func nextBlock(_ bytes: [UInt8], _ at: Int) -> (Kind, ArraySlice<UInt8>, Int)? {
        guard bytes.count - at >= 9, let kind = Kind(rawValue: bytes[at]) else { return nil }
        let length = Int(little(bytes, at + 1, 4)), start = at + 5
        guard length <= bytes.count - start - 4 else { return nil }
        var sum = ZipArchive.CRC32()
        sum.update(Data(bytes[at..<(start + length)]))
        guard UInt64(sum.checksum) == little(bytes, start + length, 4) else { return nil }
        return (kind, bytes[start..<(start + length)], start + length + 4)
    }

    private static func little(_ bytes: some RandomAccessCollection<UInt8>, _ at: Int, _ count: Int) -> UInt64 {
        var value: UInt64 = 0
        let first = bytes.index(bytes.startIndex, offsetBy: at)
        for offset in 0..<count { value |= UInt64(bytes[bytes.index(first, offsetBy: offset)]) << (8 * UInt64(offset)) }
        return value
    }

    private static let eventBytes = 41
    /// The kind of a bend that brings its own range is this plus the semitones, 1 … 96, so a row keeps its size.
    private static let rangedBend: UInt8 = 128

    private static func packed(_ events: [LoopRecording.Event]) -> Data {
        var data = Data(capacity: events.count * eventBytes)
        for event in events {
            data.append(little: event.moment.sample)
            data.append(little: event.moment.played)
            data.append(little: event.moment.generation)
            data.append(little: event.owner)
            data.append(contentsOf: [event.status, event.data1, event.data2, event.source])
            let (kind, value): (UInt8, UInt32) = switch event.noteControl {
            case nil: (0, 0)
            case .bend(let value, let range?)? where Note.PitchBend.rangeLimits.contains(range): (rangedBend + UInt8(range), value)
            case .bend(let value, _)?: (1, value)
            case .detach?: (2, 0)
            case .videoPadDisconnect?: (3, 0)
            }
            data.append(kind)
            data.append(little: value)
        }
        return data
    }

    private static func unpacked(_ content: ArraySlice<UInt8>) -> [LoopRecording.Event]? {
        guard content.count % eventBytes == 0 else { return nil }
        var events: [LoopRecording.Event] = []
        events.reserveCapacity(content.count / eventBytes)
        for at in stride(from: content.startIndex, to: content.endIndex, by: eventBytes) {
            let row = content[at..<(at + eventBytes)]
            let sample = Int64(bitPattern: little(row, 0, 8)), played = Int64(bitPattern: little(row, 8, 8))
            let data1 = row[at + 33], data2 = row[at + 34]
            guard StoredMoment.holds(sample), StoredMoment.holds(played), data1 < 128, data2 < 128 else { return nil }
            let control: LoopRecording.NoteControl?
            switch row[at + 36] {
            case 0: control = nil
            case 1: control = .bend(UInt32(truncatingIfNeeded: little(row, 37, 4)))
            case 2: control = .detach
            case 3: control = .videoPadDisconnect
            case let kind where kind > rangedBend && Note.PitchBend.rangeLimits.contains(Int(kind - rangedBend)):
                control = .bend(UInt32(truncatingIfNeeded: little(row, 37, 4)), range: Int(kind - rangedBend))
            default: return nil
            }
            events.append(.init(moment: .init(sample: sample, played: played, generation: little(row, 16, 8)),
                                status: row[at + 32], data1: data1, data2: data2, owner: little(row, 24, 8),
                                noteControl: control, source: row[at + 35]))
        }
        return events
    }

    // MARK: - What the blocks store

    // A song can come from somewhere else with such a file in it, so nothing here is taken as it stands.

    private struct StoredMoment: Codable {
        let sample: Int64, played: Int64, generation: UInt64
        init(_ moment: LoopRecording.Moment) {
            (sample, played, generation) = (moment.sample, moment.played, moment.generation)
        }
        /// Frames of about seven centuries at 192 kHz: sums of them do not overflow.
        static func holds(_ frames: Int64) -> Bool { frames >= 0 && frames < 1 << 52 }
        var moment: LoopRecording.Moment? {
            guard Self.holds(sample), Self.holds(played) else { return nil }
            return .init(sample: sample, played: played, generation: generation)
        }
    }

    private struct StoredTempo: Codable {
        let generation: UInt64, bpm: Double, changes: [TempoChange]
        init(generation: UInt64, map: TempoMap) {
            self.generation = generation
            bpm = map.segments.first?.bpm ?? Tempo.defaultBPM
            changes = zip(map.segments, map.segments.dropFirst()).map { before, segment in
                TempoChange(tick: segment.startTick, bpm: segment.bpm, curve: before.isRamp ? .linear : .step)
            }
        }
        var tempoMap: TempoMap? {
            guard ([bpm] + changes.map(\.bpm)).allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= 10_000 }),
                  changes.allSatisfy({ MusicalTime.holds($0.tick) }) else { return nil }
            return TempoMap(bpm: bpm, changes: changes)
        }
    }

    private struct Progress: Codable {
        let now: StoredMoment, wraps: [Int64], tempo: [StoredTempo]
    }

    private struct StoredHead: Codable {
        let track: TrackID, start: StoredMoment, latency: Int64, rest: Tick?, sampleRate: Double
        let loop: [Tick]?, videoPads: Bool, hostedInstrument: Bool, builtInSynth: Bool
        let tempo: StoredTempo, signature: TimeSignature, signatures: [TimeSignatureChange]

        init(_ head: Head) {
            track = head.track
            start = StoredMoment(head.start)
            latency = head.latency
            rest = head.rest
            sampleRate = head.sampleRate
            loop = head.loop.map { [$0.lowerBound, $0.upperBound] }
            videoPads = head.videoPads
            hostedInstrument = head.hostedInstrument
            builtInSynth = head.builtInSynth
            tempo = StoredTempo(generation: 0, map: head.tempo)
            signature = head.meter.segments.first?.signature ?? .common
            signatures = head.meter.segments.dropFirst().map { TimeSignatureChange(tick: $0.startTick, signature: $0.signature) }
        }

        var head: Head? {
            guard let start = start.moment, StoredMoment.holds(latency), sampleRate.isFinite,
                  (8_000...768_000).contains(sampleRate), rest.map(MusicalTime.holds) ?? true, signature.isValid,
                  signatures.allSatisfy({ MusicalTime.holds($0.tick) && $0.signature.isValid }),
                  let tempo = tempo.tempoMap else { return nil }
            var span: Range<Tick>?
            if let loop {
                guard loop.count == 2, loop.allSatisfy(MusicalTime.holds), loop[0] < loop[1] else { return nil }
                span = loop[0]..<loop[1]
            }
            return Head(track: track, start: start, latency: latency, rest: rest, sampleRate: sampleRate, loop: span,
                        videoPads: videoPads, hostedInstrument: hostedInstrument, builtInSynth: builtInSynth, tempo: tempo,
                        meter: MeterMap(signature: signature, changes: signatures))
        }
    }
}

private extension MusicalTime {
    static func holds(_ tick: Tick) -> Bool { tick >= 0 && tick <= maximumTick }
}

private extension Data {
    mutating func append(little value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
