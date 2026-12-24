import AVFoundation
import CoreGraphics
import CoreVideo
import EchoelCore
import Foundation

/// One instance per editing session. The private cache holds at most one segment
/// per shot. A completed export belongs to the caller, independent of that cache.
actor MotionWriter {
    enum Failure: String, LocalizedError {
        case busy = "A motion guide is already rendering."
        case invalid = "Check your motion guide and the selected shot."
        case write = "Could not encode the guide. Check free space or try a smaller frame."
        case stalled = "The video encoder stopped accepting frames. Retry at a smaller size."
        case join = "The four shots could not be joined without re-encoding."
        case check = "The guide did not pass picture, timing or silent-track checks."
        case flash = "A flash check stopped this export. Reduce motion or change the shot."
        var errorDescription: String? { rawValue }
    }

    private struct Saved: Sendable {
        let key: MotionGuide.Segment
        let url: URL
        let size: Int
        let modified: Date

        init(_ key: MotionGuide.Segment, at url: URL) throws {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            guard let size = values.fileSize, size > 0, let modified = values.contentModificationDate else {
                throw Failure.check
            }
            self.key = key
            self.url = url
            self.size = size
            self.modified = modified
        }

        func matches(_ requested: MotionGuide.Segment) -> Bool {
            guard key == requested, let fresh = try? Saved(key, at: URL(fileURLWithPath: url.path)) else {
                return false
            }
            return fresh.size == size && fresh.modified == modified
        }
    }

    private var cache = [Int: Saved]()
    private var busy = false
    private(set) var reusedShots = Set<Int>()

    deinit {
        for entry in cache.values { try? FileManager.default.removeItem(at: entry.url) }
    }

    /// 'shot' is zero-based. Progress counts frames available for this cut.
    /// The URL is returned only after decoding the actual MP4 and checking the loop.
    func render(_ plan: MotionGuide, shot: Int? = nil,
                progress: @escaping @Sendable (Int, Int) -> Void) async throws -> URL {
        try Task.checkCancellation()
        guard !busy else { throw Failure.busy }
        guard plan.isValid, plan.fps == 30, plan.stage.isValid, plan.stage.enabled,
              shot.map({ (0..<4).contains($0) }) ?? true else { throw Failure.invalid }
        busy = true
        defer { busy = false }
        reusedShots.removeAll()
        let fm = FileManager.default
        let indices = shot.map { [$0] } ?? Array(0..<4)
        let total = indices.reduce(0) { $0 + plan.frames(for: $1).count }
        guard total > 0, shot != nil || total == plan.frameCount else { throw Failure.invalid }
        let output = Self.uniqueURL()
        var pending: [URL] = [output]
        defer { for url in pending { try? fm.removeItem(at: url) } }
        var clips: [Int: Saved] = [:]
        var reused = Set<Int>()
        var completed = 0
        progress(0, total)
        for index in indices {
            try Task.checkCancellation()
            let range = plan.frames(for: index)
            let key = plan.cacheKey(for: index)
            if let entry = cache[index], entry.matches(key) {
                clips[index] = entry
                reused.insert(index)
            } else {
                let url = Self.uniqueURL()
                pending.append(url)
                try await Self.encode(plan, range: range, to: url) { [completed] count in
                    progress(completed + count, total)
                }
                clips[index] = try Saved(key, at: url)
            }
            completed += range.count
            progress(completed, total)
        }
        try Task.checkCancellation()
        do {
            if let shot, let entry = clips[shot] {
                try fm.copyItem(at: entry.url, to: output)
            } else {
                try await Self.join(clips, plan: plan, to: output)
            }
            try await Self.verify(output, frames: total, plan: plan)
            try Task.checkCancellation()
        } catch {
            // A purged or damaged cache must not poison the next attempt.
            if !Task.isCancelled {
                for index in reused {
                    if let bad = cache.removeValue(forKey: index) { try? fm.removeItem(at: bad.url) }
                }
            }
            throw error
        }
        for (index, clip) in clips where !reused.contains(index) {
            if let old = cache.updateValue(clip, forKey: index) { try? fm.removeItem(at: old.url) }
        }
        reusedShots = reused
        pending.removeAll()
        return output
    }

    private static func uniqueURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Motion-\(UUID().uuidString).mp4")
    }

    private static func time(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: 30) }

    private static func encode(_ plan: MotionGuide, range: Range<Int>, to url: URL,
                               progress: @Sendable (Int) -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let width = plan.width, height = plan.height
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAverageBitRateKey: max(1_500_000, width * height * 4),
                AVVideoAllowFrameReorderingKey: false,
                AVVideoExpectedSourceFrameRateKey: 30, AVVideoMaxKeyFrameIntervalKey: 30
            ] as [String: Any]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.write }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.mediaTimeScale = 600
        guard writer.canAdd(input) else { throw Failure.write }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.write }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw Failure.write }
        for (offset, frame) in range.enumerated() {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw Failure.write }
                guard ContinuousClock.now < deadline else { throw Failure.stalled }
                try await Task.sleep(for: .milliseconds(5))
            }
            try autoreleasepool {
                var image: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &image) == kCVReturnSuccess,
                      let image else { throw Failure.write }
                try paint(plan, frame: frame, into: image)
                guard adaptor.append(image, withPresentationTime: time(offset)) else { throw Failure.write }
            }
            if (offset + 1).isMultiple(of: 6) { progress(offset + 1) }
        }
        writer.endSession(atSourceTime: time(range.count))
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw Failure.write }
    }

    private static func paint(_ plan: MotionGuide, frame: Int, into image: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess else { throw Failure.write }
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let size = CGSize(width: plan.width, height: plan.height)
        guard let data = CVPixelBufferGetBaseAddress(image), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: data, width: plan.width, height: plan.height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(image), space: space,
                                  bitmapInfo: bitmap) else { throw Failure.write }
        ctx.setFillColor(red: 4.0 / 255, green: 12.0 / 255, blue: 25.0 / 255, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        AvatarDrawing.paint(plan.stage, plan.moment(at: frame), in: ctx, size: size)
        ctx.flush()
    }

    private static func join(_ clips: [Int: Saved], plan: MotionGuide, to url: URL) async throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.join }
        for index in 0..<4 {
            try Task.checkCancellation()
            guard let clip = clips[index] else { throw Failure.join }
            let frames = plan.frames(for: index)
            let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let videos = try await asset.loadTracks(withMediaType: .video)
            guard videos.count == 1, let video = videos.first else { throw Failure.join }
            let span = try await video.load(.timeRange)
            guard span.start == .zero, span.duration == time(frames.count) else { throw Failure.join }
            try track.insertTimeRange(span, of: video, at: time(frames.lowerBound))
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw Failure.join }
        try Task.checkCancellation()
        try await session.export(to: url, as: .mp4)
    }

    private static func verify(_ url: URL, frames: Int, plan: MotionGuide) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard duration == time(frames), videos.count == 1, let track = videos.first, audio.isEmpty else {
            throw Failure.check
        }
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        guard size == CGSize(width: plan.width, height: plan.height), transform.isIdentity,
              !formats.isEmpty, formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 })
        else { throw Failure.check }
        let reader = try AVAssetReader(asset: asset)
        let pictures = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        pictures.alwaysCopiesSampleData = false
        guard reader.canAdd(pictures) else { throw Failure.check }
        reader.add(pictures)
        guard reader.startReading() else { throw Failure.check }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var first: [VideoFlashCells] = []
        var limit = VideoFlashLimit()
        var cells = VideoFlashCells()
        for index in 0..<frames {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let sample = pictures.copyNextSampleBuffer(),
                      CMSampleBufferGetPresentationTimeStamp(sample) == time(index),
                      let image = CMSampleBufferGetImageBuffer(sample),
                      VideoExport.measure(image, into: &cells) else { throw Failure.check }
                if index < 30 { first.append(cells) }
                guard limit.next(time: Double(index) / 30, frame: cells, blended: false) >= 1 else {
                    throw Failure.flash
                }
            }
        }
        guard pictures.copyNextSampleBuffer() == nil, reader.status == .completed else { throw Failure.check }
        // Check the cut back to the beginning without holding a second decoded movie.
        for (index, cells) in first.enumerated() {
            guard limit.next(time: Double(frames + index) / 30, frame: cells, blended: false) >= 1 else {
                throw Failure.flash
            }
        }
    }
}
