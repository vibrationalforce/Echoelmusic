import EchoelCore
import Synchronization

/// A live, session-only connection to a single internal synth. The render callback reads one
/// atomic. The sensor owner closes the connection on stop, including snapshots already in flight.
public final class HandFilterBinding: Sendable {
    public let track: TrackID
    private let bits = Atomic<UInt64>(Double.nan.bitPattern)

    public init(track: TrackID) { self.track = track }

    public var value: Double? {
        let reading = Double(bitPattern: bits.load(ordering: .relaxed))
        return reading.isFinite ? reading : nil
    }

    /// Only the serial motion owner publishes. Close can race a callback and always wins.
    public func update(_ reading: Double?) {
        let previous = bits.load(ordering: .relaxed)
        guard previous != Double.infinity.bitPattern else { return }
        let next = reading.flatMap { (0...1).contains($0) ? $0 : nil } ?? .nan
        _ = bits.compareExchange(expected: previous, desired: next.bitPattern, ordering: .relaxed)
    }

    public func close() { bits.store(Double.infinity.bitPattern, ordering: .relaxed) }
}
