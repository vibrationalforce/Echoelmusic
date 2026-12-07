/// Beat-derived modulation sources share only a continuous run of RR intervals. A pulse-only
/// notification does not extend that run. Time is the monotonic arrival time on the receiver.
public struct StrapBeatHistory: Sendable {
    public static let maximumIntervals = 64
    public private(set) var intervals: [Double] = []
    public private(set) var readings = BeatDerivedSources.Readings(hrv: nil, coherence: nil)
    public var breath: Double? { estimator.breath }

    private let maximumAge: Double
    private var lastIntervalTime: Double?
    private var estimator = BreathEstimator()

    public init(maximumAgeSeconds: Double) {
        precondition(maximumAgeSeconds.isFinite && maximumAgeSeconds > 0)
        maximumAge = maximumAgeSeconds
    }

    public mutating func reset() {
        intervals.removeAll(keepingCapacity: true)
        readings = .init(hrv: nil, coherence: nil)
        lastIntervalTime = nil
        estimator.reset()
    }

    public mutating func age(to now: Double) {
        guard let last = lastIntervalTime else { return }
        guard now.isFinite, now >= last, now - last <= maximumAge else {
            reset()
            return
        }
        estimator.age(to: now)
    }

    public mutating func receive(_ packet: HeartRateMeasurement, at now: Double) {
        age(to: now)
        guard now.isFinite, !packet.rrIntervalsMilliseconds.isEmpty else { return }
        lastIntervalTime = now
        let incoming = packet.rrIntervalsMilliseconds.suffix(Self.maximumIntervals)
        let excess = intervals.count + incoming.count - Self.maximumIntervals
        if excess > 0 { intervals.removeFirst(excess) }
        intervals.append(contentsOf: incoming)
        readings = BeatDerivedSources.readings(rrMs: intervals)
        estimator.add(packet: Array(incoming), arrivedAt: now)
    }
}
