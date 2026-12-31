import EchoelCore
import EchoelDSP
import Foundation
import Observation

/// Keep the pitch window and its mutable DSP state on one serial executor.
private actor VoicePitchWorker {
    private let tracker: HumTracker

    init(rate: Double, reference: Double) {
        tracker = HumTracker(sampleRate: rate, concertA: reference)
    }

    func append(_ samples: [Float]) -> Int? {
        tracker.append(samples)
        return tracker.currentPitch
    }

    func finish() -> [VoiceTone] {
        tracker.finish().map {
            VoiceTone(pitch: $0.pitch, velocity: $0.velocity, start: $0.startSeconds, duration: $0.durationSeconds)
        }
    }
}

/// Exactly one explicit listening gesture. A cancelled permission prompt, previous recognizer or
/// in-flight pitch estimate cannot take over the next gesture. No microphone audio is saved.
@MainActor
@Observable
final class VoiceSession {
    enum Phase { case idle, opening, speaking, humming, finishing }
    private(set) var phase: Phase = .idle
    private(set) var sampleCount = 0
    private(set) var filterReady = false
    private(set) var partial = ""
    private(set) var pitch: Int?
    private(set) var seconds = 0
    private(set) var monitoring = false
    private(set) var tones: [VoiceTone] = []
    var request = ""
    var message: String?
    var busy: Bool { phase != .idle }

    // Sample-rate updates are only read by the small foreground Field timeline.
    @ObservationIgnored private var activation = VoiceActivation()
    @ObservationIgnored private let speech = StudioSpeech()
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private weak var input: AudioEngine?
    @ObservationIgnored private var inputID: UInt64?
    @ObservationIgnored private var ending = false
    private static let overtaken = "Audio or an export started, so listening stopped. Nothing was added. Try again."

    func localField(_ frame: FieldFrame) -> FieldFrame { activation.localField(frame) }

    func forgetVoice() {
        if busy { cancel() }
        activation.forget()
        sampleCount = 0
        filterReady = false
    }

    func clearMelody() {
        guard !busy else { return }
        tones = []
        message = nil
    }

    func begin(engine: AudioEngine, store: ProjectStore, locale: Locale?, monitor: TrackID?,
               mode: VoiceActivation.Mode, onRequest: @escaping @MainActor () -> Void,
               available: @escaping @MainActor () -> Bool) {
        guard !busy, available() else { return }
        if locale != nil {
            guard activation.begin(mode) else {
                message = "Check your voice filter and try again."
                return
            }
        }
        guard let owner = engine.reserveVoiceInput() else {
            activation.cancel()
            message = "Input is in use. Finish the other recording or USB check first."
            return
        }
        input = engine
        inputID = owner
        let current = UUID()
        token = current
        let document = store.documentGeneration
        let original = store.project
        let reference = original.context.concertPitch
        phase = .opening
        ending = false
        seconds = 0
        message = nil
        capture = Task { @MainActor [weak self] in
            guard let self else {
                if engine.voiceInputID == owner { engine.stopVoiceInput() }
                return
            }
            guard token == current else { return }
            guard !Task.isCancelled, engine.voiceInputID == owner,
                  store.documentGeneration == document, available() else {
                cancel("The input or song changed. Please try again.")
                return
            }
            if locale != nil {
                let allowed = await speech.authorize()
                guard token == current else { return }
                guard allowed else {
                    cancel("Allow speech recognition in Settings or type a request. Humming needs only the microphone.")
                    return
                }
            }
            guard token == current else { return }
            guard engine.voiceInputID == owner, store.documentGeneration == document, available() else {
                cancel("The input or song changed. Please try again.")
                return
            }
            let opened = await engine.startVoiceInput(id: owner, while: {
                self.token == current && store.documentGeneration == document && available()
            })
            guard token == current else { return }
            guard opened, engine.voiceInputID == owner else {
                cancel(engine.microphoneDenied ? "Allow microphone access in Settings or type a request." :
                       "Input 1 is unavailable. Check the audio route and stop any recording.")
                return
            }
            let rate = engine.voiceSampleRate
            guard (8_000...384_000).contains(rate) else { cancel("Unsupported input sample rate."); return }
            let worker: VoicePitchWorker?
            if let locale {
                worker = nil
                phase = .speaking
                do {
                    try speech.start(sampleRate: rate, locale: locale, onText: { [weak self] text, final in
                        guard let self, self.token == current else { return }
                        guard available(), store.documentGeneration == document,
                              self.phase == .finishing || (engine.voiceInputID == owner && engine.voiceIsCurrent) else {
                            self.cancel("The input or song changed. Please speak again.")
                            return
                        }
                        guard !final || store.project == original else {
                            self.cancel("The song changed. Please speak again.")
                            return
                        }
                        switch self.activation.receive(text, final: final) {
                        case .pending:
                            // An unverified speaker's partial transcript is never shown.
                            if mode == .direct { self.partial = text }
                        case .cancelled:
                            self.cancel("Listening cancelled. No changes were made.")
                        case .ignored:
                            self.cancel(mode == .learn ? "Say just “Hey Echoel” clearly and try again."
                                        : "No request accepted. Check the phrase and try again.")
                        case .mismatch:
                            self.cancel("Voice too different or unclear. Try again or type your request.")
                        case .learned:
                            self.sampleCount = self.activation.count
                            self.filterReady = self.activation.ready
                            self.cancel(self.filterReady ? "Voice filter ready." : "Sample accepted.")
                        case .request(let command):
                            self.cancel()
                            self.request = command
                            // Deliver immediately under this gesture's token. A later view update
                            // cannot accidentally preview a different, newly typed request.
                            onRequest()
                        }
                    }, onError: { [weak self] reason in
                        guard self?.token == current else { return }
                        self?.cancel(reason)
                    })
                } catch { cancel(error.localizedDescription); return }
            } else {
                worker = VoicePitchWorker(rate: rate, reference: reference)
                phase = .humming
            }
            let limit = locale == nil ? HumTracker.maximumSeconds : (mode == .learn ? 6 : 30)
            let started = ContinuousClock.now
            var received = 0
            var lastFrame = started
            while token == current && !Task.isCancelled {
                guard available() else { cancel(Self.overtaken); return }
                guard store.documentGeneration == document,
                      store.project.context.concertPitch == reference,
                      engine.voiceInputID == owner, let samples = engine.readVoiceInput() else {
                    cancel("Input changed or fell behind. Nothing was added. Try again.")
                    return
                }
                let now = ContinuousClock.now
                if !samples.isEmpty {
                    lastFrame = now
                    received += samples.count
                    let elapsed = Int(Double(received) / rate)
                    if seconds != elapsed { seconds = elapsed }
                    if let worker {
                        let note = await worker.append(samples)
                        guard token == current else { return }
                        guard engine.voiceInputID == owner, engine.voiceIsCurrent, available(),
                              store.documentGeneration == document, store.project.context.concertPitch == reference else {
                            cancel("The input or song changed. Please hum again.")
                            return
                        }
                        if pitch != note || (monitor != nil && monitoring != engine.canMonitorHum) {
                            pitch = note
                            monitoring = monitor != nil && engine.canMonitorHum
                            if let note, let monitor, monitoring { engine.monitorHum(track: monitor, pitch: note) }
                            else { engine.stopAudition() }
                        }
                    } else {
                        activation.append(samples, sampleRate: rate)
                        speech.append(samples)
                        guard token == current else { return }
                    }
                }
                if now - lastFrame > .seconds(2) { cancel("No input frames. Check the microphone or USB route."); return }
                if ending || Double(received) >= rate * limit || now - started >= .seconds(limit) {
                    phase = .finishing
                    releaseInput()
                    if let worker {
                        let notes = await worker.finish()
                        guard token == current else { return }
                        guard available(), store.documentGeneration == document,
                              store.project.context.concertPitch == reference else {
                            cancel("The song changed. Please hum again.")
                            return
                        }
                        cancel()
                        if notes.isEmpty {
                            message = "No clear melody. Hum one note at a time near the microphone."
                        } else {
                            tones = notes
                            message = "\(notes.count) MIDI notes ready. Review the timing before applying."
                        }
                    } else {
                        speech.finish()
                        // The last words can take seconds. Audio that starts meanwhile still goes first.
                        while token == current, !Task.isCancelled {
                            guard available() else { cancel(Self.overtaken); return }
                            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                        }
                    }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
        }
    }

    func finish() {
        guard phase == .speaking || phase == .humming else { return }
        ending = true
    }

    private func releaseInput() {
        if let inputID, input?.voiceInputID == inputID { input?.stopVoiceInput() }
        inputID = nil
        input = nil
        monitoring = false
        pitch = nil
    }

    func cancel(_ reason: String? = nil) {
        token = UUID()
        capture?.cancel()
        capture = nil
        speech.cancel()
        activation.cancel()
        releaseInput()
        partial = ""
        phase = .idle
        message = reason
    }
}
