import Foundation
import WatchConnectivity

// This executable sees the injected WCSession test double, never an actual device.
@main
enum PollDelivery {
    @MainActor static func main() async throws {
        let wire = WCSession.default
        let mode = CommandLine.arguments[1]
        let remote = WatchTransportRemote()
        wire.activationState = .notActivated
        remote.setActive(true)
        if mode == "registration" {
            precondition(WatchTransportProbe.start(remote) == nil)
            remote.refresh()
            precondition(wire.activationState == .activated && wire.outgoing.isEmpty,
                         "The registration launch must activate without sending any transport message")
            return
        }

        func waitFor(_ limit: Duration = .seconds(3), _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + limit
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            precondition(condition(), "The expected transport state was not observed before the deadline")
        }
        func request(_ index: Int) -> WatchTransportRequest {
            guard let decoded = WatchTransportWire.decode(WatchTransportRequest.self, wire.outgoing[index].bytes) else {
                preconditionFailure("Outgoing message \(index) is not a transport request")
            }
            return decoded
        }
        let first = request(0)
        let lease = UUID()
        func reply(to index: Int) {
            let response = WatchTransportReply(id: request(index).id, result: .ready, lease: lease, playing: false,
                                               phoneTime: Date().timeIntervalSince1970)
            wire.outgoing[index].reply(WatchTransportWire.encode(response))
        }
        precondition(first.action == .status)
        try await waitFor(WatchTransportClock.replyLimit + .seconds(3)) { remote.pending == nil }
        precondition(remote.pending == nil && remote.playing == nil, "The logical reply timed out")
        for _ in 0..<4 { remote.refresh() }
        precondition(wire.outgoing.count == 1, "A timed-out poll is still outstanding in WatchConnectivity")

        if mode == "lost" {
            // Neither a reply nor an error ever arrives for the first poll. Until the abandon
            // window passes it still blocks; after it the remote asks again on its own.
            try await waitFor(WatchTransportRemote.abandonLimit + .seconds(3)) {
                remote.refresh()
                return wire.outgoing.count == 2
            }
            precondition(remote.playing == nil && remote.lastCommand == nil, "A lost poll authorized transport")
        } else if mode == "reconnect" {
            remote.setActive(false)
            remote.setActive(true)
            precondition(wire.outgoing.count == 2, "A newly activated scene can make a new request")
            reply(to: 0)
            try await waitFor { remote.probeMessages.contains("callback status " + first.id.uuidString) }
            precondition(remote.pending == request(1).id && remote.playing == nil, "An old reply changed the new session")
        } else {
            if mode == "late-reply" { reply(to: 0) }
            else { wire.outgoing[0].error(NSError(domain: "WatchTransportAcceptance", code: 1)) }
            try await waitFor {
                remote.refresh()
                return wire.outgoing.count == 2
            }
            precondition(remote.playing == nil && remote.lastCommand == nil, "A stale callback authorized transport")
        }
        precondition(request(1).id != first.id)
        reply(to: 1)
        try await waitFor { remote.pending == nil }
        precondition(remote.playing == false && remote.lastCommand == nil)
        FileHandle.standardOutput.write(Data("Passed Watch status delivery: \(mode)\n".utf8))
    }
}
