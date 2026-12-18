import AVFoundation
import CoreImage
import EchoelCore
import Foundation

/// A silent preview proxy, decoded once per open pad page. Never give the decoder a
/// deadline on the audio thread, nor seek an AVPlayer on each 100 ms retrigger.
/// CGImages are immutable and fully materialized before publication.
struct VideoPadFrames: Sendable {
    private struct Frame: Sendable {
        let time: Double
        let image: CGImage
    }

    private let frames: [Frame]
    private static let budget = 48 * 1_024 * 1_024
    private enum Failure: Error { case unreadable, memory }

    func image(at seconds: Double) -> CGImage? {
        guard seconds.isFinite else { return nil }
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if frames[mid].time <= seconds { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : frames[lo - 1].image
    }

    struct Source: Sendable, Equatable {
        let index: Int
        let track: TrackID
        let sample: MediaID
        let url: URL
        let rate: Double
        let duration: Double
    }

    struct Layer: Sendable {
        let source: Source
        let proxy: VideoPadFrames
    }

    /// One decoder at a time. Reuse identical movies even across independently pitched
    /// samplers. A failed layer has no picture, but keeps its index in the mix.
    static func prepareMix(_ sources: [Source]) async throws -> [Layer] {
        guard (1...VideoPadBlend.limit).contains(sources.count) else { throw Failure.unreadable }
        var lengths: [URL: Double] = [:]
        for source in sources {
            lengths[source.url] = max(lengths[source.url] ?? 0, source.duration)
        }
        var loaded: [URL: Self] = [:]
        for (url, seconds) in lengths {
            try Task.checkCancellation()
            do {
                loaded[url] = try await prepare(url, seconds: seconds, sharing: lengths.count)
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        guard !loaded.isEmpty else { throw Failure.unreadable }
        return sources.compactMap { source in
            loaded[source.url].map { Layer(source: source, proxy: $0) }
        }
    }

    static func prepare(_ url: URL, seconds: Double, sharing: Int = 1) async throws -> Self {
        guard (1...VideoPadBlend.limit).contains(sharing) else { throw Failure.unreadable }
        let allowance = budget / sharing
        guard url.isFileURL, seconds.isFinite, seconds > 0, seconds <= VideoPadPlan.maximumSeconds else {
            throw Failure.unreadable
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let transform = try await track.load(.preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 48_000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let context = CIContext(options: [.cacheIntermediates: false])
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        let upright = flip.concatenating(transform).concatenating(flip)
        let bytes = Double(allowance) / (ceil(seconds * 30) + 1)
        var used = 0
        var provenScale = 1.0
        var pictures: [Frame] = []
        var previous = -1
        var more = true
        while more {
            try Task.checkCancellation()
            more = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard time.isFinite, time >= 0, time < seconds else { return true }
                let bucket = Int(floor(time * 30 + 1e-7))
                guard bucket > previous, let pixel = CMSampleBufferGetImageBuffer(sample) else { return true }
                let source = CIImage(cvPixelBuffer: pixel).transformed(by: upright)
                let size = source.extent.size
                guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
                    throw Failure.unreadable
                }
                // Allow for row alignment and colour-management overhead on portrait assets.
                func card(_ factor: Double) -> CGImage? {
                    let scale = CGFloat(factor)
                    let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale),
                                                   highQualityDownsample: true)
                    return context.createCGImage(small, from: small.extent.integral,
                                                 format: .BGRA8, colorSpace: space, deferred: false)
                }
                var factor = min(provenScale, 640.0 / Double(max(size.width, size.height)),
                                 sqrt(bytes / (6 * Double(size.width * size.height))))
                guard var image = card(factor) else { throw Failure.unreadable }
                // On narrow portrait sources a padded row may cost more than the pixels.
                // Keep the 30 Hz cursor grid, reducing the proxy dimensions as needed.
                for _ in 0..<8 {
                    if Double(image.bytesPerRow * image.height) <= bytes { break }
                    try Task.checkCancellation()
                    guard min(image.width, image.height) > 8 else { throw Failure.memory }
                    factor *= 0.8
                    guard let smaller = card(factor) else { throw Failure.unreadable }
                    image = smaller
                }
                guard min(image.width, image.height) >= 8 else { throw Failure.unreadable }
                guard Double(image.bytesPerRow * image.height) <= bytes else { throw Failure.memory }
                provenScale = factor
                used += image.bytesPerRow * image.height
                guard used <= allowance else { throw Failure.memory }
                pictures.append(Frame(time: time, image: image))
                previous = bucket
                return true
            }
        }
        guard reader.status == .completed, !pictures.isEmpty else { throw Failure.unreadable }
        return Self(frames: pictures)
    }
}
