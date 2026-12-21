import EchoelCore
import EchoelDSP
import Foundation

/// A short effects-only review through the real arrangement renderer. A fresh project
/// isolates the dry stem from live transport, solos, inserts, hosted units and capture.
/// The file starts at song zero, including any leading gap, for direct video sync.
public enum FilmSoundStem {
    public enum Failure: String, LocalizedError {
        case duration = "For effects beyond the first minute, add the tracks and use the song’s stem export."
        case missing = "A sound is missing or has changed. Refresh the sound tray."
        case level = "The effects stem is silent or clips. Check the sounds and lower the target level."
        public var errorDescription: String? { rawValue }
    }

    public static func writeOfflineWAV(_ regions: [FilmSoundPlan.Region], song: Project,
                              samples: [MediaID: SampleBuffer], spatial: Bool, to url: URL) throws {
        try Task.checkCancellation()
        var stem = Project(tempo: song.tempo, tempoChanges: song.tempoChanges, timeSignature: song.timeSignature)
        for command in try FilmSoundPlan.commands(regions, in: stem, spatial: spatial) {
            try command.apply(to: &stem)
        }
        let rate = 48_000.0
        let map = stem.tempoMap
        var end = 0.0
        var cues: [WAVCue] = []
        for region in regions {
            let file = region.file
            guard let source = samples[file.id], source.frameCount == file.frameCount,
                  source.sampleRate == file.sampleRate else { throw Failure.missing }
            end = max(end, map.seconds(at: region.start) + Double(region.length) / file.sampleRate)
            guard end <= 60 else { throw Failure.duration }
            cues.append(.init(frame: Int((region.cue.seconds * rate).rounded()), name: region.cue.kind.rawValue))
        }
        guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing }
        do {
            let writer = try WAVWriter(url: url, sampleRate: rate, bitDepth: .twentyFour)
            let result = try OfflineRender.render(stem, sampleRate: rate, samples: samples,
                                                   frameCount: Int(ceil(end * rate)) + 2) { left, right, count in
                try Task.checkCancellation()
                try writer.append(left: left, right: right, count: count)
            }
            guard result.peak > 0, result.peak < 1 else { throw Failure.level }
            try writer.finish(cues: cues)
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
