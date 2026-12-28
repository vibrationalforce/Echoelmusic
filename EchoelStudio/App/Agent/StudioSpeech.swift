#if canImport(AVFoundation) && canImport(Speech)
import AVFoundation
import Foundation
import Speech

/// One spoken request at a time. The engine owns the input, audio route and clock.
/// Only the controller's drained mono batches reach this object, never the render callback.
@MainActor
final class StudioSpeech {
    private var active: StudioSpeechUtterance?

    func authorize() async -> Bool {
        await SpeechTranscription.authorize()
    }

    /// The callback receives the entire evolving transcript. Only a final result is
    /// suitable for a proposal. A cancelled request delivers no further callbacks.
    func start(sampleRate: Double, locale: Locale,
               onText: @escaping @MainActor (String, Bool) -> Void,
               onError: @escaping @MainActor (String) -> Void) throws {
        cancel()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw Failure(SpeechTranscription.Failure.notAllowed.message)
        }
        guard sampleRate.isFinite, sampleRate > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else {
            throw Failure("Choose an audio input with a valid sample rate.")
        }

        // A recognizer can fall back to the keyboard's language. Do not silently
        // use it, or start a request on a recognizer that cannot work offline.
        guard let language = locale.language.languageCode,
              let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.locale.language.languageCode == language,
              recognizer.supportsOnDeviceRecognition else {
            throw Failure(SpeechTranscription.Failure.notOnDevice(SpeechTranscription.name(of: locale)).message)
        }
        guard recognizer.isAvailable else {
            throw Failure("Speech recognition is temporarily unavailable. Try again or type your request.")
        }

        let run = StudioSpeechUtterance(recognizer: recognizer, format: format, onText: onText, onError: onError)
        run.request.requiresOnDeviceRecognition = true
        run.request.shouldReportPartialResults = true
        run.request.taskHint = .dictation
        run.request.contextualStrings = ["Hey Echoel", "BPM", "MIDI", "Kick", "Hi-Hat", "Snare", "Phaser", "Swing", "Synth",
                                         "Bass", "Reverb", "Delay", "Bossa Nova"]
            + (language.identifier == "de" ? ["Stopp", "Abbrechen", "Takte", "Moll", "Dur", "Akkorde"]
                                      : ["Stop", "Cancel", "bars", "minor", "major", "chords"])
        active = run
        let id = run.id
        run.task = recognizer.recognitionTask(with: run.request) { @Sendable [weak self] result, error in
            // Only value types cross the actor boundary. Speech can still reply
            // after cancellation, or after the next utterance has already begun.
            let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let final = result?.isFinal == true
            let failed = error != nil || result == nil
            Task { @MainActor [weak self] in
                guard let self, self.active?.id == id else { return }
                self.receive(text, final: final, failed: failed)
            }
        }
    }

    func append(_ samples: [Float]) {
        guard let run = active, !run.ended, !samples.isEmpty else { return }
        var offset = 0
        while offset < samples.count {
            let count = min(8192, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: run.format, frameCapacity: AVAudioFrameCount(count)),
                  let channel = buffer.floatChannelData?[0] else {
                fail("Could not prepare the input for speech recognition. Try again.")
                return
            }
            for index in 0..<count {
                let sample = samples[offset + index]
                channel[index] = sample.isFinite ? sample : 0
            }
            buffer.frameLength = AVAudioFrameCount(count)
            run.request.append(buffer)
            offset += count
        }
    }

    /// End the audio once and allow the recognizer to finish its last word.
    /// Never treat an earlier partial result as final on timeout.
    func finish() {
        guard let run = active, !run.ended else { return }
        run.endInput()
        let id = run.id
        run.timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard let self, self.active?.id == id else { return }
            self.fail("Speech recognition took too long. Try again or type your request.")
        }
    }

    func cancel() {
        let previous = active
        active = nil
        previous?.stop()
    }

    private func receive(_ text: String, final: Bool, failed: Bool) {
        guard let run = active else { return }
        if failed || (final && text.isEmpty) {
            fail("Could not recognize the request. Check the input and language, or type the request.")
        } else if final {
            // Speech may finish naturally before the musician taps Stop.
            active = nil
            run.task = nil
            run.stop()
            run.onText(text, true)
        } else if !run.ended, !text.isEmpty {
            run.onText(text, false)
        }
    }

    private func fail(_ message: String) {
        guard let run = active else { return }
        cancel()
        run.onError(message)
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

/// Kept exclusively by StudioSpeech. The recognition handler captures only
/// the ID and a weak owner, so dropping the controller also stops the task.
private final class StudioSpeechUtterance {
    let id = UUID()
    let recognizer: SFSpeechRecognizer
    let format: AVAudioFormat
    let request = SFSpeechAudioBufferRecognitionRequest()
    let onText: @MainActor (String, Bool) -> Void
    let onError: @MainActor (String) -> Void
    var task: SFSpeechRecognitionTask?
    var timeout: Task<Void, Never>?
    private(set) var ended = false

    init(recognizer: SFSpeechRecognizer, format: AVAudioFormat,
         onText: @escaping @MainActor (String, Bool) -> Void,
         onError: @escaping @MainActor (String) -> Void) {
        self.recognizer = recognizer
        self.format = format
        self.onText = onText
        self.onError = onError
    }

    func endInput() {
        guard !ended else { return }
        ended = true
        request.endAudio()
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        endInput()
        task?.cancel()
        task = nil
    }

    deinit { stop() }
}
#endif
