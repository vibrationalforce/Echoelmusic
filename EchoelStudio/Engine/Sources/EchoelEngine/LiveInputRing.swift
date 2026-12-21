import Synchronization

/// One take, one audio input callback and one disk worker. Frames are always interleaved in
/// the order the musician selected. An invalid block ends *all* tracks at the previous block.
/// There is no overwrite, silent substitution or resumption on the far side of a gap.
public final class LiveInputRing: @unchecked Sendable {
    public enum Fault: String, Sendable {
        case overflow, invalidInput, nonFinite, discontinuity
    }

    /// Zero-based hardware inputs. Their order never changes during a take.
    public let channels: [Int]
    public let channelCount: Int
    public let capacityFrames: Int
    private let storage: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)
    private let failure = Atomic<Int>(0)
    /// Producer-owned hardware sample time, independent of song tempo, loop wraps and MIDI.
    private var expectedSampleTime: Int64?
    // 0 stopped, 1 open, 2 publishing a block, 3 stop pending publication.
    private let state = Atomic<Int>(1)

    /// Control thread only. Bound the total reservation to 64 MiB even on malformed requests.
    public init?(channels: [Int], capacityFrames: Int) {
        guard (1...32).contains(channels.count), (1...960_000).contains(capacityFrames),
              capacityFrames <= 16_777_216 / channels.count,
              channels.allSatisfy({ (0..<64).contains($0) }),
              Set(channels).count == channels.count else { return nil }
        self.channels = channels
        channelCount = channels.count
        self.capacityFrames = capacityFrames
        let count = capacityFrames * channels.count
        storage = .allocate(capacity: count)
        storage.initialize(repeating: 0, count: count)
    }

    deinit { storage.deallocate() }

    public var totalFrames: Int { written.load(ordering: .acquiring) }

    public var fault: Fault? {
        switch failure.load(ordering: .acquiring) {
        case 1: .overflow
        case 2: .invalidInput
        case 3: .nonFinite
        case 4: .discontinuity
        default: nil
        }
    }

    /// Once true the worker has drained the last complete block and may close its files.
    public var isFinished: Bool {
        state.load(ordering: .acquiring) == 0 &&
            consumed.load(ordering: .acquiring) == written.load(ordering: .acquiring)
    }

    public var isStopped: Bool { state.load(ordering: .acquiring) == 0 }

    /// Control or worker thread. A producer which already owns a block finishes that block.
    public func stop() {
        while true {
            let seen = state.load(ordering: .acquiring)
            guard seen == 1 || seen == 2 else { return }
            if state.compareExchange(expected: seen, desired: seen == 1 ? 0 : 3,
                                     ordering: .acquiringAndReleasing).exchanged { return }
        }
    }

    /// Input thread. Resolve each hardware lane once. The caller must guarantee that each
    /// returned source is valid for its declared frame count, starting at its own first lane.
    /// No source pointer is retained. A consumer cannot see provisional writes.
    public func append(frames: Int, sampleTime: Int64? = nil, source: (Int) -> PairedInputTake.Source?) {
        guard frames != 0,
              state.compareExchange(expected: 1, desired: 2, ordering: .acquiringAndReleasing).exchanged else { return }
        let start = written.load(ordering: .relaxed)
        let available = capacityFrames - (start - consumed.load(ordering: .acquiring))
        guard frames > 0 else { fail(2); return }
        guard frames <= available, start <= Int.max - frames else { fail(1); return }
        if let sampleTime, let expectedSampleTime, sampleTime != expectedSampleTime {
            fail(4)
            return
        }
        // Some devices provide no timestamps. Once anchored, carry the expected time across
        // any missing timestamp so the next valid time still detects a discontinuity.
        if let position = sampleTime ?? expectedSampleTime {
            let next = position.addingReportingOverflow(Int64(frames))
            guard !next.overflow else { fail(4); return }
            expectedSampleTime = next.partialValue
        }
        let offset = start % capacityFrames
        let first = min(capacityFrames - offset, frames)
        for column in 0..<channelCount {
            guard let lane = source(channels[column]), lane.frames >= frames,
                  lane.stride > 0, lane.stride <= 64 else { fail(2); return }
            for i in 0..<first {
                let value = lane.first[i * lane.stride]
                guard value.isFinite else { fail(3); return }
                storage[(offset + i) * channelCount + column] = value
            }
            for i in first..<frames {
                let value = lane.first[i * lane.stride]
                guard value.isFinite else { fail(3); return }
                storage[(i - first) * channelCount + column] = value
            }
        }
        written.store(start + frames, ordering: .releasing)
        if !state.compareExchange(expected: 2, desired: 1, ordering: .acquiringAndReleasing).exchanged {
            state.store(0, ordering: .releasing)
        }
    }

    private func fail(_ code: Int) {
        failure.store(code, ordering: .releasing)
        state.store(0, ordering: .releasing)
    }

    /// Disk worker only. Provide initialized storage for maxFrames × channelCount floats.
    /// Returns frames, never samples. Both halves of a wrap are copied before recycling slots.
    public func read(into destination: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
        let start = consumed.load(ordering: .relaxed)
        let count = min(maxFrames, written.load(ordering: .acquiring) - start)
        guard count > 0 else { return 0 }
        let offset = start % capacityFrames
        let first = min(count, capacityFrames - offset)
        destination.update(from: storage + offset * channelCount, count: first * channelCount)
        if first < count {
            (destination + first * channelCount).update(from: storage, count: (count - first) * channelCount)
        }
        consumed.store(start + count, ordering: .releasing)
        return count
    }
}

/// One tap per graph. Only the main actor installs and releases a take. The callback
/// borrows a stable slot for the duration of append, even if Stop arrives halfway through.
/// If Stop meets a busy callback the tap retains at most one retired ring until the next
/// start, stop or graph teardown. Never wait for a disk operation in the callback.
public final class LiveInputTap: @unchecked Sendable {
    // 0 vacant, 1 installed, 2 borrowed, 3 retiring. Only the audio callback enters 2.
    private let state = Atomic<Int>(0)
    private var owner: LiveInputRing?

    public init() {}

    deinit { owner?.stop() }

    @MainActor
    public func start(_ ring: LiveInputRing) -> Bool {
        guard state.load(ordering: .acquiring) == 0, !ring.isStopped else { return false }
        owner = ring
        state.store(1, ordering: .releasing)
        return true
    }

    @MainActor
    public func stop() {
        let prior = state.exchange(3, ordering: .acquiringAndReleasing)
        owner?.stop()
        if prior == 0 || prior == 1 {
            owner = nil
            state.store(0, ordering: .releasing)
        }
    }

    public func append(frames: Int, sampleTime: Int64? = nil, source: (Int) -> PairedInputTake.Source?) {
        guard state.load(ordering: .acquiring) == 1,
              state.compareExchange(expected: 1, desired: 2, ordering: .acquiringAndReleasing).exchanged else { return }
        deliver(frames: frames, sampleTime: sampleTime, source: source)
        if !state.compareExchange(expected: 2, desired: 1, ordering: .acquiringAndReleasing).exchanged {
            state.store(0, ordering: .releasing)
        }
    }

    // End the lifetime of the callback's reference before the owner can release its copy.
    @inline(never)
    private func deliver(frames: Int, sampleTime: Int64?, source: (Int) -> PairedInputTake.Source?) {
        owner?.append(frames: frames, sampleTime: sampleTime, source: source)
    }
}
