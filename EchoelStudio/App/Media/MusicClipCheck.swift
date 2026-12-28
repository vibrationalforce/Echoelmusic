import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation

/// Check the local MP4 before offering it for review. Decode both tracks in
/// presentation order, including every edit, with one buffer alive at a time.
/// Silence and still frames can be deliberate and are left for the artist.
enum MusicClipCheck {
    enum Failure: String, LocalizedError {
        case flash = "A flash check stopped this composite. Reduce movement or change the shot."
        case duration = "The exported clip does not match the selected duration."
        case picture = "The clip needs a complete H.264 picture in the selected frame."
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

        var cells = VideoFlashCells()
        var limit = VideoFlashLimit()
        let frames = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: checkFlash ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        try read(asset, output: frames, failure: .picture) { sample in
            guard let image = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetWidth(image) >= shape.width, CVPixelBufferGetHeight(image) >= shape.height,
                  clock.acceptPicture(at: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
            else { throw Failure.picture }
            if checkFlash {
                guard VideoExport.measure(image, into: &cells),
                      limit.next(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds,
                                 frame: cells, blended: false) >= 1 else { throw Failure.flash }
            }
        }
        guard clock.pictureComplete else { throw Failure.picture }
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
