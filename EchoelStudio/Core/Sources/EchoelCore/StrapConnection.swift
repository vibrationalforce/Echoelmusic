/// The selected heart rate strap. Never accept a delayed discovery after a timeout or Off.
public enum StrapConnection: Equatable, Sendable {
    case off, unavailable, denied, searching, notFound
    case connecting(String), connected(String), lost(String)

    public var acceptsDiscovery: Bool { self == .searching }

    public var canRetry: Bool {
        switch self {
        case .unavailable, .lost, .notFound: true
        case .off, .denied, .searching, .connecting, .connected: false
        }
    }
}
