import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// Encodes the silent track directly from VideoExport's placed, graded, flash-checked composition.
/// No intermediate video encode. The picture and IAMF tracks share the same 48 kHz origin.
enum ImmersivePicture {
    private static let scale: CMTimeScale = 48_000
    private static let ticks: CMTimeValue = 1_600

    private enum Failure: LocalizedError {
        case destination, format, duration, frame(Int), read(String), write(String)

        var errorDescription: String? {
            switch self {
            case .destination: "Choose an unused local MP4 file for the immersive picture."
            case .format: "The immersive picture needs an even frame size and 30 frames per second."
            case .duration: "The picture and the immersive timeline have different lengths. No frames were cut."
            case .frame(let number): "Frame \(number) was missing, out of order or the wrong size."
            case .read(let reason): "The immersive picture could not be read. \(reason)"
            case .write(let reason): "The immersive picture could not be encoded. \(reason)"
            }
        }
    }

    private static func time(_ index: Int) -> CMTime {
        CMTime(value: CMTimeValue(index) * ticks, timescale: scale)
    }

    private static func settings(width: Int, height: Int) -> [String: Any] {
        let compression: [String: Any] = [
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAverageBitRateKey: 8_000_000,
            AVVideoExpectedSourceFrameRateKey: 30,
            AVVideoMaxKeyFrameIntervalKey: 15,
            AVVideoAllowFrameReorderingKey: false
        ]
        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    /// The caller lays black beyond the last shot. Only a single trailing frame may have to be
    /// held at clean EOF. Missing interior frames, extra pictures and failed reads stop the export.
    nonisolated static func prepare(composition: AVComposition, videoComposition: AVVideoComposition,
                                    frameCount: Int, width: Int, height: Int, to destination: URL) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        guard destination.isFileURL, (destination.host ?? "").isEmpty || destination.host?.lowercased() == "localhost",
              destination.pathExtension.lowercased() == "mp4", !destination.hasDirectoryPath,
              !fm.fileExists(atPath: destination.path) else { throw Failure.destination }
        guard width > 0, height > 0, width.isMultiple(of: 2), height.isMultiple(of: 2),
              videoComposition.renderSize == CGSize(width: width, height: height),
              CMTimeCompare(videoComposition.frameDuration, time(1)) == 0 else { throw Failure.format }
        guard frameCount > 0, frameCount <= Int(Int64.max / ticks) else { throw Failure.duration }
        let end = time(frameCount)
        let duration = try await composition.load(.duration)
        guard duration.isNumeric, CMTimeCompare(duration, .zero) > 0,
              CMTimeCompare(duration, time(frameCount - 1)) >= 0,
              CMTimeCompare(duration, end) <= 0 else { throw Failure.duration }
        let tracks = try await composition.loadTracks(withMediaType: .video)
        guard !tracks.isEmpty else { throw Failure.read("No video track was found.") }
        try Task.checkCancellation()

        // FieldLayerCompositor and ColorGradeCompositor require BGRA surfaces. The built-in
        // compositor can supply 4:2:0 directly. H.264 High encodes both as progressive 4:2:0.
        let format = videoComposition.customVideoCompositorClass == nil
            ? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let pixels = [kCVPixelBufferPixelFormatTypeKey as String: format]
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: pixels)
        output.videoComposition = videoComposition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.read("The compositor is unavailable.") }
        reader.add(output)

        let staged = destination.deletingLastPathComponent().appendingPathComponent("picture-\(UUID().uuidString).mp4")
        defer { try? fm.removeItem(at: staged) }
        let writer = try AVAssetWriter(outputURL: staged, fileType: .mp4)
        writer.movieTimeScale = scale
        writer.shouldOptimizeForNetworkUse = true
        let encoding = settings(width: width, height: height)
        guard writer.canApply(outputSettings: encoding, forMediaType: .video) else {
            throw Failure.write("This device cannot encode the requested H.264 profile.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: encoding)
        input.mediaTimeScale = scale
        input.expectsMediaDataInRealTime = false
        // The reader owns the surfaces. The adaptor needs no second pixel buffer pool.
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw Failure.write("The video track could not be added.") }
        writer.add(input)
        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        guard reader.startReading() else { throw readFailure(reader) }
        guard writer.startWriting() else { throw writeFailure(writer) }
        writer.startSession(atSourceTime: .zero)

        var penultimate: CVPixelBuffer?
        for index in 0..<frameCount {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now + .seconds(30)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writeFailure(writer) }
                guard ContinuousClock.now < deadline else { throw Failure.write("The encoder stopped accepting frames.") }
                try await Task.sleep(for: .milliseconds(3))
            }
            try autoreleasepool {
                let timestamp = time(index)
                let picture: CVPixelBuffer
                if let sample = output.copyNextSampleBuffer() {
                    guard CMSampleBufferGetNumSamples(sample) == 1,
                          CMTimeCompare(CMSampleBufferGetOutputPresentationTimeStamp(sample), timestamp) == 0,
                          let image = CMSampleBufferGetImageBuffer(sample),
                          CVPixelBufferGetWidth(image) == width, CVPixelBufferGetHeight(image) == height else {
                        throw Failure.frame(index + 1)
                    }
                    picture = image
                } else {
                    guard reader.status == .completed else { throw readFailure(reader) }
                    guard index == frameCount - 1, let penultimate else { throw Failure.frame(index + 1) }
                    picture = penultimate
                }
                try Task.checkCancellation()
                guard adaptor.append(picture, withPresentationTime: timestamp) else { throw writeFailure(writer) }
                if index == frameCount - 2 { penultimate = picture }
            }
        }
        // Drain once to catch an overlong input instead of silently ending at the requested frame.
        if reader.status == .reading, output.copyNextSampleBuffer() != nil { throw Failure.duration }
        guard reader.status == .completed else { throw readFailure(reader) }
        try Task.checkCancellation()
        guard writer.status == .writing else { throw writeFailure(writer) }
        writer.endSession(atSourceTime: end)
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writeFailure(writer) }
        try fm.moveItem(at: staged, to: destination)
    }

    private static func readFailure(_ reader: AVAssetReader) -> Failure {
        .read(reader.error?.localizedDescription ?? "The frame reader stopped.")
    }

    private static func writeFailure(_ writer: AVAssetWriter) -> Failure {
        .write(writer.error?.localizedDescription ?? "The H.264 encoder stopped.")
    }
}
