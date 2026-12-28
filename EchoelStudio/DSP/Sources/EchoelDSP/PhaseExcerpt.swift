import Foundation

/// Offline only. Keep the highest-energy 3 s of the pre-master on a 500 ms grid,
/// with real half-second handles for both filter directions. Array storage is
/// shared until the next chunk replaces it. Memory is independent of song length.
public struct PhaseExcerpt: Sendable {
    private struct Chunk: Sendable {
        var left = [Float]()
        var right = [Float]()
        var energy = 0.0
    }

    private let rate: Double
    private let hop: Int
    private var recent = [Chunk]()
    private var best = [Chunk]()
    private var pending = Chunk()
    private var score = -1.0
    private var start = 0
    private var next = 0
    private var valid = true
    private var frames = 0

    public init?(sampleRate: Double) {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate) else { return nil }
        rate = sampleRate
        hop = Int((sampleRate / 2).rounded())
        recent = [Chunk()] // No real samples before the start of the song.
    }

    public mutating func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard valid, count > 0 else { return }
        var i = 0
        while i < count {
            let n = min(count - i, hop - pending.left.count)
            for k in i..<(i + n) {
                let l = Double(left[k]), r = Double(right[k])
                guard l.isFinite, r.isFinite else { valid = false; return }
                pending.energy += l * l + r * r
            }
            pending.left.append(contentsOf: UnsafeBufferPointer(start: left + i, count: n))
            pending.right.append(contentsOf: UnsafeBufferPointer(start: right + i, count: n))
            frames += n
            i += n
            if pending.left.count == hop { advance() }
        }
    }

    private mutating func advance() {
        recent.append(pending)
        pending = Chunk()
        guard recent.count == 8 else { return }
        let energy = recent[1...6].reduce(0.0) { $0 + $1.energy }
        if energy > score {
            score = energy
            best = recent
            start = next
        }
        next += hop
        recent.removeFirst()
    }

    /// The right handle can end early. Only actual frames enter the meters.
    public func comparison(hz: Double, slope: Int, ceiling: Double) -> PhaseComparison? {
        guard valid, frames > 0, !Task.isCancelled else { return nil }
        var capture = self
        if !capture.pending.left.isEmpty { capture.advance() }
        repeat { capture.advance() } while capture.best.isEmpty
        let first = capture.best[0].left.count
        let count = min(frames - capture.start, hop * 6)
        guard count > 0 else { return nil }
        return PhaseComparison.make(left: capture.best.flatMap(\.left), right: capture.best.flatMap(\.right),
                                    sampleRate: rate, range: first..<(first + count), startFrame: capture.start,
                                    hz: hz, slope: slope, ceiling: ceiling)
    }
}

/// Accumulate just the portion of a selected stem that coincides with the mix.
/// Each instance starts at song frame zero. No resampling or alignment guessing.
public struct PhaseStem: Sendable {
    private let window: Range<Int>
    private var position = 0
    private var mono = [Float]()
    public init(comparison: PhaseComparison) {
        window = comparison.startFrame..<(comparison.startFrame + comparison.frameCount)
    }

    public mutating func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        let end = position + count
        let common = window.clamped(to: position..<end)
        for i in common {
            let j = i - position
            mono.append(0.5 * left[j] + 0.5 * right[j])
        }
        position = end
    }

    public var samples: [Float]? { mono.count == window.count ? mono : nil }
}
