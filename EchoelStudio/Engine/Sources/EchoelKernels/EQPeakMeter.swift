import EchoelCore
import Foundation
import Synchronization

extension StandardEffect {
    /// The console strip and both Deepmaster variants are measured as complete chains.
    public var supportsEQPeaks: Bool {
        switch self {
        case .equalizer, .liveEQ, .dynamicEQ, .tubeEQ, .consoleChannel, .deepmaster, .deepmasterLive: true
        default: false
        }
    }
}

/// Largest absolute sample across both channels over one latency-aligned interval.
/// This measures sample peaks. Input and output maxima can occur at different instants.
public struct EQPeakReading: Equatable, Sendable {
    public let inputPeak: Float
    public let outputPeak: Float
    public var inputDBFS: Double? { inputPeak > 0 ? 20 * log10(Double(inputPeak)) : nil }
    public var outputDBFS: Double? { outputPeak > 0 ? 20 * log10(Double(outputPeak)) : nil }
    /// Negative when the insert exceeds digital full scale. Silence has no finite reading.
    public var headroomDB: Double? { outputDBFS.map { -$0 } }
    public var deltaDB: Double? {
        guard let inputDBFS, let outputDBFS else { return nil }
        return outputDBFS - inputDBFS
    }
}

/// One render writer, one display reader. A pair of unsigned Float magnitudes fits in
/// one atomic, leaving negative bit patterns for control. Only the reader calculates dB.
/// The audio thread never waits for the UI, grows its buffer or loops on contention.
final class EQPeakMeter {
    private static var idle: UInt64 { UInt64.max }
    private static var restart: UInt64 { UInt64.max - 1 }
    private static var requested: UInt64 { UInt64.max - 2 }
    private static var priming: UInt64 { UInt64.max - 3 }
    private let pair = Atomic<UInt64>(idle)

    // Render owner only. Hold the peak of each stereo frame until its processed counterpart
    // arrives. After a gap, skip the output that belongs to the previous, unobserved input.
    private let delay: Int
    private let line: UnsafeMutablePointer<Float>
    private var position = 0
    private var missing = 0
    private let lifetime: Int
    private var remaining = 0

    init(delay: Int, sampleRate: Double) {
        self.delay = delay
        line = .allocate(capacity: Swift.max(1, delay))
        line.initialize(repeating: 0, count: Swift.max(1, delay))
        lifetime = Swift.max(1, Int(Swift.min(sampleRate, 1_536_000) * 0.5))
    }

    deinit {
        line.deinitialize(count: Swift.max(1, delay))
        line.deallocate()
    }

    func read(restarting: Bool) -> EQPeakReading? {
        if restarting {
            pair.store(Self.restart, ordering: .relaxed)
            return nil
        }
        guard pair.load(ordering: .relaxed) != Self.restart else { return nil }
        let bits = pair.exchange(Self.requested, ordering: .relaxed)
        guard bits < Self.priming else { return nil }
        return EQPeakReading(inputPeak: Float(bitPattern: UInt32(bits >> 32)),
                             outputPeak: Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
    }

    func reset() {
        remaining = 0
        if pair.load(ordering: .relaxed) != Self.idle { pair.store(Self.restart, ordering: .relaxed) }
    }

    struct Input {
        let peak: Float
        let skip: Int
    }

    func begin(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int) -> Input? {
        let bits = pair.load(ordering: .relaxed)
        guard bits != Self.idle, frames > 0 else { return nil }
        if bits == Self.restart || bits == Self.requested {
            if bits == Self.restart || remaining <= 0 {
                missing = delay
                position = 0
            }
            remaining = lifetime
            // A subsequent restart, even in the middle of this block, must invalidate it.
            _ = pair.compareExchange(expected: bits, desired: Self.priming, ordering: .relaxed)
        } else if remaining <= 0 {
            _ = pair.compareExchange(expected: bits, desired: Self.idle, ordering: .relaxed)
            return nil
        }
        remaining -= frames
        let skip = Swift.min(missing, frames)
        var peak: Float = 0
        for i in 0..<frames {
            let value = Self.magnitude(left[i], right[i])
            if delay == 0 {
                peak = Swift.max(peak, value)
            } else {
                if missing > 0 { missing -= 1 } else { peak = Swift.max(peak, line[position]) }
                line[position] = value
                position += 1
                if position == delay { position = 0 }
            }
        }
        return skip < frames ? Input(peak: peak, skip: skip) : nil
    }

    func end(_ input: Input, _ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int) {
        var output: Float = 0
        for i in input.skip..<frames { output = Swift.max(output, Self.magnitude(left[i], right[i])) }
        let bits = pair.load(ordering: .relaxed)
        guard bits != Self.restart, bits != Self.idle else { return }
        let current = UInt64(input.peak.bitPattern) << 32 | UInt64(output.bitPattern)
        var combined = current
        if bits < Self.priming {
            let high = UInt64.max << 32, low = UInt64(UInt32.max)
            combined = Swift.max(bits & high, current & high) | Swift.max(bits & low, current & low)
        }
        if pair.compareExchange(expected: bits, desired: combined, ordering: .relaxed).exchanged {
            if bits == Self.requested { remaining = lifetime }
        } else {
            // The display consumed the previous interval during publication. Carry only
            // this block forward. A restart always wins, including over this handoff.
            if pair.compareExchange(expected: Self.requested, desired: current, ordering: .relaxed).exchanged {
                remaining = lifetime
            }
        }
    }

    @inline(__always) private static func magnitude(_ left: Float, _ right: Float) -> Float {
        Swift.max(left.isFinite ? abs(left) : 0, right.isFinite ? abs(right) : 0)
    }
}
