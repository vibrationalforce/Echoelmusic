import Synchronization

/// One optional mono reader of a graph's existing input. start/stop/drain belong to a single
/// control thread. The sole producer is the sink callback. No reference is swapped on that thread.
public final class VoiceInputBuffer: @unchecked Sendable {
    private let ring: AudioRing
    private let scratch: UnsafeMutablePointer<Float>
    private static let chunk = 512
    // High bits identify the request. Bit 0 allows a callback, bit 1 holds an in-flight borrow.
    private let state = Atomic<Int>(0)
    private let interrupted = Atomic<Bool>(false)

    public init(capacity: Int) {
        ring = AudioRing(capacity: min(96_000, max(1, capacity)))
        scratch = .allocate(capacity: Self.chunk)
        scratch.initialize(repeating: 0, count: Self.chunk)
    }

    deinit { scratch.deallocate() }

    public func start() -> Bool {
        let previous = state.load(ordering: .acquiring)
        guard previous & 3 == 0 else { return false }
        ring.discardAvailable()
        interrupted.store(false, ordering: .relaxed)
        state.store((previous &+ 4) | 1, ordering: .releasing)
        return true
    }

    public func stop() {
        // Only the consumer clears bit 0. Subtraction leaves an in-flight producer's bit intact.
        if state.load(ordering: .acquiring) & 1 != 0 {
            state.add(-1, ordering: .acquiringAndReleasing)
        }
    }

    /// Control thread only. Nil signals a broken stream. Never splice a gap into a melody.
    public func drain() -> [Float]? {
        guard state.load(ordering: .acquiring) & 1 != 0, !interrupted.load(ordering: .acquiring) else { return nil }
        let count = ring.available
        guard count > 0 else { return [] }
        var result = [Float](repeating: 0, count: count)
        let copied = result.withUnsafeMutableBufferPointer { destination -> Int in
            guard let base = destination.baseAddress else { return 0 }
            return ring.read(into: base, count: count)
        }
        guard copied == count, !interrupted.load(ordering: .acquiring) else { return nil }
        for i in result.indices where !result[i].isFinite { result[i] = 0 }
        return result
    }

    /// Sink callback. Resolve the first buffer only when requested. A missing channel, a short
    /// block or a stalled reader invalidates the entire gesture without affecting disk recording.
    public func receive(frames: Int, input: () -> (UnsafeBufferPointer<Float>, Int)?) {
        let observed = state.load(ordering: .acquiring)
        guard observed & 3 == 1, frames > 0, !interrupted.load(ordering: .relaxed),
              state.compareExchange(expected: observed, desired: observed | 2,
                                    ordering: .acquiringAndReleasing).exchanged else { return }
        defer { state.add(-2, ordering: .releasing) }
        guard let (block, width) = input(), let source = block.baseAddress,
              width > 0, frames <= block.count / width,
              frames <= ring.capacity - ring.available else {
            interrupted.store(true, ordering: .releasing)
            return
        }
        if width == 1 {
            ring.write(source, count: frames)
            return
        }
        var offset = 0
        while offset < frames {
            let count = min(Self.chunk, frames - offset)
            for i in 0..<count { scratch[i] = source[(offset + i) * width] }
            ring.write(scratch, count: count)
            offset += count
        }
    }
}
