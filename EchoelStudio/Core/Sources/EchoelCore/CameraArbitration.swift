import Foundation

/// A video take holds the camera until it ends, even when it switches lenses.
/// The pulse resumes only if the musician still has it selected. Otherwise the camera stays idle.
/// A generation identifies the current owner so callers can discard late callbacks.
public struct CameraArbitration: Equatable, Sendable {
    public enum Holder: Equatable, Sendable {
        case none
        case pulse
        case take
    }

    /// What the app does after a request.
    public enum Step: Equatable, Sendable {
        case openPulse
        case suspendPulse
        case resumePulse
        case closePulse
        case openTake
        case closeTake
    }

    public private(set) var holder: Holder = .none
    /// The musician has the pulse on — it holds the camera, or waits for a take to end.
    public private(set) var pulseChosen = false
    /// Raised at every change of holder; a callback carrying an older one is stale.
    public private(set) var generation: UInt64 = 0

    public init() {}

    /// The musician turned the camera pulse on.
    public mutating func choosePulse() -> [Step] {
        guard !pulseChosen else { return [] }
        pulseChosen = true
        guard holder == .none else { return [] }
        hand(to: .pulse)
        return [.openPulse]
    }

    /// Called only on an explicit selection. A previous capture interruption can
    /// outlive Off in BodyChannel. Only a current take should keep the new run suspended.
    public func pulseStart(permission: BodyChannel.Permission) -> [BodyChannel.Event] {
        guard pulseChosen else { return [] }
        let start = BodyChannel.Event.start(.camera, permission)
        return holder == .take ? [start, .suspend] : [.resume, start]
    }

    /// The musician turned the camera pulse off.
    public mutating func dropPulse() -> [Step] {
        guard pulseChosen else { return [] }
        pulseChosen = false
        guard holder == .pulse else { return [] }
        hand(to: .none)
        return [.closePulse]
    }

    /// A take wants the camera: it gets it, the pulse pausing first. Nil while a take holds it.
    public mutating func beginTake() -> [Step]? {
        guard holder != .take else { return nil }
        let before = holder
        hand(to: .take)
        return before == .pulse ? [.suspendPulse, .openTake] : [.openTake]
    }

    /// The take ended (stopped, failed or interrupted): the camera goes back to a chosen pulse.
    public mutating func endTake() -> [Step] {
        guard holder == .take else { return [] }
        if pulseChosen {
            hand(to: .pulse)
            return [.closeTake, .resumePulse]
        }
        hand(to: .none)
        return [.closeTake]
    }

    /// Whether a callback stamped with `generation` belongs to the holder now.
    public func isCurrent(_ stamped: UInt64) -> Bool { stamped == generation }

    private mutating func hand(to next: Holder) {
        holder = next
        generation &+= 1
    }
}
