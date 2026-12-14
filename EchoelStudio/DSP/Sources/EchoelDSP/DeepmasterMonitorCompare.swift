import Foundation

/// Prepares a bounded excerpt for a local listening comparison, off the audio callback.
/// The fresh processor and the two listen buffers are independent of project state, the
/// live engine, bounced audio, stream output and the adaptive gain match in Deepmaster.
public enum DeepmasterMonitorCompare {
    public struct Stereo: Equatable, Sendable {
        public let left: [Float]
        public let right: [Float]
        public let sampleRate: Double

        public init(left: [Float], right: [Float], sampleRate: Double) {
            self.left = left
            self.right = right
            self.sampleRate = sampleRate
        }
    }

    public struct Excerpt: Equatable, Sendable {
        /// Listening copies. Neither one is a mastering render or a project edit.
        public let original: Stereo
        public let processed: Stereo
        /// Fixed linear attenuation in each listening copy; neither gain exceeds unity.
        public let originalGain: Double
        public let processedGain: Double
        public let latencySamples: Int
        /// RMS of (aligned processed − original) relative to original RMS, before listening
        /// attenuation. Nil is an exact null, not an unavailable or inaudible measurement.
        /// This is the entire chain's difference; not limiter Delta or a measure of quality.
        public let fullChainResidualDB: Double?
    }

    public enum Failure: Error, Equatable {
        case sampleRate, frameCount, latency, nonFiniteOrExcessiveSample, belowListeningFloor
    }

    /// Cap both work and memory before allocating. A valid excerpt is never silently truncated.
    public static let maximumFrames = 1_536_000
    /// Sample-peak headroom for the listening copies, not a true-peak or playback-volume limit.
    public static let samplePeakCeiling = 0.8912509381337456  // −1 dBFS
    private static let minimumMeanSquare = 1e-8  // −80 dB relative to full-scale sample power
    private static let maximumMagnitude = 16.0

    /// Process one bounded source in a fresh Deepmaster. The selected excerpt starts with clean
    /// history; it is not a claim about a part of an already-running mastering session. Feed zero
    /// for the delayed frames so no part of the selected excerpt is dropped for alignment.
    public static func render(_ source: Stereo, settings: Deepmaster.Settings,
                              live: Bool = false) throws -> Excerpt {
        let count = try validate(source)
        try validateSamples(source)
        var fixed = settings
        fixed.match = false
        let processor = Deepmaster(sampleRate: source.sampleRate, settings: fixed, live: live)
        processor.offline = true
        let latency = processor.latency
        guard (0...Int(source.sampleRate)).contains(latency) else { throw Failure.latency }
        var wetLeft: [Float] = []
        var wetRight: [Float] = []
        wetLeft.reserveCapacity(count + latency)
        wetRight.reserveCapacity(count + latency)
        for i in 0..<(count + latency) {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let a = i < count ? Double(source.left[i]) : 0
            let b = i < count ? Double(source.right[i]) : 0
            let (left, right) = processor.tick(a, b)
            guard allowed(left), allowed(right) else { throw Failure.nonFiniteOrExcessiveSample }
            wetLeft.append(Float(left))
            wetRight.append(Float(right))
        }
        let output = Stereo(left: wetLeft, right: wetRight, sampleRate: source.sampleRate)
        return try alignAndMatch(original: source, delayed: output, latencySamples: latency)
    }

    /// Accept only an explicitly delayed render of the same source window, at the same rate,
    /// with its whole tail of latency padding. Never find a best-fit shift or resample.
    public static func alignAndMatch(original: Stereo, delayed: Stereo,
                                     latencySamples: Int) throws -> Excerpt {
        let n = try validate(original)
        guard delayed.sampleRate == original.sampleRate else { throw Failure.sampleRate }
        guard (0...Int(original.sampleRate)).contains(latencySamples) else { throw Failure.latency }
        guard delayed.left.count == n + latencySamples, delayed.right.count == n + latencySamples
        else { throw Failure.frameCount }
        // Validate even the portion removed for timing; a corrupt render is not a valid preview.
        try validateSamples(original)
        try validateSamples(delayed)

        let rate = original.sampleRate
        var aKLeft = KWeighting(sampleRate: rate), aKRight = KWeighting(sampleRate: rate)
        var bKLeft = KWeighting(sampleRate: rate), bKRight = KWeighting(sampleRate: rate)
        var aPower = 0.0, bPower = 0.0, aKPower = 0.0, bKPower = 0.0, residual = 0.0
        var peakA = 0.0, peakB = 0.0
        for i in 0..<n {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let j = i + latencySamples
            let al = Double(original.left[i]), ar = Double(original.right[i])
            let bl = Double(delayed.left[j]), br = Double(delayed.right[j])
            let akl = aKLeft.process(al), akr = aKRight.process(ar)
            let bkl = bKLeft.process(bl), bkr = bKRight.process(br)
            aPower += al * al + ar * ar
            bPower += bl * bl + br * br
            aKPower += akl * akl + akr * akr
            bKPower += bkl * bkl + bkr * bkr
            let dl = bl - al, dr = br - ar
            residual += dl * dl + dr * dr
            peakA = Swift.max(peakA, Swift.max(abs(al), abs(ar)))
            peakB = Swift.max(peakB, Swift.max(abs(bl), abs(br)))
        }
        let floor = minimumMeanSquare * Double(2 * n)
        guard aPower > floor, bPower > floor, aKPower > floor, bKPower > floor
        else { throw Failure.belowListeningFloor }
        // Use fixed, ungated K-weighted energy over the *same* window. This is not integrated
        // LUFS or live AGC. First attenuate the louder side only, then give both sample headroom.
        let reference = Swift.min(aKPower, bKPower)
        let aMatch = sqrt(reference / aKPower)
        let bMatch = sqrt(reference / bKPower)
        let headroom = Swift.min(1, samplePeakCeiling / Swift.max(peakA * aMatch, peakB * bMatch))
        let aGain = aMatch * headroom, bGain = bMatch * headroom

        var aLeft: [Float] = [], aRight: [Float] = [], bLeft: [Float] = [], bRight: [Float] = []
        aLeft.reserveCapacity(n); aRight.reserveCapacity(n)
        bLeft.reserveCapacity(n); bRight.reserveCapacity(n)
        for i in 0..<n {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let j = i + latencySamples
            aLeft.append(Float(Double(original.left[i]) * aGain))
            aRight.append(Float(Double(original.right[i]) * aGain))
            bLeft.append(Float(Double(delayed.left[j]) * bGain))
            bRight.append(Float(Double(delayed.right[j]) * bGain))
        }
        return Excerpt(original: Stereo(left: aLeft, right: aRight, sampleRate: rate),
                       processed: Stereo(left: bLeft, right: bRight, sampleRate: rate),
                       originalGain: aGain, processedGain: bGain, latencySamples: latencySamples,
                       fullChainResidualDB: residual == 0 ? nil : 10 * log10(residual / aPower))
    }

    private static func validate(_ signal: Stereo) throws -> Int {
        guard signal.sampleRate.isFinite, (8_000...192_000).contains(signal.sampleRate)
        else { throw Failure.sampleRate }
        let count = signal.left.count
        guard (1...maximumFrames).contains(count), signal.right.count == count else { throw Failure.frameCount }
        return count
    }

    private static func allowed(_ sample: Double) -> Bool {
        sample.isFinite && abs(sample) <= maximumMagnitude
    }

    private static func validateSamples(_ signal: Stereo) throws {
        for i in signal.left.indices {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard allowed(Double(signal.left[i])), allowed(Double(signal.right[i]))
            else { throw Failure.nonFiniteOrExcessiveSample }
        }
    }
}
