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

/// Control-side response to session notifications. A USB inspection may open its
/// own input graph. Only an explicit disruption should cancel that pending request.
public enum LiveInputChange: Sendable {
    case route, category(usbID: String?), interruption, servicesUnavailable, rebuild, background

    /// Compare the sink we connected, the post-start channel count and the current
    /// hardware. An interface may change its input without changing its output or UID.
    public static func matchesGraph(connected: Int, started: Int, graphRate: Double?,
                                    channels: Int, rate: Double, float32: Bool) -> Bool {
        guard float32, channels > 0, connected == channels, started == channels,
              let graphRate, graphRate == rate, let hz = Int(exactly: rate) else { return false }
        return (8_000...192_000).contains(hz)
    }

    public enum Action: Equatable, Sendable {
        case keep, discardCheck, stopAndDrain
    }

    public func action(checkedID: String?, busy: Bool) -> Action {
        switch self {
        case .category(let current) where checkedID == nil || current == checkedID:
            return .keep
        case .rebuild where checkedID == nil && !busy:
            return .keep
        case .background where busy:
            return .keep
        default:
            return busy ? .stopAndDrain : .discardCheck
        }
    }

    /// The caller already owns teardown or must defer it until iOS restores audio.
    public var deferInputClose: Bool {
        switch self {
        case .interruption, .servicesUnavailable, .rebuild: true
        case .background, .route, .category: false
        }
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
