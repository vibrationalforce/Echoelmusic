import Foundation

/// The original MIDI 1.0 performance alongside an editable take. A standard format-0 file
/// retains member channels, including pressure, and orders simultaneous events as received.
public struct MPEPerformance: Sendable {
    public enum CaptureError: Error { case tooLong, invalidRate }
    public static let maximumEvents = 262_144
    public static let maximumBytes = 4 * 1024 * 1024
    private struct Played: Sendable {
        let source: UInt64
        let frame: Int64
        let status: UInt8
        let first: UInt8
        let second: UInt8
    }
    private var events: [Played] = []
    private var source: UInt64?
    private var overflow = false

    public init() {}

    /// The first member-channel strike selects one input. Retain its setup messages before
    /// the strike; a second keyboard cannot move or release that controller's notes.
    public mutating func receive(source incoming: UInt64, frame: Int64, status: UInt8, _ first: UInt8, _ second: UInt8) {
        let kind = status & 0xf0
        guard !overflow, source == nil || source == incoming, frame >= 0, first < 128, second < 128,
              [0x80, 0x90, 0xa0, 0xb0, 0xd0, 0xe0].contains(kind) else { return }
        if source == nil, kind == 0x90, status & 15 != 0, second > 0 {
            source = incoming
            events.removeAll { $0.source != incoming }
        }
        guard events.count < Self.maximumEvents else {
            events.removeAll()
            overflow = true
            return
        }
        events.append(Played(source: incoming, frame: frame, status: status, first: first, second: second))
    }

    public mutating func disconnected(_ incoming: UInt64, at frame: Int64) {
        guard source == incoming else { return }
        for channel in UInt8(0)...15 {
            receive(source: incoming, frame: frame, status: 0xb0 | channel, 64, 0)
            receive(source: incoming, frame: frame, status: 0xb0 | channel, 123, 0)
        }
    }

    /// The captured clock never jumps at an arrangement loop. A fixed 120 BPM and 960 PPQ
    /// encode wall time to the nearest 0.521 ms, independent of later tempo edits.
    public func file(from start: Int64, until end: Int64, sampleRate: Double) throws -> Data? {
        guard !overflow else { throw CaptureError.tooLong }
        guard let source else { return nil }
        guard start >= 0, end >= start, MediaFile.sampleRateRange.contains(sampleRate) else { throw CaptureError.invalidRate }
        let resolution = 1_920.0 / sampleRate
        guard Double(end - start) * resolution < Double(0x0fff_ffff) else { throw CaptureError.tooLong }
        func tick(_ frame: Int64) -> Tick { Tick((Double(min(max(frame, start), end) - start) * resolution).rounded()) }
        var body: [MIDIFile.Event] = [.init(tick: 0, bytes: [0xff, 0x51, 3, 7, 0xa1, 0x20])]
        var held = Set<Int>()
        var pedalled = Set<UInt8>()
        for event in events where event.source == source {
            let channel = event.status & 15, kind = event.status & 0xf0
            let key = Int(channel) * 128 + Int(event.first)
            if kind == 0x90 && event.second != 0 { held.insert(key) }
            if kind == 0x80 || kind == 0x90 && event.second == 0 { held.remove(key) }
            if kind == 0xb0 {
                if event.first == 64 {
                    if event.second >= 64 { pedalled.insert(channel) } else { pedalled.remove(channel) }
                }
                if event.first == 120 || event.first == 123 { held = held.filter { $0 / 128 != Int(channel) } }
                if event.first == 121 { pedalled.remove(channel) }
            }
            let bytes = kind == 0xd0 ? [event.status, event.first] : [event.status, event.first, event.second]
            body.append(.init(tick: tick(event.frame), bytes: bytes))
        }
        for key in held.sorted() {
            body.append(.init(tick: tick(end), bytes: [0x80 | UInt8(key / 128), UInt8(key % 128), 0]))
        }
        for channel in pedalled.sorted() {
            body.append(.init(tick: tick(end), bytes: [0xb0 | channel, 64, 0]))
        }
        // 960 ticks per quarter, 0x03c0. Every message writes its own status byte.
        var data = Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 3, 192])
        MIDIFile.chunk(body, to: &data)
        return data
    }

    public struct Message: Equatable, Sendable {
        /// Start of the original MIDI channel message, after its variable-length delta.
        let statusOffset: Int
        public let tick: Int
        public let status: UInt8
        public let first: UInt8
        public let second: UInt8
        public var seconds: Double { Double(tick) / 1_920 }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            (lhs.tick, lhs.status, lhs.first, lhs.second) == (rhs.tick, rhs.status, rhs.first, rhs.second)
        }
    }

    /// Read only the bounded single-track MIDI subset the recorder writes. A received song
    /// cannot turn an audition into SysEx, additional tracks, file data or an arbitrary tempo.
    public static func messages(in data: Data) throws -> [Message] {
        let invalid = CocoaError(.fileReadCorruptFile)
        let header: [UInt8] = [77,84,104,100,0,0,0,6,0,0,0,1,3,192,77,84,114,107]
        guard (33...maximumBytes).contains(data.count), data.prefix(18).elementsEqual(header) else { throw invalid }
        let bytes = Array(data)
        let length = bytes[18..<22].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length == UInt32(bytes.count - 22), bytes[22..<29].elementsEqual([0,255,81,3,7,161,32]) else { throw invalid }
        var i = 29, tick = 0
        var events: [Message] = []
        while i < bytes.count {
            var delta = 0, n = 0
            while true {
                guard i < bytes.count, n < 4 else { throw invalid }
                let byte = bytes[i]
                i += 1
                n += 1
                delta = delta * 128 + Int(byte & 127)
                if byte < 128 { break }
            }
            tick += delta
            guard tick <= 0x0fff_ffff, i < bytes.count else { throw invalid }
            let statusOffset = i
            let status = bytes[i]
            i += 1
            if status == 0xff {
                guard i + 2 == bytes.count, bytes[i] == 0x2f, bytes[i+1] == 0, !events.isEmpty else { throw invalid }
                return events
            }
            let kind = status & 0xf0
            guard [0x80, 0x90, 0xa0, 0xb0, 0xd0, 0xe0].contains(kind), i < bytes.count,
                  events.count < maximumEvents + 2_064 else { throw invalid }
            let first = bytes[i]
            i += 1
            var second: UInt8 = 0
            if kind != 0xd0 {
                guard i < bytes.count else { throw invalid }
                second = bytes[i]
                i += 1
            }
            guard first < 128, second < 128 else { throw invalid }
            events.append(Message(statusOffset: statusOffset, tick: tick, status: status, first: first, second: second))
        }
        throw invalid
    }

    /// Files belong to clip IDs, so renaming a clip keeps its original and an undone clip
    /// has no shareable performance. The same path confinement as all package media applies.
    public enum Format: String, Sendable, CaseIterable { case midi1 = "mid", midi2 = "midi2" }

    public static func url(for clip: ClipID, in package: URL, format: Format = .midi1) -> URL? {
        let path = "Media/MPE/\(clip.description).\(format.rawValue)"
        return MediaFile(name: "MPE", path: path, frameCount: 1, sampleRate: 48_000).url(in: package)
    }

    public static func savedClips(in project: Project, package: URL?, format: Format = .midi1) -> Set<ClipID> {
        guard let package else { return [] }
        let index = MediaFile(name: "MPE", path: "Media/MPE", frameCount: 1, sampleRate: 48_000)
        guard let directory = index.url(in: package),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        let files = Set(names)
        return Set(project.tracks.flatMap(\.clips).compactMap { clip in
            guard files.contains(clip.id.description + "." + format.rawValue), let file = url(for: clip.id, in: package, format: format),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return clip.id
        })
    }

    public static func save(_ data: Data, for clip: ClipID, in package: URL, format: Format = .midi1) throws {
        guard data.count <= maximumBytes, let file = url(for: clip, in: package, format: format) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic])
    }
}
