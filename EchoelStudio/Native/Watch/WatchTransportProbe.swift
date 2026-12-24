#if WATCH_TRANSPORT_ACCEPTANCE
import Foundation

/// Only included in the paired simulator acceptance build. The view and probe share the real remote.
@MainActor
enum WatchTransportProbe {
    @MainActor private struct Report {
        let directory: URL
        var values: [String: Any] = ["passed": false]

        mutating func write(_ stage: String, remote: WatchTransportRemote, terminal: Bool = false) {
            values["stage"] = stage
            values["status"] = remote.status
            values["connection"] = remote.probeConnection
            values["messages"] = remote.probeMessages
            let name = terminal ? "watch-transport-receipt.json" : "watch-transport-progress.json"
            do {
                let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
                try data.write(to: directory.appendingPathComponent(name), options: .atomic)
            } catch {
                FileHandle.standardError.write(Data("Watch acceptance could not write \(name): \(error)\n".utf8))
            }
        }
    }

    /// Write the startup marker synchronously. No scene or WCSession callback is needed to diagnose launch.
    @discardableResult
    static func start(_ remote: WatchTransportRemote, arguments: [String] = ProcessInfo.processInfo.arguments)
        -> Task<Void, Never>? {
        guard !arguments.contains("--register-watch-transport") else { return nil }
        do {
            let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            return start(remote, directory: directory, arguments: arguments)
        } catch {
            FileHandle.standardError.write(Data("Watch acceptance could not open Documents: \(error)\n".utf8))
            return nil
        }
    }

    @discardableResult
    static func start(_ remote: WatchTransportRemote, directory: URL, arguments: [String]) -> Task<Void, Never>? {
        // This launch has its own nonce and file. It cannot consume the acceptance request
        // or produce a command receipt. The remote still enforces reply freshness.
        if let index = arguments.firstIndex(of: "--warm-watch-transport") {
            guard arguments.indices.contains(index + 2), let nonce = UUID(uuidString: arguments[index + 1]),
                  let budget = Int(arguments[index + 2]), budget == 180 || budget == 360,
                  !arguments.contains("--verify-watch-transport") else { return nil }
            return Task {
                let deadline = ContinuousClock.now + .seconds(budget)
                var askedForSecondReply = false
                while !Task.isCancelled, ContinuousClock.now < deadline {
                    // When a cold queue drains at the deadline, use the first timely
                    // stopped reply to request one more poll without waiting for the
                    // three-second view timer. The second ID and lease are still checked.
                    if !askedForSecondReply, remote.warmReplies == 1,
                       remote.playing == false, remote.pending == nil {
                        askedForSecondReply = true
                        remote.refresh()
                    }
                    if remote.warmReplies == 2, remote.playing == false, remote.pending == nil {
                        let file = directory.appendingPathComponent("watch-transport-warm.txt")
                        do { try Data(nonce.uuidString.utf8).write(to: file, options: .atomic) }
                        catch { FileHandle.standardError.write(Data("Could not write Watch warm-up marker.\n".utf8)) }
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
            }
        }
        var report = Report(directory: directory)
        let request = directory.appendingPathComponent("watch-transport-request.txt")
        let text = try? String(contentsOf: request, encoding: .utf8)
        let run = text.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        report.values["runID"] = run?.uuidString
        report.write("launch", remote: remote)
        guard let run, let flag = arguments.firstIndex(of: "--verify-watch-transport"),
              arguments.indices.contains(flag + 1), UUID(uuidString: arguments[flag + 1]) == run else {
            report.values["error"] = "Missing or mismatched request file and launch argument."
            report.write("requestRejected", remote: remote, terminal: true)
            return nil
        }
        return Task { await exercise(remote, report: report) }
    }

    /// Simulator startup only. In job 156233041661 the iPhone received six expired status
    /// requests together, the first 102 seconds old. Let a connected watch make fresh polls
    /// after the queue clears. Never widen the age of a reply or retry a transport action.
    static func canWaitForFreshStatus(connection: [String: Bool], messages: [String]) -> Bool {
        guard connection["sceneActive"] == true, connection["sessionActivated"] == true,
              connection["companionAppInstalled"] == true, connection["sessionReachable"] == true,
              messages.allSatisfy({ $0.hasPrefix("send status ") || $0.hasPrefix("timeout status ") })
        else { return false }
        return messages.filter { $0.hasPrefix("timeout status ") }.count >= 2
    }

    private static func exercise(_ remote: WatchTransportRemote, report initial: Report) async {
        var report = initial
        let clock = ContinuousClock()
        let initialDeadline = clock.now + .seconds(100)
        let finalDeadline = initialDeadline + WatchTransportRemote.abandonLimit + WatchTransportRemote.abandonLimit
        var waitingForFreshStatus = false
        var nextUpdate = clock.now
        while remote.playing == nil || remote.pending != nil {
            if clock.now >= finalDeadline { break }
            if clock.now >= initialDeadline, !waitingForFreshStatus {
                guard remote.playing == nil,
                      canWaitForFreshStatus(connection: remote.probeConnection, messages: remote.probeMessages)
                else { break }
                waitingForFreshStatus = true
                report.values["delayedStartup"] = true
            }
            if clock.now >= nextUpdate {
                report.write("waitingForPhone", remote: remote)
                nextUpdate = clock.now + .seconds(3)
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch {
                report.write("cancelled", remote: remote, terminal: true)
                return
            }
        }
        guard remote.playing == false, remote.pending == nil else {
            report.values["error"] = "Expected a connected, stopped iPhone."
            report.write("handshakeFailed", remote: remote, terminal: true)
            return
        }
        for action in [WatchTransportAction.play, .stop] {
            guard let id = remote.command(action) else {
                report.values["error"] = "Could not send " + action.rawValue
                report.write("commandFailed", remote: remote, terminal: true)
                return
            }
            report.write("sent-" + action.rawValue, remote: remote)
            // Cover the direct reply, the receipt poll, and exactly one bounded
            // recovery. The remote still enforces the original per-message expiry.
            let until = clock.now + WatchTransportClock.replyLimit * 2
                + WatchTransportRemote.receiptRecoveryWindow + .seconds(1)
            while (remote.lastCommand?.id != id || remote.pending != nil) && clock.now < until {
                do { try await Task.sleep(for: .milliseconds(50)) } catch {
                    report.write("cancelled", remote: remote, terminal: true)
                    return
                }
            }
            guard let reply = remote.lastCommand, reply.id == id, reply.result == .ready,
                  reply.playing == (action == .play) else {
                report.values["error"] = "Unconfirmed " + action.rawValue
                report.write("replyFailed", remote: remote, terminal: true)
                return
            }
            report.values[action.rawValue] = ["id": id.uuidString, "playing": action == .play]
        }
        report.values["passed"] = true
        report.write("completed", remote: remote, terminal: true)
    }
}
#endif
