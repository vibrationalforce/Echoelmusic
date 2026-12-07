#if WATCH_TRANSPORT_ACCEPTANCE
import Foundation

/// Simulator acceptance only. Use both normal controls and wait for their own iPhone replies.
@MainActor
enum WatchTransportProbe {
    static func run(_ remote: WatchTransportRemote) async {
        var receipt: [String: Any] = ["passed": false]
        defer {
            receipt["status"] = remote.status
            if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
               let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
                try? data.write(to: documents.appendingPathComponent("watch-transport-receipt.json"), options: .atomic)
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(120)
        while (remote.playing == nil || remote.pending != nil) && clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard remote.playing == false else { receipt["error"] = "Expected a connected, stopped iPhone."; return }
        for action in [WatchTransportAction.play, .stop] {
            guard let id = remote.command(action) else { receipt["error"] = "Could not send " + action.rawValue; return }
            let until = clock.now + .seconds(10)
            while remote.lastCommand?.id != id && clock.now < until {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard let reply = remote.lastCommand, reply.id == id, reply.result == .ready,
                  reply.playing == (action == .play) else { receipt["error"] = "Unconfirmed " + action.rawValue; return }
            receipt[action.rawValue] = ["id": id.uuidString, "playing": action == .play]
        }
        receipt["passed"] = true
    }
}
#endif
