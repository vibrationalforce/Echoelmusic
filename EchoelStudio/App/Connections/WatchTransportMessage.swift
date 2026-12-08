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
    /// A status poll can ask the iPhone for the receipt of one exact earlier command.
    var confirmationID: UUID?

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
    /// Only a status acknowledgement carries the phone clock. Older peers ignore this field.
    var phoneTime: TimeInterval?
    var commandReceipt: WatchTransportCommandReceipt?
}

/// An applied or already-satisfied command, recorded by the iPhone under its live lease.
struct WatchTransportCommandReceipt: Codable, Sendable {
    let id: UUID
    let action: WatchTransportAction
    let lease: UUID
    let playing: Bool

    func verified(for command: WatchTransportRequest, poll: WatchTransportRequest,
                  response: WatchTransportReply) -> WatchTransportReply? {
        guard command.action != .status, id == command.id, action == command.action,
              playing == (action == .play), command.lease == lease, poll.client == command.client,
              poll.action == .status, poll.confirmationID == id, poll.lease == lease,
              response.id == poll.id, response.result == .ready, response.lease == lease,
              response.playing == playing else { return nil }
        return WatchTransportReply(id: id, result: .ready, lease: lease, playing: playing)
    }
}

/// A clock sample from the paired phone. Only its matching status request can establish the
/// sample, and only the lease received with it can timestamp a command.
struct WatchTransportClock {
    static let replyLimit: Duration = .seconds(6)
    private let phoneTime: TimeInterval
    private let receipt: ContinuousClock.Instant
    let lease: UUID?

    init?(reply: WatchTransportReply, to request: WatchTransportRequest, pending: UUID?,
          sent: ContinuousClock.Instant, received: ContinuousClock.Instant) {
        let elapsed = sent.duration(to: received)
        guard request.action == .status, pending == request.id, reply.id == request.id,
              elapsed >= .zero && elapsed < Self.replyLimit, let timestamp = reply.phoneTime, timestamp.isFinite,
              (reply.result == .ready && reply.lease != nil) || (reply.result == .refresh && reply.lease == nil) else { return nil }
        phoneTime = timestamp
        receipt = received
        lease = reply.lease
    }

    func timestamp(at now: ContinuousClock.Instant, for currentLease: UUID?) -> TimeInterval? {
        guard currentLease == lease, now >= receipt else { return nil }
        let duration = receipt.duration(to: now).components
        // Do not add any estimated transit time: return-path latency makes this timestamp older.
        return phoneTime + Double(duration.seconds) + Double(duration.attoseconds) * 1e-18
    }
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
    private var lastReceipt: WatchTransportCommandReceipt?

    mutating func invalidate() { self = Self() }

    mutating func begin(_ request: WatchTransportRequest, enabled: Bool, available: Bool,
                        playing: Bool, now: TimeInterval) -> Decision {
        func answer(_ result: WatchTransportResult, phoneTime: TimeInterval? = nil) -> Decision {
            .reply(WatchTransportReply(id: request.id, result: result, lease: result == .ready ? lease : nil,
                                       playing: result == .ready ? playing : nil, phoneTime: phoneTime))
        }
        guard enabled else { return answer(.off) }
        guard available else { return answer(.unavailable) }
        guard request.version == 1 else { return answer(.refresh) }
        guard (-3...6).contains(now - request.sentAt) else {
            return answer(.refresh, phoneTime: request.action == .status ? now : nil)
        }
        guard inFlight == nil else { return answer(.busy) }
        if request.action == .status {
            if client != request.client { invalidate(); client = request.client }
            var status = WatchTransportReply(id: request.id, result: .ready, lease: lease, playing: playing, phoneTime: now)
            if let lastReceipt, request.lease == lease, request.confirmationID == lastReceipt.id,
               lastReceipt.playing == playing {
                status.commandReceipt = lastReceipt
            }
            return .reply(status)
        }
        guard client == request.client, request.lease == lease, request.sequence > sequence else { return answer(.refresh) }
        sequence = request.sequence
        lastReceipt = nil
        let desired = request.action == .play
        if playing == desired {
            lastReceipt = WatchTransportCommandReceipt(id: request.id, action: request.action, lease: lease, playing: playing)
            return answer(.ready)
        }
        inFlight = request.id
        return .apply(desired)
    }

    mutating func finish(_ request: WatchTransportRequest, playing: Bool) -> WatchTransportReply {
        guard inFlight == request.id else { return .init(id: request.id, result: .refresh, lease: nil, playing: nil) }
        inFlight = nil
        let success = playing == (request.action == .play)
        if success {
            lastReceipt = WatchTransportCommandReceipt(id: request.id, action: request.action, lease: lease, playing: playing)
        }
        return .init(id: request.id, result: success ? .ready : .failed, lease: success ? lease : nil, playing: playing)
    }
}
