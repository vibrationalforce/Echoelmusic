import Synchronization

/// A lower-zone controller monitored unchanged on one explicitly armed MIDI 1.0 output.
/// Input and route changes share the lock so a late note-on cannot overtake Stop's note-offs.
/// Neither the audio render callback nor the song's MIDI lanes use this route.
public final class MPELiveThru: Sendable {
    public typealias Sink = @Sendable ([MPEZone.Message]) -> Void

    private struct Route: Sendable {
        var source: UInt64
        var send: Sink
        var held: Set<UInt16> = []
        var usedChannels: UInt16 = 0
    }

    private let route = Mutex<Route?>(nil)
    private let enabled = Atomic<Bool>(false)

    public init() {}

    public var source: UInt64? { route.withLock { $0?.source } }

    public func arm(source: UInt64, send: @escaping Sink) {
        route.withLock { active in
            if let active { active.send(Self.cleanup(active)) }
            active = Route(source: source, send: send)
            enabled.store(true, ordering: .releasing)
        }
    }

    public func receive(source: UInt64, status: UInt8, _ first: UInt8, _ second: UInt8) {
        guard enabled.load(ordering: .acquiring), first < 128, second < 128 else { return }
        let kind = status & 0xf0, channel = status & 15
        switch kind {
        case 0x80, 0x90, 0xa0: guard channel != 0 else { return }
        case 0xb0, 0xd0, 0xe0: break
        default: return
        }
        route.withLock { active in
            guard active?.source == source else { return }
            let key = UInt16(channel) << 7 | UInt16(first)
            if kind == 0x90 && second != 0 { active?.held.insert(key) }
            if kind == 0x80 || (kind == 0x90 && second == 0) { active?.held.remove(key) }
            active?.usedChannels |= UInt16(1) << channel
            active?.send([MPEZone.Message(status, first, second)])
        }
    }

    /// If a cable is already gone, the caller retains the cleanup until that same port returns.
    @discardableResult public func disarm(deliver: Bool = true) -> [MPEZone.Message] {
        route.withLock { active in
            enabled.store(false, ordering: .releasing)
            guard let old = active else { return [] }
            active = nil
            let messages = Self.cleanup(old)
            if deliver && !messages.isEmpty { old.send(messages) }
            return messages
        }
    }

    private static func cleanup(_ active: Route) -> [MPEZone.Message] {
        guard active.usedChannels != 0 else { return [] }
        var messages = active.held.sorted().map { key in
            MPEZone.Message(0x80 | UInt8(key >> 7), UInt8(key & 127), 0)
        }
        for channel in UInt8(0)...15 where active.usedChannels & (UInt16(1) << channel) != 0 {
            messages += MPEZone.pedalsUp(on: channel)
            messages += [MPEZone.Message(0xb0 | channel, 123, 0),
                         MPEZone.Message(0xb0 | channel, 120, 0), MPEZone.Message(0xe0 | channel, 0, 64),
                         MPEZone.Message(0xd0 | channel, 0), MPEZone.Message(0xb0 | channel, 74, 64)]
        }
        return messages
    }
}
