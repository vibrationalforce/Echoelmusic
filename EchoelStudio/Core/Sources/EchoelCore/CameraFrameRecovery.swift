/// Session-queue policy. A session start buys time for frames to arrive, never proof
/// that a frame arrived. Only fresh advancing frames restore the retry budget.
public struct CameraFrameRecovery: Sendable {
    public enum Action: Equatable, Sendable { case wait, rebuild, stop }
    public static let maxAttempts = 6
    public static let stallSeconds = 4.0
    public static let cooldownSeconds = 6.0
    public private(set) var attempts = 0
    private var started: Double
    private var lastAttempt: Double?
    private var confirmingFrame: Double?
    private var stopped = false

    public init(startedAt time: Double) { started = time }

    /// The caller invokes this after a rebuild or an interruption, never for a frame.
    public mutating func resumed(at time: Double) {
        guard time.isFinite, time >= started else { return }
        started = time
        confirmingFrame = nil
    }

    /// The frame timestamp and uptime are read on different queues. Always sample uptime
    /// after taking the frame snapshot or an arriving frame can look like clock corruption.
    public mutating func poll(lastFrame: () -> Double?, uptime: () -> Double, running: Bool,
                              runtimeError: Bool = false) -> Action {
        let frame = lastFrame()
        return check(at: uptime(), lastFrame: frame, running: running, runtimeError: runtimeError)
    }

    /// Times are monotonic uptime seconds. Runtime errors and missing frames share a limit.
    public mutating func check(at now: Double, lastFrame: Double?, running: Bool,
                               runtimeError: Bool = false) -> Action {
        guard !stopped, now.isFinite, now >= started else { return .wait }
        let usable = lastFrame.flatMap { $0.isFinite && $0 > started && $0 <= now ? $0 : nil }
        if running && !runtimeError && now - (usable ?? started) <= Self.stallSeconds {
            // Polls run two seconds apart. A lone frame can stay fresh for two polls.
            if let frame = usable, now - frame <= 1 {
                if let before = confirmingFrame, frame - before >= 1, frame - before <= Self.stallSeconds {
                    attempts = 0
                }
                confirmingFrame = frame
            } else {
                confirmingFrame = nil
            }
            return .wait
        }
        confirmingFrame = nil
        if let lastAttempt, now - lastAttempt < Self.cooldownSeconds { return .wait }
        guard attempts < Self.maxAttempts else {
            stopped = true
            return .stop
        }
        attempts += 1
        lastAttempt = now
        return .rebuild
    }
}
