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
        var settings = Deepmaster.Settings()
        settings.highPass = hz
        settings.highPassSlope = slope
        let cut = settings.clamped
        let pairs = cut.highPassSlope
        guard pairs > 0 else { return samples.map { $0.isFinite ? $0 : 0 } }
        let rate = sampleRate.isFinite ? Deepmaster.clamp(sampleRate, 1_000, 1_536_000) : 48_000
        let c = Deepmaster.filter(.highPass, rate, cut.highPass, 0.7071)

        // Each slope has 2p identical sections H. Splitting them evenly gives
        // H^p * conjugate(H)^p = |H|^(2p). Running the entire cascade twice
        // would double the slope and invalidate the comparison.
        let backwards = mode == .aligned ? pairs : 0
        // The reverse pass needs the forward decay beyond the right edge.
        // Complex poles have radius sqrt(a2). Allow 32 decay time constants
        // even at 10 Hz with a repeated pair. There is no circular extension.
        let tail = backwards > 0 ? Int(ceil(-64 / log(c.a2))) : 0
        var work = [Double](repeating: 0, count: samples.count + tail)
        for i in samples.indices where samples[i].isFinite { work[i] = Double(samples[i]) }
        for _ in 0..<(2 * pairs - backwards) {
            var stage = Deepmaster.Section()
            for i in work.indices { work[i] = stage.tick(work[i], c) }
        }
        for _ in 0..<backwards {
            var stage = Deepmaster.Section()
            for i in work.indices.reversed() { work[i] = stage.tick(work[i], c) }
        }
        // Keep excursions above full scale. Only protect the Float conversion.
        let limit = Double(Float.greatestFiniteMagnitude)
        return work.prefix(samples.count).map { Float(Deepmaster.clamp($0, -limit, limit)) }
    }
}
