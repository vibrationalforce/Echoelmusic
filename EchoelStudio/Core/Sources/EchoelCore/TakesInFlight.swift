/// The takes being written into the open song's package, each from the file made for it until it
/// is on the song or given up, and what the app owes them on the way.
public struct TakesInFlight: Equatable, Sendable {
    /// Every one of them: meanwhile the package neither moves nor closes.
    public private(set) var ids: Set<MediaID> = []
    /// Those no longer captured: the file closes, is read and is laid on the song.
    private var landing: Set<MediaID> = []

    public init() {}

    public var isEmpty: Bool { ids.isEmpty }

    /// Within seconds iOS suspends an app that has left the screen and plays nothing. A running
    /// audio take keeps it awake; one whose capture is over does not, nor does a film, which ends
    /// when the camera is taken away. So the app asks for time from there until they have landed.
    public var needTime: Bool { !landing.isEmpty }

    public mutating func began(_ id: MediaID) {
        ids.insert(id)
    }

    /// The capture of `id` is over. A take that has landed already, or never began, stays out.
    public mutating func captureEnded(_ id: MediaID) {
        if ids.contains(id) { landing.insert(id) }
    }

    /// `id` is on the song, or given up.
    public mutating func landed(_ id: MediaID) {
        ids.remove(id)
        landing.remove(id)
    }
}
