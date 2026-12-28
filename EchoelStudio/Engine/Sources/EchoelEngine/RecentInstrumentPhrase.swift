import EchoelCore
import Synchronization

/// The bounded PCM staging for an explicitly started, single-instrument capture. This type
/// does not attach a tap, request input permission, write a file or change a song. Only a
/// trusted pre-insert built-in instrument lane is suitable as the producer: never a mixer,
/// the shared stream tap, a hosted unit, a live input or an export render.
///
/// Thread ownership: one render producer and one main-actor consumer. The producer owns the
/// sample buffers and cursors until it acknowledges freeze/discard at a render boundary. The
/// consumer never reads a live ring, and the callback never waits or allocates. The graph must
/// retain the capture until it can no longer be reached by the callback.
final class RecentInstrumentPhrase: @unchecked Sendable {
    enum Status: Int, Sendable {
        case idle, armed, freezePending, frozen, discardPending, discarded, finished
    }

    struct Audio: Sendable {
        let left: [Float]
        let right: [Float]
        let sampleRate: Double
    }

    static let maximumSeconds = 8.0
    static let maximumBlockFrames = 4_096

    let source: TrackID
    let sampleRate: Double
    let capacity: Int

    private let state = Atomic<Int>(Status.idle.rawValue)
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>

    // Render-owned from .armed through the acknowledgement. Main-actor reads or clears
    // these only after the release/acquire handoff to .frozen or .discarded.
    private var next = 0
    private var count = 0

    /// Construct off the render thread, only in response to an explicit opt-in. The rate and
    /// source stay fixed for this capture. Route changes must discard; never splice rates.
    @MainActor
    init?(source: TrackID, sampleRate: Double, seconds: Double = 4) {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
              seconds.isFinite, seconds > 0, seconds <= Self.maximumSeconds else { return nil }
        let frames = Int((sampleRate * seconds).rounded(.down))
        guard frames > 0 else { return nil }
        self.source = source
        self.sampleRate = sampleRate
        capacity = frames
        left = .allocate(capacity: frames)
        right = .allocate(capacity: frames)
        left.initialize(repeating: 0, count: frames)
        right.initialize(repeating: 0, count: frames)
    }

    deinit {
        left.deinitialize(count: capacity)
        right.deinitialize(count: capacity)
        left.deallocate()
        right.deallocate()
    }

    @MainActor var status: Status {
        Status(rawValue: state.load(ordering: .acquiring)) ?? .finished
    }

    /// One object, one opt-in. Reading or discarding a phrase cannot rearm it.
    @MainActor @discardableResult
    func arm() -> Bool {
        guard status == .idle else { return false }
        state.store(Status.armed.rawValue, ordering: .releasing)
        return true
    }

    @MainActor @discardableResult
    func requestFreeze() -> Bool {
        state.compareExchange(expected: Status.armed.rawValue, desired: Status.freezePending.rawValue,
                              ordering: .acquiringAndReleasing).exchanged
    }

    /// Discard always takes priority over an unread freeze. When the graph is still running,
    /// call `finishDiscard` after the callback acknowledges it; the pending state is already
    /// unreadable. If the graph has stopped, release the retained object after callback teardown.
    @MainActor
    func discard() {
        while true {
            switch status {
            case .idle, .frozen, .discarded:
                clear()
                return
            case .armed, .freezePending:
                let observed = state.load(ordering: .acquiring)
                guard observed == Status.armed.rawValue || observed == Status.freezePending.rawValue else { continue }
                if state.compareExchange(expected: observed, desired: Status.discardPending.rawValue,
                                         ordering: .acquiringAndReleasing).exchanged { return }
            case .discardPending, .finished: return
            }
        }
    }

    @MainActor
    func finishDiscard() {
        if status == .discarded { clear() }
    }

    /// Render thread, once per block even if the source is silent or gone. In particular an
    /// acknowledgement must not depend on the target lane still being in the snapshot.
    func acknowledgeBoundary() {
        switch state.load(ordering: .acquiring) {
        case Status.freezePending.rawValue:
            // A discard can supersede this request. A failed CAS leaves it pending for
            // the next boundary; do not make a discarded buffer readable.
            _ = state.compareExchange(expected: Status.freezePending.rawValue, desired: Status.frozen.rawValue,
                                      ordering: .acquiringAndReleasing)
        case Status.discardPending.rawValue:
            state.store(Status.discarded.rawValue, ordering: .releasing)
        default: break
        }
    }

    /// Render thread only. Input must have at least `frames` contiguous samples per side.
    /// The identity check is not a license to feed mixed output. This function performs
    /// at most four bounded memory copies and touches no samples while disarmed.
    func append(source: TrackID, left inputLeft: UnsafePointer<Float>,
                right inputRight: UnsafePointer<Float>, frames: Int) {
        guard state.load(ordering: .acquiring) == Status.armed.rawValue,
              source == self.source, frames > 0, frames <= Self.maximumBlockFrames else { return }
        let amount = Swift.min(frames, capacity)
        let skipped = frames - amount
        let first = Swift.min(amount, capacity - next)
        left.advanced(by: next).update(from: inputLeft.advanced(by: skipped), count: first)
        right.advanced(by: next).update(from: inputRight.advanced(by: skipped), count: first)
        if first < amount {
            left.update(from: inputLeft.advanced(by: skipped + first), count: amount - first)
            right.update(from: inputRight.advanced(by: skipped + first), count: amount - first)
        }
        next = (next + amount) % capacity
        count = Swift.min(count + amount, capacity)
    }

    /// Main actor only. This returns memory, not a file. The chronological window has only
    /// real frames (no prefixed silence); repeated take, pending request or discard return nil.
    @MainActor
    func takeFrozen() -> Audio? {
        guard status == .frozen else { return nil }
        defer { clear() }
        guard count > 0 else { return nil }
        let oldest = (next + capacity - count) % capacity
        return Audio(left: read(left, oldest: oldest), right: read(right, oldest: oldest), sampleRate: sampleRate)
    }

    @MainActor
    private func read(_ channel: UnsafePointer<Float>, oldest: Int) -> [Float] {
        let first = Swift.min(capacity - oldest, count)
        var samples = [Float]()
        samples.reserveCapacity(count)
        samples.append(contentsOf: UnsafeBufferPointer(start: channel.advanced(by: oldest), count: first))
        if first < count {
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count - first))
        }
        return samples
    }

    @MainActor
    private func clear() {
        // Never run this memory sweep on the render thread, and never rearm a finished buffer.
        left.update(repeating: 0, count: capacity)
        right.update(repeating: 0, count: capacity)
        next = 0
        count = 0
        state.store(Status.finished.rawValue, ordering: .releasing)
    }
}
