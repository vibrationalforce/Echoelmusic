import EchoelEngine
import Foundation

#if canImport(AVFoundation)
import AVFoundation
import CoreVideo
import EchoelCore

/// Packages the final local Studio movie for a Hap RGB stage player. The separate, aligned WAV
/// preserves the final mix when an audio track exists. Only a finished package becomes visible.
enum FilmHapExport {
    struct Output: Sendable { let movie: URL; let soundtrack: URL? }
    enum Failure: LocalizedError {
        case source, timeline, picture, audio, destination
        var errorDescription: String? {
            switch self {
            case .source: "Choose a local movie with one video track and at most one mixed audio track."
            case .timeline: "The movie needs increasing presentation timestamps, starting at zero."
            case .picture: "The movie needs upright BGRA-decodable video, up to Full HD."
            case .audio: "The final song mix could not be delivered as a stereo WAV."
            case .destination: "Choose a new folder on local storage for the stage package."
            }
        }
    }

    @MainActor
    static func render(_ source: URL, to directory: URL) async throws -> Output {
        let screenID = StudioIdleTimer.beginPictureExport()
        defer { StudioIdleTimer.update(nil, for: screenID) }
        return try await write(source, to: directory)
    }

    private static func write(_ source: URL, to directory: URL) async throws -> Output {
        try Task.checkCancellation()
        let fm = FileManager.default
        func local(_ url: URL) -> Bool { url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost") }
        guard local(source), local(directory), !fm.fileExists(atPath: directory.path) else { throw Failure.destination }
        let asset = AVURLAsset(url: source)
        let pictures = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard pictures.count == 1, let video = pictures.first, sounds.count <= 1 else { throw Failure.source }
        let transform = try await video.load(.preferredTransform)
        guard transform.isIdentity else { throw Failure.picture }
        let size = try await video.load(.naturalSize)
        guard size.width.isFinite, size.height.isFinite, (4...1920).contains(size.width), (4...1920).contains(size.height),
              let w = Int(exactly: size.width), let h = Int(exactly: size.height) else { throw Failure.picture }
        let scale = try await video.load(.naturalTimeScale)
        let range = try await video.load(.timeRange)
        let duration = try await asset.load(.duration)
        guard range.start == .zero else { throw Failure.timeline }
        let stage = directory.deletingLastPathComponent().appendingPathComponent(".stage-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let name = "Show.mov", soundName = "Soundtrack.wav"
        let movie = try StageHapMovie(width: w, height: h, timescale: scale, to: stage.appendingPathComponent(name))
        defer { movie.cancel() }
        let imageOutput = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        try read(asset, output: imageOutput, failure: .picture) { sample in
            guard let image = CMSampleBufferGetImageBuffer(sample), CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetWidth(image) == w, CVPixelBufferGetHeight(image) == h,
                  CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Failure.picture }
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(image) else { throw Failure.picture }
            let row = CVPixelBufferGetBytesPerRow(image)
            guard row >= w*4, row <= Int.max/h else { throw Failure.picture }
            try movie.append(bgra: UnsafeRawBufferPointer(start: base, count: row*h), bytesPerRow: row,
                             at: exactTick(CMSampleBufferGetPresentationTimeStamp(sample), scale))
        }
        try movie.finish(at: exactTick(CMTimeRangeGetEnd(range), scale))
        if let track = sounds.first {
            try soundtrack(asset, track: track, duration: duration, to: stage.appendingPathComponent(soundName))
        }
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: directory)
        return Output(movie: directory.appendingPathComponent(name),
                      soundtrack: sounds.isEmpty ? nil : directory.appendingPathComponent(soundName))
    }

    private static func exactTick(_ time: CMTime, _ scale: Int32) throws -> Int64 {
        guard time.isNumeric, time.epoch == 0, scale > 0 else { throw Failure.timeline }
        let converted = CMTimeConvertScale(time, timescale: scale, method: .roundHalfAwayFromZero)
        guard converted.isNumeric, converted == time else { throw Failure.timeline }
        return converted.value
    }

    private static func read(_ asset: AVAsset, output: AVAssetReaderTrackOutput, failure: Failure,
                             consume: (CMSampleBuffer) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw failure }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? failure }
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
        guard reader.status == .completed else { throw reader.error ?? failure }
    }

    private static func soundtrack(_ asset: AVAsset, track: AVAssetTrack, duration: CMTime, to url: URL) throws {
        let rate: Int32 = 48_000
        guard duration.isNumeric, duration.seconds > 0 else { throw Failure.audio }
        let end = CMTimeConvertScale(duration, timescale: rate, method: .roundHalfAwayFromZero)
        guard let limit = Int(exactly: end.value) else { throw Failure.audio }
        let sound = try StageHapSound(url: url, frames: limit)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        try read(asset, output: output, failure: .audio) { sample in
            guard let block = CMSampleBufferGetDataBuffer(sample) else { throw Failure.audio }
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, count <= 1_048_576, CMBlockBufferGetDataLength(block) == count*8 else { throw Failure.audio }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            guard time.isNumeric, time.epoch == 0 else { throw Failure.audio }
            let rounded = CMTimeConvertScale(time, timescale: rate, method: .roundHalfAwayFromZero)
            guard let start = Int(exactly: rounded.value) else { throw Failure.audio }
            var interleaved = [Float](repeating: 0, count: 2*count)
            let status = interleaved.withUnsafeMutableBytes { buf -> OSStatus in
                guard let base = buf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count*8, destination: base)
            }
            guard status == kCMBlockBufferNoErr else { throw Failure.audio }
            try sound.append(interleaved: interleaved, at: start)
        }
        try sound.finish()
    }
}
#endif

/// Stereo PCM at 48 kHz, aligned to the same presentation origin as the stage movie.
final class StageHapSound {
    enum Failure: Error { case invalidAudio }
    private let writer: WAVWriter
    private let limit: Int
    private let silence = [Float](repeating: 0, count: 8192)
    private var heard = false

    init(url: URL, frames: Int) throws {
        guard frames > 0, frames <= WAVFile.maximumFrames(.twentyFour, channels: 2) else { throw Failure.invalidAudio }
        limit = frames
        writer = try WAVWriter(url: url, sampleRate: 48_000, bitDepth: .twentyFour, channels: 2)
    }

    func append(interleaved: [Float], at start: Int) throws {
        guard !interleaved.isEmpty, interleaved.count.isMultiple(of: 2), start >= -48_000, start <= limit else {
            throw Failure.invalidAudio
        }
        try pad(to: max(0, start))
        let count = interleaved.count/2
        let skip = min(count, max(0, writer.frameCount-start))
        let n = min(count-skip, limit-writer.frameCount)
        guard n > 0 else { return }
        var left = [Float](repeating: 0, count: n), right = left
        for i in 0..<n {
            left[i] = interleaved[2*(i+skip)]
            right[i] = interleaved[2*(i+skip)+1]
        }
        try writer.append(left: left, right: right, count: n)
        heard = true
    }

    func finish() throws {
        guard heard else { throw Failure.invalidAudio }
        try pad(to: limit)
        try writer.finish()
    }

    private func pad(to frame: Int) throws {
        while writer.frameCount < frame {
            try Task.checkCancellation()
            try writer.append(left: silence, right: silence, count: min(silence.count, frame-writer.frameCount))
        }
    }
}
