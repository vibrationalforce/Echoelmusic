import Accelerate
import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation

/// Check the local MP4 before offering it for review. Decode both tracks in
/// presentation order, including every edit, with one buffer alive at a time.
/// Silence and still frames can be deliberate and are left for the artist.
enum MusicClipCheck {
    enum Failure: String, LocalizedError {
        case duration = "The exported clip does not match the selected duration."
        case picture = "The clip needs a complete H.264 picture in the selected frame."
        case flash = "Rapid changes in the finished reel. Try longer shots, a calmer Field look or fewer lyric changes."
        case sound = "The clip needs a complete stereo AAC mix. Check the mix and the selected bars."

        var errorDescription: String? { rawValue }
    }

    static func verify(_ url: URL, shape: VideoExportPlan.Shape, seconds: Double, requireAudio: Bool,
                       checkFlash: Bool = false) async throws {
        try Task.checkCancellation()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              shape != .spherical else { throw Failure.picture }
        guard var clock = MusicClipTiming(seconds: seconds, framesPerSecond: FieldExport.framesPerSecond)
        else { throw Failure.duration }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard clock.matchesDuration(duration.seconds) else { throw Failure.duration }
        let pictures = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard pictures.count == 1, let video = pictures.first else { throw Failure.picture }
        guard sounds.count <= 1, !requireAudio || !sounds.isEmpty else { throw Failure.sound }
        let (size, transform, range, formats) = try await video.load(.naturalSize, .preferredTransform, .timeRange, .formatDescriptions)
        guard transform.isIdentity, Int(exactly: size.width) == shape.width, Int(exactly: size.height) == shape.height,
              range.start == .zero, clock.matchesDuration(range.duration.seconds),
              !formats.isEmpty, formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 })
        else { throw Failure.picture }

        var flash = checkFlash ? FinalPicture() : nil
        let format = checkFlash ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let frames = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format
        ])
        try read(asset, output: frames, failure: .picture) { sample in
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let image = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetWidth(image) >= shape.width, CVPixelBufferGetHeight(image) >= shape.height,
                  clock.acceptPicture(at: time) else { throw Failure.picture }
            try flash?.check(image, at: time)
        }
        guard clock.pictureComplete else { throw Failure.picture }
        try flash?.checkRepeat(after: duration.seconds)
        if let track = sounds.first {
            let (audioRange, descriptions) = try await track.load(.timeRange, .formatDescriptions)
            guard descriptions.count == 1, let description = descriptions.first,
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  format.mFormatID == kAudioFormatMPEG4AAC, format.mChannelsPerFrame == 2,
                  var sound = MusicClipTiming.Sound(clip: clock, sampleRate: format.mSampleRate,
                                                   start: audioRange.start.seconds, end: CMTimeRangeGetEnd(audioRange).seconds)
            else { throw Failure.sound }
            let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            try read(asset, output: pcm, failure: .sound) { sample in
                let count = CMSampleBufferGetNumSamples(sample)
                guard count > 0, count <= Int.max / 8, let data = CMSampleBufferGetDataBuffer(sample),
                      CMBlockBufferGetDataLength(data) == count * 8,
                      sound.acceptPCM(at: CMSampleBufferGetPresentationTimeStamp(sample).seconds, frames: count)
                else { throw Failure.sound }
            }
            guard sound.complete else { throw Failure.sound }
        }
        try Task.checkCancellation()
    }

    /// The pre-render gate measures camera footage. This one also sees Field,
    /// text and the encoded result. On a finished composite there is no other
    /// layer to estimate, so use the same unblended gate as the player.
    struct FinalPicture {
        private var cells = VideoFlashCells()
        private var limit = VideoFlashLimit()
        private var opening: [(time: Double, cells: VideoFlashCells)] = []
        private var grid = [UInt8](repeating: 0, count: VideoFlashCells.pixelsPerSide * VideoFlashCells.pixelsPerSide * 4)

        mutating func check(_ frame: CVPixelBuffer, at time: Double) throws {
            guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { throw Failure.picture }
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(frame) else { throw Failure.picture }
            var source = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(frame)),
                                       width: vImagePixelCount(CVPixelBufferGetWidth(frame)),
                                       rowBytes: CVPixelBufferGetBytesPerRow(frame))
            let size = VideoFlashCells.pixelsPerSide
            try grid.withUnsafeMutableBytes { bytes in
                guard let address = bytes.baseAddress else { throw Failure.picture }
                var small = vImage_Buffer(data: address, height: vImagePixelCount(size),
                                          width: vImagePixelCount(size), rowBytes: size * 4)
                guard vImageScale_ARGB8888(&source, &small, nil, vImage_Flags(kvImageHighQualityResampling)) == kvImageNoError,
                      cells.measure(bgra: UnsafeRawBufferPointer(bytes), width: size, height: size, bytesPerRow: small.rowBytes)
                else { throw Failure.picture }
            }
            guard limit.next(time: time, frame: cells, blended: false) == 1 else { throw Failure.flash }
            if time < VideoFlashLimit.windowSeconds { opening.append((time, cells)) }
        }

        // Reels may repeat immediately. Keep only the first second of measured
        // grids and carry the limiter across the seam on a continuous clock.
        mutating func checkRepeat(after duration: Double) throws {
            guard duration.isFinite, duration > 0, !opening.isEmpty else { throw Failure.duration }
            let period = max(duration, 1 / Double(FieldExport.framesPerSecond))
            var offset = period
            repeat {
                for sample in opening {
                    try Task.checkCancellation()
                    guard limit.next(time: offset + sample.time, frame: sample.cells, blended: false) == 1
                    else { throw Failure.flash }
                }
                offset += period
            } while offset < period + VideoFlashLimit.windowSeconds
        }
    }

    private static func read(_ asset: AVAsset, output: AVAssetReaderTrackOutput, failure: Failure,
                             consume: (CMSampleBuffer) throws -> Void) throws {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw failure }
        reader.add(output)
        guard reader.startReading() else { throw failure }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var more = true
        while more {
            try Task.checkCancellation()
            more = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                try consume(sample)
                return true
            }
        }
        guard reader.status == .completed else { throw failure }
    }
}
