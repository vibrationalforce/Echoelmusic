import CoreMotion
import EchoelCore
import EchoelEngine
import Foundation
import Observation

/// The musician enables one local device-motion owner. General Phone Motion feeds the song's
/// four routes at 60 Hz. The 30 Hz hand filter drives only one internal synth. The serial
/// sensor queue receives raw readings. A background watchdog checks freshness ten times a second.
/// The diagnostics contain lifecycle events and durations only.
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
    /// The sources this class feeds right now: all four or none. Changes only when samples start
    /// or stop arriving.
    private(set) var measuring: Set<ModulationSource> = []

    nonisolated static let sampleInterval = 1.0 / 60

    @ObservationIgnored var output: ModulationInputs?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.echoelmusic.studio.body.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    @ObservationIgnored private var processor: PhoneMotionFeed?
    @ObservationIgnored var bindHandFilter: ((HandFilterBinding?) -> Void)?
    private(set) var filterTrack: TrackID?
    private(set) var pauseReason: String?
    var acceptsMotion: Bool { motion.isDeviceMotionAvailable }
    private var tooHot: Bool {
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .serious || thermal == .critical
    }
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let started = ContinuousClock.now
    /// Phone Motion's life in the diagnostics log (BR-8): on, lost, measured again, off. Fixed words
    /// and durations only, never a tilt or a movement: the log is a file the musician shares.
    @ObservationIgnored private var lifecycle = BodySourceLog(.motion)

    var isOn: Bool { status != .off }

    /// Standard Phone Motion retains its four song routes. The hand filter has its own
    /// transient value for the selected internal synth. Only one motion manager runs.
    func start() { start(track: nil, range: .standard) }

    func start(track: TrackID?, range: TiltFilterControl.Range) {
        if isOn { stop() }
        pauseReason = nil
        guard !tooHot else { pauseReason = "Bewegung pausiert. Das Gerät ist zu warm."; return }
        guard let output, acceptsMotion else { status = .unavailable; return }
        let binding = track.map { HandFilterBinding(track: $0) }
        filterTrack = track
        bindHandFilter?(binding)
        let feed = PhoneMotionFeed(output: output, handFilter: binding, range: range)
        processor = feed
        noteLifecycle(lifecycle.start(at: nowMilliseconds))
        status = .waiting
        motion.deviceMotionUpdateInterval = track == nil ? Self.sampleInterval : 1.0 / 30
        let callback = Self.handler(for: feed) { [weak self] in
            guard let self, self.processor === feed else { return }
            self.pause("Bewegung pausiert. Der Sensor liefert keine Daten. Starte erneut oder bediene den Filter von Hand.")
        }
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue, withHandler: callback)
        ticker = feed.startWatchdog { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.processor === feed else { return }
                // If the editor was busy, present the latest state instead of queued transitions.
                let fresh = feed.isMeasuring(at: ProcessInfo.processInfo.systemUptime)
                let next: Status = fresh ? .measuring : .waiting
                guard self.status != next else { return }
                self.status = next
                self.measuring = fresh && self.filterTrack == nil ? Set(PhoneMotion.sources) : []
                self.noteLifecycle(self.lifecycle.measures(fresh, at: self.nowMilliseconds))
            }
        }
    }

    func stop() {
        pauseReason = nil
        guard isOn else { return }
        processor?.stop()
        processor = nil
        ticker?.cancel()
        ticker = nil
        motion.stopDeviceMotionUpdates()
        filterTrack = nil
        bindHandFilter?(nil)
        measuring = []
        status = .off
        noteLifecycle(lifecycle.stop(at: nowMilliseconds))
    }

    func pause(_ reason: String) {
        guard processor != nil else { return }
        stop()
        pauseReason = reason
    }

    func checkTemperature() {
        if tooHot { pause("Bewegung pausiert. Das Gerät ist zu warm.") }
    }

    /// Built away from main-actor isolation. The worker passes only numeric values to its own feed.
    private nonisolated static func handler(for feed: PhoneMotionFeed,
                                            onFailure: @escaping @MainActor @Sendable () -> Void) -> CMDeviceMotionHandler {
        let callback: @Sendable (CMDeviceMotion?, (any Error)?) -> Void = { data, error in
            if error != nil {
                feed.stop()
                Task { @MainActor in onFailure() }
                return
            }
            guard let data else { return }
            let reading = PhoneMotion.Reading(seconds: data.timestamp, roll: data.attitude.roll,
                pitch: data.attitude.pitch, yawRate: data.rotationRate.z, accelerationX: data.userAcceleration.x,
                accelerationY: data.userAcceleration.y, accelerationZ: data.userAcceleration.z)
            feed.take(reading, at: ProcessInfo.processInfo.systemUptime)
        }
        return callback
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
