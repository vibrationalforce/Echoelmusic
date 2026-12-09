import Foundation

/// Bounded offline reference: identical excitation is sent through two acoustic paths, optionally
/// through a prepared material resonator first. It returns stereo receiver signals, not binaural
/// ears. Only attenuation is permitted for headroom. No I/O, audio framework or render callback.
public enum CreativeFieldPrint {
    public struct Result: Sendable {
        public let left: [Float]
        public let right: [Float]
        public let gain: Float
        public let fingerprint: SoundFingerprint?
    }
    public static let maximumFrames = 2_304_000 // 12 seconds at 192 kHz, stereo bounded
    public static func render(excitation: [Float], sampleRate: Double, leftSeconds: Double, rightSeconds: Double,
                              materialFrequencies: [Double] = [], decay: Double = 0.25,
                              mix: Double = 0, cancelled: () -> Bool = { false }) -> Result? {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
              (1...maximumFrames).contains(excitation.count), excitation.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              mix.isFinite, (0...1).contains(mix), decay.isFinite, HarmonicResonator.decayRange.contains(decay),
              leftSeconds.isFinite, rightSeconds.isFinite, (0...2).contains(leftSeconds), (0...2).contains(rightSeconds),
              let leftPath = AcousticTravelDelay(sampleRate: sampleRate, initialSeconds: leftSeconds),
              let rightPath = AcousticTravelDelay(sampleRate: sampleRate, initialSeconds: rightSeconds) else { return nil }
        let tail = Int(ceil((max(leftSeconds,rightSeconds) + (mix > 0 ? decay : 0)) * sampleRate))
        guard excitation.count + tail <= maximumFrames, !cancelled() else { return nil }
        let material: HarmonicResonator?
        if mix > 0 {
            guard let tuning = HarmonicResonator.prepare(frequencies: materialFrequencies, sampleRate: sampleRate,
                                                        decay: decay, spread: 0) else { return nil }
            material = HarmonicResonator(tuning: tuning, mix: mix)
        } else { material = nil }
        let count = excitation.count + tail
        var l = [Float](repeating: 0, count: count), r = l
        var peak: Float = 0
        for i in 0..<count {
            if i % 1024 == 0 && cancelled() { return nil }
            let input: Float = i < excitation.count ? excitation[i] : 0
            let x = material?.process(input, input).0 ?? input
            l[i] = leftPath.process(x); r[i] = rightPath.process(x)
            peak = max(peak, abs(l[i]), abs(r[i]))
        }
        guard peak.isFinite, !cancelled() else { return nil }
        let gain: Float = peak > 0.85 ? 0.85 / peak : 1
        if gain != 1 { for i in l.indices { l[i] *= gain; r[i] *= gain } }
        let fingerprint = l.withUnsafeBufferPointer {
            SoundFingerprint.measure(frames: $0, channels: 1, sampleRate: sampleRate, isCancelled: cancelled)
        }
        guard !cancelled() else { return nil }
        return Result(left: l, right: r, gain: gain, fingerprint: fingerprint)
    }
}
