import Foundation

@main
enum WatchTransportAcceptance {
    static func main() throws {
        var gate = WatchTransportGate()
        let client = UUID(), other = UUID(), now: TimeInterval = 10_000
        func request(_ action: WatchTransportAction, _ seq: UInt64, _ lease: UUID? = nil,
                     from source: UUID? = nil, at time: TimeInterval? = nil) -> WatchTransportRequest {
            WatchTransportRequest(action, client: source ?? client, sequence: seq, lease: lease, now: time ?? now)
        }
        func reply(_ decision: WatchTransportGate.Decision, _ result: WatchTransportResult) -> WatchTransportReply {
            guard case .reply(let reply) = decision, reply.result == result else { fatalError("Expected \(result)") }
            return reply
        }
        func begin(_ message: WatchTransportRequest, playing: Bool = false, enabled: Bool = true,
                   paired: Bool = true) -> WatchTransportGate.Decision {
            gate.begin(message, enabled: enabled, available: paired, playing: playing, now: now)
        }
        let status = request(.status, 1)
        precondition(reply(begin(status, enabled: false), .off).playing == nil)
        precondition(reply(begin(status, paired: false), .unavailable).lease == nil)
        precondition(reply(begin(request(.play, 2)), .refresh).playing == nil)
        let handshake = reply(begin(status), .ready)
        guard let lease = handshake.lease else { preconditionFailure("Missing paired watch lease") }
        precondition(handshake.playing == false && handshake.id == status.id)
        let roundTrip = WatchTransportWire.decode(WatchTransportRequest.self, WatchTransportWire.encode(status))
        precondition(roundTrip?.id == status.id && roundTrip?.action == .status)
        let statusObject = try JSONSerialization.jsonObject(with: WatchTransportWire.encode(status))
        guard var badVersion = statusObject as? [String: Any] else { preconditionFailure("Expected a status object") }
        badVersion["version"] = 2
        let unsupportedData = try JSONSerialization.data(withJSONObject: badVersion)
        guard let unsupported = WatchTransportWire.decode(WatchTransportRequest.self, unsupportedData) else {
            preconditionFailure("Expected an otherwise valid request with an unsupported version")
        }
        _ = reply(begin(unsupported), .refresh)
        precondition(WatchTransportWire.decode(WatchTransportRequest.self, Data(repeating: 0, count: 1025)) == nil)
        _ = reply(begin(request(.play, 3, lease, at: now - 7)), .refresh)
        _ = reply(begin(request(.play, 3, lease, at: now + 4)), .refresh)
        _ = reply(begin(request(.play, 3, lease, from: other)), .refresh)
        let play = request(.play, 3, lease)
        guard case .apply(true) = begin(play) else { fatalError("Play did not reach transport") }
        _ = reply(begin(status), .busy)
        precondition(gate.finish(play, playing: true).playing == true)
        _ = reply(begin(play, playing: true), .refresh)
        precondition(reply(begin(request(.play, 4, lease), playing: true), .ready).playing == true)
        let stop = request(.stop, 5, lease)
        guard case .apply(false) = begin(stop, playing: true) else { fatalError("Stop did not reach transport") }
        precondition(gate.finish(stop, playing: false).result == .ready)
        // An extra explicit Stop must leave the cue where it is (the iPhone's second Stop rewinds).
        _ = reply(begin(request(.stop, 6, lease)), .ready)
        let failed = request(.play, 7, lease)
        guard case .apply(true) = begin(failed) else { fatalError() }
        precondition(gate.finish(failed, playing: false).result == .failed)
        let inFlight = request(.play, 8, lease)
        guard case .apply(true) = begin(inFlight) else { fatalError() }
        gate.invalidate()
        precondition(gate.finish(inFlight, playing: true).result == .refresh)
        _ = reply(begin(request(.stop, 9, lease), playing: true), .refresh)
        guard let afterReconnect = reply(begin(status), .ready).lease else { preconditionFailure("Missing reconnect lease") }
        precondition(afterReconnect != lease)
        guard let afterSwitch = reply(begin(request(.status, 1, from: other)), .ready).lease else {
            preconditionFailure("Missing lease for the other watch")
        }
        precondition(afterSwitch != afterReconnect)
        _ = reply(begin(request(.play, 10, afterReconnect)), .refresh)
        _ = reply(begin(request(.play, 10, afterSwitch), enabled: false), .off)
        for offset: TimeInterval in [-30, -6.007, -6, 6, 6.007, 30] { try checkClockOffset(offset) }
        try checkCommandReceipts()
        try checkWaitingStart()
        checkOutOfOrderDelivery()
        checkRetiredClientAfterInvalidation()
        let receipt = "Watch transport acceptance passed (pairing, opt-in, acknowledgement, duplicate, order, age, failure, reconnect, waiting start, document/peer lease, exact command receipt, bounded JSON).\n"
        FileHandle.standardOutput.write(Data(receipt.utf8))
    }

    private static func checkCommandReceipts() throws {
        var gate = WatchTransportGate()
        let client = UUID(), now: TimeInterval = 100
        func request(_ action: WatchTransportAction, _ sequence: UInt64, lease: UUID? = nil) -> WatchTransportRequest {
            WatchTransportRequest(action, client: client, sequence: sequence, lease: lease, now: now)
        }
        func status(_ poll: WatchTransportRequest, playing: Bool) -> WatchTransportReply {
            guard case .reply(let reply) = gate.begin(poll, enabled: true, available: true, playing: playing, now: now) else {
                preconditionFailure("A receipt query changed the transport")
            }
            return reply
        }
        guard let lease = status(request(.status, 1), playing: true).lease else { preconditionFailure("Missing lease") }
        let missing = request(.stop, 2, lease: lease)
        var missingPoll = request(.status, 3, lease: lease)
        missingPoll.confirmationID = missing.id
        precondition(status(missingPoll, playing: false).commandReceipt == nil) // Stopped alone proves nothing.
        guard case .reply(let late) = gate.begin(missing, enabled: true, available: true, playing: true, now: now),
              late.result == .refresh else { preconditionFailure("An overtaken Stop was applied") }
        let stop = request(.stop, 4, lease: lease)
        var poll = request(.status, 5, lease: lease)
        poll.confirmationID = stop.id
        guard case .apply(false) = gate.begin(stop, enabled: true, available: true, playing: true, now: now) else {
            preconditionFailure("Stop was not applied")
        }
        precondition(status(poll, playing: false).result == .busy)
        precondition(gate.finish(stop, playing: false).result == .ready)
        let response = status(poll, playing: false)
        let bytes = WatchTransportWire.encode(response)
        guard let readback = WatchTransportWire.decode(WatchTransportReply.self, bytes),
              let receipt = readback.commandReceipt else { preconditionFailure("Missing recorded command") }
        precondition(receipt.verified(for: stop, poll: poll, response: readback)?.id == stop.id)
        precondition(status(poll, playing: true).commandReceipt == nil)
        let ordinary = request(.status, 6, lease: lease)
        precondition(status(ordinary, playing: false).commandReceipt == nil)
        precondition(receipt.verified(for: stop, poll: ordinary, response: readback) == nil)
        var otherID = poll; otherID.confirmationID = UUID()
        precondition(status(otherID, playing: false).commandReceipt == nil)
        var otherLease = request(.status, 7, lease: UUID()); otherLease.confirmationID = stop.id
        precondition(status(otherLease, playing: false).commandReceipt == nil)
        precondition(receipt.verified(for: stop, poll: otherLease, response: readback) == nil)
        let wrong = WatchTransportCommandReceipt(id: stop.id, action: .play, lease: lease, playing: true)
        precondition(wrong.verified(for: stop, poll: poll, response: readback) == nil)
        let uncorrelated = WatchTransportReply(id: UUID(), result: .ready, lease: lease, playing: false)
        precondition(receipt.verified(for: stop, poll: poll, response: uncorrelated) == nil)
        var legacy = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        legacy.removeValue(forKey: "commandReceipt")
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacy)
        guard let legacyStatus = WatchTransportWire.decode(WatchTransportReply.self, legacyBytes) else {
            preconditionFailure("Older status could not be decoded")
        }
        precondition(legacyStatus.commandReceipt == nil)
        let play = request(.play, 8, lease: lease)
        guard case .apply(true) = gate.begin(play, enabled: true, available: true, playing: false, now: now) else {
            preconditionFailure("Play was not applied")
        }
        precondition(gate.finish(play, playing: true).result == .ready)
        precondition(status(poll, playing: false).commandReceipt == nil) // A newer command superseded Stop.
        let latestStop = request(.stop, 9, lease: lease)
        guard case .apply(false) = gate.begin(latestStop, enabled: true, available: true, playing: true, now: now) else {
            preconditionFailure("New Stop was not applied")
        }
        precondition(gate.finish(latestStop, playing: true).result == .failed)
        var failed = request(.status, 10, lease: lease); failed.confirmationID = latestStop.id
        precondition(status(failed, playing: false).commandReceipt == nil)
        gate.invalidate()
        let reconnect = status(poll, playing: false)
        precondition(reconnect.lease != lease && reconnect.commandReceipt == nil)
    }

    /// A jam start that waits for its bar line is silent: never reported as playing, and a Stop
    /// before the bar has something to call off.
    private static func checkWaitingStart() throws {
        var gate = WatchTransportGate()
        let client = UUID(), now: TimeInterval = 100
        func begin(_ action: WatchTransportAction, _ sequence: UInt64, _ lease: UUID? = nil, waiting: Bool,
                   confirming: UUID? = nil) -> (WatchTransportRequest, WatchTransportGate.Decision) {
            var request = WatchTransportRequest(action, client: client, sequence: sequence, lease: lease, now: now)
            request.confirmationID = confirming
            return (request, gate.begin(request, enabled: true, available: true, playing: false, waiting: waiting, now: now))
        }
        guard case .reply(let status) = begin(.status, 1, waiting: true).1, let lease = status.lease else {
            preconditionFailure("Missing lease while a start waits")
        }
        precondition(status.playing == false && status.waiting == true, "A waiting start was reported as playing")
        guard case .reply(let play) = begin(.play, 2, lease, waiting: true).1, play.result == .busy, play.playing == nil else {
            preconditionFailure("Play replaced or confirmed a start that waits for its bar")
        }
        let (kept, first) = begin(.stop, 3, lease, waiting: true)
        guard case .apply(false) = first else { preconditionFailure("Stop found nothing to call off") }
        precondition(gate.finish(kept, playing: false, waiting: true).result == .failed, "A start still waits after Stop")
        let (stop, second) = begin(.stop, 4, lease, waiting: true)
        guard case .apply(false) = second else { preconditionFailure("Stop found nothing to call off") }
        let done = gate.finish(stop, playing: false)
        precondition(done.result == .ready && done.playing == false && done.waiting != true)
        guard case .reply(let checked) = begin(.status, 5, lease, waiting: false, confirming: stop.id).1 else {
            preconditionFailure("Status changed playback")
        }
        precondition(checked.commandReceipt?.id == stop.id && checked.waiting != true)
        // The host starts again: the old Stop is no proof about this start.
        guard case .reply(let again) = begin(.status, 6, lease, waiting: true, confirming: stop.id).1 else {
            preconditionFailure("Status changed playback")
        }
        precondition(again.commandReceipt == nil && again.waiting == true && again.playing == false)
        // An older watch does not know the word, an older iPhone does not say it.
        var older = try JSONSerialization.jsonObject(with: WatchTransportWire.encode(status)) as? [String: Any] ?? [:]
        older.removeValue(forKey: "waiting")
        let bytes = try JSONSerialization.data(withJSONObject: older)
        precondition(WatchTransportWire.decode(WatchTransportReply.self, bytes)?.waiting == nil)
    }

    private static func checkRetiredClientAfterInvalidation() {
        let old = UUID(), live = UUID(), now: TimeInterval = 100
        var gate = WatchTransportGate()
        func status(_ client: UUID) -> WatchTransportReply {
            let poll = WatchTransportRequest(.status, client: client, sequence: 1, lease: nil, now: now)
            guard case .reply(let reply) = gate.begin(poll, enabled: true, available: true, playing: false, now: now) else {
                preconditionFailure("Status changed playback")
            }
            return reply
        }
        let initial = status(old)
        gate.invalidate()
        gate.invalidate()
        let current = status(live)
        precondition(current.result == .ready && current.lease != nil && current.lease != initial.lease)
        precondition(status(old).result == .refresh, "An invalidated client displaced its replacement")
        precondition(status(live).lease == current.lease)
        let play = WatchTransportRequest(.play, client: live, sequence: 2, lease: current.lease, now: now)
        guard case .apply(true) = gate.begin(play, enabled: true, available: true, playing: false, now: now) else {
            preconditionFailure("Delayed poll invalidated the live Play")
        }
        precondition(gate.finish(play, playing: true).result == .ready)
    }

    private static func checkOutOfOrderDelivery() {
        var gate = WatchTransportGate()
        let old = UUID(), next = UUID(), live = UUID()
        func begin(_ request: WatchTransportRequest, playing: Bool = false) -> WatchTransportGate.Decision {
            gate.begin(request, enabled: true, available: true, playing: playing, now: 102)
        }
        func status(_ client: UUID, _ sequence: UInt64 = 1, lease: UUID? = nil,
                    confirming command: UUID? = nil) -> WatchTransportReply {
            var poll = WatchTransportRequest(.status, client: client, sequence: sequence, lease: lease, now: 101)
            poll.confirmationID = command
            guard case .reply(let response) = begin(poll) else { preconditionFailure("Status changed playback") }
            return response
        }
        let initial = status(old)
        let play = WatchTransportRequest(.play, client: old, sequence: 2, lease: initial.lease, now: 100)
        let answer = status(old, 3, lease: initial.lease, confirming: play.id)
        precondition(answer.playing == false && answer.commandReceipt == nil)
        guard case .reply(let late) = begin(play), late.result == .refresh else {
            preconditionFailure("Overtaken Play started after the phone reported stopped")
        }
        // A stale lease must not consume the live sequence.
        _ = status(old, 100, lease: UUID(), confirming: UUID())
        let stop = WatchTransportRequest(.stop, client: old, sequence: 4, lease: initial.lease, now: 102)
        guard case .apply(false) = begin(stop, playing: true) else { preconditionFailure("Stop was refused") }
        gate.invalidate()
        gate.invalidate()
        precondition(status(next).result == .busy)
        precondition(gate.finish(play, playing: true).result == .refresh)
        precondition(status(next).result == .busy)
        precondition(gate.finish(stop, playing: false).result == .refresh)
        let resumed = status(old)
        precondition(resumed.result == .ready && resumed.lease != initial.lease && resumed.commandReceipt == nil)
        precondition(status(next).result == .ready)
        let current = status(live)
        precondition(status(old, 5, lease: resumed.lease).result == .refresh)
        precondition(status(next).result == .refresh)
        precondition(status(live).lease == current.lease)
        let fresh = WatchTransportRequest(.play, client: live, sequence: 2, lease: current.lease, now: 102)
        guard case .apply(true) = begin(fresh) else { preconditionFailure("Delayed poll displaced active client") }
        precondition(gate.finish(fresh, playing: true).result == .ready)
    }

    private static func checkClockOffset(_ offset: TimeInterval) throws {
        let phoneNow: TimeInterval = 10_000
        let client = UUID()
        let start = ContinuousClock.now
        var gate = WatchTransportGate()
        func status(_ time: TimeInterval, sequence: UInt64) -> WatchTransportRequest {
            WatchTransportRequest(.status, client: client, sequence: sequence, lease: nil, now: time)
        }
        func respond(_ request: WatchTransportRequest, now: TimeInterval, playing: Bool = false) -> WatchTransportReply {
            guard case .reply(let reply) = gate.begin(request, enabled: true, available: true, playing: playing, now: now) else {
                preconditionFailure("Unexpected transport change")
            }
            return reply
        }
        var request = status(phoneNow + offset, sequence: 1)
        var response = respond(request, now: phoneNow)
        let then = start.advanced(by: .milliseconds(20))
        if response.result == .refresh {
            guard let seed = WatchTransportClock(reply: response, to: request, pending: request.id, sent: start, received: then),
                  let stamp = seed.timestamp(at: then, for: nil) else { preconditionFailure("Missing clock bootstrap") }
            precondition(response.lease == nil && seed.timestamp(at: then, for: UUID()) == nil)
            request = status(stamp, sequence: 2)
            response = respond(request, now: phoneNow + 0.02)
        }
        precondition(response.result == .ready)
        let replyData = WatchTransportWire.encode(response)
        guard let readback = WatchTransportWire.decode(WatchTransportReply.self, replyData),
              let lease = readback.lease,
              let clock = WatchTransportClock(reply: readback, to: request, pending: request.id, sent: then, received: then),
              let stamp = clock.timestamp(at: then.advanced(by: .seconds(2)), for: lease) else {
            preconditionFailure("Missing correlated lease clock")
        }
        precondition(clock.timestamp(at: then, for: UUID()) == nil)
        precondition(WatchTransportClock(reply: response, to: request, pending: UUID(), sent: start, received: then) == nil)
        precondition(WatchTransportClock(reply: response, to: request, pending: request.id, sent: start,
                                         received: start.advanced(by: .seconds(6))) == nil)
        let other = status(phoneNow, sequence: 3)
        precondition(WatchTransportClock(reply: response, to: other, pending: other.id, sent: start, received: then) == nil)
        for action in [WatchTransportAction.play, .stop] {
            let desired = action == .play
            let seq: UInt64 = desired ? 3 : 5
            let expired = WatchTransportRequest(action, client: client, sequence: seq, lease: lease, now: stamp)
            let rejection = respond(expired, now: stamp + 6.01, playing: !desired)
            precondition(rejection.result == .refresh && rejection.phoneTime == nil && rejection.lease == nil)
            let fresh = WatchTransportRequest(action, client: client, sequence: seq + 1, lease: lease, now: stamp)
            guard case .apply(let target) = gate.begin(fresh, enabled: true, available: true,
                                                       playing: !desired, now: stamp + 5.99), target == desired else {
                preconditionFailure("Fresh command rejected")
            }
            precondition(gate.finish(fresh, playing: desired).result == .ready)
        }
        gate.invalidate()
        let old = WatchTransportRequest(.play, client: client, sequence: 7, lease: lease, now: stamp)
        precondition(respond(old, now: stamp).result == .refresh)
    }

}
