import Synchronization

/// Two stereo tracks received on one input clock. The callback publishes complete four-channel
/// frames. The disk thread reads both pairs together, so a stall cannot skew or time-compress one.
public final class PairedInputTake: @unchecked Sendable {
    public struct Source {
        public let first: UnsafePointer<Float>
        public let stride: Int
        public let frames: Int
        public init(first: UnsafePointer<Float>, stride: Int, frames: Int) {
            self.first = first
            self.stride = stride
            self.frames = frames
        }
    }

    private let ring: AudioRing
    private let scratch: UnsafeMutablePointer<Float>
    private static let chunkFrames = 512
    // Stopped, ready, receiving, stop requested during receive. One graph callback is the producer.
    private let state = Atomic<Int>(0)
    private let truncated = Atomic<Bool>(false)
    private let firstSample = Atomic<Int64>(-1)
    private let firstPlayed = Atomic<Int64>(-1)
    public var isStopped: Bool { state.load(ordering: .acquiring) == 0 }
    public var isTruncated: Bool { truncated.load(ordering: .acquiring) }
    public var startSample: Int64 { firstSample.load(ordering: .acquiring) }
    public var startPlayed: Int64 { firstPlayed.load(ordering: .acquiring) }

    public init(capacityFrames: Int) {
        ring = AudioRing(capacity: max(1, min(capacityFrames, 960_000)) * 4)
        scratch = .allocate(capacity: Self.chunkFrames * 4)
        scratch.initialize(repeating: 0, count: Self.chunkFrames * 4)
    }
    deinit { scratch.deallocate() }

    /// Control thread, after the preceding writer has finished. No callback can still use a
    /// previous take after its control thread observed isStopped.
    public func arm() {
        guard isStopped else { return }
        ring.discardAvailable()
        firstSample.store(-1, ordering: .relaxed)
        firstPlayed.store(-1, ordering: .relaxed)
        truncated.store(false, ordering: .relaxed)
        state.store(1, ordering: .releasing)
    }

    /// Never spins against the input thread. An accepted block is published before isStopped.
    public func stop() {
        while true {
            let seen = state.load(ordering: .acquiring)
            guard seen == 1 || seen == 2 else { return }
            if state.compareExchange(expected: seen, desired: seen == 1 ? 0 : 3,
                                     ordering: .acquiringAndReleasing).exchanged { return }
        }
    }

    /// Callback. The caller resolves inputs only for an active group, while this borrow is held.
    public func beginBlock() -> Bool {
        guard state.load(ordering: .acquiring) == 1 else { return false }
        return state.compareExchange(expected: 1, desired: 2, ordering: .acquiringAndReleasing).exchanged
    }

    public func endBlock() {
        if truncated.load(ordering: .relaxed) ||
            !state.compareExchange(expected: 2, desired: 1, ordering: .acquiringAndReleasing).exchanged {
            state.store(0, ordering: .releasing)
        }
    }

    /// Missing lanes or a partial block end the common prefix of both tracks. Nil/short input is
    /// never filled with a different channel, and input arriving after a gap never moves earlier.
    public func append(_ a: Source?, _ b: Source?, _ c: Source?, _ d: Source?, frames: Int, skipping lead: Int,
                       positionAfterBlock: Int64, playedAfterBlock: Int64) {
        guard frames > 0, lead >= 0, lead < frames else { return }
        guard let a, let b, let c, let d, min(min(a.stride, b.stride), min(c.stride, d.stride)) > 0 else {
            truncated.store(true, ordering: .relaxed)
            return
        }
        let end = min(frames, min(min(a.frames, b.frames), min(c.frames, d.frames)))
        var at = lead
        while at < end {
            let count = min(end - at, Self.chunkFrames)
            for i in 0..<count {
                scratch[4 * i] = a.first[(at + i) * a.stride]
                scratch[4 * i + 1] = b.first[(at + i) * b.stride]
                scratch[4 * i + 2] = c.first[(at + i) * c.stride]
                scratch[4 * i + 3] = d.first[(at + i) * d.stride]
            }
            let written = ring.write(scratch, count: count * 4)
            if written > 0, firstSample.load(ordering: .relaxed) < 0 {
                let afterLead = Int64(frames - lead)
                firstSample.store(max(0, positionAfterBlock - afterLead), ordering: .releasing)
                firstPlayed.store(playedAfterBlock - afterLead, ordering: .releasing)
            }
            if written != count * 4 { truncated.store(true, ordering: .relaxed); return }
            at += count
        }
        if end < frames { truncated.store(true, ordering: .relaxed) }
    }

    /// Disk thread. Returns the number of complete frames, each containing A-L, A-R, B-L, B-R.
    public func read(into destination: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        return ring.read(into: destination, count: min(frames, ring.capacity / 4) * 4) / 4
    }
}
