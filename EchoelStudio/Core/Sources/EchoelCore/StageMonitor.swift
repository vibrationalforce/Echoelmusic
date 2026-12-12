import Foundation

/// The small read-only view of the song that the musician explicitly shares with one stage TV.
public struct StageMonitorSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let session: UUID
    public let sequence: UInt64
    public let title: String
    public let playing: Bool
    public let bpm: Double
    public let bar: Int64
    public let beat: Int64

    public init(session: UUID, sequence: UInt64, project: Project, tick: Tick, bpm: Double, playing: Bool,
                playedMeter: MeterMap? = nil) {
        version = 1
        self.session = session
        self.sequence = sequence
        title = String(project.name.prefix(128))
        self.playing = playing
        self.bpm = bpm
        // A guest follows the playing signature without editing the saved song.
        let position = TimelineGeometry.position(at: tick, meter: playedMeter ?? project.meterMap)
        bar = position.bar
        beat = position.beat
    }

    public var isValid: Bool {
        version == 1 && sequence > 0 && title.count <= 128 && Tempo.range.contains(bpm) && (1...MusicalTime.maximumTick + 1).contains(bar) && (1...32).contains(beat)
    }
}

/// The sender gives every chosen reference a sequence within its current connection. The name
/// contains no path or original file name. Both peers check the exact byte count.
public struct StageMovieTransfer: Equatable, Sendable {
    public static let maximumBytes = 256 * 1024 * 1024
    public let session: UUID
    public let sequence: UInt64
    public let bytes: Int

    public init?(session: UUID, sequence: UInt64, bytes: Int) {
        guard sequence > 0, (1...Self.maximumBytes).contains(bytes) else { return nil }
        self.session = session
        self.sequence = sequence
        self.bytes = bytes
    }

    public var name: String { "stage1_\(session.uuidString)_\(sequence)_\(bytes).mp4" }

    public init?(name: String) {
        guard name.hasSuffix(".mp4"), name.utf8.count < 100 else { return nil }
        let parts = name.dropLast(4).split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "stage1", let id = UUID(uuidString: String(parts[1])),
              let seq = UInt64(parts[2]), let size = Int(parts[3]) else { return nil }
        self.init(session: id, sequence: seq, bytes: size)
    }
}

/// Connection identity is local. Reconnecting the same named studio starts with a blank stage.
/// Wire state and file completions from the old connection can never populate it.
public struct StageMonitorFeed: Sendable {
    public private(set) var link: UUID?
    public private(set) var snapshot: StageMonitorSnapshot?
    private var movieSequence: UInt64 = 0
    public init() {}

    public mutating func connect(_ id: UUID) {
        guard link != id else { return }
        link = id
        snapshot = nil
        movieSequence = 0
    }

    @discardableResult public mutating func receive(_ update: StageMonitorSnapshot, on id: UUID) -> Bool {
        guard link == id, update.isValid else { return false }
        if let snapshot, snapshot.session != update.session || snapshot.sequence >= update.sequence { return false }
        snapshot = update
        return true
    }

    public mutating func receive(_ movie: StageMovieTransfer, actualBytes: Int, on id: UUID) -> Bool {
        guard link == id, snapshot?.session == movie.session, movie.sequence > movieSequence,
              movie.bytes == actualBytes else { return false }
        movieSequence = movie.sequence
        return true
    }

    @discardableResult public mutating func disconnect(_ id: UUID) -> Bool {
        guard link == id else { return false }
        self = Self()
        return true
    }
}

/// Stage playback reads a local, self-contained MP4. Check its container before handing it to
/// the player. Playlist text and tracks pointing at an outside file are outside this format.
public enum StageMovieFileFormat {
    private struct Box {
        let kind: String
        let content: Range<Int>
    }

    public static func accepts(_ url: URL, bytes: Int) -> Bool {
        guard url.isFileURL, (1...StageMovieTransfer.maximumBytes).contains(bytes),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == bytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count == bytes else { return false }
        func number(_ start: Int, _ length: Int) -> UInt64 {
            data[start..<(start + length)].reduce(0) { $0 << 8 | UInt64($1) }
        }
        func type(_ start: Int) -> String {
            String(decoding: data[start..<(start + 4)], as: UTF8.self)
        }
        var budget = 8_192
        func boxes(_ range: Range<Int>) -> [Box]? {
            var result = [Box](), start = range.lowerBound
            while start < range.upperBound {
                let remaining = range.upperBound - start
                guard remaining >= 8, budget > 0 else { return nil }
                budget -= 1
                let word = number(start, 4)
                let header = word == 1 ? 16 : 8
                guard remaining >= header else { return nil }
                let size = word == 1 ? number(start + 8, 8) : (word == 0 ? UInt64(remaining) : word)
                guard size >= header, size <= remaining else { return nil }
                let end = start + Int(size)
                result.append(Box(kind: type(start + 4), content: start + header..<end))
                start = end
            }
            return result
        }
        guard let top = boxes(0..<bytes), let first = top.first, first.kind == "ftyp", first.content.count >= 8,
              first.content.count <= 4096, first.content.count.isMultiple(of: 4),
              top.contains(where: { $0.kind == "mdat" && !$0.content.isEmpty }),
              let movie = top.first(where: { $0.kind == "moov" }), top.last(where: { $0.kind == "moov" })?.content == movie.content,
              let contents = boxes(movie.content),
              !contents.contains(where: { $0.kind == "rmra" }) else { return false }
        let brands = ["isom", "iso2", "iso3", "iso4", "iso5", "iso6", "iso7", "iso8", "iso9", "mp41", "mp42", "avc1", "M4V "]
        let major = first.content.lowerBound
        guard brands.contains(type(major)) || stride(from: major + 8, to: first.content.upperBound, by: 4)
            .contains(where: { brands.contains(type($0)) }) else { return false }
        let tracks = contents.filter { $0.kind == "trak" }
        guard !tracks.isEmpty else { return false }
        for track in tracks {
            var branch = track
            for kind in ["mdia", "minf", "dinf", "dref"] {
                guard let children = boxes(branch.content),
                      let child = children.first(where: { $0.kind == kind }),
                      children.last(where: { $0.kind == kind })?.content == child.content else { return false }
                branch = child
            }
            let start = branch.content.lowerBound
            guard branch.content.count >= 8, number(start, 4) == 0,
                  let entries = boxes(start + 8..<branch.content.upperBound), !entries.isEmpty,
                  number(start + 4, 4) == UInt64(entries.count),
                  entries.allSatisfy({ $0.kind == "url " && $0.content.count == 4 && number($0.content.lowerBound, 4) == 1 })
            else { return false }
        }
        return true
    }
}
