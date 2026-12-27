/// When the app's audio graph is tried again after a start that failed (ultra-audit R1). A start
/// fails when the session cannot be activated — the app launched or came back during a call, the
/// media services were reset, another app holds the hardware — and a failure that is final until
/// relaunch leaves Play greyed out. So a failure waits a short settle and tries again, a few
/// times, each wait longer; anything that can change the outcome (the app back in the foreground,
/// an interface plugged in or out, an interruption ended, the user asking) starts the count again.
public struct AudioRecoveryPolicy: Equatable, Sendable {
    /// The first wait; the n-th retry waits n times as long.
    public static var settle: Duration { .milliseconds(300) }
    /// Automatic tries after the first failure, before it waits for one of the events above.
    public static var retryLimit: Int { 3 }

    public private(set) var failures = 0
    public private(set) var waitingForForeground = false

    public init() {}

    public static func needsAudio(playing: Bool, recording: Bool, monitoring: Bool, following: Bool) -> Bool {
        playing || recording || monitoring || following
    }

    /// Once the system refuses a background playback start, wait for the foreground instead of
    /// spending retries on a start the system has just denied.
    public mutating func deferIfStartDenied(inBackground: Bool, startDenied: Bool) -> Bool {
        guard inBackground && startDenied else { return false }
        waitingForForeground = true
        return true
    }

    /// A start failed. Returns how long to wait before the next automatic try, or nil when the
    /// automatic tries are used up.
    public mutating func failed() -> Duration? {
        guard !waitingForForeground else { return nil }
        failures += 1
        guard failures <= Self.retryLimit else { return nil }
        return Self.settle * failures
    }

    /// The graph started, or something happened that can change the outcome: the count starts
    /// again.
    public mutating func reset() {
        failures = 0
        waitingForForeground = false
    }
}

/// Only ordinary playback can be resumed once after an interruption.
public struct InterruptionPlayback: Sendable {
    private var requestedDocument: Int?

    public init() {}

    public mutating func began(playing: Bool, recording: Bool, document: Int = 0) {
        requestedDocument = playing && !recording ? document : nil
    }

    /// An open, including a reload of the same URL, ends the old song's permission.
    public mutating func ended(shouldResume: Bool, document: Int = 0) -> Bool {
        defer { requestedDocument = nil }
        return shouldResume && requestedDocument == document
    }
}

/// Only idle suspension defers input. Playback can wake in the background without reopening it.
public struct IdleInputRestoration: Sendable {
    private var document: Int?

    public init() {}
    public var waiting: Bool { document != nil }

    public mutating func suspended(document: Int) {
        if self.document == nil { self.document = document }
    }

    /// nil means no input was deferred. A document change invalidates its previous input.
    public mutating func foreground(document: Int, microphoneGranted: Bool) -> Bool? {
        guard let previous = self.document else { return nil }
        self.document = nil
        return previous == document && microphoneGranted
    }
}
