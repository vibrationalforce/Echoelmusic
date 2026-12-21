/// Health of a clock input carrying MPC (or other sequencer) transport. Times are monotonic
/// host seconds. A timeout is deliberately much longer than a pulse even at the slowest tempo.
/// A silent cable cannot tell us where the next beat belongs. Keep the local transport running
/// at the last tempo, without following a stale position or implicitly starting the recorder.
public struct ExternalTransportWatch: Sendable {
    public enum State: Equatable, Sendable {
        case waiting, measuring, receiving, stopped, lost, disconnected
    }

    public private(set) var state: State = .waiting
    private var lastActivity: Double?
    private var needsAnchor = false
    public static let silence = 1.5

    public init() {}

    public mutating func disconnected() {
        state = .disconnected
        invalidateAnchor()
    }

    public mutating func reconnected() {
        if state == .disconnected { state = .lost }
    }

    /// After an audio interruption, Continue alone cannot restore the position
    /// discarded with the old follower. Preserve the state of a disconnected port.
    public mutating func invalidateAnchor() {
        lastActivity = nil
        needsAnchor = true
        if state != .disconnected { state = .lost }
    }

    /// Check again at the head of a batch so a busy UI cannot hide an entire dropout.
    @discardableResult
    public mutating func check(at seconds: Double) -> Bool {
        guard seconds.isFinite, let previous = lastActivity, seconds - previous >= Self.silence else { return false }
        invalidateAnchor()
        return true
    }

    /// False means discard the message, keeping the previous playing state.
    /// A Stop is always actionable on a connected route, including after clock loss.
    public mutating func accepts(_ status: UInt8, at seconds: Double) -> Bool {
        guard state != .disconnected, seconds.isFinite else { return false }
        switch status {
        case 0xFA, 0xF2:
            needsAnchor = false
            state = .waiting
            lastActivity = status == 0xFA ? seconds : nil
        case 0xFB:
            guard !needsAnchor else { return false }
            state = .waiting
            lastActivity = seconds
        case 0xFC:
            lastActivity = nil
            state = needsAnchor ? .lost : .stopped
        case 0xF8:
            guard !needsAnchor else { return false }
            // Some devices clock through Stop. Keep measuring tempo without restarting.
            if state != .stopped {
                if state != .receiving { state = .measuring }
                lastActivity = seconds
            }
        default:
            return false
        }
        return true
    }

    public mutating func measuredTempo() {
        if state == .measuring { state = .receiving }
    }
}
