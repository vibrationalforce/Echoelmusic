import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// One workspace per review. Project audio is borrowed, previews and new media are
/// private until explicitly added. The tray limits are independent of the song budget.
struct FilmSoundSession: Sendable {
    typealias Failure = FilmSoundPlan.Failure

    struct Cue: Identifiable, Equatable, Sendable {
        let id = UUID()
        let time: Double
        var kind: FilmSoundKind
        var strength: Double
        var selection: MediaID?
        var enabled = true
        var shiftMS = 0

        init(_ suggestion: FilmPictureCue, selection: MediaID? = nil) {
            time = suggestion.seconds
            kind = suggestion.kind
            strength = suggestion.strength
            self.selection = selection
        }

        var mark: FilmPictureCue {
            .init(seconds: time + Double(shiftMS) / 1_000, kind: kind, strength: strength)
        }
    }

    struct Mix: Equatable, Sendable {
        var level = -18.0
        var protect = true
        var grid = false
        var spatial = false
    }

    let song: Project
    let generation: Int
    let revision: Int
    let package: URL?
    var sounds: [FilmSoundAsset] = []
    var cues: [Cue] = []
    var mix = Mix()

    mutating func add(_ asset: FilmSoundAsset) throws {
        if sounds.contains(where: { $0.id == asset.id }) { return }
        let bytes = sounds.filter(\.isNew).reduce(0) { $0 + $1.buffer.heldBytes }
        guard sounds.count < 64, !asset.isNew || bytes + asset.buffer.heldBytes <= 32 * 1_024 * 1_024
        else { throw Failure.capacity }
        sounds.append(asset)
    }

    func best(_ prompt: String) -> FilmSoundAsset? {
        sounds.max { FilmSoundAnalysis.score($0.features, prompt: prompt) <
                     FilmSoundAnalysis.score($1.features, prompt: prompt) }
    }

    /// Keep a bad match unassigned. A generated take is a separate, explicit choice.
    mutating func propose(_ marks: [FilmPictureCue]) throws {
        guard cues.count + marks.count <= FilmSoundExchange.cueLimit else { throw Failure.material }
        for mark in marks {
            let sound = best(mark.kind.rawValue)
            let score = sound.map { FilmSoundAnalysis.score($0.features, prompt: mark.kind.rawValue) } ?? 0
            cues.append(Cue(mark, selection: score >= 0.32 ? sound?.id : nil))
        }
        cues.sort { $0.time < $1.time }
    }

    func regions() throws -> [FilmSoundPlan.Region] {
        let events = try cues.filter(\.enabled).map { cue -> FilmSoundPlan.Event in
            guard let sound = sounds.first(where: { $0.id == cue.selection }) else { throw Failure.material }
            let sweep = cue.kind == .rise || cue.kind == .whoosh
            let anchor = sweep ? sound.features.peakSeconds : sound.features.onsetSeconds
            return .init(cue: cue.mark, file: sound.file, anchor: anchor, peak: sound.peak)
        }
        return try FilmSoundPlan.arrange(events, in: song, targetDB: mix.level,
                                         protectCaptions: mix.protect, beatGrid: mix.grid)
    }

    // All non-UI work runs outside the MainActor. Structured awaits keep cancellation.
    func analyzing(_ samples: [MediaID: SampleBuffer]) async throws -> Self {
        var result = self
        for file in song.media where file.kind == .audio && file.duration <= 8 {
            try Task.checkCancellation()
            if result.sounds.count >= 48 { break }
            guard !result.sounds.contains(where: { $0.id == file.id }), let buffer = samples[file.id],
                  let sound = FilmSoundAsset.existing(file, buffer: buffer) else { continue }
            try result.add(sound)
        }
        return result
    }

    func generatingMissing() async throws -> Self {
        var result = self
        var generated: [FilmSoundKind: MediaID] = [:]
        for (index, cue) in cues.enumerated() where cue.enabled && cue.selection == nil {
            if generated[cue.kind] == nil {
                let sound = try FilmSoundAsset.make(cue.kind, seed: UInt64(index + 1))
                try result.add(sound)
                generated[cue.kind] = sound.id
            }
            result.cues[index].selection = generated[cue.kind]
        }
        return result
    }

    func scanning(from start: Double) async throws -> Self {
        guard let package else { throw Failure.picture }
        let limit = start + 30
        let segments = VideoPlan.program(of: song).filter { $0.songEnd > start && $0.songSeconds < limit }
        guard !segments.isEmpty else { throw Failure.picture }
        var marks: [FilmPictureCue] = []
        // Retain visible edit boundaries even when the footage itself is static.
        // Bound both the number of readers opened and the duration they see.
        for segment in segments.prefix(24) {
            try Task.checkCancellation()
            if segment.songSeconds >= start && segment.songSeconds > 0 {
                marks.append(.init(seconds: segment.songSeconds, kind: .hit, strength: 1))
            }
            let begin = max(start, segment.songSeconds)
            let duration = min(30, min(limit, segment.songEnd) - begin)
            guard duration >= 0.1 else { continue }
            guard let file = song.mediaFile(segment.media), let url = file.url(in: package) else { throw Failure.picture }
            let source = max(0, segment.fileSeconds + (begin - segment.songSeconds))
            let found = try await FilmPictureScan.scan(url: url, start: source, duration: duration)
            marks += found.map { .init(seconds: begin + $0.seconds, kind: $0.kind, strength: $0.strength) }
        }
        var chosen: [FilmPictureCue] = []
        for mark in marks.sorted(by: { $0.strength > $1.strength }) {
            if cues.count + chosen.count == FilmSoundExchange.cueLimit { break }
            guard !cues.contains(where: { abs($0.mark.seconds - mark.seconds) < 0.25 }),
                  !chosen.contains(where: { abs($0.seconds - mark.seconds) < 0.25 }) else { continue }
            chosen.append(mark)
        }
        var result = self
        try result.propose(chosen)
        return result
    }

    static func localSound(_ url: URL) async throws -> FilmSoundAsset {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try FilmSoundAsset.read(url: url, name: url.deletingPathExtension().lastPathComponent, credit: nil)
    }

    static func sheet(_ url: URL) async throws -> [FilmPictureCue] {
        guard url.isFileURL else { throw FilmSoundExchange.Failure.format }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: FilmSoundExchange.byteLimit + 1) ?? Data()
        return try FilmSoundExchange.read(data)
    }

    static func generated(_ kind: FilmSoundKind, seed: UInt64) async throws -> FilmSoundAsset {
        try FilmSoundAsset.make(kind, seed: seed)
    }

    static func preview(_ asset: FilmSoundAsset, level: Double) async throws -> Data {
        try asset.audition(gainDB: min(12, level - 20 * log10(asset.peak)))
    }

    func render(_ regions: [FilmSoundPlan.Region], to url: URL) async throws {
        let samples = Dictionary(uniqueKeysWithValues: sounds.map { ($0.id, $0.buffer) })
        try FilmSoundStem.writeOfflineWAV(regions, song: song, samples: samples, spatial: mix.spatial, to: url)
    }

    func stage(_ regions: [FilmSoundPlan.Region], in folder: URL) async throws -> [AudioFileImport.Imported] {
        let needed = Set(regions.map(\.file.id))
        return try sounds.filter { $0.isNew && needed.contains($0.id) }.map { try $0.stage(in: folder) }
    }
}
