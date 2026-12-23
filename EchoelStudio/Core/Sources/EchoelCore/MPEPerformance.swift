import Foundation

/// The original MIDI 1.0 performance alongside an editable take. A standard format-0 file
/// retains member channels, including pressure, and orders simultaneous events as received.
public struct MPEPerformance: Sendable {
    public enum CaptureError: Error { case tooLong, invalidRate }
    public static let maximumEvents = 262_144
    public static let maximumBytes = 4 * 1024 * 1024
    // A normal stop can append up to 128 note-offs and three pedal releases per channel.
    private static let maximumFileEvents = maximumEvents + 16 * (128 + 3)
    private struct Played: Sendable {
        let source: UInt64
        let frame: Int64
        let status: UInt8
        let first: UInt8
        let second: UInt8
    }
    private var events: [Played] = []
    private var source: UInt64?
    private var disconnectedAt: Int64?
    private var overflow = false

    public init() {}

    /// The first member-channel strike selects one input. Retain its setup messages before
    /// the strike; a second keyboard cannot move or release that controller's notes.
    public mutating func receive(source incoming: UInt64, frame: Int64, status: UInt8, _ first: UInt8, _ second: UInt8) {
        let kind = status & 0xf0
        guard !overflow, disconnectedAt == nil, source == nil || source == incoming, frame >= 0, first < 128, second < 128,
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
        // Synthesise releases at export, outside the capture budget. Even a full
        // take must survive unplugging and late callbacks must not restart it.
        guard source == incoming, disconnectedAt == nil else { return }
        disconnectedAt = max(0, frame)
    }

    /// The captured clock never jumps at an arrangement loop. A fixed 120 BPM and 960 PPQ
    /// encode wall time to the nearest 0.521 ms, independent of later tempo edits.
    public func file(from start: Int64, until end: Int64, sampleRate: Double) throws -> Data? {
        guard !overflow else { throw CaptureError.tooLong }
        guard let source else { return nil }
        guard start >= 0, end >= start, MediaFile.sampleRateRange.contains(sampleRate) else { throw CaptureError.invalidRate }
        let resolution = 1_920.0 / sampleRate
        guard Double(end - start) * resolution < Double(0x0fff_ffff) else { throw CaptureError.tooLong }
        let stop = max(start, min(end, disconnectedAt ?? end))
        func tick(_ frame: Int64) -> Tick { Tick((Double(min(max(frame, start), stop) - start) * resolution).rounded()) }
        var body: [MIDIFile.Event] = [.init(tick: 0, bytes: [0xff, 0x51, 3, 7, 0xa1, 0x20])]
        var held = Array(repeating: [UInt8: Int](), count: 16)
        var pedals = Array(repeating: Set<UInt8>(), count: 16)
        // Compute outstanding releases in playback order, not callback order.
        // Stable sorting keeps simultaneous strikes and gestures in wire order.
        for event in events.sorted(by: { $0.frame < $1.frame }) where event.source == source {
            let channel = Int(event.status & 15), kind = event.status & 0xf0
            let key = event.first
            if kind == 0x90 && event.second != 0 {
                held[channel][key, default: 0] += 1
            } else if kind == 0x80 || kind == 0x90 {
                if let count = held[channel][key] { held[channel][key] = count == 1 ? nil : count - 1 }
            } else if kind == 0xb0 {
                switch key {
                case 64, 66, 69:
                    if event.second >= 64 { pedals[channel].insert(key) } else { pedals[channel].remove(key) }
                case 120, 123: held[channel].removeAll()
                case 121: pedals[channel].removeAll()
                default: break
                }
            }
            let bytes = kind == 0xd0 ? [event.status, event.first] : [event.status, event.first, event.second]
            body.append(.init(tick: tick(event.frame), bytes: bytes))
        }
        let finalTick = tick(stop)
        if disconnectedAt != nil {
            // Preserve the existing all-channel safety sweep on source loss.
            // Release any additional holds before All Notes Off on that channel.
            for channel in pedals.indices {
                let status = 0xb0 | UInt8(channel)
                pedals[channel].insert(64)
                for cc in pedals[channel].sorted() {
                    body.append(.init(tick: finalTick, bytes: [status, cc, 0]))
                }
                body.append(.init(tick: finalTick, bytes: [status, 123, 0]))
            }
        } else {
            for channel in held.indices {
                // Retriggers can leave several outstanding strikes on the same key.
                // Bound synthetic events even for a controller that never releases.
                if held[channel].values.reduce(0, +) > 128 {
                    body.append(.init(tick: finalTick, bytes: [0xb0 | UInt8(channel), 123, 0]))
                    continue
                }
                for (key, count) in held[channel].sorted(by: { $0.key < $1.key }) {
                    for _ in 0..<count {
                        body.append(.init(tick: finalTick, bytes: [0x80 | UInt8(channel), key, 0]))
                    }
                }
            }
            for channel in pedals.indices {
                for cc in pedals[channel].sorted() {
                    body.append(.init(tick: finalTick, bytes: [0xb0 | UInt8(channel), cc, 0]))
                }
            }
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
                  events.count < maximumFileEvents else { throw invalid }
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
