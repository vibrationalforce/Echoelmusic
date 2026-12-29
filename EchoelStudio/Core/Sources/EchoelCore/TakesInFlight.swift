/// The takes being written into the open song's package, each from the file made for it until it
/// is on the song or given up, and what the app owes them on the way.
public struct TakesInFlight: Equatable, Sendable {
    /// Every one of them: meanwhile the package neither moves nor closes.
    public private(set) var ids: Set<MediaID> = []
    /// Those no longer captured: the file closes, is read and is laid on the song.
    private var landing: Set<MediaID> = []
    /// What the strip read when the last take landed, while others are still landing.
    private var said: String?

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

    /// `id` is on the song, or given up, and the status strip reads `line` now.
    public mutating func landed(_ id: MediaID, line: String?) {
        ids.remove(id)
        landing.remove(id)
        said = landing.isEmpty ? nil : line
    }

    /// What of the strip's `line` outlasts the next edit of the song, which clears it: what a take
    /// said that landed while another is still landing. That one's landing is such an edit, a
    /// moment later, and nobody could have read the line by then.
    public func staying(of line: String?) -> String? {
        guard let said, let line, line.contains(said) else { return nil }
        return said
    }
}
