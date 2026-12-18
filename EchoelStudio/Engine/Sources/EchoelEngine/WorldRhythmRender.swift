import EchoelCore
import EchoelDSP
import Foundation

/// A proposal has a real, ordinary sampler buffer. Neither a track nor a file is created by
/// listening. Only a deliberate Add writes this exact buffer to a private staging package.
public struct WorldRhythmRender: Sendable {
    public let file: MediaFile
    public let buffer: SampleBuffer
    public let slices: [SampleSlice]

    public init(tone: Double) throws {
        var hits: [[Float]] = []
        for pitch in WorldKit.voices {
            try Task.checkCancellation()
            hits.append(WorldPercussion.bakeSample(note: pitch, tone: tone))
        }
        let kit = try WorldKit(samples: hits)
        guard let sample = SampleBuffer(samples: kit.samples, sampleRate: WorldKit.sampleRate)
        else { throw SampleBuffer.OutOfMemory() }
        let id = MediaID()
        file = MediaFile(id: id, name: "World Percussion", path: WorldKit.path(audio: id),
                         frameCount: sample.frameCount, sampleRate: sample.sampleRate)
        buffer = sample
        slices = kit.slices
    }

    public func commands(clip: Clip, at start: Tick, track: TrackID, body: Bool,
                         spatial: Bool, expression: Bool) throws -> [Command] {
        try WorldKit.commands(file: file, slices: slices, clip: clip, at: start, track: track,
                              body: body, spatial: spatial, expression: expression)
    }

    public func write(in staging: URL) throws {
        try Task.checkCancellation()
        guard let url = file.url(in: staging), url.isFileURL else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        let writer = try WAVWriter(url: url, sampleRate: file.sampleRate, bitDepth: .float32, channels: 1)
        try buffer.withFrames { frames in
            guard let base = frames.baseAddress else { throw CocoaError(.fileWriteUnknown) }
            for start in stride(from: 0, to: frames.count, by: 4_096) {
                try Task.checkCancellation()
                try writer.append(left: base + start, right: base + start, count: min(4_096, frames.count - start))
            }
        }
        try writer.finish()
    }

    /// The local preview follows the chosen tempo and uses the same sampler, curves and slices.
    /// No song bus, live readings, effects, external instruments or recording enter this render.
    public func audition(clip: Clip, bpm: Double, spatial: Bool, expression: Bool) throws -> SampleBuffer {
        try Task.checkCancellation()
        guard Tempo.range.contains(bpm), bpm.isFinite else { throw CommandError.invalidValue(parameter: "tempo", reason: "outside the supported range") }
        var song = Project(tempo: bpm)
        let batch = try commands(clip: clip, at: 0, track: TrackID(), body: false,
                                 spatial: spatial, expression: expression)
        for command in batch { try command.apply(to: &song) }
        let time = TimeConversion(bpm: bpm, sampleRate: WorldKit.sampleRate)
        let count = min(Int64(SketchAudition.maximumFrames), time.sample(at: clip.length) + 36_000)
        let audio = OfflineRender.render(song, sampleRate: WorldKit.sampleRate, samples: [file.id: buffer],
                                         frameCount: Int(count), headphoneSpatial: spatial)
        try Task.checkCancellation()
        guard let take = SketchAudition.listenable(audio) else { throw CocoaError(.fileReadCorruptFile) }
        return take
    }

    /// Serialize renders per app. A cancellation removes pending work before it can audition.
    public actor Worker {
        public func prepare(tone: Double, in staging: URL) throws -> WorldRhythmRender {
            let kit = try WorldRhythmRender(tone: tone)
            try kit.write(in: staging)
            return kit
        }

        public func listen(clip: Clip, bpm: Double, tone: Double, spatial: Bool, expression: Bool) throws -> SampleBuffer {
            let kit = try WorldRhythmRender(tone: tone)
            return try kit.audition(clip: clip, bpm: bpm, spatial: spatial, expression: expression)
        }
    }

    public static let worker = Worker()
}
