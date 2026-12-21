import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// A proposal owns its immutable audio before any file joins the song. Analysis,
/// audition and the eventual project edit all refer to this same take.
struct FilmSoundAsset: Identifiable, Sendable {
    let file: MediaFile
    let buffer: SampleBuffer
    let features: FilmSoundFeatures
    let peak: Double
    let isNew: Bool
    let credit: String?

    var id: MediaID { file.id }
    var name: String { file.name }

    private static let maximumFrames = 768_000
    private static let maximumSeconds = 8.0

    private enum Failure: String, LocalizedError {
        case local = "Choose a local audio file up to 16 MiB."
        case material = "Choose a sound with a clear signal, up to 8 seconds and 768,000 frames at 8–192 kHz."
        case staging = "The sound could not be staged. The song is unchanged."
        case gain = "Choose a valid preview level."
        var errorDescription: String? { rawValue }
    }

    static func existing(_ file: MediaFile, buffer: SampleBuffer) -> Self? {
        Self(file: file, buffer: buffer, isNew: false, credit: nil)
    }

    static func read(url: URL, name: String, credit: String?) throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw Failure.local }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, (1...16_777_216).contains(bytes) else { throw Failure.local }
        let sample = try AudioFileImport.decode(url, maximumSeconds: maximumSeconds, maximumFrames: maximumFrames)
        try Task.checkCancellation()
        return try prepared(sample, name: name, credit: credit)
    }

    static func make(_ kind: FilmSoundKind, seed: UInt64) throws -> Self {
        try Task.checkCancellation()
        let mono = FilmSoundAnalysis.synthesize(kind, seed: seed, rate: 48_000)
        guard let sample = SampleBuffer(samples: mono, sampleRate: 48_000) else { throw Failure.material }
        return try prepared(sample, name: "SFX \(kind.rawValue) \(seed)", credit: nil)
    }

    private static func prepared(_ source: SampleBuffer, name: String, credit: String?) throws -> Self {
        // The studio transport softens the first 64 output frames. A short silent
        // leader keeps an immediate attack clear of that fade without shifting the
        // measured cue. Do not copy song assets or change existing regions.
        let sample = try withLeader(source)
        let clean = name.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined(separator: " ")
        let id = MediaID()
        let file = MediaFile(id: id, name: Names.derived(clean, suffix: ""),
                             path: "\(MediaFile.directory)/\(id).wav", frameCount: sample.frameCount,
                             sampleRate: sample.sampleRate)
        guard let asset = Self(file: file, buffer: sample, isNew: true, credit: credit) else { throw Failure.material }
        return asset
    }

    private static func withLeader(_ source: SampleBuffer) throws -> SampleBuffer {
        let rate = source.sampleRate
        guard (8_000...192_000).contains(rate), source.frameCount > 0 else { throw Failure.material }
        let count = Int(ceil(rate * 0.003))
        let frames = source.frameCount + count
        guard frames <= maximumFrames, Double(frames) <= maximumSeconds * rate else { return source }
        let channels = source.channelCount
        guard let padded = try SampleBuffer(capacity: frames, channels: channels, sampleRate: rate, fill: { output in
            for index in 0..<(count * channels) { output[index] = 0 }
            source.withFrames { values in
                for index in values.indices { output[count * channels + index] = values[index] }
            }
            return frames
        }) else { throw Failure.material }
        return padded
    }

    private init?(file: MediaFile, buffer: SampleBuffer, isNew: Bool, credit: String?) {
        guard file.kind == .audio, file.frameCount == buffer.frameCount, file.sampleRate == buffer.sampleRate,
              (2...Self.maximumFrames).contains(file.frameCount), file.duration <= Self.maximumSeconds,
              (8_000.0...192_000.0).contains(file.sampleRate), file.sampleRate.rounded() == file.sampleRate,
              (1...2).contains(buffer.channelCount) else { return nil }

        // Analyse the more energetic side instead of collapsing opposite-polarity
        // transients. The peak bound always includes both channels, even a lone spike.
        var strongest: FilmSoundFeatures?
        var maximum: Float = 0
        buffer.withFrames { values in
            var mono = [Float](repeating: 0, count: buffer.frameCount)
            for channel in 0..<buffer.channelCount {
                for frame in mono.indices {
                    let sample = values[frame * buffer.channelCount + channel]
                    mono[frame] = sample
                    maximum = max(maximum, abs(sample))
                }
                if let measured = FilmSoundAnalysis.measure(mono, rate: buffer.sampleRate),
                   measured.rms > (strongest?.rms ?? 0) { strongest = measured }
            }
        }
        // Reject malformed float files with extreme values before a mono
        // downmix or an unattenuated media-browser preview can overflow.
        guard let strongest, maximum > 0, maximum <= 32 else { return nil }
        self.file = file
        self.buffer = buffer
        self.features = strongest
        self.peak = Double(maximum)
        self.isNew = isNew
        self.credit = credit
    }

    /// The caller commits the entire private staging directory or discards it.
    /// Keep a mono take mono, and preserve the original float samples on both sides.
    func stage(in folder: URL) throws -> AudioFileImport.Imported {
        try Task.checkCancellation()
        guard isNew, folder.isFileURL, let url = file.url(in: folder),
              !FileManager.default.fileExists(atPath: url.path) else { throw Failure.staging }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let writer = try WAVWriter(url: url, sampleRate: file.sampleRate, bitDepth: .float32, channels: buffer.channelCount)
            let (left, right) = channels(gain: 1)
            try left.withUnsafeBufferPointer { a in
                try right.withUnsafeBufferPointer { b in
                    guard let l = a.baseAddress, let r = b.baseAddress else { throw Failure.staging }
                    for frame in stride(from: 0, to: file.frameCount, by: 4_096) {
                        try Task.checkCancellation()
                        try writer.append(left: l + frame, right: r + frame, count: min(4_096, file.frameCount - frame))
                    }
                }
            }
            try writer.finish(sourceNote: credit)
            try Task.checkCancellation()
            return AudioFileImport.Imported(file: file, buffer: buffer, channels: buffer.channelCount)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// A preview has its own sample ceiling, independent of the song's mixer.
    func audition(gainDB: Double) throws -> Data {
        try Task.checkCancellation()
        guard gainDB.isFinite else { throw Failure.gain }
        let scalar = min(0.5 / peak, pow(10, gainDB / 20))
        let (left, right) = channels(gain: Float(scalar))
        let data = WAVFile.data(left: left, right: right, sampleRate: file.sampleRate, bitDepth: .twentyFour)
        try Task.checkCancellation()
        return data
    }

    private func channels(gain: Float) -> ([Float], [Float]) {
        buffer.withFrames { values in
            var left = [Float](repeating: 0, count: buffer.frameCount)
            var right = [Float](repeating: 0, count: buffer.channelCount == 2 ? buffer.frameCount : 0)
            for frame in left.indices {
                let base = frame * buffer.channelCount
                left[frame] = values[base] * gain
                if buffer.channelCount == 2 { right[frame] = values[base + 1] * gain }
            }
            return (left, buffer.channelCount == 1 ? left : right)
        }
    }
}
