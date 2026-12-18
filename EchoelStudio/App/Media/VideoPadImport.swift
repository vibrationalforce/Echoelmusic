import AVFoundation
import CoreVideo
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// A video stays a video. A single ordinary PCM sample supplies every voice on
/// the sampler track. No movie reader or asset lookup runs in the audio engine.
@MainActor
enum VideoPadImport {
    /// A reviewed, local movie becomes a new instrument. Neither the arrangement
    /// nor its media bin sees a partial import if decoding or validation fails.
    static func resampleReel(_ url: URL, clip: MusicClipPlan.Clip, project: Project, generation: Int,
                             documents: DocumentController) async throws -> TrackID {
        guard url.isFileURL, !documents.packageIsBusy, clip.seconds <= VideoPadPlan.maximumSeconds
        else { throw VideoPadImportError.destination }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let job = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let file = try await VideoFileImport.importFile(url, into: staging)
            guard let copy = file.url(in: staging) else { throw VideoPadImportError.destination }
            let source = MediaFile(id: file.id, name: "Layer Reel", path: file.path, frameCount: file.frameCount,
                                   sampleRate: file.sampleRate, kind: .video)
            let pcm = try await PadDecoder.prepare(source, at: copy, mode: .grid, channel: .both, in: staging)
            let (id, commands) = try LayerReelPlan.resample(clip, in: project, generation: generation,
                                                           movie: source, audio: pcm.audio.file)
            return (source, pcm.audio, id, commands)
        }
        let (source, audio, id, commands) = try await withTaskCancellationHandler {
            try await job.value
        } onCancel: { job.cancel() }
        try Task.checkCancellation()
        try documents.addVideoPads(audio, commands: commands, from: staging, in: project,
                                   generation: generation, newMovie: source)
        return id
    }

    static func install(source: MediaFile, track: TrackID?, mode: VideoPadPlan.Mode, count: Int,
                        channel: VideoPadPCM.Channel = .both, store: ProjectStore, documents: DocumentController) async throws -> TrackID {
        try Task.checkCancellation()
        let generation = store.documentGeneration
        guard !documents.packageIsBusy, (1...SampleSlice.maximumCount).contains(count),
              let pending = VideoPadPlan.Pending(source: source, track: track, in: store.project,
                                                 documentGeneration: generation),
              let url = documents.mediaURL(source), url.isFileURL else { throw VideoPadImportError.destination }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let job = Task.detached(priority: .userInitiated) {
            try await PadDecoder.prepare(source, at: url, mode: mode, channel: channel, in: staging)
        }
        let prepared = try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
        try Task.checkCancellation()
        let file = prepared.audio.file
        let slices = VideoPadPlan.slices(mode: mode, count: count, frameCount: file.frameCount,
                                         sampleRate: file.sampleRate, bpm: store.project.tempoMap.bpm(at: 0),
                                         onsets: prepared.onsets, cuts: prepared.cuts)
        guard let commands = pending.commands(in: store.project, documentGeneration: store.documentGeneration,
                                               audio: file, slices: slices),
              let current = documents.mediaURL(source),
              (try? PadDecoder.Revision(current)) == prepared.revision else { throw VideoPadImportError.destination }
        do {
            try documents.addVideoPads(prepared.audio, commands: commands, from: staging,
                                       in: store.project, generation: generation)
        } catch FilmDirectorError.changed {
            throw VideoPadImportError.destination
        } catch FilmDirectorError.budget {
            throw VideoPadImportError.budget
        }
        return pending.trackID
    }
}

enum VideoPadImportError: String, LocalizedError {
    case destination = "The song, sampler or source changed, or the song is busy. Check the destination and try again."
    case budget = "There is not enough room for this sample within the song’s audio memory limit."
    case cancellation = "The two channels cancel in mono. Choose Left only or Right only for the sampler."
    case silent = "Choose a video with sound in its first 30 seconds."
    case audio = "Could not read the sound of this video."
    case picture = "Could not read the picture of this video."
    var errorDescription: String? { rawValue }
}

private enum PadDecoder {
    struct Revision: Equatable, Sendable {
        let inode: UInt64
        let size: UInt64
        let date: Date

        init(_ url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let node = attributes[.systemFileNumber] as? NSNumber,
                  let bytes = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else { throw VideoPadImportError.destination }
            inode = node.uint64Value
            size = bytes.uint64Value
            date = modified
        }
    }

    struct Prepared: Sendable {
        let audio: AudioFileImport.Imported
        let revision: Revision
        let onsets: [Double]
        let cuts: [Double]
    }

    static func prepare(_ source: MediaFile, at url: URL, mode: VideoPadPlan.Mode, channel: VideoPadPCM.Channel, in staging: URL) async throws -> Prepared {
        try Task.checkCancellation()
        let revision = try Revision(url)
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw VideoPadImportError.picture }
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw VideoPadImportError.silent }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, abs(duration.seconds - source.duration) <= 1 / source.sampleRate,
              let frames = MediaFile.videoLength(seconds: min(source.duration, VideoPadPlan.maximumSeconds))
        else { throw VideoPadImportError.destination }
        let fileID = MediaID()
        let file = MediaFile(id: fileID, name: Names.derived(source.name, suffix: "Pads"),
                             path: VideoPadPlan.path(source: source.id, audio: fileID),
                             frameCount: frames, sampleRate: VideoPadPCM.rate)
        guard let target = file.url(in: staging) else { throw VideoPadImportError.destination }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let onsets = try writeSound(asset, track: track, frames: frames, at: target, channel: channel, findHits: mode == .hits)
        try Task.checkCancellation()
        let cuts = mode == .cuts ? try pictureCuts(asset, track: video, frames: frames) : []
        try Task.checkCancellation()
        let buffer = try AudioFileImport.decode(target, maximumSeconds: VideoPadPlan.maximumSeconds,
                                                 maximumFrames: VideoPadPCM.maximumFrames)
        guard buffer.frameCount == frames, buffer.sampleRate == file.sampleRate else { throw VideoPadImportError.audio }
        return Prepared(audio: AudioFileImport.Imported(file: file, buffer: buffer, channels: 2),
                        revision: revision, onsets: onsets, cuts: cuts)
    }

    /// The time range bounds both audio and picture. A cancelled job releases its reader
    /// between buffers and never competes with the next job for the same temporary file.
    private static func read(_ asset: AVAsset, output: AVAssetReaderTrackOutput, frames: Int, failure: VideoPadImportError,
                             consume: (CMSampleBuffer) throws -> Void) throws {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(value: Int64(frames), timescale: 48_000))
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
                if CMSampleBufferGetNumSamples(sample) > 0 { try consume(sample) }
                return true
            }
        }
        guard reader.status == .completed else { throw failure }
    }

    /// Write Float PCM to preserve the sampler's original dynamics. Analyse the
    /// two sides separately so an out-of-phase hit is still a hit.
    private static func writeSound(_ asset: AVAsset, track: AVAssetTrack, frames: Int, at target: URL,
                                   channel: VideoPadPCM.Channel, findHits: Bool) throws -> [Double] {
        let rate = VideoPadPCM.rate
        guard var pcm = VideoPadPCM(seconds: Double(frames) / rate) else { throw VideoPadImportError.audio }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        try read(asset, output: output, frames: frames, failure: .audio) { sample in
            let count = CMSampleBufferGetNumSamples(sample)
            let stamp = CMSampleBufferGetPresentationTimeStamp(sample)
            guard stamp.isNumeric, stamp.epoch == 0, count <= 1_048_576,
                  let format = CMSampleBufferGetFormatDescription(sample),
                  let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  description.mFormatID == kAudioFormatLinearPCM,
                  description.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  description.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian) == 0,
                  description.mSampleRate == rate, description.mChannelsPerFrame == 2,
                  description.mBitsPerChannel == 32, description.mBytesPerFrame == 8,
                  let block = CMSampleBufferGetDataBuffer(sample),
                  CMBlockBufferGetDataLength(block) == count * 8 else { throw VideoPadImportError.audio }
            let time = CMTimeConvertScale(stamp, timescale: 48_000, method: .roundHalfAwayFromZero)
            guard time.isNumeric, let start = Int(exactly: time.value) else { throw VideoPadImportError.audio }
            var interleaved = [Float](repeating: 0, count: 2 * count)
            let status = interleaved.withUnsafeMutableBytes { bytes -> OSStatus in
                guard let pointer = bytes.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: pointer)
            }
            guard status == kCMBlockBufferNoErr, pcm.append(interleaved, at: start) else { throw VideoPadImportError.audio }
        }
        pcm.select(channel)
        guard pcm.hasSound else { throw VideoPadImportError.silent }
        if channel == .both && pcm.cancelsInMono { throw VideoPadImportError.cancellation }
        let writer = try WAVWriter(url: target, sampleRate: rate, bitDepth: .float32, channels: 2)
        var a = OnsetDetector(sampleRate: rate), b = OnsetDetector(sampleRate: rate)
        try pcm.left.withUnsafeBufferPointer { left in
            try pcm.right.withUnsafeBufferPointer { right in
                guard let l = left.baseAddress, let r = right.baseAddress else { throw VideoPadImportError.audio }
                for base in stride(from: 0, to: frames, by: 4_096) {
                    try Task.checkCancellation()
                    let count = min(4_096, frames - base)
                    try writer.append(left: l + base, right: r + base, count: count)
                    if findHits {
                        a.process(l + base, count: count)
                        b.process(r + base, count: count)
                    }
                }
            }
        }
        try writer.finish()
        return findHits ? a.onsets + b.onsets : []
    }

    private static func pictureCuts(_ asset: AVAsset, track: AVAssetTrack, frames: Int) throws -> [Double] {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        var detector = CutDetector()
        var cells = [Float](repeating: 0, count: VideoHitSearch.rows * VideoHitSearch.columns)
        var measured = 0
        try read(asset, output: output, frames: frames, failure: .picture) { sample in
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            guard time.isNumeric, time.epoch == 0, let image = CMSampleBufferGetImageBuffer(sample),
                  VideoHitSearch.brightness(of: image, into: &cells) else { throw VideoPadImportError.picture }
            detector.add(cells, at: time.seconds)
            measured += 1
        }
        guard measured > 0 else { throw VideoPadImportError.picture }
        return detector.cuts
    }
}
