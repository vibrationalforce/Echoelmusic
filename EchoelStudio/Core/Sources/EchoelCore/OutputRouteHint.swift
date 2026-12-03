import Foundation

/// The status-line hint that sound leaves the device over a wireless link (FOUNDER_INBOX, week 50:
/// "a hint as soon as the output runs over Bluetooth"). Bluetooth and AirPlay play late — 150 ms
/// to 2 s, depending on the headphones or speaker — so a note played on the glass is heard after
/// the touch, and a take played to it lands late. The hint says so once, when the route becomes
/// wireless; it is not repeated for every route change iOS reports while the route stays wireless.
///
/// A value type with the rule only: the app maps the session's port types to `Link` and reads the
/// session's own reported output latency, which a wireless device may understate.
public enum OutputRouteHint {
    /// How one output port carries the sound.
    public enum Link: Sendable, Equatable {
        case bluetooth
        case airPlay
        /// Anything played on time: the speaker, wired headphones, an interface, a line output,
        /// HDMI or a car's cable. Only the two wireless links above are late enough to name.
        case wired
    }

    /// The wireless link of a route, or nil when every output is played on time. Bluetooth wins
    /// over AirPlay when both report: it is the one in the musician's ears.
    public static func wireless(_ outputs: [Link]) -> Link? {
        if outputs.contains(.bluetooth) { return .bluetooth }
        if outputs.contains(.airPlay) { return .airPlay }
        return nil
    }

    /// The text for the status line, or nil for a route played on time. `reportedLatency` is the
    /// session's output latency in seconds; a value that is no number, zero or below, or longer
    /// than ten seconds is left out rather than shown.
    public static func text(for outputs: [Link], reportedLatency: Double) -> String? {
        guard let link = wireless(outputs) else { return nil }
        let name = link == .bluetooth ? "Bluetooth" : "AirPlay"
        let late: String
        if reportedLatency.isFinite, reportedLatency > 0, reportedLatency <= 10 {
            let ms = Int((reportedLatency * 1_000).rounded())
            late = "plays late (the device reports \(ms) ms)"
        } else {
            late = "plays late"
        }
        return "Sound goes out over \(name) and \(late). To play and record in time, use wired headphones or an audio interface."
    }

    /// Whether a route change shows the hint: the route is wireless now and was not before, or the
    /// wireless link changed (Bluetooth to AirPlay). Staying on the same link says nothing again.
    public static func isNews(_ now: [Link], after before: Link?) -> Bool {
        guard let link = wireless(now) else { return false }
        return link != before
    }
}
