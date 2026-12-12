/// MIDI clock fan-out on the output pump only. A successful send means the driver
/// accepted the packet. It is not a receipt from the physical device.
public struct ClockDelivery: Sendable {
    public typealias Send = (UInt32, UInt32, UInt64) -> Bool
    private var destinations: [UInt32] = []
    private var running: Set<UInt32> = []
    private var lastTime: UInt64 = 0

    public init() {}

    /// Close only streams opened by this sender. Never flush the entire MIDI endpoint:
    /// another port can be using it for notes. A time of zero means immediate.
    public mutating func select(_ endpoints: [UInt32], now: UInt64, send: Send) {
        for endpoint in destinations where !endpoints.contains(endpoint) && running.contains(endpoint) {
            close(endpoint, now: now, send: send)
        }
        destinations = endpoints
    }

    /// The old engine will no longer render a Stop after an interface rate change.
    public mutating func endStream(now: UInt64, send: Send) {
        for endpoint in destinations where running.contains(endpoint) {
            close(endpoint, now: now, send: send)
        }
    }

    private mutating func close(_ endpoint: UInt32, now: UInt64, send: Send) {
        _ = send(endpoint, 0x10FC0000, time(for: 0, now: now))
        running.remove(endpoint)
    }

    /// Do not schedule Stop before a previously queued Start or clock tick when the
    /// output latency drops. Keep the floor on rapid reselection until host time passes it.
    private func time(for proposed: UInt64, now: UInt64) -> UInt64 {
        lastTime > now ? max(proposed, lastTime) : proposed
    }

    public mutating func deliver(word: UInt32, at proposed: UInt64, now: UInt64, send: Send) {
        let stamp = time(for: proposed, now: now)
        let status = (word >> 16) & 0xFF
        for endpoint in destinations where send(endpoint, word, stamp) {
            lastTime = max(lastTime, stamp)
            switch status {
            case 0xFA, 0xFB: running.insert(endpoint)
            case 0xFC: running.remove(endpoint)
            default: break
            }
        }
    }
}
