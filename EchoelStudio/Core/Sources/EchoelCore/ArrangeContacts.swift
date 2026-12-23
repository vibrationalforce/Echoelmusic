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

    /// A named accessibility command need not start a new canvas touch. It can run
    /// after all contacts lift without releasing the veto on a delayed drag end.
    public func canAppendClip(editable: Bool, accessibilityAction: Bool) -> Bool {
        editable && (accessibilityAction ? active == 0 : !blocksEdits)
    }
}

/// Ruler, loop strip and take lanes share the same six-point tap tolerance.
/// A vertical scroll must never seek, toggle the loop or change a comp.
public enum ArrangeGesture: Equatable, Sendable {
    case tap, horizontal, scroll

    public init(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite, abs(dy) <= max(abs(dx), 6) else {
            self = .scroll
            return
        }
        self = abs(dx) < 6 ? .tap : .horizontal
    }
}
