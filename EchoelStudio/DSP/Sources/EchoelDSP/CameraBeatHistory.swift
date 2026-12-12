/// Beat-derived camera modulation uses the closing beats of overlapping analysis windows.
/// The capture clock advances independently of polls and of BPM estimates from autocorrelation.
public struct CameraBeatHistory: Sendable {
    public private(set) var readings = BeatDerivedSources.Readings(hrv: nil, coherence: nil)
    public var breath: Double? { breathing.breath }

    private let maximumAge: Double
    private var intervals: [Double] = []
    private var frameSteps: [Double] = []
    private var lastSeen: Double?
    private var lastAccepted: Double?
    private var breathing = BreathEstimator()

    public init(maximumAgeSeconds: Double) {
        precondition(maximumAgeSeconds.isFinite && maximumAgeSeconds > 0)
        maximumAge = maximumAgeSeconds
    }

    /// A later scan may repeat an expired window. Keep the cursor when discarding the old run.
    private mutating func clearRun() {
        intervals.removeAll(keepingCapacity: true)
        frameSteps.removeAll(keepingCapacity: true)
        lastAccepted = nil
        readings = .init(hrv: nil, coherence: nil)
        breathing.reset()
    }

    public mutating func age(to now: Double) {
        guard let lastAccepted else { return }
        if !now.isFinite || now < lastAccepted || now - lastAccepted > maximumAge {
            clearRun()
        } else {
            breathing.age(to: now)
        }
    }

    public mutating func receive(intervals incoming: [Double], endingAt times: [Double],
                                 frameMilliseconds: Double, now: Double) {
        guard now.isFinite, frameMilliseconds.isFinite, frameMilliseconds > 0,
              incoming.count == times.count else {
            age(to: now)
            return
        }
        var changed = false
        for (interval, time) in zip(incoming, times) {
            guard time.isFinite, time >= 0, time <= now, lastSeen.map({ time > $0 }) ?? true else { continue }
            lastSeen = time
            guard interval > 250, interval < 2_000 else { continue }
            // The analyzer can discard a peak or an interval. A compacted array
            // does not imply adjacent beats, even within the freshness deadline.
            if let lastAccepted, time - lastAccepted > maximumAge
                || abs(time - interval / 1_000 - lastAccepted) > RRAdjacency.toleranceSeconds {
                clearRun()
            }
            lastAccepted = time
            intervals.append(interval)
            frameSteps.append(frameMilliseconds)
            breathing.add(intervalMilliseconds: interval, endingAt: time, resolutionMilliseconds: frameMilliseconds)
            changed = true
        }
        if changed {
            if intervals.count > 64 {
                frameSteps.removeFirst(intervals.count - 64)
                intervals.removeFirst(intervals.count - 64)
            }
            // Only the camera timestamps peaks on a frame grid. A constant period
            // can look like alternating short and long beats. Leave the modulation
            // absent while frame rounding alone explains the whole window.
            // A rejected double interval cannot supply evidence of variation.
            // Test exactly the continuous runs used for successive differences.
            let runs = RRIntervalHygiene.acceptedSegments(rrMs: intervals)
            if let step = frameSteps.max(), runs.allSatisfy({ Self.fitsSteadyPeriod($0, frame: step) }) {
                readings = .init(hrv: nil, coherence: nil)
            } else {
                readings = BeatDerivedSources.readings(rrMs: intervals)
            }
        }
        age(to: now)
    }

    /// For N beats between two rounded peaks the total timing error is at most
    /// one frame, regardless of N. Intersect the possible periods of every span.
    /// The coarsest frame in the retained window also covers a change of rate.
    /// At most 2,080 spans on the camera polling path, never on the audio thread.
    private static func fitsSteadyPeriod(_ intervals: [Double], frame: Double) -> Bool {
        var minimum = 0.0
        var maximum = Double.infinity
        let tolerance = frame + 1e-5  // milliseconds, for timestamp subtraction
        for start in intervals.indices {
            var elapsed = 0.0
            for end in start..<intervals.count {
                elapsed += intervals[end]
                let count = Double(end - start + 1)
                minimum = Swift.max(minimum, (elapsed - tolerance) / count)
                maximum = Swift.min(maximum, (elapsed + tolerance) / count)
                if minimum > maximum { return false }
            }
        }
        return true
    }
}
