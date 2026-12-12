/// Possible host-minus-guest clock offsets at the instant a musician checks the link.
/// This bounds the clocks only. Sound hardware and a musician's reaction have their own delays.
public enum JamClockWindow: Equatable, Sendable {
    case collecting
    case incompatible
    case bounded(ClosedRange<Double>)

    /// An explicit model assumption for the relative rate of the two monotonic clocks.
    public static let driftPPM = 100

    struct Exchange: Sendable {
        let sent: Double
        let received: Double
        /// H(sent) <= hostReceive and H(received) >= hostSend by causality.
        let upperAtSend: Double
        let lowerAtReceive: Double

        init(sent: Double, hostReceive: Double, hostSend: Double, received: Double) {
            self.sent = sent
            self.received = received
            upperAtSend = (hostReceive - sent).nextUp
            lowerAtReceive = (hostSend - received).nextDown
        }
    }

    /// The lower envelope is constrained at each receive and the upper at each send.
    /// Check every lower/upper pair: extrapolation to a late inspection could otherwise
    /// hide contradictory history. Only evaluated on request, for at most 32 probes.
    static func assess(_ exchanges: [Exchange], at now: Double, minimumSamples: Int) -> Self {
        guard exchanges.count >= minimumSamples, now.isFinite else { return .collecting }
        var lower = -Double.infinity, upper = Double.infinity
        func drift(_ a: Double, _ b: Double) -> Double {
            ((a - b).magnitude.nextUp * (Double(driftPPM) / 1_000_000).nextUp).nextUp
        }
        for observation in exchanges {
            guard observation.received <= now else { return .incompatible }
            for ceiling in exchanges {
                let allowed = (ceiling.upperAtSend + drift(observation.received, ceiling.sent)).nextUp
                if observation.lowerAtReceive > allowed { return .incompatible }
            }
            lower = max(lower, (observation.lowerAtReceive - drift(now, observation.received)).nextDown)
            upper = min(upper, (observation.upperAtSend + drift(now, observation.sent)).nextUp)
        }
        guard lower.isFinite, upper.isFinite, lower <= upper, (upper-lower).isFinite else { return .incompatible }
        return .bounded(lower...upper)
    }
}
