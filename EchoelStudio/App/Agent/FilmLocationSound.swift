import AVFoundation
import EchoelCore
import Foundation

enum FilmLocationSound {
    /// Extract only the chosen take range on the device. A silent movie is a
    /// valid picture source and contributes no extra audio region.
    static func extract(_ source: URL, start: Int, duration: Int, in folder: URL) async throws -> URL? {
        guard source.isFileURL, start >= 0, (1...30).contains(duration) else { throw FilmStoryboard.Failure.material }
        let asset = AVURLAsset(url: source)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { return nil }
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw FilmStoryboard.Failure.material
        }
        let target = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        exporter.timeRange = CMTimeRange(start: CMTime(value: Int64(start), timescale: 1),
                                         duration: CMTime(value: Int64(duration), timescale: 1))
        do {
            try Task.checkCancellation()
            try await exporter.export(to: target, as: .m4a)
            try Task.checkCancellation()
            return target
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
