/// The regular MPE stream has one serialized sender. Never let a latency reduction, or
/// a cleanup marked "immediate", get ahead of a note already submitted to CoreMIDI.
/// Once the deadline passes, zero recovers its normal meaning (deliver immediately).
public struct MPEOutputSchedule: Sendable {
    private var latest: UInt64 = 0

    public init() {}

    public mutating func time(for proposed: UInt64, now: UInt64) -> UInt64 {
        // Equal times are valid within a chord. Preserve order when a later batch
        // would otherwise jump backwards across an already queued one.
        if latest > now && proposed < latest {
            if latest < UInt64.max { latest += 1 }
            return latest
        }
        latest = proposed
        return proposed
    }

    /// The clock conversion can be invalid during hardware changes. Do not trap or wrap.
    public static func adding(ticks: Double, to hostTime: UInt64) -> UInt64 {
        guard ticks.isFinite, ticks >= 0, let delta = UInt64(exactly: ticks.rounded(.towardZero)) else {
            return hostTime
        }
        let result = hostTime.addingReportingOverflow(delta)
        return result.overflow ? hostTime : result.partialValue
    }
}
