import Foundation

/// The single portable .echoel.json take written by Project.sharedDocumentData in 10.79.
/// The local session envelope is a different format, handled by LegacySong on app upgrade.
public struct LegacySharedTake: Sendable {
    public let project: Project
    public let report: String
    public static let reportFilename = "Migration.txt"

    public enum ImportError: LocalizedError {
        case wrongDocument, newerVersion, invalidPerformance, noAudibleNotes, tooLarge

        public var errorDescription: String? {
            switch self {
            case .wrongDocument: "Choose a single .echoel.json take shared from Echoelmusic 10.79."
            case .newerVersion: "This take uses a different schema version. Its original file is intact."
            case .invalidPerformance: "This take has invalid timing, pitch, note identities or levels. No song was created."
            case .noAudibleNotes: "This take contains no supported audible melody notes. Drum grids or one pre-mix bar alone cannot be imported."
            case .tooLarge: "This take exceeds the song document size limit."
            }
        }
    }

    private struct Take: Decodable {
        let id: UUID
        let schemaVersion: Int
        let name: String
        let savedAt: Date
        let artist: String
        let bpm: Double
        let keyRoot: Int
        let scaleRaw: String
        let loopBars: Int
        let a4Hz: Double
        let toneSystemID: String?
        let notes: [LegacyTake.Event]
        let rawTake: LegacySong.Lenient<LegacyTake.Composed>?
        let drumSteps: [[Bool]]
        let drumAccents: [[Bool]]
        let patch: Patch
        struct Patch: Decodable { let name: String }
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    private struct Fields: Decodable {
        let names: Set<String>
        init(from decoder: any Decoder) throws {
            names = Set(try decoder.container(keyedBy: Key.self).allKeys.map(\.stringValue))
        }
    }

    public init(contentsOf url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard data.count <= ProjectCodec.maximumDocumentBytes - chunk.count else { throw ImportError.tooLarge }
            data.append(chunk)
        }
        try self.init(data: data)
    }

    public init(data: Data) throws {
        guard data.count <= ProjectCodec.maximumDocumentBytes else { throw ImportError.tooLarge }
        let decoder = JSONDecoder()
        guard let fields = try? decoder.decode(Fields.self, from: data).names,
              fields.isSuperset(of: ["schemaVersion", "notes", "patch", "drumSteps", "styleRaw", "modeRaw"]),
              !fields.contains("session") else { throw ImportError.wrongDocument }
        struct Version: Decodable { let schemaVersion: Int }
        guard try decoder.decode(Version.self, from: data).schemaVersion == 1 else { throw ImportError.newerVersion }
        let take = try decoder.decode(Take.self, from: data)
        // Several composed bars are the take; the notes beside them are the one bar that sounded.
        let bars = take.rawTake?.value?.events ?? []
        let composed = LegacyTake.arrangement(of: bars, sounding: take.notes)
        let events = composed ?? take.notes
        let barCount = composed == nil ? take.loopBars : max(take.loopBars, bars.count)
        let (nominalLength, overflow) = Tick(barCount).multipliedReportingOverflow(by: MusicalTime.ticksPerQuarter * 4)
        guard !overflow, (1...MusicalTime.maximumTick).contains(nominalLength),
              Tempo.range.contains(take.bpm), MusicalContext.rootRange.contains(take.keyRoot) else { throw ImportError.invalidPerformance }
        var song = Project()
        try Command.renameProject(name: LegacySong.safeName(take.name, fallback: "Earlier Take")).apply(to: &song)
        try Command.setTempo(bpm: take.bpm).apply(to: &song)
        try Command.setKeyRoot(take.keyRoot).apply(to: &song)
        var details: [String] = []
        if let scale = LegacySong.scale(named: take.scaleRaw) {
            try Command.setScale(scale).apply(to: &song)
            details.append("Scale: \(scale.title).")
        } else {
            details.append("Unmapped scale: \(take.scaleRaw). The Studio default scale is in use.")
        }
        if MusicalContext.concertPitchRange.contains(take.a4Hz) {
            try Command.setConcertPitch(hertz: take.a4Hz).apply(to: &song)
            details.append("Concert pitch: \(take.a4Hz) Hz.")
        } else {
            details.append("Concert pitch \(take.a4Hz) Hz is outside Studio's range. Studio uses its default.")
        }
        if let id = take.toneSystemID, TuningSystem.library.contains(where: { $0.id == id }) {
            try Command.setTuning(id: id).apply(to: &song)
            details.append("Tuning: \(id).")
        } else {
            details.append("Original tuning: \(take.toneSystemID ?? "unspecified"). Studio uses twelve equal steps.")
        }

        var tracks = LegacyTake(length: nominalLength)
        var ids: Set<UUID> = []
        var silent = 0
        for event in events {
            guard ids.insert(event.id).inserted else { throw ImportError.invalidPerformance }
            switch tracks.add(event) {
            case .placed: break
            case .silent: silent += 1
            case .impossible: throw ImportError.invalidPerformance
            }
        }
        guard !tracks.parts.isEmpty else { throw ImportError.noAudibleNotes }
        try tracks.place(in: &song)
        try song.validate()
        project = song
        // Inventory the selected file itself, including fields a future writer might add.
        var mapped: Set<String> = ["schemaVersion", "name", "bpm", "keyRoot", "scaleRaw", "a4Hz", "toneSystemID", "loopBars", "notes"]
        if composed != nil { mapped.insert("rawTake") }
        let notMapped = fields.subtracting(mapped).sorted().joined(separator: ", ")
        let hits = take.drumSteps.reduce(0) { $0 + $1.filter { $0 }.count }
        let accents = take.drumAccents.reduce(0) { $0 + $1.filter { $0 }.count }
        let creator = take.artist.isEmpty ? "No artist was recorded." : "Original artist: \(take.artist)."
        report = ([
            "Imported \(events.count - silent) notes on \(tracks.parts.count) role tracks. Name: \(song.name). Tempo: \(take.bpm) BPM. Root: \(take.keyRoot).",
            "\(creator) Original save date: \(take.savedAt.ISO8601Format()).",
            "Pitch, note identity, start and duration retained (480 to 960 ticks per quarter). Audible velocities mapped to 1–127 as in the earlier MIDI exporter. Silent notes skipped: \(silent).",
            "Original loop: \(take.loopBars) four-beat bars. Clips start at tick 0 and last \(tracks.length) Studio ticks, including any notes extending beyond the loop.",
        ] + details + [
            composed == nil ? "The bar that sounded was imported. Pre-mix bars are not recreated."
                : "The \(bars.count) composed bars follow one another, each role at the level it had in the bar that sounded.",
            "Each role uses Studio's default synth. Original patch “\(take.patch.name)”, mix character and composer settings are not recreated.",
            "Drum grid omitted. Active steps: \(hits). Accent flags: \(accents). Notes with omitted play operators: \(events.filter(\.hasOperators).count). Notes with omitted MPE overrides: \(events.filter(\.hasMPE).count). Imported notes play at their written pitches and times.",
            "Source fields without separate Studio settings: \(notMapped). Take ID: \(take.id.uuidString).",
            "The earlier app kept the song around a take and its media out of shared files. The original file is untouched."
        ]).joined(separator: "\n")
    }

    /// Stage the report and song together. Publish the complete package under a collision-free
    /// name; the source URL is never a write target, even on a retry or a disk error.
    public func save(in library: ProjectLibrary) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: library.directory, withIntermediateDirectories: true)
        let staging = library.directory.appendingPathComponent(".take-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        try library.write(project, to: staging)
        try Data(report.utf8).write(to: staging.appendingPathComponent(Self.reportFilename), options: .atomic)
        for _ in 0..<100 {
            let target = library.newURL(for: project.name)
            do {
                try manager.moveItem(at: staging, to: target)
                return target
            } catch {
                guard manager.fileExists(atPath: target.path) else { throw error }
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
