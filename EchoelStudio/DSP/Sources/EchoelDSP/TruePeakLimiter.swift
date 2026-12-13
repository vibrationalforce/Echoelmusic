import Foundation

/// A stereo true-peak limiter with lookahead, ported from the digital limiter of Deepmaster
/// (Desktop-Plug-Ins, `Deepmaster/src/Engine.h`, `detect` and `limiterGain`). Where `Limiter`
/// keeps every SAMPLE under its ceiling, this one keeps the reconstructed wave under it: the
/// peaks a converter draws between two samples, which a sample-peak limiter lets through.
///
/// How it works, in the order a sample passes:
/// - The input is delayed by `latency` samples (12 ms plus 66, 642 at 48 kHz).
/// - For every new sample two detectors predict the wave between samples: a 4× polyphase
///   Blackman sinc (65 taps a phase) and, as a safety bound, an 8× one. From both it computes
///   the gain this sample may not exceed and writes it over the next 65 output samples, the
///   whole support of the interpolation window, so a peak between samples counts even when it
///   straddles two host blocks.
/// - The applied gain is the moving average, over the lookahead, of the moving minimum of
///   that requirement. It therefore reaches the required gain by the time the sample leaves
///   the delay, as a linear ramp instead of a step, and recovers on the release.
///
/// Measured against the C++ original (same steps, bit for bit in the reference build): a 1 kHz
/// sine at +6 dBFS into a −1 dB ceiling comes out at −1.41 dBTP by a 16× reconstruction, a
/// 0 dBFS square burst at −1.40 dBTP. Non-finite input enters as silence. Owned by the render
/// thread; nothing allocates after `init`.
public final class TruePeakLimiter: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// Gain into the limiter in dB, 0 … 24: how hard it is pushed.
        public var drive: Double
        /// The true-peak ceiling in dBTP, −12 … 0.
        public var ceiling: Double
        /// How early the gain starts to fall before a peak, in ms, 0.5 … 12 (Deepmaster's range).
        public var lookahead: Double
        /// How long the gain takes to recover, in ms, 5 … 1000 (Deepmaster's 15 … 800, scaled by its
        /// character down to 0.42, fits inside).
        public var release: Double

        public init(drive: Double = 0, ceiling: Double = -1, lookahead: Double = 5, release: Double = 120) {
            self.drive = drive
            self.ceiling = ceiling
            self.lookahead = lookahead
            self.release = release
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(drive: clamp(drive, 0...24, base.drive),
                            ceiling: clamp(ceiling, -12...0, base.ceiling),
                            lookahead: clamp(lookahead, 0.5...12, base.lookahead),
                            release: clamp(release, 5...1000, base.release))
        }
    }

    /// Taps per phase of both interpolation kernels.
    public static let taps = 65

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            derive()
        }
    }

    public let sampleRate: Double
    /// The delay through the limiter, in samples.
    public let latency: Int

    private let detectorKernel: UnsafeMutablePointer<Double>   // 4 phases × taps
    private let safetyKernel: UnsafeMutablePointer<Double>     // 8 phases × taps
    private let histories: UnsafeMutablePointer<Double>        // 4 histories × 2 taps
    private var historyPositions: (Int, Int, Int, Int) = (0, 0, 0, 0)
    private let lineLength: Int
    private let wetLeft: UnsafeMutablePointer<Double>
    private let wetRight: UnsafeMutablePointer<Double>
    private var write = 0
    private let needCount: Int
    private let need: UnsafeMutablePointer<Double>
    private let windowCount: Int
    private let windowMin: UnsafeMutablePointer<Double>
    private let queueCount: Int
    private let queue: UnsafeMutablePointer<Int>
    private var queueHead = 0
    private var queueSize = 0
    private var clock = 0
    private var windowSum = 0.0
    private var rebuild = true
    private var attack = 1
    private var drive = 1.0
    private var ceiling = 1.0
    private var ceilingTarget = 1.0
    private let ceilingGlide: Double
    private var releaseCoefficient = 0.0
    private var gain = 1.0

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate.isFinite ? Swift.min(Swift.max(sampleRate, 1000), 1_536_000) : 48_000
        self.sampleRate = rate
        let taps = Self.taps
        latency = Int((0.012 * rate).rounded(.up)) + taps + 1
        detectorKernel = Self.kernel(taps: taps, factor: 4)
        safetyKernel = Self.kernel(taps: taps, factor: 8)
        histories = .allocate(capacity: 4 * 2 * taps)
        histories.initialize(repeating: 0, count: 4 * 2 * taps)
        lineLength = latency + 49
        wetLeft = .allocate(capacity: lineLength)
        wetLeft.initialize(repeating: 0, count: lineLength)
        wetRight = .allocate(capacity: lineLength)
        wetRight.initialize(repeating: 0, count: lineLength)
        needCount = 2 * latency + taps + 2
        need = .allocate(capacity: needCount)
        need.initialize(repeating: 1, count: needCount)
        windowCount = latency + 1
        windowMin = .allocate(capacity: windowCount)
        windowMin.initialize(repeating: 1, count: windowCount)
        queueCount = latency + 1
        queue = .allocate(capacity: queueCount)
        queue.initialize(repeating: 0, count: queueCount)
        clock = 4 * needCount
        ceilingGlide = -Foundation.expm1(-1 / (rate * 0.01))
        self.settings = settings.clamped
        derive()
        ceiling = ceilingTarget
    }

    deinit {
        detectorKernel.deallocate()
        safetyKernel.deallocate()
        histories.deallocate()
        wetLeft.deallocate()
        wetRight.deallocate()
        need.deallocate()
        windowMin.deallocate()
        queue.deallocate()
    }

    /// Empties the delay, the detectors and the gain computer; the settings stay.
    public func reset() {
        let taps = Self.taps
        histories.update(repeating: 0, count: 4 * 2 * taps)
        historyPositions = (0, 0, 0, 0)
        wetLeft.update(repeating: 0, count: lineLength)
        wetRight.update(repeating: 0, count: lineLength)
        write = 0
        need.update(repeating: 1, count: needCount)
        windowMin.update(repeating: 1, count: windowCount)
        queue.update(repeating: 0, count: queueCount)
        queueHead = 0
        queueSize = 0
        clock = 4 * needCount
        windowSum = 0
        rebuild = true
        gain = 1
        ceiling = ceilingTarget
    }

    /// The gain reduction in dB (0 or less), for a meter.
    public var reduction: Double { 20 * Foundation.log10(Swift.max(gain, 1e-9)) }

    /// Processes `frames` samples in place. The output is the input `latency` samples ago.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        for i in 0..<frames {
            let rawLeft = Double(left[i]), rawRight = Double(right[i])
            let out = tick(rawLeft.isFinite ? rawLeft : 0, rawRight.isFinite ? rawRight : 0)
            left[i] = Float(out.0)
            right[i] = Float(out.1)
        }
    }

    /// One stereo sample, in double precision: the step the C++ original takes per sample.
    public func tick(_ inLeft: Double, _ inRight: Double) -> (Double, Double) {
        let out = step(inLeft, inRight)
        return (out.left * out.gain, out.right * out.gain)
    }

    /// One stereo sample: the delayed signal before the gain, and the gain the limiter applies to
    /// it. A chain that scales its output further (Deepmaster's output trim and match) multiplies
    /// in the original's order with this.
    func step(_ inLeft: Double, _ inRight: Double, driveOverride: Double? = nil) -> (left: Double, right: Double, gain: Double) {
        ceiling += ceilingGlide * (ceilingTarget - ceiling)
        let effectiveDrive = driveOverride ?? drive
        let x0 = inLeft * effectiveDrive, x1 = inRight * effectiveDrive
        wetLeft[write] = x0
        wetRight[write] = x1
        clock += 1
        detect(x0, x1)
        limiterGain()
        let back = (write + lineLength - latency) % lineLength
        let out = (left: wetLeft[back], right: wetRight[back], gain: gain)
        write = (write + 1) % lineLength
        return out
    }

    // MARK: - Detection

    private func detect(_ x0: Double, _ x1: Double) {
        let taps = Self.taps
        var bound = Swift.max(Swift.abs(x0), Swift.abs(x1))
        var peak = 0.0
        for channel in 0..<2 {
            let x = channel == 0 ? x0 : x1
            let safety = channel        // histories 0 and 1: 8× safety bound
            let detector = 2 + channel  // histories 2 and 3: 4× detector
            push(x, into: safety)
            for p in 1..<8 {
                bound = Swift.max(bound, Swift.abs(dot(safety, safetyKernel + p * taps)))
            }
            push(x, into: detector)
            var pk = Swift.abs(x)
            for p in 1..<4 {
                pk = Swift.max(pk, Swift.abs(dot(detector, detectorKernel + p * taps)))
            }
            peak = Swift.max(peak, pk)
        }
        let r = Swift.min(1, Swift.min(ceiling * 0.95 / Swift.max(bound, 1e-12),
                                       ceiling * 0.991 / Swift.max(peak, 1e-12)))
        need[clock % needCount] = 1
        for t in 0..<taps {
            let k = (clock - t) % needCount
            need[k] = Swift.min(need[k], r)
        }
    }

    private func position(_ history: Int) -> Int {
        switch history {
        case 0: return historyPositions.0
        case 1: return historyPositions.1
        case 2: return historyPositions.2
        default: return historyPositions.3
        }
    }

    private func push(_ x: Double, into history: Int) {
        let taps = Self.taps
        let old = position(history)
        let pos = old == 0 ? taps - 1 : old - 1
        switch history {
        case 0: historyPositions.0 = pos
        case 1: historyPositions.1 = pos
        case 2: historyPositions.2 = pos
        default: historyPositions.3 = pos
        }
        let buffer = histories + history * 2 * taps
        buffer[pos] = x
        buffer[pos + taps] = x
    }

    private func dot(_ history: Int, _ kernel: UnsafeMutablePointer<Double>) -> Double {
        let taps = Self.taps
        let buffer = histories + history * 2 * taps + position(history)
        var sum = 0.0
        for i in 0..<taps { sum += kernel[i] * buffer[i] }
        return sum
    }

    // MARK: - Gain computer

    private func needAt(_ i: Int) -> Double { need[i % needCount] }
    private func queueAt(_ k: Int) -> Int { queue[(queueHead + k) % queueCount] }

    private func enqueue(_ i: Int) {
        let v = needAt(i)
        while queueSize > 0 && needAt(queueAt(queueSize - 1)) >= v { queueSize -= 1 }
        queue[(queueHead + queueSize) % queueCount] = i
        queueSize += 1
    }

    private func dequeue(before first: Int) {
        while queueSize > 0 && queueAt(0) < first {
            queueHead = (queueHead + 1) % queueCount
            queueSize -= 1
        }
    }

    private func sumWindow(_ last: Int) {
        windowSum = 0
        for k in (last - attack + 1)...last { windowSum += windowMin[k % windowCount] }
    }

    /// The state that follows output sample `last` for the current lookahead; runs only after
    /// the lookahead changed, in O(lookahead).
    private func rebuildWindow(_ last: Int) {
        queueHead = 0
        queueSize = 0
        let first = last - attack + 1
        for i in first...(last + attack - 1) {
            enqueue(i)
            let k = i - attack + 1
            if k >= first {
                dequeue(before: k)
                windowMin[k % windowCount] = needAt(queueAt(0))
            }
        }
        sumWindow(last)
        rebuild = false
    }

    private func limiterGain() {
        let at = clock - latency
        if rebuild { rebuildWindow(at - 1) }
        enqueue(at + attack - 1)
        dequeue(before: at)
        let m = needAt(queueAt(0))
        windowSum += m - windowMin[(at - attack) % windowCount]
        windowMin[at % windowCount] = m
        // Bounds the rounding drift of the running sum.
        if at % windowCount == 0 { sumWindow(at) }
        let ramp = windowSum / Double(attack)
        if ramp < gain {
            gain = ramp
        } else {
            gain += releaseCoefficient * (ramp - gain)
        }
        // Exact guarantee; only active after a lookahead change or by rounding.
        gain = Swift.min(gain, needAt(at))
    }

    // MARK: - Settings and kernels

    private func derive() {
        drive = Self.gain(settings.drive)
        ceilingTarget = Self.gain(settings.ceiling)
        let look = Swift.min(Swift.max(Int(sampleRate * 0.001 * settings.lookahead), 1), latency - Self.taps)
        if look != attack {
            attack = look
            rebuild = true
        }
        releaseCoefficient = -Foundation.expm1(-1000 / (sampleRate * settings.release))
    }

    /// dB to amplitude, with the constant of the original (ln 10 / 20).
    static func gain(_ dB: Double) -> Double { Foundation.exp(dB * 0.11512925464970229) }

    /// Polyphase Blackman-windowed sinc, each phase normalised to unity gain.
    static func kernel(taps: Int, factor: Int) -> UnsafeMutablePointer<Double> {
        let h = UnsafeMutablePointer<Double>.allocate(capacity: factor * taps)
        h.initialize(repeating: 0, count: factor * taps)
        let length = factor * (taps - 1)
        for n in 0...length {
            let x = Double(n - length / 2) / Double(factor)
            let sinc = x == 0 ? 1 : Foundation.sin(Double.pi * x) / (Double.pi * x)
            let window = 0.42 - 0.5 * Foundation.cos(2 * Double.pi * Double(n) / Double(length))
                + 0.08 * Foundation.cos(4 * Double.pi * Double(n) / Double(length))
            h[(n % factor) * taps + n / factor] = sinc * window
        }
        for phase in 0..<factor {
            var sum = 0.0
            for i in 0..<taps { sum += h[phase * taps + i] }
            for i in 0..<taps { h[phase * taps + i] /= sum }
        }
        return h
    }
}
