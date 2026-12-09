import Foundation

/// A small, level-independent descriptor for finding related local samples. It measures four
/// approximate spectral bands and peak/RMS shape in up to four short windows from the first
/// two seconds. It is not a pitch, genre or semantic classifier. Offline only; no model or I/O.
public struct SoundFingerprint: Equatable, Sendable {
    public let bands: [Double]
    public let crest: Double
    public static let windowLimit = 8_192
    public static let windowCount = 4
    public static let openingSeconds: Double = 2

    public static func measure(_ buffer: SampleBuffer, isCancelled: () -> Bool = { false }) -> Self? {
        buffer.withFrames { frames in
            measure(frames: frames, channels: buffer.channelCount, sampleRate: buffer.sampleRate,
                    isCancelled: isCancelled)
        }
    }

    /// Separate sides are measured independently: an out-of-phase stereo file is not silence.
    public static func measure(frames: UnsafeBufferPointer<Float>, channels: Int, sampleRate: Double,
                               isCancelled: () -> Bool = { false }) -> Self? {
        guard (1...2).contains(channels), sampleRate.isFinite, (8_000...384_000).contains(sampleRate),
              frames.count >= channels else { return nil }
        let count = min(frames.count / channels, Int(openingSeconds * sampleRate))
        let window = min(count, windowLimit, max(32, Int(sampleRate * 0.06)))
        guard window > 0 else { return nil }
        let windows = min(windowCount, max(1, count / window))
        let a = 1 - exp(-2 * Double.pi * 160 / sampleRate)
        let b = 1 - exp(-2 * Double.pi * 1_000 / sampleRate)
        let c = 1 - exp(-2 * Double.pi * min(4_000, sampleRate * 0.4) / sampleRate)
        var low = 0.0, lowMid = 0.0, highMid = 0.0, high = 0.0
        var peak = 0.0, sum = 0.0
        var measured = 0
        for index in 0..<windows {
            if isCancelled() { return nil }
            let start = windows == 1 ? 0 : (count - window) * index / (windows - 1)
            for channel in 0..<channels {
                var l = 0.0, m = 0.0, h = 0.0
                for i in start..<(start + window) {
                    let raw = Double(frames[i * channels + channel])
                    let x = raw.isFinite ? min(8, max(-8, raw)) : 0
                    l += a * (x - l)
                    m += b * (x - m)
                    h += c * (x - h)
                    low += l * l
                    lowMid += (m - l) * (m - l)
                    highMid += (h - m) * (h - m)
                    high += (x - h) * (x - h)
                    peak = max(peak, abs(x))
                    sum += x * x
                    measured += 1
                }
            }
        }
        guard !isCancelled(), measured > 0 else { return nil }
        let energy = low + lowMid + highMid + high
        let rms = sqrt(sum / Double(measured))
        guard energy.isFinite, energy > 0, rms.isFinite, rms >= 0.000_001 else { return nil }
        let bands = [low, lowMid, highMid, high].map { $0 / energy }
        // Logarithmic peak/RMS, bounded to 0…1; a sparse hit differs from a sustained sound.
        let crest = min(1, max(0, log2(max(1, peak / rms)) / 5))
        return Self(bands: bands, crest: crest)
    }

    /// A bounded distance: 0 means equal descriptors, not identical recordings. Stable across
    /// input gain changes above the silence floor. A smaller value is a closer measured match.
    public func distance(to other: Self) -> Double {
        let spectral = zip(bands, other.bands).reduce(0.0) { $0 + abs($1.0 - $1.1) } / 2
        return min(1, max(0, 0.85 * spectral + 0.15 * abs(crest - other.crest)))
    }
}
