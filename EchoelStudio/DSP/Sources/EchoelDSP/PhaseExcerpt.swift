import Foundation

/// Offline only. Keep the highest-energy 3 s of the pre-master on a 500 ms grid,
/// with a real half-second on each side when available. Preallocate the
/// rolling window and best window once. No array growth while feeding a mix.
public struct PhaseExcerpt: Sendable {
    private struct Stereo: Sendable {
        var left: [Float]
        var right: [Float]

        init(_ size: Int) {
            left = [Float](repeating: 0, count: size)
            right = [Float](repeating: 0, count: size)
        }

        mutating func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, at offset: Int, count: Int) {
            left.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress?.advanced(by: offset).update(from: l, count: count)
            }
            right.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress?.advanced(by: offset).update(from: r, count: count)
            }
        }

        mutating func snapshot(_ ring: Stereo, at start: Int, count: Int) {
            ring.left.withUnsafeBufferPointer { a in
                ring.right.withUnsafeBufferPointer { b in
                    guard let l = a.baseAddress, let r = b.baseAddress else { return }
                    let n = min(count, a.count - start)
                    write(l + start, r + start, at: 0, count: n)
                    if n < count { write(l, r, at: n, count: count - n) }
                }
            }
        }
    }

    private let rate: Double
    private let hop: Int
    private var ring: Stereo
    private var best: Stereo
    private var energy = [Double](repeating: 0, count: 8)
    private var score = -1.0
    private var start = 0
    private var stored = 0
    private var valid = true
    private var frames = 0

    public init?(sampleRate: Double) {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate) else { return nil }
        rate = sampleRate
        hop = Int((sampleRate / 2).rounded())
        ring = Stereo(8 * hop)
        best = Stereo(8 * hop)
    }

    public mutating func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard valid, count > 0 else { return }
        var i = 0
        while i < count {
            let slot = (frames / hop) % 8
            let offset = frames % hop
            let n = min(count - i, hop - offset)
            var sum = offset == 0 ? 0 : energy[slot]
            for k in i..<(i + n) {
                let l = Double(left[k]), r = Double(right[k])
                guard l.isFinite, r.isFinite else { valid = false; return }
                sum += l * l + r * r
            }
            energy[slot] = sum
            ring.write(left + i, right + i, at: slot * hop + offset, count: n)
            frames += n
            i += n
            if offset + n == hop, frames >= 7 * hop { consider(frames / hop - 7) }
        }
    }

    private mutating func consider(_ firstHop: Int) {
        var sum = 0.0
        for offset in 0..<6 { sum += energy[(firstHop + offset) % 8] }
        guard sum > score else { return }
        score = sum
        start = firstHop * hop
        let first = max(0, start - hop)
        stored = min(frames, start + 7 * hop) - first
        best.snapshot(ring, at: first % (8 * hop), count: stored)
    }

    /// The final complete window can have a partial or empty right handle.
    /// Songs shorter than three seconds use only their actual samples.
    public func comparison(hz: Double, slope: Int, ceiling: Double) -> PhaseComparison? {
        guard valid, frames > 0, !Task.isCancelled else { return nil }
        var capture = self
        capture.consider(max(0, frames / hop - 6))
        let first = min(hop, capture.start)
        let count = min(frames - capture.start, hop * 6)
        let n = capture.stored
        return PhaseComparison.make(left: Array(capture.best.left.prefix(n)),
                                    right: Array(capture.best.right.prefix(n)),
                                    sampleRate: rate, range: first..<(first + count), startFrame: capture.start,
                                    hz: hz, slope: slope, ceiling: ceiling)
    }
}

/// Accumulate just the portion of a selected stem that coincides with the mix.
/// Each instance starts at song frame zero. No resampling or alignment guessing.
public struct PhaseStem: Sendable {
    private let window: Range<Int>
    private var position = 0
    private var mono: [Float]
    public init(comparison: PhaseComparison) {
        mono = [Float](repeating: 0, count: comparison.frameCount)
        window = comparison.startFrame..<(comparison.startFrame + comparison.frameCount)
    }

    public mutating func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        let end = position + count
        let common = window.clamped(to: position..<end)
        for i in common {
            let j = i - position
            mono[i - window.lowerBound] = 0.5 * left[j] + 0.5 * right[j]
        }
        position = end
    }

    public var samples: [Float]? { position >= window.upperBound ? mono : nil }
}
