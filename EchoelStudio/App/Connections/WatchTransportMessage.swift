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
    /// A jam start waits for its bar line: nothing sounds yet, and Stop calls it off.
    /// Older peers ignore this field.
    var waiting: Bool?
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
              response.playing == playing, response.waiting != true else { return nil }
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

    // A client is replaced whenever the remote clears its connection. An older status can
    // arrive up to nine seconds later (three seconds of skew plus the six second age limit).
    private var retired: [UUID: TimeInterval] = [:]

    mutating func invalidate() {
        // A Stop can still be finishing a take on the main actor. Only finish may release
        // its lockout. Rotate the lease now so that completion cannot confirm the old tap.
        // Keep the last client until a replacement can retire it. The fresh lease
        // already invalidates every old transport command.
        lease = UUID()
        sequence = 0
        lastReceipt = nil
    }

    mutating func begin(_ request: WatchTransportRequest, enabled: Bool, available: Bool,
                        playing: Bool, waiting: Bool = false, now: TimeInterval) -> Decision {
        func answer(_ result: WatchTransportResult, phoneTime: TimeInterval? = nil) -> Decision {
            .reply(WatchTransportReply(id: request.id, result: result, lease: result == .ready ? lease : nil,
                                       playing: result == .ready ? playing : nil,
                                       waiting: result == .ready && waiting ? true : nil, phoneTime: phoneTime))
        }
        guard enabled else { return answer(.off) }
        guard available else { return answer(.unavailable) }
        guard request.version == 1 else { return answer(.refresh) }
        guard (-3...6).contains(now - request.sentAt) else {
            return answer(.refresh, phoneTime: request.action == .status ? now : nil)
        }
        guard inFlight == nil else { return answer(.busy) }
        if request.action == .status {
            if client != request.client {
                retired = retired.filter { $0.value >= now }
                guard retired[request.client] == nil else { return answer(.refresh, phoneTime: now) }
                if let previous = client {
                    // Bound space even if a faulty peer changes identifiers on every packet.
                    guard retired.count < 16 else { return answer(.busy) }
                    retired[previous] = now + 9
                }
                invalidate()
                client = request.client
            }
            // A receipt query is sent only after the remote has abandoned a command reply.
            // If it overtakes the command, never apply that older tap after reporting state.
            if request.lease == lease, request.confirmationID != nil {
                sequence = max(sequence, request.sequence)
            }
            var status = WatchTransportReply(id: request.id, result: .ready, lease: lease, playing: playing,
                                             waiting: waiting ? true : nil, phoneTime: now)
            if !waiting, let lastReceipt, request.lease == lease, request.confirmationID == lastReceipt.id,
               lastReceipt.playing == playing {
                status.commandReceipt = lastReceipt
            }
            return .reply(status)
        }
        guard client == request.client, request.lease == lease, request.sequence > sequence else { return answer(.refresh) }
        sequence = request.sequence
        lastReceipt = nil
        let desired = request.action == .play
        // The bar line brings the start: Play has nothing to add and nothing sounds to confirm.
        if waiting, desired, !playing { return answer(.busy) }
        if playing == desired, !waiting {
            lastReceipt = WatchTransportCommandReceipt(id: request.id, action: request.action, lease: lease, playing: playing)
            return answer(.ready)
        }
        inFlight = request.id
        return .apply(desired)
    }

    mutating func finish(_ request: WatchTransportRequest, playing: Bool, waiting: Bool = false) -> WatchTransportReply {
        guard inFlight == request.id else { return .init(id: request.id, result: .refresh, lease: nil, playing: nil) }
        inFlight = nil
        guard request.lease == lease, request.client == client else {
            return .init(id: request.id, result: .refresh, lease: nil, playing: nil)
        }
        let success = playing == (request.action == .play) && (playing || !waiting)
        if success {
            lastReceipt = WatchTransportCommandReceipt(id: request.id, action: request.action, lease: lease, playing: playing)
        }
        return .init(id: request.id, result: success ? .ready : .failed, lease: success ? lease : nil, playing: playing)
    }
}
