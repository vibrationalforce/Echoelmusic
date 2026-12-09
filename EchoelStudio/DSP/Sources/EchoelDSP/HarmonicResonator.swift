import Foundation

/// Audio-excited modal resonance. Up to eight complex poles, independent on the two sides.
/// Coefficients are prepared outside the render thread; the render owner copies fixed-size values.
/// Decay is the amplitude time to -60 dB. The input feed is normalized by pole radius, so a held
/// tone cannot cause runaway feedback. Retuning crossfades between two preallocated value banks.
/// This is a DSP core, not a registered Audio Unit or a health-related resonance model.
public final class HarmonicResonator {
    public static let maximumModes = 8
    public static let decayRange: ClosedRange<Double> = 0.02...8
    public struct Tuning: Equatable, Sendable {
        public let sampleRate: Double
        public let decay: Double
        public let count: Int
        fileprivate let a: SIMD8<Double>
        fileprivate let b: SIMD8<Double>
        fileprivate let feed: SIMD8<Double>
        fileprivate let gainL: SIMD8<Double>
        fileprivate let gainR: SIMD8<Double>
    }

    /// Each frequency is explicit in Hz, including non-equal-tempered frequencies. No implicit
    /// octave wrapping or clamping: frequencies outside the valid range reject the whole proposal.
    public static func prepare(frequencies: [Double], sampleRate: Double, decay: Double,
                               spread: Double = 0.5) -> Tuning? {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate), decay.isFinite,
              decayRange.contains(decay), spread.isFinite, (0...1).contains(spread),
              (1...maximumModes).contains(frequencies.count), Set(frequencies).count == frequencies.count,
              frequencies.allSatisfy({ $0.isFinite && $0 >= 20 && $0 <= 0.45 * sampleRate }) else { return nil }
        let radius = exp(log(0.001) / (sampleRate * decay))
        var a = SIMD8<Double>(repeating: 0), b = a, feed = a, left = a, right = a
        let count = frequencies.count
        var sumL = 0.0, sumR = 0.0
        for i in frequencies.indices {
            let omega = 2 * Double.pi * frequencies[i] / sampleRate
            a[i] = radius * cos(omega)
            b[i] = radius * sin(omega)
            feed[i] = 2 * (1 - radius)
            let pos = count == 1 ? 0.5 : 0.5 + spread * (Double(i) / Double(count - 1) - 0.5)
            left[i] = cos(pos * Double.pi / 2)
            right[i] = sin(pos * Double.pi / 2)
            sumL += left[i]
            sumR += right[i]
        }
        // A shared bound keeps a hard-panned mode hard-panned instead of renormalizing it to mono.
        let normalization = max(1, max(sumL, sumR))
        left /= SIMD8<Double>(repeating: normalization)
        right /= SIMD8<Double>(repeating: normalization)
        return Tuning(sampleRate: sampleRate, decay: decay, count: count, a: a, b: b, feed: feed,
                      gainL: left, gainR: right)
    }

    private struct Bank {
        let tuning: Tuning
        var realL = SIMD8<Double>(repeating: 0), imagL = SIMD8<Double>(repeating: 0)
        var realR = SIMD8<Double>(repeating: 0), imagR = SIMD8<Double>(repeating: 0)

        @inline(__always) mutating func process(_ left: Double, _ right: Double) -> (Double, Double) {
            let oldL = realL, oldR = realR
            realL = tuning.a * oldL - tuning.b * imagL + tuning.feed * SIMD8<Double>(repeating: left)
            realR = tuning.a * oldR - tuning.b * imagR + tuning.feed * SIMD8<Double>(repeating: right)
            imagL = tuning.b * oldL + tuning.a * imagL
            imagR = tuning.b * oldR + tuning.a * imagR
            var l = 0.0, r = 0.0
            for i in 0..<tuning.count {
                // Clear a decayed mode rather than enter denormal arithmetic.
                if abs(realL[i]) + abs(imagL[i]) < 1e-20 { realL[i] = 0; imagL[i] = 0 }
                if abs(realR[i]) + abs(imagR[i]) < 1e-20 { realR[i] = 0; imagR[i] = 0 }
                l += realL[i] * tuning.gainL[i]
                r += realR[i] * tuning.gainR[i]
            }
            return (l, r)
        }
    }

    public let sampleRate: Double
    public let retuneFrames: Int
    private var current: Bank
    private var previous: Bank
    private var pending: Tuning?
    private var remaining = 0
    private var mixNow: Double, mixTarget: Double
    private var driveNow: Double, driveTarget: Double
    private let glide: Double

    public init(tuning: Tuning, mix: Double = 0.5, drive: Double = 1) {
        sampleRate = tuning.sampleRate
        retuneFrames = max(1, Int((tuning.sampleRate * 0.02).rounded()))
        current = Bank(tuning: tuning)
        previous = Bank(tuning: tuning)
        let initialMix = mix.isFinite ? min(1, max(0, mix)) : 0.5
        let initialDrive = drive.isFinite ? min(16, max(1, drive)) : 1
        mixNow = initialMix; mixTarget = initialMix
        driveNow = initialDrive; driveTarget = initialDrive
        glide = 1 - exp(-1 / (0.005 * tuning.sampleRate))
    }

    /// Render-owner only. A second retune during a crossfade replaces the pending value; it
    /// cannot allocate a third bank or restart the fade every sample. Rebuild on sample-rate change.
    @discardableResult public func retune(_ tuning: Tuning) -> Bool {
        guard tuning.sampleRate == sampleRate else { return false }
        if remaining > 0 {
            pending = tuning == current.tuning ? nil : tuning
        } else if tuning != current.tuning {
            begin(tuning)
        }
        return true
    }

    public func setMix(_ value: Double) {
        guard value.isFinite else { return }
        mixTarget = min(1, max(0, value))
    }

    public func setDrive(_ value: Double) {
        guard value.isFinite else { return }
        driveTarget = min(16, max(1, value))
    }

    private func begin(_ tuning: Tuning) {
        previous = current
        current = Bank(tuning: tuning)
        remaining = retuneFrames
    }

    public func reset() {
        let target = pending ?? current.tuning
        current = Bank(tuning: target)
        previous = Bank(tuning: target)
        pending = nil
        remaining = 0
        mixNow = mixTarget; driveNow = driveTarget
    }

    /// One stereo frame. No allocation, locks, I/O, task, ObjC or reference-counted buffer work.
    @inline(__always) public func process(_ left: Float, _ right: Float) -> (Float, Float) {
        let dryL = left.isFinite ? Double(left) : 0
        let dryR = right.isFinite ? Double(right) : 0
        let inputL = min(8, max(-8, dryL)), inputR = min(8, max(-8, dryR))
        var (l, r) = current.process(inputL, inputR)
        if remaining > 0 {
            let (oldL, oldR) = previous.process(inputL, inputR)
            let x = 1 - Double(remaining) / Double(retuneFrames)
            l = oldL + (l - oldL) * x
            r = oldR + (r - oldR) * x
            remaining -= 1
            if remaining == 0, let next = pending {
                pending = nil
                if next != current.tuning { begin(next) }
            }
        }
        mixNow += glide * (mixTarget - mixNow)
        driveNow += glide * (driveTarget - driveNow)
        if abs(mixNow - mixTarget) < 1e-9 { mixNow = mixTarget }
        if abs(driveNow - driveTarget) < 1e-9 { driveNow = driveTarget }
        if mixNow == 0 { return (Float(dryL), Float(dryR)) }
        // Creative drive can overload the wet signal; it cannot output a non-finite value or
        // exceed full scale. No hidden gain is applied to the dry signal.
        let wetL = min(1, max(-1, l * driveNow)), wetR = min(1, max(-1, r * driveNow))
        return (Float(dryL * (1 - mixNow) + wetL * mixNow), Float(dryR * (1 - mixNow) + wetR * mixNow))
    }

    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        for i in 0..<frames {
            let (l, r) = process(left[i], right[i])
            left[i] = l; right[i] = r
        }
    }
}
