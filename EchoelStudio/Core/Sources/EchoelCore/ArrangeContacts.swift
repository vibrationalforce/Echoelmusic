import Observation

/// An edit belongs to one uninterrupted single-finger sequence. Keep the veto through the
/// last lift: SwiftUI may deliver a drag's end after the magnification gesture has ended.
@MainActor @Observable
public final class ArrangeContacts {
    public private(set) var blocksEdits = false
    @ObservationIgnored private var active = 0

    public init() {}

    public func began(_ count: Int) {
        if active == 0 { blocksEdits = false }
        active += count
        if active > 1 { blocksEdits = true }
    }

    public func ended(_ count: Int, cancelled: Bool = false) {
        active = max(0, active - count)
        if cancelled { blocksEdits = true }
    }

    public func resetContacts() { active = 0 }
}
