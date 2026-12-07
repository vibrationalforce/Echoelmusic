import Foundation
import Observation
import WatchConnectivity

@MainActor @Observable
final class WatchTransportRemote: NSObject, WCSessionDelegate {
    private(set) var status = "Open Echoelmusic on the iPhone."
    private(set) var playing: Bool?
    private(set) var pending: UUID?
    private(set) var lastCommand: WatchTransportReply?
    @ObservationIgnored private var session: WCSession?
    @ObservationIgnored private var lease: UUID?
    @ObservationIgnored private var client = UUID()
    @ObservationIgnored private var sequence: UInt64 = 0
    @ObservationIgnored private var active = false
    @ObservationIgnored private var timeout: Task<Void, Never>?

    #if WATCH_TRANSPORT_ACCEPTANCE
    var probeConnection: [String: Bool] {
        ["sceneActive": active, "sessionActivated": session?.activationState == .activated,
         "sessionReachable": session?.isReachable == true, "requestPending": pending != nil]
    }
    #endif

    func setActive(_ value: Bool) {
        if !value {
            active = false
            clearConnection("Open Echoelmusic on the iPhone.")
            return
        }
        active = true
        guard WCSession.isSupported() else { status = "Paired iPhone connection unavailable."; return }
        if session == nil {
            let session = WCSession.default
            self.session = session
            session.delegate = self
        }
        if session?.activationState != .activated { session?.activate() }
        refresh()
    }

    func refresh() {
        guard active else { return }
        guard let session, session.activationState == .activated, session.isReachable else {
            clearConnection("On iPhone, open Echoelmusic and enable Apple Watch Remote in Song → Connect.")
            return
        }
        if pending == nil { send(.status, session: session) }
    }

    @discardableResult
    func command(_ action: WatchTransportAction) -> UUID? {
        guard action != .status, active, pending == nil, lease != nil, let playing,
              playing != (action == .play), let session, session.activationState == .activated,
              session.isReachable else { return nil }
        return send(action, session: session)
    }

    @discardableResult
    private func send(_ action: WatchTransportAction, session: WCSession) -> UUID {
        sequence += 1
        let request = WatchTransportRequest(action, client: client, sequence: sequence, lease: lease,
                                           now: Date().timeIntervalSince1970)
        pending = request.id
        if action != .status { lastCommand = nil; status = "Waiting for the iPhone…" }
        timeout?.cancel()
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.pending == request.id else { return }
            self.clearConnection("No reply from the iPhone.")
        }
        // WatchConnectivity calls both handlers on its own queue. In a main-actor method an
        // unannotated closure inherits isolation and traps before it can hop to the actor.
        session.sendMessageData(WatchTransportWire.encode(request), replyHandler: { @Sendable [weak self] data in
            Task { @MainActor in self?.received(data, for: request) }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self, self.pending == request.id else { return }
                self.clearConnection("Could not reach the iPhone. Check Apple Watch Remote in Song → Connect.")
            }
        })
        return request.id
    }

    private func received(_ data: Data, for request: WatchTransportRequest) {
        guard active, pending == request.id else { return }
        guard let reply = WatchTransportWire.decode(WatchTransportReply.self, data), reply.id == request.id else {
            clearConnection("Unreadable reply from the iPhone.")
            return
        }
        timeout?.cancel()
        pending = nil
        switch reply.result {
        case .ready:
            guard let playing = reply.playing, let lease = reply.lease else {
                clearConnection("Incomplete reply from the iPhone.")
                return
            }
            self.lease = lease
            self.playing = playing
            status = playing ? "Playing on iPhone" : "Stopped on iPhone"
            if request.action != .status { lastCommand = reply }
        case .off: clearConnection("On iPhone, enable Apple Watch Remote in Song → Connect.")
        case .refresh: clearConnection("Refreshing the iPhone connection…")
        case .busy: clearConnection("The iPhone transport is busy.")
        case .failed: clearConnection("The iPhone could not change playback.")
        case .unavailable: clearConnection("Open Echoelmusic on the paired iPhone.")
        }
    }

    private func clearConnection(_ message: String) {
        timeout?.cancel()
        timeout = nil
        pending = nil
        playing = nil
        lastCommand = nil
        lease = nil
        client = UUID()
        sequence = 0
        status = message
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let failed = error != nil
        Task { @MainActor [weak self] in
            guard let self, self.active else { return }
            if failed { self.clearConnection("Could not connect. Reopen the watch app to retry.") }
            else { self.refresh() }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let lost = !session.isReachable
        Task { @MainActor [weak self] in
            guard let self, self.active else { return }
            if lost { self.clearConnection("Connection lost. Check the iPhone.") }
            self.refresh()
        }
    }
}
