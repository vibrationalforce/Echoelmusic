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

    static func prepare(_ url: URL, seconds: Double) async throws -> Self {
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
        let bytes = Double(budget) / (ceil(seconds * 30) + 1)
        var used = 0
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
                let scale: Double = min(1.0, 640.0 / Double(max(size.width, size.height)),
                                sqrt(bytes / (6 * Double(size.width * size.height))))
                let card = source.transformed(by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)),
                                              highQualityDownsample: true)
                guard let image = context.createCGImage(card, from: card.extent.integral,
                                                        format: .BGRA8, colorSpace: space, deferred: false) else {
                    throw Failure.unreadable
                }
                used += image.bytesPerRow * image.height
                guard used <= budget else { throw Failure.memory }
                pictures.append(Frame(time: time, image: image))
                previous = bucket
                return true
            }
        }
        guard reader.status == .completed, !pictures.isEmpty else { throw Failure.unreadable }
        return Self(frames: pictures)
    }
}
