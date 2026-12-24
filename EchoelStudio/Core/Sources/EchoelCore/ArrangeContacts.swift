import Observation

/// Keep the existing travel for the body of a clip or region and for its finer grips.
public enum ArrangeDragZone: Double, CaseIterable, Sendable {
    case block = 6
    case grip = 2
}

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

    /// Check both preview and release. A scroll can curve back toward the horizontal
    /// before the finger lifts. Keep the same veto as a pinch through late callbacks.
    /// Returning close to the origin never snaps an off-grid clip onto the grid.
    public func allowsBlockDrag(_ zone: ArrangeDragZone, dx: Double, dy: Double) -> Bool {
        guard !blocksEdits else { return false }
        guard dx.isFinite, dy.isFinite else {
            blocksEdits = true
            return false
        }
        let x = abs(dx), y = abs(dy)
        if y >= zone.rawValue && y >= x {
            blocksEdits = true
            return false
        }
        return x >= zone.rawValue && x > y
    }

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
