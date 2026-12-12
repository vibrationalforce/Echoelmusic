/// The selected heart rate strap. Never accept a delayed discovery after a timeout or Off.
public enum StrapConnection: Equatable, Sendable {
    case off, unavailable, denied, searching, notFound
    case connecting(String), connected(String), lost(String)

    public var acceptsDiscovery: Bool { self == .searching }

    /// A Bluetooth link alone cannot deliver a pulse. Keep the setup deadline
    /// armed until the measurement characteristic has subscribed successfully.
    public var awaitingSubscription: Bool {
        if case .connecting = self { return true }
        return false
    }

    public var acceptsMeasurement: Bool {
        if case .connected = self { return true }
        return false
    }

    public var canRetry: Bool {
        switch self {
        case .unavailable, .lost, .notFound: true
        case .off, .denied, .searching, .connecting, .connected: false
        }
    }
}
