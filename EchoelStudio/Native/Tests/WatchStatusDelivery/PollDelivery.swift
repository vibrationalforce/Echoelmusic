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
            let ready = ["sceneActive": true, "sessionActivated": true,
                         "companionAppInstalled": true, "sessionReachable": true]
            let late = ["send status a", "timeout status a", "send status b", "timeout status b"]
            precondition(WatchTransportProbe.canWaitForFreshStatus(connection: ready, messages: late))
            for key in ready.keys {
                var absent = ready
                absent[key] = false
                precondition(!WatchTransportProbe.canWaitForFreshStatus(connection: absent, messages: late))
            }
            let negatives: [[String]] = [
                [], Array(late.prefix(2)), late + ["send play c"], late + ["send stop c"],
                late + ["ready status c"], late + ["delivery-error-1 status c"]
            ]
            for denied in negatives {
                precondition(!WatchTransportProbe.canWaitForFreshStatus(connection: ready, messages: denied))
            }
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
        if mode == "warm" {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let marker = directory.appendingPathComponent("watch-transport-warm.txt")
            let arguments = CommandLine.arguments
            for invalid in [[], ["0"], ["181"], ["361"], ["unbounded"]] {
                precondition(WatchTransportProbe.start(remote, directory: directory,
                             arguments: Array(arguments.dropLast()) + invalid) == nil)
            }
            precondition(WatchTransportProbe.start(remote, directory: directory,
                                                   arguments: arguments + ["--verify-watch-transport"]) == nil)
            guard let task = WatchTransportProbe.start(remote, directory: directory, arguments: arguments)
            else { preconditionFailure("Missing status-only launch") }
            defer { task.cancel() }
            reply(to: 0)
            // No view timer runs in this harness. The first timely reply must
            // trigger a distinct status request, never a marker or a command.
            try await waitFor { wire.outgoing.count == 2 }
            precondition(remote.warmReplies == 1 && remote.command(.play) == nil)
            precondition(request(1).id != first.id && request(1).lease == lease)
            precondition(!FileManager.default.fileExists(atPath: marker.path))
            remote.refresh()
            precondition(wire.outgoing.count == 2)
            reply(to: 0)
            try await waitFor { remote.probeMessages.filter { $0.hasPrefix("callback status") }.count == 2 }
            precondition(remote.warmReplies == 1 && remote.pending == request(1).id)
            let other = WatchTransportReply(id: request(1).id, result: .ready, lease: UUID(), playing: false)
            wire.outgoing[1].reply(WatchTransportWire.encode(other))
            try await waitFor { remote.pending == nil }
            precondition(remote.warmReplies == 1)
            remote.setActive(false)
            precondition(remote.warmReplies == 0)
            remote.setActive(true)
            reply(to: 2)
            try await waitFor { remote.pending == nil }
            precondition(remote.warmReplies == 1 && !FileManager.default.fileExists(atPath: marker.path))
            remote.refresh()
            reply(to: 3)
            try await waitFor { FileManager.default.fileExists(atPath: marker.path) }
            let written = try String(contentsOf: marker, encoding: .utf8)
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            precondition(written == arguments[3] && files == [marker.lastPathComponent])
            precondition(remote.command(.play) == nil && remote.command(.stop) == nil)
            precondition(wire.outgoing.count == 4 && (0..<4).allSatisfy { request($0).action == .status })
            FileHandle.standardOutput.write(Data("Passed Watch status-only warm-up, stale callback, lease change and disconnect\n".utf8))
            return
        }
        if mode == "waiting" {
            // A jam start waits for its bar line: silent, not yet playing, and Stop calls it off.
            var phone = WatchTransportGate()
            func answer(_ index: Int, waiting: Bool) -> WatchTransportGate.Decision {
                phone.begin(request(index), enabled: true, available: true, playing: false, waiting: waiting,
                            now: Date().timeIntervalSince1970)
            }
            guard case .reply(let state) = answer(0, waiting: true) else { preconditionFailure("Status changed playback") }
            wire.outgoing[0].reply(WatchTransportWire.encode(state))
            try await waitFor { remote.pending == nil }
            precondition(remote.playing == false && remote.waiting && remote.status == "Starts on the next bar",
                         "A start that waits must not read as playing")
            precondition(remote.command(.play) == nil && wire.outgoing.count == 1, "Play was offered while a start waits")
            guard remote.command(.stop) != nil, case .apply(false) = answer(1, waiting: true) else {
                preconditionFailure("Stop did not call the start off")
            }
            // An iPhone whose start still waits has not stopped, whatever else it says.
            let untrue = WatchTransportReply(id: request(1).id, result: .ready, lease: request(1).lease, playing: false, waiting: true)
            let stopped = phone.finish(request(1), playing: false)
            wire.outgoing[1].reply(WatchTransportWire.encode(untrue))
            try await waitFor { remote.pending == nil }
            precondition(stopped.result == .ready && remote.lastCommand == nil && remote.playing == nil && !remote.waiting)
            remote.refresh()
            guard case .reply(let next) = answer(2, waiting: true) else { preconditionFailure("Status changed playback") }
            wire.outgoing[2].reply(WatchTransportWire.encode(next))
            try await waitFor { remote.waiting }
            guard let id = remote.command(.stop), case .apply(false) = answer(3, waiting: true) else {
                preconditionFailure("Stop did not call the start off")
            }
            wire.outgoing[3].reply(WatchTransportWire.encode(phone.finish(request(3), playing: false)))
            try await waitFor { remote.pending == nil }
            precondition(remote.lastCommand?.id == id && remote.playing == false && !remote.waiting)
            precondition(remote.status == "Stopped on iPhone" && wire.outgoing.count == 4)
            FileHandle.standardOutput.write(Data("Passed Watch waiting jam start\n".utf8))
            return
        }
        if mode.hasPrefix("command-") {
            var phone = WatchTransportGate()
            func status(_ index: Int, playing: Bool) -> WatchTransportReply {
                let poll = request(index)
                precondition(poll.action == .status, "Recovery must never replay a command")
                guard case .reply(let response) = phone.begin(poll, enabled: true, available: true,
                                                               playing: playing, now: Date().timeIntervalSince1970) else {
                    preconditionFailure("A status request changed playback")
                }
                return response
            }
            wire.outgoing[0].reply(WatchTransportWire.encode(status(0, playing: false)))
            try await waitFor { remote.pending == nil }
            var playing = false
            for action in [WatchTransportAction.play, .stop] {
                let index = wire.outgoing.count
                guard let id = remote.command(action) else { preconditionFailure("Expected an enabled command") }
                let command = request(index)
                precondition(command.id == id && command.action == action)
                if mode == "command-lease" || mode == "command-state" {
                    let invalid = WatchTransportReply(id: id, result: .ready,
                                                      lease: mode == "command-lease" ? UUID() : command.lease,
                                                      playing: mode != "command-state")
                    wire.outgoing[index].reply(WatchTransportWire.encode(invalid))
                    try await waitFor { remote.pending == nil }
                    precondition(remote.lastCommand == nil && remote.playing == nil, "Invalid reply confirmed Play")
                    break
                }
                if mode != "command-missing" {
                    guard case .apply(let desired) = phone.begin(command, enabled: true, available: true,
                                                                  playing: playing, now: Date().timeIntervalSince1970) else {
                        preconditionFailure("Expected one transport command")
                    }
                    playing = desired
                    let result = phone.finish(command, playing: playing)
                    precondition(result.result == .ready)
                    if mode == "command-ok" {
                        wire.outgoing[index].reply(WatchTransportWire.encode(result))
                        try await waitFor { remote.pending == nil }
                        precondition(remote.lastCommand?.id == id && remote.playing == playing)
                        precondition(wire.outgoing.count == index + 1)
                        continue
                    }
                }
                let stalled = mode.hasPrefix("command-stalled")
                if mode != "command-timeout" && !stalled {
                    wire.outgoing[index].error(NSError(domain: "WatchTransportAcceptance", code: 2))
                }
                try await waitFor(WatchTransportClock.replyLimit + .seconds(2)) {
                    wire.outgoing.count > index + 1 || remote.pending == nil
                }
                precondition(wire.outgoing.count == index + 2, "Lost command reply must trigger one receipt query")
                if mode != "command-timeout" && !stalled {
                    precondition(remote.probeMessages.contains("delivery-error-2 " + action.rawValue + " " + id.uuidString))
                }
                let poll = request(index + 1)
                precondition(poll.confirmationID == id && poll.client == command.client && poll.lease == command.lease)
                precondition(remote.playing == nil && remote.lastCommand == nil && remote.command(action) == nil)
                if stalled {
                    // Job 157664356734: the phone applied Play, then the command and its
                    // receipt query both came back late. Neither stale packet is authority.
                    let direct = WatchTransportReply(id: id, result: .ready, lease: command.lease, playing: playing)
                    wire.outgoing[index].reply(WatchTransportWire.encode(direct))
                    try await waitFor { remote.probeMessages.contains("callback " + action.rawValue + " " + id.uuidString) }
                    precondition(remote.pending == poll.id && remote.lastCommand == nil)
                    try await waitFor(WatchTransportClock.replyLimit + .seconds(2)) { remote.pending == nil }
                    remote.refresh()
                    precondition(wire.outgoing.count == index + 2 && remote.playing == nil)
                    guard case .reply(let expired) = phone.begin(poll, enabled: true, available: true,
                                                                 playing: playing, now: poll.sentAt + 9.68),
                          expired.result == .refresh else { preconditionFailure("Expired poll accepted") }
                    wire.outgoing[index + 1].reply(WatchTransportWire.encode(expired))
                    try await waitFor { wire.outgoing.count == index + 3 }
                    let fresh = request(index + 2)
                    precondition(fresh.id != poll.id && fresh.confirmationID == id && fresh.sequence > poll.sequence)
                    precondition(fresh.client == command.client && fresh.lease == command.lease)
                    precondition(remote.pending == fresh.id && remote.lastCommand == nil && remote.command(action) == nil)
                    if mode == "command-stalled-revoked" { phone.invalidate() }
                    let checked = status(index + 2, playing: playing)
                    wire.outgoing[index + 2].reply(WatchTransportWire.encode(checked))
                    try await waitFor { remote.pending == nil }
                    precondition(wire.outgoing.count == index + 3)
                    if mode == "command-stalled-revoked" {
                        precondition(remote.lastCommand == nil, "A new lease confirmed an expired command")
                        break
                    }
                    precondition(remote.lastCommand?.id == id && remote.playing == playing)
                    continue
                }
                let response = status(index + 1, playing: playing)
                if mode == "command-disconnect" { remote.setActive(false) }
                wire.outgoing[index + 1].reply(WatchTransportWire.encode(response))
                try await waitFor { remote.probeMessages.contains("callback status " + poll.id.uuidString) }
                if mode == "command-disconnect" || mode == "command-missing" {
                    precondition(remote.lastCommand == nil, "Missing or stale receipt confirmed the command")
                    if mode == "command-missing" {
                        // Deliver the withheld packet once, after its confirmation poll has overtaken it.
                        guard case .reply(let stale) = phone.begin(command, enabled: true, available: true,
                                                                  playing: playing, now: command.sentAt + 1),
                              stale.result == .refresh else { preconditionFailure("Overtaken command took effect") }
                        precondition(wire.outgoing.count == index + 2)
                    }
                    break
                }
                precondition(remote.lastCommand?.id == id && remote.playing == playing)
                precondition(wire.outgoing.count == index + 2)
            }
            if mode == "command-ok" {
                // A call holds the song: Stop still reaches the phone, which must not play on after it.
                let index = wire.outgoing.count
                guard let id = remote.command(.stop) else { preconditionFailure("Stop was withheld while nothing plays") }
                guard case .reply(let result) = phone.begin(request(index), enabled: true, available: true,
                                                            playing: false, now: Date().timeIntervalSince1970),
                      result.result == .ready else { preconditionFailure("A Stop with nothing to stop was applied or refused") }
                wire.outgoing[index].reply(WatchTransportWire.encode(result))
                try await waitFor { remote.pending == nil }
                precondition(remote.lastCommand?.id == id && remote.playing == false && remote.command(.play) != nil)
            }
            FileHandle.standardOutput.write(Data("Passed Watch command delivery: \(mode)\n".utf8))
            return
        }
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
