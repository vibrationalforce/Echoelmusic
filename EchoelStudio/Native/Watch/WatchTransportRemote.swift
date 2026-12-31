import Foundation
import Observation
import WatchConnectivity

@MainActor @Observable
final class WatchTransportRemote: NSObject, WCSessionDelegate {
    private(set) var status = "Open Echoelmusic on the iPhone."
    private(set) var playing: Bool?
    /// A jam start waits for its bar line on the iPhone: not playing yet, and Stop calls it off.
    private(set) var waiting = false
    private(set) var pending: UUID?
    private(set) var lastCommand: WatchTransportReply?
    @ObservationIgnored private var session: WCSession?
    @ObservationIgnored private var lease: UUID?
    @ObservationIgnored private var phoneClock: WatchTransportClock?
    @ObservationIgnored private var client = UUID()
    @ObservationIgnored private var sequence: UInt64 = 0
    @ObservationIgnored private var active = false
    @ObservationIgnored private var timeout: Task<Void, Never>?
    // An application timeout does not cancel sendMessageData. Do not queue another poll
    // on this connection until WatchConnectivity returns the first reply or error, or until
    // `abandonLimit` has passed: a message lost in transit returns neither, and waiting for it
    // for ever left the remote silent until relaunch (CI job 147547817060, 2026-12-08).
    @ObservationIgnored private var statusDelivery: (id: UUID, abandonAt: ContinuousClock.Instant)?
    /// Three reply windows after sending, an unanswered poll no longer blocks the next one.
    static let abandonLimit = WatchTransportClock.replyLimit * 3
    /// A queued command can delay its receipt query as well. Allow one fresh, read-only
    /// query after that delivery drains. Every individual reply still expires after six seconds.
    static let receiptRecoveryWindow = WatchTransportClock.replyLimit * 2
    @ObservationIgnored private var confirmation: (command: WatchTransportRequest, until: ContinuousClock.Instant, retried: Bool)?

    #if WATCH_TRANSPORT_ACCEPTANCE
    @ObservationIgnored private let registrationOnly = ProcessInfo.processInfo.arguments.contains("--register-watch-transport")
    // A simulator can report reachability before its peer can deliver any messages.
    // In this separate launch the view may poll, but it can never issue Play or Stop.
    @ObservationIgnored private let statusOnly = ProcessInfo.processInfo.arguments.contains("--warm-watch-transport")
    @ObservationIgnored private(set) var warmReplies = 0
    @ObservationIgnored private(set) var probeMessages: [String] = []
    private func trace(_ event: String, _ request: WatchTransportRequest) {
        if probeMessages.count == 24 { probeMessages.removeFirst() }
        probeMessages.append("\(event) \(request.action.rawValue) \(request.id.uuidString)")
    }
    var probeConnection: [String: Bool] {
        ["sceneActive": active, "sessionActivated": session?.activationState == .activated,
         "companionAppInstalled": session?.activationState == .activated && session?.isCompanionAppInstalled == true,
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
        #if WATCH_TRANSPORT_ACCEPTANCE
        if registrationOnly { return }
        #endif
        let delivering = statusDelivery.map { ContinuousClock.now < $0.abandonAt } ?? false
        if pending == nil, !delivering { send(.status, session: session) }
    }

    @discardableResult
    func command(_ action: WatchTransportAction) -> UUID? {
        #if WATCH_TRANSPORT_ACCEPTANCE
        guard !statusOnly, !registrationOnly else { return nil }
        #endif
        guard action != .status, active, pending == nil, lease != nil, let playing,
              action == .stop || !playing && !waiting, let session, session.activationState == .activated,
              session.isReachable else { return nil }
        return send(action, session: session)
    }

    @discardableResult
    private func send(_ action: WatchTransportAction, session: WCSession) -> UUID {
        sequence += 1
        let sent = ContinuousClock.now
        let timestamp = phoneClock?.timestamp(at: sent, for: lease) ?? Date().timeIntervalSince1970
        if action != .status || confirmation.map({ sent >= $0.until }) == true { confirmation = nil }
        var message = WatchTransportRequest(action, client: client, sequence: sequence, lease: lease, now: timestamp)
        if action == .status { message.confirmationID = confirmation?.command.id }
        let request = message
        pending = request.id
        if action == .status { statusDelivery = (request.id, sent + Self.abandonLimit) }
        #if WATCH_TRANSPORT_ACCEPTANCE
        trace("send", request)
        #endif
        if action != .status { lastCommand = nil; status = "Waiting for the iPhone…" }
        timeout?.cancel()
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: WatchTransportClock.replyLimit)
            guard !Task.isCancelled, let self, self.pending == request.id else { return }
            #if WATCH_TRANSPORT_ACCEPTANCE
            self.trace("timeout", request)
            #endif
            if request.action == .status {
                if !self.recoverTimedOutReceipt(request) {
                    self.clearConnection("No reply from the iPhone.", keepingStatusDelivery: true)
                }
            } else {
                self.checkReceipt(for: request)
            }
        }
        // WatchConnectivity calls both handlers on its own queue. In a main-actor method an
        // unannotated closure inherits isolation and traps before it can hop to the actor.
        session.sendMessageData(WatchTransportWire.encode(request), replyHandler: { @Sendable [weak self] data in
            Task { @MainActor in self?.received(data, for: request, sent: sent) }
        }, errorHandler: { @Sendable [weak self] error in
            #if WATCH_TRANSPORT_ACCEPTANCE
            let code = (error as NSError).code
            #endif
            Task { @MainActor in
                guard let self else { return }
                #if WATCH_TRANSPORT_ACCEPTANCE
                self.trace("delivery-error-\(code)", request)
                #endif
                if self.statusDelivery?.id == request.id { self.statusDelivery = nil }
                guard self.pending == request.id else { return }
                if request.action != .status {
                    self.checkReceipt(for: request)
                    return
                }
                self.clearConnection("Could not reach the iPhone. Check Apple Watch Remote in Song → Connect.")
            }
        })
        return request.id
    }

    /// A failed reply can follow a successful transport change. Ask only for
    /// its receipt on the same connection. Never issue the command again.
    private func checkReceipt(for command: WatchTransportRequest) {
        guard active, pending == command.id, command.action != .status,
              command.client == client, let lease, lease == command.lease else { return }
        timeout?.cancel()
        pending = nil
        playing = nil
        waiting = false
        confirmation = (command, .now + WatchTransportClock.replyLimit, false)
        status = "Checking the command with the iPhone…"
        refresh()
    }

    /// Keep the command identity only. Never accept the expired status or enqueue a second
    /// poll behind it. A disconnect, another client or a changed lease cancels recovery.
    private func recoverTimedOutReceipt(_ poll: WatchTransportRequest) -> Bool {
        guard active, pending == poll.id, poll.action == .status, let confirmation, !confirmation.retried,
              confirmation.command.id == poll.confirmationID, confirmation.command.client == client,
              poll.client == client, let lease, lease == poll.lease, lease == confirmation.command.lease
        else { return false }
        let deadline = confirmation.until + Self.receiptRecoveryWindow
        guard ContinuousClock.now < deadline else { return false }
        pending = nil
        playing = nil
        waiting = false
        self.confirmation = (confirmation.command, deadline, true)
        // The callback may have drained before the timeout task ran. Otherwise
        // statusDelivery deliberately blocks refresh until the callback or abandonment.
        refresh()
        return true
    }

    private func received(_ data: Data, for request: WatchTransportRequest, sent: ContinuousClock.Instant) {
        let drained = statusDelivery?.id == request.id
        if drained { statusDelivery = nil }
        let received = ContinuousClock.now
        #if WATCH_TRANSPORT_ACCEPTANCE
        trace("callback", request)
        #endif
        if drained, active, pending == nil, let confirmation, confirmation.retried,
           request.confirmationID == confirmation.command.id {
            // A late callback releases the wire, never the command. Verify a new nonce.
            refresh()
            return
        }
        guard active, pending == request.id, sent.duration(to: received) < WatchTransportClock.replyLimit else { return }
        guard let reply = WatchTransportWire.decode(WatchTransportReply.self, data), reply.id == request.id else {
            clearConnection("Unreadable reply from the iPhone.")
            return
        }
        #if WATCH_TRANSPORT_ACCEPTANCE
        trace(reply.result.rawValue, request)
        #endif
        let clock = WatchTransportClock(reply: reply, to: request, pending: pending, sent: sent, received: received)
        timeout?.cancel()
        pending = nil
        switch reply.result {
        case .ready:
            guard let playing = reply.playing, let lease = reply.lease else {
                clearConnection("Incomplete reply from the iPhone.")
                return
            }
            if request.action == .status {
                phoneClock = clock
            } else if lease != request.lease || playing != (request.action == .play) || reply.waiting == true {
                clearConnection("The iPhone did not confirm this command.")
                return
            }
            #if WATCH_TRANSPORT_ACCEPTANCE
            // Only count timely, decoded replies to distinct outstanding polls on one lease.
            if statusOnly && request.action == .status {
                warmReplies = playing ? 0 : (self.lease == lease ? min(warmReplies + 1, 2) : 1)
            }
            #endif
            self.lease = lease
            self.playing = playing
            waiting = !playing && reply.waiting == true
            status = playing ? "Playing on iPhone" : waiting ? "Starts on the next bar" : "Stopped on iPhone"
            if request.action != .status {
                lastCommand = reply
            } else if let confirmation {
                self.confirmation = nil
                if lease == confirmation.command.lease, received < confirmation.until,
                   let verified = reply.commandReceipt?.verified(for: confirmation.command, poll: request, response: reply) {
                    lastCommand = verified
                    #if WATCH_TRANSPORT_ACCEPTANCE
                    trace("confirmed", confirmation.command)
                    #endif
                }
            }
        case .off: clearConnection("On iPhone, enable Apple Watch Remote in Song → Connect.")
        case .refresh:
            clearConnection("Refreshing the iPhone connection…")
            // An age-rejected status has no lease and cannot authorize Play or Stop.
            // Reuse its time only to request a fresh, timestamped lease on the next poll.
            phoneClock = clock
        case .busy:
            // The phone may still be finishing the original Stop. The regular poll can ask again.
            if request.action == .status, let confirmation, !confirmation.retried, received < confirmation.until {
                playing = nil
                waiting = false
                status = "The iPhone transport is busy."
            } else {
                clearConnection("The iPhone transport is busy.")
            }
        case .failed: clearConnection("The iPhone could not change playback.")
        case .unavailable: clearConnection("Open Echoelmusic on the paired iPhone.")
        }
    }

    private func clearConnection(_ message: String, keepingStatusDelivery: Bool = false) {
        #if WATCH_TRANSPORT_ACCEPTANCE
        warmReplies = 0
        #endif
        if !keepingStatusDelivery { statusDelivery = nil }
        timeout?.cancel()
        timeout = nil
        pending = nil
        playing = nil
        waiting = false
        lastCommand = nil
        confirmation = nil
        lease = nil
        phoneClock = nil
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
