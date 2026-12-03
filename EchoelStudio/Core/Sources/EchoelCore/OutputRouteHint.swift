import Foundation

/// The status-line hint that sound leaves the device over a wireless link (the founder's answer for
/// week 50: a hint as soon as the output runs over Bluetooth). Bluetooth and AirPlay play late — 150 ms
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
        /// Anything else: the speaker, wired headphones, an interface, a line output, HDMI, a car.
        /// Only the two wireless links above are named; their delay is the one the musician has in
        /// the ears while playing.
        case wired
    }

    /// The smallest reported latency the text names, in seconds.
    public static let shownLatency = 0.05

    /// The wireless link of a route, or nil when every output is played on time. Bluetooth wins
    /// over AirPlay when both report: it is the one in the musician's ears.
    public static func wireless(_ outputs: [Link]) -> Link? {
        if outputs.contains(.bluetooth) { return .bluetooth }
        if outputs.contains(.airPlay) { return .airPlay }
        return nil
    }

    /// The text for the status line, or nil for a route with no wireless link. `reportedLatency`
    /// is the session's output latency in seconds. It is shown only from `shownLatency` to ten
    /// seconds: below, it is not yet the wireless link's (iOS may still report the earlier route
    /// right after the change), and "plays late (… 6 ms)" would contradict itself.
    public static func text(for outputs: [Link], reportedLatency: Double) -> String? {
        guard let link = wireless(outputs) else { return nil }
        let name = link == .bluetooth ? "Bluetooth" : "AirPlay"
        let late: String
        if reportedLatency.isFinite, reportedLatency >= Self.shownLatency, reportedLatency <= 10 {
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
