import EchoelCore

/// A manual reload concerns one specific unit, even if another song reuses the slot.
public struct PluginReload<Slot: Equatable & Sendable>: Equatable, Sendable {
    public let slot: Slot
    public let document: Int
    public let loadNumber: Int?

    public init(slot: Slot, document: Int, loadNumber: Int?) {
        self.slot = slot
        self.document = document
        self.loadNumber = loadNumber
    }

    public enum Decision: Equatable, Sendable {
        case keep, confirmLoss, reload
    }

    /// A failed load has no live settings to lose. For a live unit, an empty command list
    /// counts as a successful store even if reading the unit failed. Only that read failure
    /// can be overridden. A missing slot or a rejected edit must leave the unit alone.
    public func decision(stored: Bool, capture: PluginStateCapture?, confirming: Self?) -> Decision {
        guard confirming == nil || confirming == self else { return .keep }
        guard loadNumber != nil else { return .reload }
        guard stored, let capture else { return .keep }
        return capture.wasRead || confirming == self ? .reload : .confirmLoss
    }
}
