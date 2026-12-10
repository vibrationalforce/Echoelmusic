import CoreMotion
import EchoelCore
import EchoelEngine
import Foundation
import Observation
import Synchronization
import os

/// The iPhone itself as a body source (Recovery 9): its tilt, its turning and how much it is moved
/// become four modulation sources (`PhoneMotion`). Off until the musician turns it on in the Body
/// Source menu; it runs beside the pulse source rather than instead of it, because it feeds other
/// modulation cells — one producer per source still holds.
///
/// CoreMotion samples at 60 Hz on an operation queue of this class's own. Each sample goes straight
/// from that queue into the lock-free modulation cells: no hop to the main actor per sample (the
/// 10.76.48 lesson). The main actor only starts, stops, and four times a second looks whether
/// samples still arrive — that is all `measuring` follows, so a menu may read it (Law 6).
///
/// Device motion needs no permission and asks nothing. Provenance is the camera's and the strap's
/// (`BioEgressPolicy.allowsEgress(.motion)`): measured here, so the values may leave the device —
/// but only through a route the musician makes. Connections send no motion on their own.
@MainActor
@Observable
final class PhoneMotionSource {
    enum Status: Equatable {
        case off
        /// This device has no motion sensors.
        case unavailable
        /// On; no sample yet, or none for a while.
        case waiting
        case measuring
    }

    private(set) var status: Status = .off
    /// The channels whose latest sample supplies a usable value.
    private(set) var measuring: Set<ModulationSource> = []

    nonisolated static let sampleInterval = 1.0 / 60
    /// No sample for this long and the four sources are absent until samples come back.
    nonisolated static let staleSeconds = 0.5

    private(set) var pointingStatus = PointingCalibration.Status()

    /// A separate, explicitly captured musical gesture. The continuous tilt routes and recorded
    /// takes keep using their existing channels. Both clocks count seconds since boot.
    func setPointingNeutral() -> Bool {
        guard let processor else { return false }
        let set = processor.pointing.withLock { $0.setNeutral(at: ProcessInfo.processInfo.systemUptime) }
        refreshPointing()
        return set
    }

    func forgetPointingNeutral() {
        processor?.pointing.withLock { $0.forgetNeutral() }
        refreshPointing()
    }

    func pointingPosition() -> PointingCalibration.Position? {
        processor?.pointing.withLock { $0.position(at: ProcessInfo.processInfo.systemUptime) }
    }

    func objectPosition(keeping position: SpatialPosition) -> (UUID, SpatialPosition)? {
        processor?.pointing.withLock { $0.objectPosition(at: ProcessInfo.processInfo.systemUptime, keeping: position) }
    }

    func roomBearing() -> RoomBearing? {
        processor?.pointing.withLock { $0.roomBearing(at: ProcessInfo.processInfo.systemUptime) }
    }

    private func refreshPointing() {
        let status = processor?.pointing.withLock { $0.status(at: ProcessInfo.processInfo.systemUptime) }
            ?? PointingCalibration.Status()
        if pointingStatus != status { pointingStatus = status }
    }

    @ObservationIgnored var output: ModulationInputs?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.echoelmusic.studio.body.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    @ObservationIgnored private var processor: PhoneMotionProcessor?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    private var take: MotionTake?
    private(set) var takeMessage: String?
    private(set) var shakeTrack: TrackID?
    /// The internal synth whose cutoff the phone's tilt moves, for this session only; nil: none.
    private(set) var handTrack: TrackID?
    @ObservationIgnored private var handGeneration = 0
    /// Hands a new binding to the engine, or nil to unbind; the engine closes the one it replaces.
    @ObservationIgnored var bindHandFilter: ((HandFilterBinding?) -> Void)?

    /// The tilt now moves `track`'s cutoff, around the pose the phone is in at the first reading;
    /// nil unbinds it. Only an internal synth of the open song can be chosen.
    func selectHandTrack(_ track: TrackID?, in store: ProjectStore) {
        let chosen = track.flatMap { store.project.track($0)?.instrument.device == .synth ? $0 : nil }
        guard chosen != handTrack else { return }
        handTrack = chosen
        handGeneration = store.documentGeneration
        let binding = chosen.map { HandFilterBinding(track: $0) }
        bindHandFilter?(binding)
        if let processor { queue.addOperation { @Sendable in processor.bindHand(binding) } }
    }

    /// The song changed: the hand lets go when its synth is gone, is no longer the internal synth,
    /// or another song is open.
    func songChanged(_ store: ProjectStore) {
        guard let track = handTrack else { return }
        if store.documentGeneration != handGeneration || store.project.track(track)?.instrument.device != .synth {
            selectHandTrack(nil, in: store)
        }
    }

    /// Lets the hand go without a song at hand: on Off and when the app leaves the screen.
    func releaseHand() {
        guard handTrack != nil else { return }
        handTrack = nil
        bindHandFilter?(nil)
        if let processor { queue.addOperation { @Sendable in processor.bindHand(nil) } }
    }
    @ObservationIgnored private var playShake: ((TrackID) -> Void)?
    @ObservationIgnored private var shakeEnabledSince = 0.0

    func selectShakeTrack(_ track: TrackID?, in store: ProjectStore, on engine: AudioEngine) {
        shakeTrack = track
        shakeEnabledSince = ProcessInfo.processInfo.systemUptime
        playShake = nil
        guard track != nil else { return }
        let generation = store.documentGeneration
        playShake = { [weak self, weak store, weak engine] id in
            guard let store, store.documentGeneration == generation,
                  store.project.track(id)?.instrument.device == .drums else {
                self?.shakeTrack = nil
                self?.playShake = nil
                return
            }
            engine?.audition(track: id, pitch: 36, velocity: 100)
        }
    }
    @ObservationIgnored private var takeTimer: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "body")
    @ObservationIgnored private let started = ContinuousClock.now
    /// Phone Motion's life in the diagnostics log (BR-8): on, lost, measured again, off. Fixed words
    /// and durations only, never a tilt or a movement: the log is a file the musician shares.
    @ObservationIgnored private var lifecycle = BodySourceLog(.motion)

    var isOn: Bool { status != .off }
    var isRecording: Bool { take != nil }

    /// Only the four Phone Motion channels are saved, after this explicit choice.
    func beginMotionTake(in store: ProjectStore, engine: AudioEngine) {
        guard take == nil, status == .measuring, engine.isPlaying else { return }
        takeMessage = nil
        take = MotionTake(store: store, engine: engine)
        sampleMotionTake()
        takeTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(17))
                guard !Task.isCancelled, let self, self.take != nil else { return }
                self.sampleMotionTake()
            }
        }
    }

    func finishMotionTake() {
        guard let take else { return }
        self.take = nil
        takeTimer?.cancel()
        takeTimer = nil
        guard take.store.documentGeneration == take.generation else {
            takeMessage = "Motion recording ended when the song changed."
            return
        }
        do {
            let result = try take.recording.commit(to: take.store)
            if result.reachedLimit {
                takeMessage = "Motion saved up to the song’s point limit."
            } else {
                takeMessage = result.channels == 0 ? "No motion was captured." : "Motion saved. Enabled takes follow their routes in audio exports."
            }
        } catch {
            takeMessage = "Motion could not be saved: " + error.localizedDescription
        }
    }

    private func sampleMotionTake() {
        guard let take else { return }
        let engine = take.engine
        guard engine.isPlaying, take.generation == take.store.documentGeneration else {
            finishMotionTake()
            return
        }
        let host = mach_absolute_time()
        // What sounds now, as the musician moves to it: after the loop's wrap the end of the pass
        // before, for the output latency (a quarter of a second on Bluetooth), not the bar before the loop.
        guard let heard = engine.soundingPosition(atHostTime: host), heard.tick >= 0,
              let rate = engine.sampleRate else {
            take.interrupted = true
            return
        }
        let time = engine.hostSeconds(host)
        let speed = rate / heard.samplesPerTick
        let wraps = engine.loopWrapCount
        if let last = take.last {
            let elapsed = time - last.time
            let travelled = heard.tick - last.tick
            // A locate, lost render anchor or delayed poll must not draw a line over unvisited time.
            if take.interrupted || elapsed > PhoneMotion.maximumGapSeconds {
                // A jump also absorbs any wrap the render made meanwhile; a later seek back
                // inside the loop must not be read as that wrap and fill time that never played.
                take.wrapsHandled = wraps
                take.recording.jump(from: last.tick, to: heard.tick)
            } else if travelled < -1, wraps != take.wrapsHandled, let loop = engine.activeLoop,
                      loop.contains(MusicalTime.integer(heard.tick.rounded(.down))) {
                // The render wrapped up to an output latency before the speaker does, so the wrap
                // is matched to any the render made since the last one heard, not to the last poll.
                take.wrapsHandled = wraps
                take.recording.jump(from: Double(loop.upperBound - 1), to: Double(loop.lowerBound))
            } else if travelled < -1 || travelled > (elapsed + 0.05) * max(speed, last.speed) {
                take.wrapsHandled = wraps
                take.recording.jump(from: last.tick, to: heard.tick)
            }
        }
        take.interrupted = false
        take.last = (heard.tick, time, speed, wraps)
        take.recording.record(at: heard.tick) { source in
            status == .measuring ? output?.shareableValue(source) : nil
        }
    }

    @MainActor
    private final class MotionTake {
        let store: ProjectStore
        let engine: AudioEngine
        let generation: Int
        var recording = PhoneMotionRecording()
        var last: (tick: Double, time: Double, speed: Double, wraps: Int64)?
        var interrupted = false
        /// The render's wrap count when the last wrap was heard.
        var wrapsHandled: Int64

        init(store: ProjectStore, engine: AudioEngine) {
            self.store = store
            self.engine = engine
            generation = store.documentGeneration
            wrapsHandled = engine.loopWrapCount
        }
    }

    /// The musician turned Phone Motion on.
    func start() {
        guard !isOn else { return }
        noteLifecycle(lifecycle.start(at: nowMilliseconds))
        guard motion.isDeviceMotionAvailable else {
            status = .unavailable
            log.notice("motion: no device motion on this device")
            return
        }
        let processor = PhoneMotionProcessor(output: output) { [weak self] sampleTime in
            Task { @MainActor [weak self] in
                guard let self, let track = self.shakeTrack, sampleTime >= self.shakeEnabledSince else { return }
                let age = ProcessInfo.processInfo.systemUptime - sampleTime
                guard (0...0.15).contains(age) else { return }
                self.playShake?(track)
            }
        }
        self.processor = processor
        status = .waiting
        motion.deviceMotionUpdateInterval = Self.sampleInterval
        // Roll and pitch need no north; `.xArbitraryZVertical` asks for no compass.
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue,
                                        withHandler: PhoneMotionProcessor.handler(processor, run: processor.currentRun))
        ticker = Task { @MainActor [weak self] in
            var seen: UInt64 = 0
            var quietTicks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let processor = self.processor else { return }
                let count = processor.sampleCount
                quietTicks = count == seen ? quietTicks + 1 : 0
                seen = count
                self.samplesArrive(quietTicks * 250 < Int(Self.staleSeconds * 1_000), count: count)
            }
        }
    }

    /// The musician turned it off, or chose Off: the sensor stops and the four values are gone.
    func stop() {
        guard isOn else { return }
        finishMotionTake()
        shakeTrack = nil
        playShake = nil
        releaseHand()
        noteLifecycle(lifecycle.stop(at: nowMilliseconds))
        ticker?.cancel()
        ticker = nil
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        if let processor {
            // A sample already on the queue is from the run that just ended and writes nothing;
            // the clearing runs after it on the same serial queue, so nothing lands after the clear.
            processor.endRun()
            queue.addOperation { @Sendable in processor.clear() }
        }
        processor = nil
        refreshPointing()
        for source in PhoneMotion.sources { output?.set(source, nil) }
        measuring = []
        status = .off
    }

    private func samplesArrive(_ fresh: Bool, count: UInt64) {
        guard isOn, let processor else { return }
        refreshPointing()
        let channels = PhoneMotion.measuredSources(fresh: fresh && count > 0) { output?.value($0) }
        guard channels != measuring else { return }
        let wasMeasuring = !measuring.isEmpty
        measuring = channels
        let isMeasuring = !channels.isEmpty
        if wasMeasuring != isMeasuring {
            status = isMeasuring ? .measuring : .waiting
            noteLifecycle(lifecycle.measures(isMeasuring, at: nowMilliseconds))
        }
        if !fresh {
            // A resumed sample can reach the serial queue before this cleanup.
            queue.addOperation { @Sendable in
                if processor.sampleCount == count { processor.clear() }
            }
        }
    }

    /// This class's own monotonic clock in milliseconds, for how long the motion sources measured.
    private var nowMilliseconds: Int64 {
        let elapsed = ContinuousClock.now - started
        return elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    }

    /// Writes a line of Phone Motion's life to the diagnostics log; nil writes nothing.
    private func noteLifecycle(_ line: BodySourceLog.Line?) {
        if let line { DiagnosticLog.app.note(line) }
    }
}

/// What runs on the motion queue: the smoothing state and the run token. Every method but
/// `endRun`, `currentRun` and `sampleCount` is called only on that serial queue, so `motion` has one
/// thread; the token and the counter are atomics the main actor reads.
final class PhoneMotionProcessor: @unchecked Sendable {
    private let output: ModulationInputs?
    private var motion = PhoneMotion()
    let pointing = Mutex(PointingCalibration())
    private var shake = ShakeTrigger()
    /// The hand on one synth's cutoff, if the musician bound one; queue-only, like `motion`.
    private var hand: HandFilterBinding?
    private var tilt = TiltFilterControl()
    private var tiltRun: TiltFilterControl.Run?
    private let onShake: @Sendable (Double) -> Void
    private let run = Atomic<UInt64>(1)
    private let samples = Atomic<UInt64>(0)
    /// Measured on this device, like the camera and the strap.
    private let mayLeaveDevice = BioEgressPolicy.allowsEgress(.motion)

    init(output: ModulationInputs?, onShake: @escaping @Sendable (Double) -> Void) {
        self.onShake = onShake
        self.output = output
    }

    var currentRun: UInt64 { run.load(ordering: .relaxed) }
    var sampleCount: UInt64 { samples.load(ordering: .relaxed) }

    /// The run is over: samples it already queued write nothing.
    func endRun() {
        _ = run.wrappingAdd(1, ordering: .relaxed)
    }

    /// One sample, on the queue.
    func take(_ reading: PhoneMotion.Reading, direction: PointingDirection?, run token: UInt64) {
        guard run.load(ordering: .relaxed) == token else { return }
        pointing.withLock { $0.observe(direction, seconds: reading.seconds) }
        let values = motion.take(reading)
        if shake.take(reading) { onShake(reading.seconds) }
        for source in PhoneMotion.sources {
            output?.set(source, values.value(for: source), mayLeaveDevice: mayLeaveDevice)
        }
        if let hand, let tiltRun {
            tilt.take(roll: reading.roll, stamp: reading.seconds, now: ProcessInfo.processInfo.systemUptime, run: tiltRun)
            hand.update(tilt.value)
        }
        _ = samples.wrappingAdd(1, ordering: .relaxed)
    }

    /// Binds the hand (the first reading after this is its neutral pose), or unbinds it. On the queue.
    func bindHand(_ binding: HandFilterBinding?) {
        hand = binding
        if binding == nil {
            tilt.stop()
            tiltRun = nil
        } else {
            tiltRun = tilt.begin(range: .standard)
        }
    }

    /// The four sources absent, and the next sample starts afresh. On the queue.
    func clear() {
        motion.reset()
        shake = ShakeTrigger()
        for source in PhoneMotion.sources { output?.set(source, nil) }
        // Samples stopped: the cutoff goes back to the song's value, and when they return the
        // pose the phone is in then becomes the new neutral, never a jump to the old reading.
        if let hand {
            hand.update(nil)
            tiltRun = tilt.begin(range: .standard)
        }
    }

    /// The handler CoreMotion calls on the motion queue. Built outside the main actor and
    /// `@Sendable`, so it carries no main-actor isolation check into that queue
    /// (`.claude/rules/swift-audio.md`); it hands plain numbers to `take` and nothing else.
    nonisolated static func handler(_ processor: PhoneMotionProcessor, run token: UInt64) -> CMDeviceMotionHandler {
        let handler: @Sendable (CMDeviceMotion?, (any Error)?) -> Void = { data, _ in
            guard let data else {
                processor.pointing.withLock { $0.observe(nil, seconds: ProcessInfo.processInfo.systemUptime) }
                return
            }
            let reading = PhoneMotion.Reading(seconds: data.timestamp, roll: data.attitude.roll,
                                              pitch: data.attitude.pitch, yawRate: data.rotationRate.z,
                                              accelerationX: data.userAcceleration.x,
                                              accelerationY: data.userAcceleration.y,
                                              accelerationZ: data.userAcceleration.z)
            let m = data.attitude.rotationMatrix, g = data.gravity
            let direction = PointingDirection(zRow: SIMD3(m.m31, m.m32, m.m33),
                                              zColumn: SIMD3(m.m13, m.m23, m.m33),
                                              gravity: SIMD3(g.x, g.y, g.z))
            processor.take(reading, direction: direction, run: token)
        }
        return handler
    }
}
