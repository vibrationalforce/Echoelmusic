import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import Observation
import os

/// The rear camera as a body source (wave W1): a fingertip on the lens, lit by the flash, read as a
/// pulse (rPPG). Off until the musician chooses "Camera"; only then does iOS ask for the camera.
/// This class is the ONE owner of the camera's life (`CameraCapture`), of the analyzer
/// (`PulseAnalyzer`) and of the exposure policy (`RPPGExposureLock`), on the main actor.
///
/// It publishes what the strap publishes: the pulse through a `BodyChannel` (a value only while it
/// is real — trusted, from this run, fresh), HRV and coherence from the beat-to-beat intervals once
/// enough clean beats exist, the breath read from the timing of those beats (`BreathEstimator`,
/// W12b) once it is clearly a breath, and the four as modulation sources into `output`.
///
/// What the frames become: three averaged numbers per frame, on the capture queue, pushed into a
/// queue the 10 Hz loop here drains in one batch — never a task per frame (10.76.48). No frame,
/// no image and no sample is kept or written anywhere; the camera feed never leaves the device.
/// The flash is steady at one level, never pulsed (the 3 Hz law applies to light the eye sees).
///
/// Observed properties change at most about once a second (`beatsPerMinute`, `cue`, `status`,
/// `measuring`), so a readout may read them without churning (Law 6). The analyzer's own 15 Hz
/// state is not observable at all.
@MainActor
@Observable
final class CameraPulseSource {
    enum Status: Equatable {
        case off
        /// The camera cannot be used in this build or on this device; the text says why.
        case unavailable(String)
        /// Camera access is off in Settings.
        case denied
        /// Asking for access, opening the camera.
        case starting
        /// The camera runs; `cue` says what the finger should do.
        case measuring
        /// iOS holds the camera (a call, Control Centre, the background); it resumes by itself.
        case interrupted
    }

    private(set) var status: Status = .off
    /// The last trusted rate, only while `pulse` holds a value.
    private(set) var beatsPerMinute: Int?
    /// What the finger should do right now; `.locked` while a pulse is trusted.
    private(set) var cue: PulseCue = .coverLens
    /// The sources that carry a value right now — what a route would actually follow. Changes
    /// only when a source starts or stops being measured, so a menu may read it (Law 6).
    private(set) var measuring: Set<ModulationSource> = []

    /// The pulse channel: normalized 0 … 1 over 40 … 200 bpm, nil while not measured. Not observed:
    /// it steps on every tick, and nothing on screen needs the channel itself.
    @ObservationIgnored private(set) var pulse = BodyChannel(maximumAgeMilliseconds: CameraPulseSource.freshMilliseconds,
                                                           minimumQuality: PulseTrust.displayThreshold)

    var flowPulse: FlowTempo.LivePulse? {
        isOn ? FlowTempo.LivePulse(from: pulse, at: nowMilliseconds) : nil
    }

    /// The modulation channel and the analyzer use the same capture deadline.
    nonisolated static let freshMilliseconds = Int64(PulseAnalyzer.maximumCaptureGapSeconds * 1_000)
    /// The loop's period: drains the frames, steps the exposure policy, refreshes the cue.
    nonisolated static let tickMilliseconds = 100
    /// Every tenth tick publishes to the channel — about once a second, like the strap's packets.
    nonisolated static let publishEveryTicks = 10
    /// The sources the camera feeds. The breath joined with its producer (W12b).
    nonisolated static let feeds: [ModulationSource] = [.heartRate, .hrv, .coherence, .breath]
    nonisolated static let glideSeconds = 0.6
    nonisolated static let glideStepSeconds = 1.0 / 30
    /// Frames per second below which the pulse band cannot be measured (the camera throttled to a trickle).
    nonisolated static let minMeasurableInboundHz = 6.0
    /// The analyzer's window counts as full from here (150 samples at 15 fps).
    nonisolated static let fullWindowSamples = 140

    /// Where the pulse goes as the modulation sources (W2), gliding like the strap's.
    @ObservationIgnored var output: ModulationInputs?
    @ObservationIgnored private var capture: CameraCapture?
    @ObservationIgnored private var analyzer = PulseAnalyzer()
    @ObservationIgnored private var exposure = RPPGExposureLock()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var glide: Task<Void, Never>?
    /// The current run; a start that resumes from its awaits with another number is not the owner.
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var sequence: Int64 = 0
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var beatHistory = CameraBeatHistory(maximumAgeSeconds: PulseAnalyzer.maximumCaptureGapSeconds)
    @ObservationIgnored private var gliding: [ModulationSource: Double] = [:]
    /// Frames per second the loop actually drains, smoothed; seeded at the nominal rate so a
    /// fresh start never reads as a stall.
    @ObservationIgnored private var cadence = CameraFrameCadence(startedAt: 0)
    /// When the cue became `.finding` and stayed there, in host milliseconds; 0 while it is not.
    @ObservationIgnored private var findingSince: Int64 = 0
    @ObservationIgnored private var stallWasRhythmless: Bool?
    @ObservationIgnored private var suspended = false
    /// THE arbitration of the rear camera for the whole app (`CameraArbitration`): take > pulse >
    /// sky. This class owns it because it is the camera's long-lived owner; a take
    /// (`VideoTakeRecorder`) and the sky view (`SkyCamera`) ask here and open the camera only when
    /// it answers so — never two capture sessions on the one lens.
    @ObservationIgnored private var arbitration = CameraArbitration()
    /// The sky view's camera layer may hold the camera now. Observed: it changes only at a hand-over.
    private(set) var skyHoldsCamera = false
    /// A video take holds the camera: a pulse chosen now waits suspended, and `resume()` opens it
    /// when the take gives the camera back.
    var takeHoldsCamera: Bool { arbitration.holder == .take }
    /// The current holder's generation; a callback stamped with an older one is stale.
    var cameraGeneration: UInt64 { arbitration.generation }
    func isCameraCurrent(_ generation: UInt64) -> Bool { arbitration.isCurrent(generation) }
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "body")
    /// The camera pulse's life in the diagnostics log (BR-8): on, lost, measured again, off. Fixed
    /// words and durations only, never a pulse: the log is a file the musician shares.
    @ObservationIgnored private var lifecycle = BodySourceLog(.camera)

    var isOn: Bool { status != .off }

    var canRetry: Bool {
        switch status {
        case .unavailable, .denied: true
        case .off, .starting, .measuring, .interrupted: false
        }
    }

    // MARK: - On and off

    /// The musician chose the camera. Asks for access the first time, then opens the camera and
    /// lights the flash. A build without the camera permission text refuses here, visibly, instead
    /// of letting iOS end the app at the first access.
    func start() {
        if canRetry { stop() }
        guard !isOn else { return }
        noteLifecycle(lifecycle.start(at: nowMilliseconds))
        guard CameraCapture.hasUsageDescription else {
            status = .unavailable("This build carries no camera permission text; the camera stays closed.")
            cue = .coverLens
            log.error("camera pulse refused: NSCameraUsageDescription is missing from the bundle")
            return
        }
        generation &+= 1
        let run = generation
        suspended = false
        carry(arbitration.choosePulse())
        for event in arbitration.pulseStart(permission: CameraCapture.permission()) { apply(event) }
        if takeHoldsCamera {
            suspended = true
            status = .interrupted
            return
        }
        status = .starting
        Task { @MainActor [weak self] in
            await self?.open(run: run)
        }
    }

    /// The musician turned it off: the camera is released, the flash is off, every value is gone.
    func stop() {
        guard isOn else { return }
        noteLifecycle(lifecycle.stop(at: nowMilliseconds))
        generation &+= 1
        closeCamera()
        // After the camera is closed: a waiting sky layer may take it now.
        carry(arbitration.dropPulse())
        apply(.stop)
        status = .off
        cue = .coverLens
        beatsPerMinute = nil
        forgetTake()
    }

    // MARK: - The other claimants (take, sky)

    /// A take wants the camera: it gets it — the pulse pausing, the sky layer closing — and the
    /// answer is the take's generation. Nil while a take already holds it.
    func beginTake() -> UInt64? {
        guard let steps = arbitration.beginTake() else { return nil }
        carry(steps)
        return arbitration.generation
    }

    /// The take ended: the camera goes back to a chosen pulse, else to a waiting sky view.
    func endTake() {
        carry(arbitration.endTake())
    }

    /// The sky view opened and would show its camera layer; `skyHoldsCamera` says when it may.
    func wantSky() {
        carry(arbitration.wantSky())
    }

    /// The sky view closed.
    func dropSky() {
        carry(arbitration.dropSky())
    }

    /// Carries out what the arbitration answered. Opening and closing the pulse's own camera is
    /// `start()`/`stop()`'s work; the steps here are what the OTHER claimants' moves mean for it.
    private func carry(_ steps: [CameraArbitration.Step]) {
        for step in steps {
            switch step {
            case .suspendPulse: suspend()
            case .resumePulse: resume()
            case .openSky: if !skyHoldsCamera { skyHoldsCamera = true }
            case .closeSky: if skyHoldsCamera { skyHoldsCamera = false }
            case .openPulse, .closePulse, .openTake, .closeTake: break
            }
        }
    }

    /// A production camera takes the lens (camera-arbitration: production wins): the pulse pauses
    /// without turning off, and `resume()` reopens it. Called through `beginTake()`/`endTake()`.
    func suspend() {
        guard isOn, !suspended else { return }
        noteLifecycle(lifecycle.measures(false, at: nowMilliseconds, losing: .takeHoldsCamera))
        suspended = true
        generation &+= 1
        closeCamera()
        apply(.suspend)
        status = .interrupted
        forgetTake()
    }

    func resume() {
        guard isOn, suspended else { return }
        suspended = false
        generation &+= 1
        let run = generation
        status = .starting
        apply(.resume)
        Task { @MainActor [weak self] in
            await self?.open(run: run)
        }
    }

    /// Ask, open, light, run the loops — unless a stop or another start came first.
    private func open(run: UInt64) async {
        let granted = await CameraCapture.requestAccess()
        guard run == generation, isOn else { return }
        apply(.permission(granted ? .granted : .denied, source: .camera, epoch: pulse.epoch))
        guard granted else {
            stop()
            status = .denied
            cue = .cameraDenied
            return
        }
        let capture = makeCapture(run: run)
        self.capture = capture
        do {
            try await capture.start(epoch: run)
        } catch {
            // A stop or a newer start owns the state now; the camera this call opened is torn down
            // only when it is a stop that won (a newer start has its own session to keep).
            guard run == generation else {
                if !isOn { capture.stop() }
                return
            }
            log.warning("camera pulse could not start: \(String(describing: error), privacy: .public)")
            stop()
            status = .unavailable(Self.words(for: error))
            return
        }
        guard run == generation else {
            if !isOn { capture.stop() }
            return
        }
        capture.setTorch(true)
        analyzer.start()
        exposure.reset()
        cadence = CameraFrameCadence(startedAt: ProcessInfo.processInfo.systemUptime)
        tick = 0
        status = .measuring
        cue = .coverLens
        startLoops()
        log.notice("camera pulse started")
    }

    private func makeCapture(run: UInt64) -> CameraCapture {
        CameraCapture { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.generation == run else { return }
                self.cameraEvent(event)
            }
        }
    }

    private func closeCamera() {
        loop?.cancel()
        loop = nil
        glide?.cancel()
        glide = nil
        capture?.setTorch(false)
        capture?.unlockExposure()
        capture?.stop()
        capture = nil
        analyzer.reset()
        exposure.reset()
        clearMeasured()
    }

    private func forgetTake() {
        beatHistory = CameraBeatHistory(maximumAgeSeconds: PulseAnalyzer.maximumCaptureGapSeconds)
        findingSince = 0
        stallWasRhythmless = nil
        cadence = CameraFrameCadence(startedAt: ProcessInfo.processInfo.systemUptime)
    }

    static func words(for error: Error) -> String {
        guard let start = error as? CameraCapture.StartError else { return "The camera could not be opened. Close other apps that use it and choose the camera again." }
        switch start {
        case .noCamera: return "This device has no rear camera to read a pulse from. Use a heart rate strap instead."
        case .configurationFailed: return "The camera could not be opened. Another app may be using it: close it and try again."
        }
    }

    // MARK: - Camera events (main actor, from the session queue)

    private func cameraEvent(_ event: CameraCapture.Event) {
        guard isOn, !suspended else { return }
        switch event {
        case .interrupted:
            noteLifecycle(lifecycle.measures(false, at: nowMilliseconds, losing: .interrupted))
            apply(.suspend)
            if status != .interrupted { status = .interrupted }
            clearMeasured()
        case .resumed, .restarted:
            noteLifecycle(lifecycle.measures(false, at: nowMilliseconds, losing: .interrupted))
            _ = capture?.samples.drain()
            apply(.resume)
            clearMeasured()
            forgetTake()
            // A resumed session keeps a locked exposure from before: hand it back to auto and
            // let the policy re-lock on the finger as it is now; the window re-acquires from clean.
            capture?.unlockExposure()
            exposure.sessionReset()
            analyzer.reset()
            analyzer.start()
            tick = 0
            cue = .coverLens
            if status != .measuring { status = .measuring }
        case .failed(let reason):
            noteLifecycle(lifecycle.measures(false, at: nowMilliseconds, losing: .failed))
            // Release the lens and the request together. A subsequent video take
            // must never resume a stopped channel or turn its torch back on.
            stop()
            status = .unavailable(reason)
        }
    }

    // MARK: - The loop

    private func startLoops() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(CameraPulseSource.tickMilliseconds))
                guard let self, !Task.isCancelled else { break }
                self.poll()
            }
        }
        glide?.cancel()
        glide = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CameraPulseSource.glideStepSeconds))
                guard let self, !Task.isCancelled else { break }
                self.glideTowardsPulse()
            }
        }
    }

    /// One tick: the frames since the last one into the analyzer, in order and with their capture
    /// times; then the exposure policy, the cue, and the channel on acquisition or every tenth tick.
    private func poll() {
        guard status == .measuring || status == .interrupted, let capture else { return }
        let drained = capture.samples.drain()
        for sample in drained {
            analyzer.process(red: sample.red, green: sample.green, blue: sample.blue, at: sample.time)
        }
        cadence.record(count: drained.count, lastFrame: drained.last?.time, at: ProcessInfo.processInfo.systemUptime)
        apply(.tick)
        guard status == .measuring else { return }

        let trusted = PulseTrust.isTrustworthy(confidence: analyzer.confidence, autoStrength: analyzer.autoStrength)
        // Exposure policy ticks must not repeatedly count one frozen camera image.
        if !drained.isEmpty { steerExposure(capture, trusted: trusted) }
        let uptime = ProcessInfo.processInfo.systemUptime
        let measuredAt = analyzer.trustedMeasurementTime(at: uptime)
        let enoughFrames = cadence.warmingUp || cadence.rate >= Self.minMeasurableInboundHz
        updateCue(trusted: measuredAt != nil && enoughFrames)

        tick += 1
        // A trustworthy new measurement can restore a missing source immediately.
        guard tick % Self.publishEveryTicks == 0 || pulse.freshValue(at: Int64(uptime * 1_000)) == nil else { return }
        // A camera throttled to a trickle cannot carry the pulse band: publish nothing, and the
        // channel runs stale by itself.
        guard enoughFrames else { return }
        guard let measuredAt else { return }
        let bpm = analyzer.estimatedBPM
        let quality = PulseTrust.quality(confidence: analyzer.confidence, autoStrength: analyzer.autoStrength)
        sequence += 1
        // The analyzer's own estimate moves the song, as measured and never rounded to a whole beat
        // first (BR-12): on the scale Apple Health shares (`PulseScale`), outside 40 … 200 bpm no
        // pulse. Only the number shown is whole beats.
        let normalized = PulseScale.normalized(beatsPerMinute: bpm)
        let accepted = apply(.sample(.init(source: .camera, epoch: pulse.epoch, sequence: sequence,
                            capturedMilliseconds: Int64(measuredAt * 1_000), value: normalized, quality: quality)))
        if accepted {
            let shown = Int(bpm.rounded())
            if beatsPerMinute != shown { beatsPerMinute = shown }
            let captureRate = analyzer.actualRate > 0 ? analyzer.actualRate : PulseAnalyzer.nominalSampleRate
            beatHistory.receive(intervals: analyzer.rrIntervalsMs, endingAt: analyzer.beatTimes,
                                frameMilliseconds: 1_000 / captureRate, now: uptime)
        }
    }

    private func steerExposure(_ capture: CameraCapture, trusted: Bool) {
        let input = RPPGExposureLock.Input(fingerDetected: analyzer.isFingerDetected,
                                           brightness: analyzer.brightness,
                                           red: analyzer.redChannel,
                                           autoStrength: Float(analyzer.autoStrength),
                                           confidence: Float(analyzer.confidence),
                                           windowFull: analyzer.windowSize >= Self.fullWindowSamples,
                                           settled: trusted)
        switch exposure.tick(input) {
        case .none:
            break
        case .lock:
            capture.lockExposure()
            capture.setTorch(true)   // an exposure change can drop the torch
        case .unlock(let flush):
            capture.unlockExposure()
            switch flush {
            case .none: break
            case .keepEstimate: analyzer.resetForRecovery(keepEstimate: true)
            case .dropEstimate: analyzer.resetForRecovery(keepEstimate: false)
            }
        case .flushWindow:
            analyzer.resetForRecovery(keepEstimate: false)
        }
    }

    /// The placement classification, from the live signal, then the one thing an instant cannot
    /// know: how long a clean contact has produced nothing. Assigned only on change.
    private func updateCue(trusted: Bool) {
        var next: PulseCue
        if cadence.waitingForFrames {
            next = .noFrames
        } else if trusted, analyzer.estimatedBPM > 0 {
            next = .locked
        } else if capture?.isTorchUnavailable == true {
            next = .noLight
        } else if !analyzer.isFingerDetected {
            next = .coverLens
        } else if RPPGExposureLock.isWashedOut(brightness: analyzer.brightness, red: analyzer.redChannel) {
            next = .tooBright
        } else if PulseAnalyzer.isMotionAmplitude(analyzer.filteredAmplitude) {
            next = .holdStill
        } else if analyzer.filteredAmplitude < 0.0008 {
            next = .pressGently
        } else {
            next = .finding
        }
        let now = nowMilliseconds
        if next == .finding {
            if findingSince == 0 { findingSince = now }
            if let rhythmless = stallWasRhythmless {
                next = .stalled(hasRhythmlessSignal: rhythmless)
            } else if now - findingSince >= Int64(PulseCue.stalledAfterSeconds * 1_000) {
                // Latched once: a signal of the wrong shape (re-place the finger) or none at all.
                let rhythmless = analyzer.confidence >= PulseTrust.displayThreshold
                    || analyzer.autoStrength >= PulseTrust.trustAutoFloor
                stallWasRhythmless = rhythmless
                next = .stalled(hasRhythmlessSignal: rhythmless)
            }
        } else {
            findingSince = 0
            stallWasRhythmless = nil
        }
        if next != cue { cue = next }
    }

    /// One step of the glide: each source towards its measurement, or absent at once without one.
    /// HRV, coherence and the breath exist only while the pulse does — they come from its beats.
    private func glideTowardsPulse() {
        let factor = 1 - Foundation.exp(-Self.glideStepSeconds / Self.glideSeconds)
        let uptime = ProcessInfo.processInfo.systemUptime
        let pulseValue = pulse.freshValue(at: Int64(uptime * 1_000))
        beatHistory.age(to: uptime)
        for source in Self.feeds {
            let target: Double? = switch source {
            case .heartRate: pulseValue
            case .hrv: pulseValue == nil ? nil : beatHistory.readings.hrv
            case .coherence: pulseValue == nil ? nil : beatHistory.readings.coherence
            case .breath: pulseValue == nil ? nil : beatHistory.breath
            default: nil
            }
            guard let target else {
                if gliding.removeValue(forKey: source) != nil { output?.set(source, nil) }
                continue
            }
            // The breath is already a curve in time, turned to now at every step; a glide would
            // put it behind the breath again.
            let next: Double
            if source == .breath {
                next = target
            } else {
                next = gliding[source].map { $0 + (target - $0) * factor } ?? target
            }
            gliding[source] = next
            output?.set(source, next)
        }
        let now = Set(gliding.keys)
        if now != measuring {
            measuring = now
            noteLifecycle(lifecycle.measures(!now.isEmpty, at: nowMilliseconds))
        }
    }

    private func clearMeasured() {
        for source in Self.feeds { output?.set(source, nil) }
        gliding = [:]
        if !measuring.isEmpty { measuring = [] }
        if beatsPerMinute != nil { beatsPerMinute = nil }
    }

    // MARK: - Steps

    private var nowMilliseconds: Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1_000)
    }

    @discardableResult
    private func apply(_ event: BodyChannel.Event) -> Bool {
        let step: BodyChannel.Step
        do {
            step = try pulse.step(event, at: nowMilliseconds)
        } catch {
            log.error("body clock went back — \(String(describing: error), privacy: .public)")
            return false
        }
        if step.value == nil, beatsPerMinute != nil { beatsPerMinute = nil }
        return step.acceptedSample
    }

    /// Writes a line of the camera pulse's life to the diagnostics log; nil writes nothing.
    private func noteLifecycle(_ line: BodySourceLog.Line?) {
        if let line { DiagnosticLog.app.note(line) }
    }
}
