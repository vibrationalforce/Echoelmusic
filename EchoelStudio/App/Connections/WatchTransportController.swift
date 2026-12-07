import Foundation
import Observation
import WatchConnectivity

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
        if session.activationState != .activated { connection = "Connecting to the paired watch…" }
        else if !session.isPaired { connection = "Pair an Apple Watch with this iPhone." }
        else if !session.isWatchAppInstalled { connection = "Install Echoelmusic on the paired watch." }
        else if !session.isReachable { connection = "Open Echoelmusic on the paired watch." }
        else { connection = "Paired watch connected."; return }
        gate.invalidate()
    }

    private var running: Bool { engine.isPlaying || engine.countsIn || recording.isRecording }

    private func receive(_ data: Data) async -> Data {
        guard let request = WatchTransportWire.decode(WatchTransportRequest.self, data) else { return Data() }
        checkDocument()
        let available = session?.activationState == .activated && session?.isPaired == true
            && session?.isWatchAppInstalled == true && session?.isReachable == true
        switch gate.begin(request, enabled: enabled, available: available, playing: running, now: Date().timeIntervalSince1970) {
        case .reply(let reply): return WatchTransportWire.encode(reply)
        case .apply(let play):
            if play {
                engine.play()
            } else {
                // Same Stop as the transport; finish an active take before returning the playhead.
                await recording.stopTransport()
            }
            checkDocument()
            return WatchTransportWire.encode(gate.finish(request, playing: running))
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        let responder = WatchTransportResponder(send: replyHandler)
        Task { @MainActor [weak self] in responder.send(await self?.receive(data) ?? Data()) }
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
