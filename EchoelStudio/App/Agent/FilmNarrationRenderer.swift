import Foundation

#if canImport(AVFoundation)
import AVFoundation

/// A spoken take for a film shot. The caller owns the returned WAV and decides how to place it.
enum FilmNarrationRenderer {
    struct Voice: Identifiable, Sendable {
        let id: String
        let name: String
        let language: String
    }

    struct Audio: Sendable {
        let url: URL
        let sampleRate: Double
        let frameCount: Int
        let channels: Int
    }

    enum Failure: LocalizedError {
        case emptyText, unavailableVoice, invalidDestination, invalidAudio, stalled

        var errorDescription: String? {
            switch self {
            case .emptyText: "Enter narration text for this shot."
            case .unavailableVoice: "Choose an installed Apple system voice."
            case .invalidDestination: "Choose a new local WAV file for the narration."
            case .invalidAudio: "The selected voice did not produce a readable audio take."
            case .stalled: "The selected voice stopped providing audio. Try another installed voice."
            }
        }
    }

    @MainActor
    private static func installedVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.identifier.hasPrefix("com.apple.") }
    }

    @MainActor
    static func availableVoices() -> [Voice] {
        installedVoices().map { Voice(id: $0.identifier, name: $0.name, language: $0.language) }
            .sorted { ($0.language, $0.name, $0.id) < ($1.language, $1.name, $1.id) }
    }

    /// Only a complete take is installed at the new destination. No audio session or microphone is needed.
    @MainActor
    static func render(_ text: String, voiceID: String, to destination: URL) async throws -> Audio {
        try Task.checkCancellation()
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { throw Failure.emptyText }
        guard destination.isFileURL, destination.pathExtension.lowercased() == "wav" else { throw Failure.invalidDestination }
        guard let voice = installedVoices().first(where: { $0.identifier == voiceID }) else { throw Failure.unavailableVoice }

        let stage = FilmNarrationStage(destination: destination)
        defer { stage.discard() }
        let utterance = AVSpeechUtterance(string: line)
        utterance.voice = voice
        let synthesizer = AVSpeechSynthesizer()
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let sink = Writer(url: stage.temporaryURL, continuation: continuation)
        synthesizer.delegate = sink
        // A voice that never supplies a first buffer or completion must release its waiting caller.
        let watchdog = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(15))
                sink.checkProgress()
            }
        }
        defer {
            watchdog.cancel()
            synthesizer.delegate = nil
            synthesizer.stopSpeaking(at: .immediate)
        }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            synthesizer.write(utterance, toBufferCallback: sink.receive)
            for try await _ in stream {}
        } onCancel: {
            sink.fail(CancellationError())
        }
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: stage.temporaryURL)
        let format = file.processingFormat
        guard file.length > 0, let frames = Int(exactly: file.length), format.sampleRate.isFinite,
              format.sampleRate > 0, format.channelCount > 0, try hasSignal(file) else { throw Failure.invalidAudio }
        let result = Audio(url: destination, sampleRate: format.sampleRate, frameCount: frames, channels: Int(format.channelCount))
        try stage.publish()
        return result
    }

    /// Some unavailable system voices can finish with a nonempty silent buffer.
    /// The default AVAudioFile reader provides noninterleaved Float32 from the finished PCM file.
    private static func hasSignal(_ file: AVAudioFile) throws -> Bool {
        guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { return false }
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: chunk)
            guard chunk.frameLength > 0, let data = chunk.floatChannelData else { return false }
            for channel in 0..<Int(file.processingFormat.channelCount) {
                let samples = UnsafeBufferPointer(start: data[channel], count: Int(chunk.frameLength))
                if samples.contains(where: { $0.isFinite && $0 != 0 }) { return true }
            }
        }
        return false
    }

    /// AVFAudio owns the callback buffer. Consume it synchronously on that callback before returning it.
    private final class Writer: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let url: URL
        private let continuation: AsyncThrowingStream<Void, Error>.Continuation
        private var file: AVAudioFile?
        private var framesWritten: Int64 = 0
        private var done = false
        private var lastProgress = ContinuousClock.now

        init(url: URL, continuation: AsyncThrowingStream<Void, Error>.Continuation) {
            self.url = url
            self.continuation = continuation
        }

        func receive(_ buffer: AVAudioBuffer) {
            lock.withLock {
                guard !done else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer else { return finish(throwing: Failure.invalidAudio) }
                lastProgress = .now
                guard pcm.frameLength > 0 else { return finish() }
                do {
                    if file == nil {
                        let format = pcm.format
                        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                            AVNumberOfChannelsKey: Int(format.channelCount), AVLinearPCMBitDepthKey: 16,
                            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
                        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat,
                                               interleaved: format.isInterleaved)
                    }
                    guard let file else { return finish(throwing: Failure.invalidAudio) }
                    let expected = file.processingFormat
                    guard expected.sampleRate == pcm.format.sampleRate, expected.channelCount == pcm.format.channelCount,
                          expected.commonFormat == pcm.format.commonFormat, expected.isInterleaved == pcm.format.isInterleaved
                    else { return finish(throwing: Failure.invalidAudio) }
                    try file.write(from: pcm)
                    framesWritten += Int64(pcm.frameLength)
                } catch {
                    finish(throwing: error)
                }
            }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            lock.withLock { finish() }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            fail(CancellationError())
        }

        func fail(_ error: Error) { lock.withLock { finish(throwing: error) } }

        func checkProgress() {
            lock.withLock {
                if lastProgress.duration(to: .now) >= .seconds(45) { finish(throwing: Failure.stalled) }
            }
        }

        /// Close the file and flush its WAV header before releasing the awaiting task. Called under lock.
        private func finish(throwing error: Error? = nil) {
            guard !done else { return }
            done = true
            file = nil
            if let error { continuation.finish(throwing: error) }
            else if framesWritten > 0 { continuation.finish() }
            else { continuation.finish(throwing: Failure.invalidAudio) }
        }
    }
}
#endif

/// The working file lives on the same volume. A hard link atomically installs a new name without
/// replacing an existing take, including when two render tasks choose the same destination.
struct FilmNarrationStage: Sendable {
    let destination: URL
    let temporaryURL: URL

    init(destination: URL) {
        self.destination = destination
        temporaryURL = destination.deletingLastPathComponent().appendingPathComponent(".narration-" + UUID().uuidString + ".wav")
    }

    func publish() throws {
        try Task.checkCancellation()
        try FileManager.default.linkItem(at: temporaryURL, to: destination)
    }

    func discard() { try? FileManager.default.removeItem(at: temporaryURL) }
}
