import Foundation
import Observation
import WatchConnectivity
#if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
import os
#endif

/// WatchConnectivity's reply block may be completed asynchronously on the main actor.
private struct WatchTransportResponder: @unchecked Sendable { let send: (Data) -> Void }

@MainActor @Observable
final class WatchTransportController: NSObject, WCSessionDelegate {
    private static let preference = "studio.watch.remote.enabled"
    private(set) var enabled: Bool
    private(set) var connection = "Off"
    @ObservationIgnored private let engine: AudioEngine
    @ObservationIgnored private let recording: RecordController
    @ObservationIgnored private var session: WCSession?
    @ObservationIgnored private var gate = WatchTransportGate()
    @ObservationIgnored private var document: Int?

    init(engine: AudioEngine, recording: RecordController) {
        self.enabled = UserDefaults.standard.bool(forKey: Self.preference)
        self.engine = engine
        self.recording = recording
        super.init()
    }

    func startIfEnabled() {
        guard enabled else { return }
        guard WCSession.isSupported() else { connection = "Apple Watch is unavailable on this device."; return }
        if session == nil {
            let session = WCSession.default
            self.session = session
            session.delegate = self
        }
        if session?.activationState != .activated { session?.activate() }
        refresh()
        #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
        sampleSimulatorLink()
        #endif
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preference)
        gate.invalidate()
        if value { startIfEnabled() } else { connection = "Off" }
    }

    private func checkDocument() {
        let current = engine.documentGeneration()
        if document != current { gate.invalidate(); document = current }
    }

    private func refresh() {
        guard enabled, let session else { gate.invalidate(); connection = "Off"; return }
        #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
        writeSimulatorState(session)
        #endif
        if session.activationState != .activated { connection = "Connecting to the paired watch…" }
        else if !session.isPaired { connection = "Pair an Apple Watch with this iPhone." }
        else if !session.isWatchAppInstalled { connection = "Install Echoelmusic on the paired watch." }
        else if !session.isReachable { connection = "Open Echoelmusic on the paired watch." }
        else { connection = "Paired watch connected."; return }
        gate.invalidate()
    }

    #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
    @ObservationIgnored private var probeMessages: [String] = []
    @ObservationIgnored private var probeSample = 0
    @ObservationIgnored private var samplingLink = false

    // Delegate callbacks alone can leave a pre-reboot snapshot on disk. Observe
    // without calling refresh(), touching the command gate or issuing requests.
    private func sampleSimulatorLink() {
        guard !samplingLink, ProcessInfo.processInfo.arguments.contains("--watch-transport-run") else { return }
        samplingLink = true
        Task { @MainActor [weak self] in
            defer { self?.samplingLink = false }
            for _ in 0..<600 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.enabled, let session = self.session else { return }
                self.writeSimulatorState(session)
            }
        }
    }

    private func traceSimulator(_ event: String) {
        if probeMessages.count == 24 { probeMessages.removeFirst() }
        probeMessages.append(event)
        if let session { writeSimulatorState(session) }
    }

    /// Fresh installations can be paired before the phone recognizes its companion app.
    private func writeSimulatorState(_ session: WCSession) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--watch-transport-run"),
              arguments.indices.contains(index + 1), let run = UUID(uuidString: arguments[index + 1]) else { return }
        do {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
            let activated = session.activationState == .activated
            probeSample += 1
            let state: [String: Any] = [
                "sample": probeSample,
                "runID": run.uuidString, "sessionActivated": activated,
                "isPaired": activated && session.isPaired,
                "watchAppInstalled": activated && session.isWatchAppInstalled,
                "sessionReachable": activated && session.isReachable, "messages": probeMessages
            ]
            let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
            try data.write(to: documents.appendingPathComponent("watch-transport-phone-state.json"), options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Watch acceptance could not record iPhone session state: \(error)\n".utf8))
        }
    }
    #endif

    private var runsNow: Bool { engine.isPlaying || engine.countsIn || recording.isRecording }
    /// A jam start that waits for its bar line: silent, so never "playing", but Stop calls it off.
    /// Unsaid, Stop found "nothing to stop" and the song began a moment later.
    private var waits: Bool { !runsNow && JamRegistry.shared.plansStart(of: engine) }

    private func receive(_ data: Data, from sender: ObjectIdentifier) async -> Data {
        guard let request = WatchTransportWire.decode(WatchTransportRequest.self, data) else {
            #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
            traceSimulator("undecodable")
            #endif
            return Data()
        }
        checkDocument()
        // The delegate has already received a direct message from the companion. The iPhone's
        // reachability and installation reports govern initiating transfers in the other direction.
        let available = session.map { ObjectIdentifier($0) == sender && $0.activationState == .activated && $0.isPaired } ?? false
        let now = Date().timeIntervalSince1970
        #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
        if request.action != .status { traceSimulator("received \(request.action.rawValue) \(request.id.uuidString)") }
        #endif
        let reply: WatchTransportReply
        switch gate.begin(request, enabled: enabled, available: available, playing: runsNow, waiting: waits, now: now) {
        case .reply(let result):
            // Stop during a call finds nothing to stop, and still means it for after the call.
            if request.action == .stop, result.result == .ready, !runsNow { engine.forgetPlayingOn() }
            reply = result
        case .apply(let play):
            if play {
                engine.play()
            } else {
                // Same Stop as the transport; finish an active take before returning the playhead.
                // A song that has not begun keeps its cue: a second Stop would take it to the start.
                if runsNow {
                    await recording.stopTransport()
                } else {
                    JamRegistry.shared.stoppedByHand(engine)
                    engine.forgetPlayingOn()
                }
            }
            checkDocument()
            reply = gate.finish(request, playing: runsNow, waiting: waits)
        }
        #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
        let proof = reply.commandReceipt.map { " confirmed=\($0.id.uuidString)" } ?? ""
        traceSimulator("\(request.action.rawValue) \(request.id.uuidString) \(reply.result.rawValue) age=\(now - request.sentAt)\(proof)")
        #endif
        return WatchTransportWire.encode(reply)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        #if WATCH_TRANSPORT_ACCEPTANCE && targetEnvironment(simulator)
        // Observe entry before the main-actor hop. Never log the payload or any device identifier.
        Logger(subsystem: "com.echoelmusic.studio", category: "watch")
            .notice("watch transport delegate entered, bytes: \(data.count, privacy: .public)")
        #endif
        let responder = WatchTransportResponder(send: replyHandler)
        let sender = ObjectIdentifier(session)
        Task { @MainActor [weak self] in responder.send(await self?.receive(data, from: sender) ?? Data()) }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let failed = error != nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refresh()
            if self.enabled && failed { self.connection = "Could not activate the connection. Switch the remote off and on to retry." }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let lost = !session.isReachable
        Task { @MainActor [weak self] in
            if lost { self?.gate.invalidate() }
            self?.refresh()
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.gate.invalidate(); self?.refresh() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.gate.invalidate(); self?.refresh() }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.gate.invalidate(); self?.startIfEnabled() }
    }
}
