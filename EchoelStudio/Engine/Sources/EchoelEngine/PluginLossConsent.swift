/// Leaving a song whose plugin gave no settings asks once: the first try is refused and said, the same
/// try again within two minutes goes through. A plugin that never gives settings must not lock the
/// musician into the song, and an answer from an hour ago is none for what was played since.
public struct PluginLossConsent: Sendable {
    public static let lifetime: Duration = .seconds(120)
    private var asked: (losses: [String], at: ContinuousClock.Instant)?

    public init() {}

    /// Whether the song may be left now. `losses`: the units whose settings the song does not hold.
    public mutating func mayLeave(losing losses: [String], now: ContinuousClock.Instant) -> Bool {
        guard !losses.isEmpty else {
            asked = nil
            return true
        }
        if let asked, asked.losses == losses, asked.at.duration(to: now) <= Self.lifetime {
            self.asked = nil
            return true
        }
        asked = (losses, now)
        return false
    }
}
