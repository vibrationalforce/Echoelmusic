import Observation

/// A finite profile for the one actuator that the Studio addresses on this device.
public struct FieldHapticPulse: Equatable, Sendable {
    public enum Zone: Sendable { case localDevice }
    public enum Texture: Sendable { case rounded, crisp }
    public let position: TimelineGeometry.Position
    public let zone: Zone
    public let texture: Texture
    public let intensity: Double

    public static let maximumIntensity = 0.65

    /// A beat poll may arrive just after the grid line. Never replay missed beats.
    static func at(_ tick: Tick, meter: MeterMap, limit: Double, strength: Double?) -> Self? {
        guard tick >= 0, tick <= MusicalTime.maximumTick, limit.isFinite, limit > 0,
              let strength, strength.isFinite, strength > 0,
              tick - meter.beatStart(at: tick) < max(1, meter.ticksPerBeat(at: tick) / 4) else { return nil }
        let position = TimelineGeometry.position(at: tick, meter: meter)
        let downbeat = position.beat == 1
        return Self(position: position, zone: .localDevice, texture: downbeat ? .crisp : .rounded,
                    intensity: min(limit, maximumIntensity) * (downbeat ? 1 : 0.55) * min(1, strength))
    }
}

@MainActor
public protocol FieldHapticOutput: AnyObject {
    var available: Bool { get }
    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws
    func play(_ pulse: FieldHapticPulse) throws
    func stop()
}

/// Control-rate state only. Each new view starts muted. A stopped engine can never re-arm itself.
@MainActor @Observable
public final class FieldHaptics {
    public enum State: Equatable { case off, armed, unavailable, interrupted }
    public private(set) var state = State.off
    public private(set) var limit = 0.3
    public private(set) var last: FieldHapticPulse?
    public var available: Bool { output.available }
    private let output: any FieldHapticOutput
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var previousBeat: Tick?
    @ObservationIgnored private var lastTime: Double?

    public init(output: any FieldHapticOutput) { self.output = output }

    public func arm() {
        guard state != .armed, limit > 0 else { return }
        guard available else { shutDown(.unavailable); return }
        generation &+= 1
        let token = generation
        do {
            try output.start { [weak self] in
                guard let self, self.generation == token else { return }
                self.shutDown(.interrupted)
            }
            if generation == token { state = .armed }
        } catch { shutDown(.interrupted) }
    }

    public func mute() { shutDown(.off) }

    private func shutDown(_ reason: State) {
        generation &+= 1
        state = reason
        last = nil
        previousBeat = nil
        // Keep the last physical request across rapid mute/re-arm cycles.
        output.stop()
    }

    public func setLimit(_ value: Double) {
        limit = value.isFinite ? min(max(0, value), FieldHapticPulse.maximumIntensity) : 0
        if limit == 0 { mute() }
    }

    public func transportStopped() { previousBeat = nil; last = nil }

    /// Read the existing audible transport clock on the UI actor. Leave at least 125 ms
    /// between two physical requests, including across seeks, restarts and tempo changes.
    /// Strength shapes the beat's amplitude. A missing source leaves that beat silent.
    public func observe(tick: Tick, meter: MeterMap, uptime: Double, strength: Double? = 1) {
        guard state == .armed else { return }
        guard available else { shutDown(.unavailable); return }
        guard uptime.isFinite, uptime >= 0, tick >= 0, tick <= MusicalTime.maximumTick else { return }
        let beat = meter.beatStart(at: tick)
        guard beat != previousBeat else { return }
        previousBeat = beat
        guard lastTime.map({ uptime - $0 >= 0.125 }) ?? true,
              let pulse = FieldHapticPulse.at(tick, meter: meter, limit: limit, strength: strength) else { return }
        do {
            try output.play(pulse)
            lastTime = uptime
            last = pulse
        } catch { shutDown(.interrupted) }
    }
}
