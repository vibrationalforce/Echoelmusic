import AVFoundation
import CoreMedia
import CoreVideo
import EchoelCore
import EchoelEngine
import Foundation

/// A song can make a reel without importing footage. Encode the Field directly into the
/// final movie, on the same origin as the already trimmed mix. No camera, microphone,
/// live inputs or intermediate picture file are involved.
enum LayerReelWriter {
    private static let rate: CMTimeScale = 48_000

    static func write(film: FieldLayerFilm, mix: URL, duration: Double,
                      shape: VideoExportPlan.Shape, to url: URL) async throws {
        try Task.checkCancellation()
        let files = FileManager.default
        guard local(mix), local(url), url.pathExtension.lowercased() == "mp4",
              !files.fileExists(atPath: url.path), MusicClipPlan.Brief.shapes.contains(shape)
        else { throw VideoExport.ExportError.cannotEncode }
        let fps = FieldExport.framesPerSecond
        guard MusicClipTiming(seconds: duration, framesPerSecond: fps) != nil,
              Int(rate).isMultiple(of: fps) else { throw MusicClipCheck.Failure.duration }
        let length = try sampleCount(mix, duration: duration)
        let step = Int64(rate) / Int64(fps)
        let end = CMTime(value: length, timescale: rate)

        let asset = AVURLAsset(url: mix, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try Task.checkCancellation()
        guard tracks.count == 1, let track = tracks.first else { throw VideoExport.ExportError.unreadableMix }
        let reader = try AVAssetReader(asset: asset)
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        pcm.alwaysCopiesSampleData = false
        guard reader.canAdd(pcm) else { throw VideoExport.ExportError.unreadableMix }
        reader.add(pcm)

        let staged = url.deletingLastPathComponent().appendingPathComponent("layer-\(UUID().uuidString).mp4")
        defer { try? files.removeItem(at: staged) }
        let writer = try AVAssetWriter(outputURL: staged, fileType: .mp4)
        writer.movieTimeScale = rate
        writer.shouldOptimizeForNetworkUse = true
        let imageSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: shape.width, AVVideoHeightKey: shape.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 12_000_000, AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps, AVVideoAllowFrameReorderingKey: false
            ]
        ]
        let soundSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(rate),
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000
        ]
        guard writer.canApply(outputSettings: imageSettings, forMediaType: .video),
              writer.canApply(outputSettings: soundSettings, forMediaType: .audio)
        else { throw VideoExport.ExportError.cannotEncode }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: imageSettings)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: soundSettings)
        video.mediaTimeScale = rate
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: shape.width, kCVPixelBufferHeightKey as String: shape.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()
        ])
        guard writer.canAdd(video) else { throw VideoExport.ExportError.cannotEncode }
        writer.add(video)
        guard writer.canAdd(audio) else { throw VideoExport.ExportError.cannotEncode }
        writer.add(audio)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard reader.startReading() else { throw VideoExport.ExportError.unreadableMix }
        guard writer.startWriting() else { throw failure(writer) }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw VideoExport.ExportError.cannotEncode }
        let poolLimit = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary

        // Interleave on one task. If the encoder back-pressures either input, feed the other
        // instead of waiting for a track which may itself be waiting for its partner.
        var picture: Int64 = 0
        var sound: Int64 = 0
        var lastInput = video
        var deadline = ContinuousClock.now + .seconds(30)
        while picture < length || sound < length {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw failure(writer) }
            let canPlay = sound < length && audio.isReadyForMoreMediaData
            var drew = false
            if picture < length, picture <= sound || !canPlay, video.isReadyForMoreMediaData {
                drew = try autoreleasepool {
                    var made: CVPixelBuffer?
                    let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, poolLimit, &made)
                    if result == kCVReturnWouldExceedAllocationThreshold { return false }
                    guard result == kCVReturnSuccess, let buffer = made else { throw failure(writer) }
                    let time = CMTime(value: picture, timescale: rate)
                    guard film.draw(nil, placement: nil, at: time.seconds, into: buffer)
                    else { throw VideoExport.ExportError.fieldLayerStopped }
                    guard adaptor.append(buffer, withPresentationTime: time) else { throw failure(writer) }
                    return true
                }
            }
            if drew {
                picture += step
                if picture >= length, sound < length {
                    video.markAsFinished()
                    lastInput = audio
                }
            } else if canPlay {
                let written: Int64 = try autoreleasepool {
                    guard let sample = pcm.copyNextSampleBuffer() else { throw VideoExport.ExportError.unreadableMix }
                    let count = Int64(CMSampleBufferGetNumSamples(sample))
                    let time = CMSampleBufferGetPresentationTimeStamp(sample)
                    guard time.isNumeric, time == CMTime(value: sound, timescale: rate),
                          count > 0, count <= length - sound else { throw VideoExport.ExportError.unreadableMix }
                    guard audio.append(sample) else { throw failure(writer) }
                    return count
                }
                sound += written
                if sound == length, picture < length { audio.markAsFinished() }
            } else {
                guard ContinuousClock.now < deadline else { throw failure(writer) }
                try await Task.sleep(for: .milliseconds(3))
                continue
            }
            deadline = ContinuousClock.now + .seconds(30)
        }
        if reader.status == .reading, pcm.copyNextSampleBuffer() != nil { throw VideoExport.ExportError.unreadableMix }
        guard reader.status == .completed else { throw VideoExport.ExportError.unreadableMix }
        try Task.checkCancellation()
        guard writer.status == .writing else { throw failure(writer) }
        writer.endSession(atSourceTime: end)
        // The last input is still open until the exact end of the final partial frame is set.
        lastInput.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw failure(writer) }
        try files.moveItem(at: staged, to: url)
    }

    private static func local(_ url: URL) -> Bool {
        url.isFileURL && !url.hasDirectoryPath && ((url.host ?? "").isEmpty || url.host?.lowercased() == "localhost")
    }

    private static func sampleCount(_ mix: URL, duration: Double) throws -> Int64 {
        // preparedMix rounds both absolute endpoints to the nearest sample independently.
        let file = try AVAudioFile(forReading: mix)
        guard file.processingFormat.channelCount == 2, file.processingFormat.sampleRate == Double(rate),
              file.length > 0, abs(Double(file.length) - duration * Double(rate)) <= 1.0001
        else { throw VideoExport.ExportError.unreadableMix }
        return file.length
    }

    private static func failure(_ writer: AVAssetWriter) -> VideoExport.ExportError {
        .failed(writer.error?.localizedDescription ?? "The reel encoder stopped accepting picture or sound.")
    }
}
