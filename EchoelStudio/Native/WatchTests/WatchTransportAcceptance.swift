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
        let receipt = "Watch transport acceptance passed (pairing, opt-in, acknowledgement, duplicate, order, age, failure, reconnect, document/peer lease, bounded JSON).\n"
        FileHandle.standardOutput.write(Data(receipt.utf8))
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
