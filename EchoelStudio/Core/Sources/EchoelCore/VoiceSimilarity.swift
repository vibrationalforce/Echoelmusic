import Foundation

/// Optional, session-only acoustic resemblance check for the start of a spoken phrase.
/// A similar voice or recording may pass. Never use as proof of identity or permission to act.
/// Feed only explicitly requested mono input, off the audio callback. No persistence.
public struct VoiceSimilarity: Sendable {
    private struct Example: Sendable {
        let pitch: Double
        let shape: [Double]
    }

    private var examples: [Example] = []
    private var frame = [Double](repeating: 0, count: 320)
    private var shape = [Double](repeating: 0, count: 8)
    private var pitches: [Double] = []
    private var rate = 0.0, phase = 0.0, sum = 0.0
    private var used = 0, loud = 0, clipped = 0
    private var invalid = false

    public init() {}

    public var count: Int { examples.count }
    public var ready: Bool { count == 3 }
    public private(set) var level = 0.0

    public mutating func resetInput() {
        for i in frame.indices { frame[i] = 0 }
        for i in shape.indices { shape[i] = 0 }
        pitches = []
        rate = 0
        phase = 0
        sum = 0
        used = 0
        loud = 0
        clipped = 0
        level = 0
        invalid = false
    }

    public mutating func forget() {
        examples = []
        resetInput()
    }

    public mutating func append(_ samples: [Float], sampleRate: Double) {
        guard !invalid else { return }
        guard (8_000...384_000).contains(sampleRate), rate == 0 || rate == sampleRate,
              Double(samples.count) <= sampleRate * 30 else {
            invalid = true
            level = 0
            return
        }
        rate = sampleRate
        var power = 0.0
        for raw in samples {
            let x = Double(raw)
            guard abs(x) <= 1 else {
                invalid = true
                level = 0
                return
            }
            power += x * x
            // At most a second of voiced frames or three seconds of non-silent input.
            if pitches.count >= 25 || loud >= 75 { continue }
            // Limit clipping per 40 ms frame, regardless of hardware buffer size.
            if abs(x) >= 0.999 {
                clipped += 1
                if Double(clipped) > rate * 0.04 * 0.02 {
                    invalid = true
                    level = 0
                    return
                }
            }
            // Area-average to 8 kHz, keeping fractional sample boundaries across calls.
            phase += 8_000
            if phase < rate {
                sum += x * 8_000
                continue
            }
            phase -= rate
            frame[used] = (sum + x * (8_000 - phase)) / rate
            used += 1
            sum = x * phase
            if used == 320 {
                analyse()
                for i in frame.indices { frame[i] = 0 }
                used = 0
                clipped = 0
            }
        }
        level = samples.isEmpty ? 0 : min(1, 6 * sqrt(power / Double(samples.count)))
    }

    private mutating func analyse() {
        var mean = 0.0, power = 0.0, first = 0.0, second = 0.0
        for x in frame { mean += x / 320 }
        for i in frame.indices {
            frame[i] -= mean
            power += frame[i] * frame[i]
            if i >= 2 {
                let delta = frame[i] - frame[i - 1]
                let bend = delta - frame[i - 1] + frame[i - 2]
                first += delta * delta
                second += bend * bend
            }
        }
        guard power >= 320 * 1.6e-5 else { return }
        loud += 1
        // A single sinusoid has almost no spread in frequency, regardless of level.
        guard first > 0, second * power >= 1.3 * first * first else { return }
        var lag = 0, best = 0.6
        for k in 20...114 {
            var dot = 0.0, energy = 0.0
            for i in k..<320 {
                let a = frame[i], b = frame[i - k]
                dot += a * b
                energy += a * a + b * b
            }
            // Prefer the first peak over its almost identical multiples.
            let score = 2 * dot / energy
            if score > best && (k - lag <= 3 || score > best + 0.04) {
                best = score
                lag = k
            }
        }
        guard lag > 0 else { return }
        pitches.append(12 * log2(8_000 / Double(lag)))
        // Short-lag correlations after pre-emphasis characterise spectral shape
        // independently of input gain. Keep running sums only.
        var norm = 0.0
        for i in stride(from: 319, through: 1, by: -1) {
            frame[i] -= 0.9 * frame[i - 1]
            norm += frame[i] * frame[i]
        }
        for k in 1...8 {
            var dot = 0.0
            for i in (k + 1)..<320 { dot += frame[i] * frame[i - k] }
            shape[k - 1] += dot / norm
        }
    }

    /// Enrolment and matching each consume the current phrase even on refusal.
    private mutating func consume() -> Example? {
        defer { resetInput() }
        let n = pitches.count
        guard !invalid, n >= 10, n * 3 >= loud else { return nil }
        let pitch = pitches.sorted()[n / 2]
        guard pitches.filter({ abs($0 - pitch) <= 5 }).count * 10 >= n * 7 else { return nil }
        let average = shape.map { $0 / Double(n) }
        // Conservative heuristic limits, not calibrated biometric error rates.
        for sample in examples {
            guard abs(sample.pitch - pitch) <= 3.5 else { return nil }
            var error = 0.0
            for i in shape.indices {
                let delta = sample.shape[i] - average[i]
                error += delta * delta
            }
            guard error <= 8 * 0.18 * 0.18 else { return nil }
        }
        return Example(pitch: pitch, shape: average)
    }

    public mutating func enroll() -> Bool {
        guard let sample = consume(), !ready else { return false }
        examples.append(sample)
        return true
    }

    public mutating func matches() -> Bool {
        consume() != nil && ready
    }
}
