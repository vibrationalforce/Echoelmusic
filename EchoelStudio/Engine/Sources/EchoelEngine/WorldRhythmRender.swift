import EchoelCore
import EchoelDSP
import Foundation

/// A proposal has a real, ordinary sampler buffer. Neither a track nor a file is created by
/// listening. Only a deliberate Add writes this exact buffer to a private staging package.
public struct WorldRhythmRender: Sendable {
    public let file: MediaFile
    public let buffer: SampleBuffer
    public let slices: [SampleSlice]
    private let breakBeat: Bool

    public init(tone: Double, breakBeat: Bool = false) throws {
        self.breakBeat = breakBeat
        var hits: [[Float]] = []
        for pitch in WorldKit.voices {
            try Task.checkCancellation()
            var hit = WorldPercussion.bakeSample(note: pitch, tone: tone)
            if breakBeat { Self.layerDrum(on: &hit, pitch: pitch) }
            hits.append(hit)
        }
        let kit = try WorldKit(samples: hits)
        guard let sample = SampleBuffer(samples: kit.samples, sampleRate: WorldKit.sampleRate)
        else { throw SampleBuffer.OutOfMemory() }
        let id = MediaID()
        file = MediaFile(id: id, name: breakBeat ? "Break Beat" : "World Percussion", path: WorldKit.path(audio: id),
                         frameCount: sample.frameCount, sampleRate: sample.sampleRate)
        buffer = sample
        slices = kit.slices
    }

    /// Bake the acoustic and electronic attacks into the same ordinary slice. The drum
    /// synthesis never runs in the sampler callback and does not cost another live voice.
    private static func layerDrum(on hit: inout [Float], pitch: Int) {
        let note: UInt8
        let mix: Float
        let peak: Float
        var drums = DrumKit(sampleRate: Float(WorldKit.sampleRate))
        switch pitch {
        case 62: // Slap and shell
            note = 38; mix = 0.68; peak = 0.68
            drums.setSnareModel(.shell)
            drums.setSound(.init(tune: -1, decay: 0.75), for: .snare)
        case 64: // Dum and kick
            note = 36; mix = 0.82; peak = 0.78
            drums.setKickModel(.punch)
            drums.setSound(.init(decay: 0.78), for: .kick)
        case 65: // Shaker and metal hat
            note = 42; mix = 0.48; peak = 0.40
            drums.setHatModel(.metal)
            drums.setSound(.init(tune: 1, decay: 0.8), for: .closedHat)
        default:
            return
        }
        var layer = [Float](repeating: 0, count: hit.count)
        drums.noteOn(pitch: note, velocity: 116)
        layer.withUnsafeMutableBufferPointer { drums.render(into: $0) }
        var maximum: Float = 0
        for frame in hit.indices {
            let edge = min(1, Float(frame) / 18, Float(hit.count - 1 - frame) / 960)
            hit[frame] = (1 - mix) * hit[frame] + mix * layer[frame] * edge * edge * (3 - 2 * edge)
            maximum = max(maximum, abs(hit[frame]))
        }
        if maximum > 0 {
            let gain = peak / maximum
            for frame in hit.indices { hit[frame] *= gain }
        }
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
        // The break ends on the bar boundary. Allow its full eight bars at 150 BPM,
        // keeping a fixed preview budget even for much slower projects.
        let frames = time.sample(at: clip.length)
        let count = breakBeat ? min(614_400, frames) : min(Int64(SketchAudition.maximumFrames), frames + 36_000)
        let audio = OfflineRender.render(song, sampleRate: WorldKit.sampleRate, samples: [file.id: buffer],
                                         frameCount: Int(count), headphoneSpatial: spatial)
        try Task.checkCancellation()
        guard let take = SketchAudition.listenable(audio) else { throw CocoaError(.fileReadCorruptFile) }
        return take
    }

    /// Serialize renders per app. A cancellation removes pending work before it can audition.
    public actor Worker {
        public func prepare(tone: Double, in staging: URL, breakBeat: Bool = false) throws -> WorldRhythmRender {
            let kit = try WorldRhythmRender(tone: tone, breakBeat: breakBeat)
            try kit.write(in: staging)
            return kit
        }

        public func listen(clip: Clip, bpm: Double, tone: Double, spatial: Bool, expression: Bool,
                           breakBeat: Bool = false) throws -> SampleBuffer {
            let kit = try WorldRhythmRender(tone: tone, breakBeat: breakBeat)
            return try kit.audition(clip: clip, bpm: bpm, spatial: spatial, expression: expression)
        }
    }

    public static let worker = Worker()
}
