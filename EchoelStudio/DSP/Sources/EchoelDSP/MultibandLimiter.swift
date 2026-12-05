import Foundation

/// Three stereo-linked sample-peak limiters at fixed 200 Hz and 2.5 kHz splits.
/// A fourth linked limiter catches peaks formed when the three bands add together.
public final class MultibandLimiter {
    private static let chunk = 64
    private let low: Limiter
    private let mid: Limiter
    private let high: Limiter
    private let output: Limiter
    private let g1: Float, g2: Float
    private let stages: UnsafeMutableBufferPointer<ZDFStage>
    private let bands: UnsafeMutablePointer<Float>

    public init(sampleRate: Double) {
        low = Limiter(sampleRate: sampleRate)
        mid = Limiter(sampleRate: sampleRate)
        high = Limiter(sampleRate: sampleRate)
        output = Limiter(sampleRate: sampleRate)
        g1 = ZDFStage.g(200, sampleRate: low.sampleRate)
        g2 = ZDFStage.g(2_500, sampleRate: low.sampleRate)
        stages = .allocate(capacity: 16)
        stages.initialize(repeating: ZDFStage())
        bands = .allocate(capacity: 6 * Self.chunk)
        bands.initialize(repeating: 0, count: 6 * Self.chunk)
        configure(low: -3, mid: -3, high: -3, ceiling: -0.3, release: 0.06)
    }

    deinit {
        stages.deinitialize()
        stages.deallocate()
        bands.deallocate()
    }

    public func configure(low: Double, mid: Double, high: Double, ceiling: Double, release: Double) {
        func set(_ limiter: Limiter, _ ceiling: Double) {
            let settings = Limiter.Settings(ceiling: ceiling, release: release)
            if limiter.settings != settings { limiter.settings = settings }
        }
        set(self.low, low)
        set(self.mid, mid)
        set(self.high, high)
        set(output, ceiling)
    }

    public func reset() {
        for i in stages.indices { stages[i].reset() }
        low.reset()
        mid.reset()
        high.reset()
        output.reset()
    }

    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let n = Self.chunk
        let lowL = bands, lowR = bands + n, midL = bands + 2 * n, midR = bands + 3 * n
        let highL = bands + 4 * n, highR = bands + 5 * n
        var start = 0
        while start < frames {
            let count = min(n, frames - start)
            for i in 0..<count {
                let l = left[start + i], r = right[start + i]
                // Leave headroom for the crossover arithmetic even on corrupt floating-point input.
                let a = l.isFinite ? min(max(l, -1e15), 1e15) : 0
                let b = r.isFinite ? min(max(r, -1e15), 1e15) : 0
                (lowL[i], midL[i], highL[i]) = MultibandCompressor.split(a, stages, base: 0, g1: g1, g2: g2)
                (lowR[i], midR[i], highR[i]) = MultibandCompressor.split(b, stages, base: 8, g1: g1, g2: g2)
            }
            low.process(left: lowL, right: lowR, frames: count)
            mid.process(left: midL, right: midR, frames: count)
            high.process(left: highL, right: highR, frames: count)
            for i in 0..<count {
                left[start + i] = lowL[i] + midL[i] + highL[i]
                right[start + i] = lowR[i] + midR[i] + highR[i]
            }
            output.process(left: left + start, right: right + start, frames: count)
            start += count
        }
    }
}
