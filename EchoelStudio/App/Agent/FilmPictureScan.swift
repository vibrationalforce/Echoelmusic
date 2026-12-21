import AVFoundation
import CoreMedia
import CoreVideo
import EchoelCore
import EchoelDSP
import Foundation

/// A local, bounded pass for a selected video segment. No frame-rate assumptions and no
/// seeking to guessed event positions. Decode each frame once on the generic executor.
enum FilmPictureScan {
    private enum Failure: LocalizedError {
        case segment, picture, timing, budget

        var errorDescription: String? {
            switch self {
            case .segment: "Choose up to 30 seconds from a local video."
            case .picture: "This segment has no readable picture. Try another local video."
            case .timing: "The video needs increasing frame timestamps."
            case .budget: "Use a shorter segment or a video up to 4K and 7,200 frames per scan."
            }
        }
    }

    static func scan(url: URL, start: Double, duration: Double) async throws -> [FilmPictureCue] {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              (0...9_000_000_000).contains(start), duration > 0, duration <= 30 else { throw Failure.segment }
        let begin = CMTime(seconds: start, preferredTimescale: 1_000_000_000)
        let length = CMTime(seconds: duration, preferredTimescale: 1_000_000_000)
        guard begin.isNumeric, length.isNumeric, length > .zero,
              CMTimeAdd(begin, length).isNumeric else { throw Failure.segment }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.picture }
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0, max(size.width, size.height) <= 4_096,
              size.width * size.height <= 4_096 * 2_304 else { throw Failure.budget }
        try Task.checkCancellation()

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: begin, duration: length)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.picture }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure.picture }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var cuts = CutDetector(), motion = FilmCueDetection()
        var cells = [Float](repeating: 0, count: VideoHitSearch.columns * VideoHitSearch.rows)
        var decoded = 0, count = 0, reading = true
        while reading {
            try Task.checkCancellation()
            reading = try autoreleasepool { () throws -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                decoded += 1
                guard decoded <= FilmCueDetection.frameLimit + 2 else { throw Failure.budget }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                guard time.isNumeric, time.epoch == 0 else { throw Failure.timing }
                let offset = time.seconds - start
                // Ignore decoder preroll and the first frame outside our half-open interval.
                guard offset >= 0, offset < duration else { return true }
                guard count < FilmCueDetection.frameLimit else { throw Failure.budget }
                guard let image = CMSampleBufferGetImageBuffer(sample),
                      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                      VideoHitSearch.brightness(of: image, into: &cells) else { throw Failure.picture }
                guard motion.add(cells, at: offset) else { throw Failure.timing }
                cuts.add(cells, at: offset)
                count += 1
                return true
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed, count > 0 else { throw reader.error ?? Failure.picture }
        return motion.suggestions(cuts: cuts.cuts)
    }
}
