import Foundation

/// The paired watch exchanges only transport state. Play and Stop are desired states,
/// never a toggle. No song, recording, sensor or other user data crosses this link.
enum WatchTransportAction: String, Codable, Sendable { case status, play, stop }
enum WatchTransportResult: String, Codable, Sendable { case ready, off, unavailable, refresh, busy, failed }

struct WatchTransportRequest: Codable, Sendable {
    let version: Int
    let id: UUID
    let client: UUID
    let sequence: UInt64
    let action: WatchTransportAction
    let lease: UUID?
    let sentAt: TimeInterval

    init(_ action: WatchTransportAction, client: UUID, sequence: UInt64, lease: UUID?, now: TimeInterval) {
        self.version = 1
        self.id = UUID()
        self.client = client
        self.sequence = sequence
        self.action = action
        self.lease = lease
        self.sentAt = now
    }
}

struct WatchTransportReply: Codable, Sendable {
    let id: UUID?
    let result: WatchTransportResult
    let lease: UUID?
    let playing: Bool?
}

enum WatchTransportWire {
    static func encode<T: Encodable>(_ value: T) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) -> T? {
        guard !data.isEmpty, data.count <= 1024 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// One in-flight command at a time. Revocation, another open document or a lost connection
/// retires the old lease. A delayed, repeated or reordered tap cannot affect the new session.
struct WatchTransportGate {
    enum Decision { case reply(WatchTransportReply), apply(Bool) }
    private var client: UUID?
    private var lease = UUID()
    private var sequence: UInt64 = 0
    private var inFlight: UUID?

    mutating func invalidate() { self = Self() }

    mutating func begin(_ request: WatchTransportRequest, enabled: Bool, available: Bool,
                        playing: Bool, now: TimeInterval) -> Decision {
        func answer(_ result: WatchTransportResult) -> Decision {
            .reply(WatchTransportReply(id: request.id, result: result, lease: result == .ready ? lease : nil,
                                       playing: result == .ready ? playing : nil))
        }
        guard enabled else { return answer(.off) }
        guard available else { return answer(.unavailable) }
        guard request.version == 1, (-3...6).contains(now - request.sentAt) else { return answer(.refresh) }
        guard inFlight == nil else { return answer(.busy) }
        if request.action == .status {
            if client != request.client { invalidate(); client = request.client }
            return answer(.ready)
        }
        guard client == request.client, request.lease == lease, request.sequence > sequence else { return answer(.refresh) }
        sequence = request.sequence
        let desired = request.action == .play
        if playing == desired { return answer(.ready) }
        inFlight = request.id
        return .apply(desired)
    }

    mutating func finish(_ request: WatchTransportRequest, playing: Bool) -> WatchTransportReply {
        guard inFlight == request.id else { return .init(id: request.id, result: .refresh, lease: nil, playing: nil) }
        inFlight = nil
        let success = playing == (request.action == .play)
        return .init(id: request.id, result: success ? .ready : .failed, lease: success ? lease : nil, playing: playing)
    }
}
