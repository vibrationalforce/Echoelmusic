import Foundation

/// Offline comparison of the isolated Deepmaster high-pass at the supplied rate.
/// The causal path matches the Live stage. The full mastering chain also resamples
/// and processes dynamics. Keep both of these allocating passes off the audio thread.
public enum MasterCut {
    public enum Mode: Sendable { case causal, aligned }

    /// Render one contiguous mono excerpt, assuming silence on either side. Both
    /// results are cropped to its duration. Include handles to inspect the tails.
    /// Slope uses the Deepmaster index (0 off, 1 for 24, 2 for 48 dB/octave).
    public static func render(_ samples: [Float], sampleRate: Double, hz: Double,
                              slope: Int, mode: Mode) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var pass = OfflinePass(count: samples.count, sampleRate: sampleRate, hz: hz, slope: slope)
        return pass.apply(samples, mode: mode, range: samples.indices)
    }

    /// Allocate once before the comparison. The four channel passes reuse this
    /// scratch space, never state or samples from a previous pass.
    struct OfflinePass {
        private let c: Deepmaster.Coefficients
        private let pairs: Int
        private let count: Int
        private var work: [Double]

        init(count: Int, sampleRate: Double, hz: Double, slope: Int) {
            var settings = Deepmaster.Settings()
            settings.highPass = hz
            settings.highPassSlope = slope
            let cut = settings.clamped
            self.count = count
            pairs = cut.highPassSlope
            let rate = sampleRate.isFinite ? Deepmaster.clamp(sampleRate, 1_000, 1_536_000) : 48_000
            c = Deepmaster.filter(.highPass, rate, cut.highPass, 0.7071)
            // Allow 32 decay time constants for the forward tail. The complex
            // poles have radius sqrt(a2). No circular wrap at the right edge.
            let tail = pairs > 0 ? Int(ceil(-64 / log(c.a2))) : 0
            work = [Double](repeating: 0, count: count + tail)
        }

        mutating func apply(_ samples: [Float], mode: Mode, range: Range<Int>) -> [Float] {
            precondition(samples.count == count && range.lowerBound >= 0 && range.upperBound <= count)
            for i in samples.indices { work[i] = samples[i].isFinite ? Double(samples[i]) : 0 }
            // Each slope has 2p sections. Split half in each direction so
            // H^p * conjugate(H)^p matches the causal magnitude |H|^(2p).
            let backwards = mode == .aligned ? pairs : 0
            let end = backwards == 0 ? count : work.count
            for i in count..<end { work[i] = 0 }
            for _ in 0..<(2 * pairs - backwards) {
                var stage = Deepmaster.Section()
                for i in 0..<end { work[i] = stage.tick(work[i], c) }
            }
            for _ in 0..<backwards {
                var stage = Deepmaster.Section()
                for i in stride(from: end - 1, through: 0, by: -1) { work[i] = stage.tick(work[i], c) }
            }
            // Keep excursions above full scale. Only protect the Float conversion.
            let limit = Double(Float.greatestFiniteMagnitude)
            return work[range].map { Float(Deepmaster.clamp($0, -limit, limit)) }
        }
    }
}
