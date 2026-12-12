/// Coalesce Stop presses only while closing the input and applying the transport
/// change. Opening a second document or loading media must not extend that window.
/// Every caller sees the final transport state before it returns.
@MainActor
public final class TransportStopGate {
    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// Only the first caller owns the take and performs any later file work.
    @discardableResult
    public func perform(_ stop: @MainActor () async -> Void) async -> Bool {
        guard !running else {
            await withCheckedContinuation { waiters.append($0) }
            return false
        }
        running = true
        await stop()
        running = false
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
        return true
    }
}
