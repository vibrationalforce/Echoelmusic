/// Control-side ownership of two mutually exclusive consumers of the same input.
/// AudioEngine serializes these transitions on the main actor. No callback reads this state.
/// Reserve before asking for permission. Keep the USB token until the writer has drained.
public struct StudioInputLease: Sendable {
    public enum Use: Equatable, Sendable { case voice, liveSet }

    public private(set) var owner: Use?
    private var serial: UInt64 = 0

    public init() {}

    public mutating func acquire(_ use: Use) -> UInt64? {
        guard owner == nil else { return nil }
        serial &+= 1
        owner = use
        return serial
    }

    public func holds(_ use: Use, id: UInt64) -> Bool {
        owner == use && id == serial
    }

    @discardableResult
    public mutating func release(_ use: Use, id: UInt64) -> Bool {
        guard holds(use, id: id) else { return false }
        owner = nil
        return true
    }
}

public extension LiveSetArchive.Layout {
    var twoHourBytes: Int64 { bytesPerSecond * 7_200 }

    /// Decimal GB, rounded up after reserving the greater of 3 GB and 25% of PCM.
    /// This is a preflight threshold, not a reservation by the filesystem.
    var twoHourMinimum: Int64 {
        let total = twoHourBytes + max(3_000_000_000, twoHourBytes / 4)
        return ((total + 999_999_999) / 1_000_000_000) * 1_000_000_000
    }

    func canStart(free: Int64?, requireTwoHours: Bool) -> Bool {
        guard let free, free > 256 * 1_024 * 1_024 + 10 * bytesPerSecond else { return false }
        return !requireTwoHours || free >= twoHourMinimum
    }
}
