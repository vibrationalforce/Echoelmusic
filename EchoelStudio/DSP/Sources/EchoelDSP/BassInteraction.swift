import Foundation

/// How two time-aligned mono stems at their actual mix gains combine in the bass.
/// This is a measurement of the supplied stems, never source separation from L/R.
/// The sign measures reinforcement vs cancellation, not a phase angle or its cause.
public struct BassInteraction: Equatable, Sendable {
    /// Real part of the normalized cross energy in 20–120 Hz, −1…1.
    public let correlation: Double
    /// Power of kick + sub relative to the sum of their individual powers.
    /// 0 dB = no net interaction, +3.01 dB = equal and coherent, floor −120 dB.
    public let sumDeltaDB: Double
    /// Same reference, but kick − sub. No samples are changed.
    public let invertedDeltaDB: Double
    /// Estimated time covered by active hops, excluding unsupported edge frames.
    public let overlapSeconds: Double

    /// A cue to audition both polarities. A quiet inverted layer may barely affect the sum.
    public var polarityConflict: Bool { correlation <= -0.5 && sumDeltaDB <= -1 }

    /// Offline only. Hann windows with 75% overlap give constant squared weight in the
    /// interior. Four active hops are required so one boundary cannot decide the result.
    /// A nil result means no reliable measurement, including invalid or unpaired input.
    public static func analyze(kick: [Float], sub: [Float], sampleRate: Double,
                               isCancelled: () -> Bool = { false }) -> Self? {
        guard (8_000...384_000).contains(sampleRate), kick.count == sub.count,
              kick.count >= Int(sampleRate * 0.2), !isCancelled() else { return nil }
        // Round up to a power of two covering at least 125 ms. Avoid the Hann window's
        // DC lobe (bins 0 and 1). The edges are analysis bins, not brick-wall filters.
        let fft = FFT(size: Int(ceil(sampleRate * 0.125)))
        let n = fft.size, hop = n / 4
        guard kick.count >= n + 3 * hop else { return nil }
        let first = max(2, Int(ceil(20 * Double(n) / sampleRate)))
        let last = Int(floor(120 * Double(n) / sampleRate))
        // Include the last partial hop in validation even though the FFT consumes only
        // full windows. Bound samples to avoid overflow in the unscaled Float transform.
        let limit = Float.greatestFiniteMagnitude / Float(4 * n)
        for i in kick.indices {
            if i % n == 0 && isCancelled() { return nil }
            guard abs(kick[i]) <= limit, abs(sub[i]) <= limit else { return nil }
        }
        let centre = (n / 2 - hop / 2)..<(n / 2 + hop / 2)
        let window = (0..<n).map { (i: Int) -> Float in
            Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n)))
        }
        var real = [Float](repeating: 0, count: n)
        var imag = real
        var kk = 0.0, ss = 0.0, cross = 0.0
        var active = 0
        // Hann squared sums to 3N/8. The forward FFT is unscaled and we use one side.
        let floorPower = MixAnalysis.silentHop * 3 / 8 * Double(n)
        let scale = 2 / Double(n)
        for start in stride(from: 0, through: kick.count - n, by: hop) {
            guard !isCancelled() else { return nil }
            var rawK = 0.0, rawS = 0.0, shared = 0.0
            for i in 0..<n {
                let x = kick[start + i], y = sub[start + i]
                real[i] = x * window[i]
                imag[i] = y * window[i]
                let a = Double(real[i]), b = Double(imag[i])
                rawK += a * a
                rawS += b * b
                if centre.contains(i) { shared += abs(a * b) }
            }
            // Only count support in this hop. Adjacent hits may fall in one FFT
            // window without sounding together. Never count the same hit four times.
            guard rawK > floorPower, rawS > floorPower,
                  shared > 0.05 * sqrt(rawK * rawS) else { continue }
            // Recover each real spectrum from FFT(kick + i·sub) and its mirrored bin.
            fft.transform(real: &real, imaginary: &imag)
            var k = 0.0, s = 0.0, product = 0.0
            for bin in first...last {
                let a = Double(real[bin]), b = Double(imag[bin])
                let c = Double(real[n - bin]), d = Double(imag[n - bin])
                let kr = (a + c) / 2, ki = (b - d) / 2
                let sr = (b + d) / 2, si = (c - a) / 2
                k += kr * kr + ki * ki
                s += sr * sr + si * si
                product += kr * sr + ki * si
            }
            // Ignore residual leakage below −30 dB relative to each stem's full band.
            guard k * scale > max(floorPower, rawK * 0.001),
                  s * scale > max(floorPower, rawS * 0.001) else { continue }
            kk += k
            ss += s
            cross += product
            active += 1
        }
        guard active >= 4, kk.isFinite, ss.isFinite, cross.isFinite, !isCancelled() else { return nil }
        let rho = min(1, max(-1, cross / sqrt(kk * ss)))
        let interaction = 2 * cross / (kk + ss)
        return Self(correlation: rho,
                    sumDeltaDB: 10 * log10(max(1e-12, 1 + interaction)),
                    invertedDeltaDB: 10 * log10(max(1e-12, 1 - interaction)),
                    overlapSeconds: Double(active * hop) / sampleRate)
    }
}
