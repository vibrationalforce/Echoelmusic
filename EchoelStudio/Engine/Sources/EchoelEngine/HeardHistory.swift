import Foundation

/// A short record of readings taken from the render side, kept so they can be read back when the
/// speaker plays them. The speaker runs behind the render by the output latency — a few
/// milliseconds on the built-in speaker, about a quarter of a second on Bluetooth headphones — so a
/// picture or a light that should move with the sound asks for the reading of that long ago, not
/// for the newest. The reader records each fresh reading with the time it took it, on one
/// monotonic clock, and asks for the time it wants: the record made last at or before it.
///
/// A plain value: the arrays are made once, at `init`, and a record overwrites the oldest slot.
/// For one thread, the one that owns it.
public struct HeardHistory<Value: Sendable>: Sendable {
    /// How many records are kept; at least one.
    public let capacity: Int
    /// A gap longer than this many seconds between two records starts the history afresh, so a
    /// reading from before a pause (the picture was closed, the app was away) is never read back.
    public let forgetAfter: Double
    private var times: [Double]
    private var values: [Value?]
    /// The slot of the newest record; meaningless while `count` is 0.
    private var newest = 0
    private var count = 0

    public init(capacity: Int, forgetAfter: Double) {
        self.capacity = Swift.max(1, capacity)
        self.forgetAfter = forgetAfter.isFinite ? Swift.max(0, forgetAfter) : 0
        times = Array(repeating: 0, count: self.capacity)
        values = Array(repeating: nil, count: self.capacity)
    }

    /// Records `value` as read at `time`, in seconds. A time that is not finite, or not later than
    /// the newest record's, records nothing.
    public mutating func record(_ value: Value, at time: Double) {
        guard time.isFinite else { return }
        if count > 0 {
            let last = times[newest]
            guard time > last else { return }
            if time - last > forgetAfter { count = 0 }
        }
        newest = count > 0 ? (newest + 1) % capacity : newest
        times[newest] = time
        values[newest] = value
        count = Swift.min(count + 1, capacity)
    }

    /// The value recorded last at or before `time`; the oldest kept when every record is later
    /// (the first moments after a pause); nil when nothing is recorded or `time` is not finite.
    public func reading(at time: Double) -> Value? {
        guard time.isFinite, count > 0 else { return nil }
        var slot = newest
        for _ in 0..<count {
            if times[slot] <= time { return values[slot] }
            slot = (slot - 1 + capacity) % capacity
        }
        return values[(newest - count + 1 + capacity) % capacity]
    }
}
