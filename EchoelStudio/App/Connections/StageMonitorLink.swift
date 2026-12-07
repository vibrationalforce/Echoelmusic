import EchoelCore
import Foundation
@preconcurrency import MultipeerConnectivity
#if os(iOS)
import SwiftUI
import UIKit
#endif

/// Owns one reference file for precisely as long as the sender is transferring it or the TV is
/// presenting it. Dropping a late callback also drops its private copy.
final class StageMovieFile: Sendable {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }

    static func privateURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString).mp4")
    }
}

/// A user-selected local stage TV. Apple's browser selects the display and its advertiser
/// presents the invitation there. The encrypted session accepts exactly one peer. A new run
/// uses a new link, with a new identity, even if both device names stay the same.
final class StageMonitorLink: NSObject, MCSessionDelegate, @unchecked Sendable {
    enum Role: Sendable { case studio, display }
    enum Event: Sendable {
        case connected(String)
        case disconnected
        case state(StageMonitorSnapshot)
        case movie(StageMovieTransfer, StageMovieFile)
        case sentMovie
        case problem(String)
    }

    static let service = "echoel-stage"
    let id = UUID()
    let events: AsyncStream<Event>
    private let output: AsyncStream<Event>.Continuation
    private let role: Role
    fileprivate let socket: MCSession
    #if ECHOEL_STAGE_LINK_TEST
    /// Available only to the tvOS integration test that exchanges local discovery data.
    var testSession: MCSession { socket }
    #endif
    private let lock = NSLock()
    private var peer: MCPeerID?
    private var closed = false
    private var incoming: (name: String, progress: Progress)?
    private var outgoing: Progress?
    @MainActor private var advertiser: MCAdvertiserAssistant?

    @MainActor init(role: Role) {
        self.role = role
        let defaults = UserDefaults.standard
        let key = role == .studio ? "stageStudioPeerIdentity" : "stageDisplayPeerIdentity"
        let identity: MCPeerID
        if let data = defaults.data(forKey: key),
           let saved = try? NSKeyedUnarchiver.unarchivedObject(ofClass: MCPeerID.self, from: data) {
            identity = saved
        } else {
            let tag = UUID().uuidString.prefix(6)
            identity = MCPeerID(displayName: (role == .studio ? "Echoelmusic " : "Echoelmusic TV ") + tag)
            if let encoded = try? NSKeyedArchiver.archivedData(withRootObject: identity, requiringSecureCoding: true) {
                defaults.set(encoded, forKey: key)
            }
        }
        socket = MCSession(peer: identity, securityIdentity: nil, encryptionPreference: .required)
        (events, output) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .bufferingNewest(16))
        super.init()
        socket.delegate = self
    }

    @MainActor func allowInvitations() {
        guard role == .display, advertiser == nil else { return }
        advertiser = MCAdvertiserAssistant(serviceType: Self.service, discoveryInfo: nil, session: socket)
        advertiser?.start()
    }

    @MainActor func stopInvitations() {
        advertiser?.stop()
        advertiser = nil
    }

    @MainActor func stop() {
        stopInvitations()
        let transfers = lock.withLock {
            closed = true
            peer = nil
            let held = [incoming?.progress, outgoing].compactMap { $0 }
            incoming = nil
            outgoing = nil
            return held
        }
        for transfer in transfers { transfer.cancel() }
        socket.disconnect()
        output.finish()
    }

    func send(_ update: StageMonitorSnapshot) throws {
        guard role == .studio, let recipient = lock.withLock({ closed ? nil : peer }) else { return }
        try socket.send(JSONEncoder().encode(update), toPeers: [recipient], with: .reliable)
    }

    /// Retain the sender's private movie until the framework completes or cancels the send.
    func send(_ file: StageMovieFile, as transfer: StageMovieTransfer) {
        guard role == .studio, let recipient = lock.withLock({ closed ? nil : peer }) else { return }
        let progress = socket.sendResource(at: file.url, withName: transfer.name, toPeer: recipient) { [weak self, file] error in
            withExtendedLifetime(file) {}
            guard let self, self.lock.withLock({ !self.closed }) else { return }
            self.output.yield(error == nil ? .sentMovie : .problem("The reference movie could not be delivered."))
        }
        let cancel = lock.withLock {
            guard !closed else { return true }
            outgoing = progress
            return false
        }
        if cancel { progress?.cancel() }
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let event: Event? = lock.withLock {
            guard !closed else { return nil }
            switch state {
            case .connected:
                if peer == peerID { return nil }
                guard peer == nil else { closed = true; return .disconnected }
                peer = peerID
                return .connected(peerID.displayName)
            case .notConnected:
                guard peer == nil || peer == peerID else { return nil }
                closed = true
                peer = nil
                return .disconnected
            default: return nil
            }
        }
        if let event {
            output.yield(event)
            if case .disconnected = event { socket.disconnect(); output.finish() }
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard role == .display, data.count <= 4_096, lock.withLock({ !closed && peer == peerID }),
              let value = try? JSONDecoder().decode(StageMonitorSnapshot.self, from: data), value.isValid else { return }
        output.yield(.state(value))
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName name: String,
                 fromPeer peerID: MCPeerID) { stream.close() }

    func session(_ session: MCSession, didStartReceivingResourceWithName name: String,
                 fromPeer peerID: MCPeerID, with progress: Progress) {
        let accept = lock.withLock {
            guard role == .display, !closed, peer == peerID, incoming == nil,
                  StageMovieTransfer(name: name) != nil, progress.totalUnitCount <= StageMovieTransfer.maximumBytes else { return false }
            incoming = (name, progress)
            return true
        }
        if !accept { progress.cancel() }
    }

    func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID,
                 at localURL: URL?, withError error: (any Error)?) {
        let accept = lock.withLock {
            guard !closed, role == .display, peer == peerID, incoming?.name == name else { return false }
            incoming = nil
            return true
        }
        guard accept else { return }
        guard error == nil, let localURL, let transfer = StageMovieTransfer(name: name),
              let size = try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == transfer.bytes else {
            output.yield(.problem("The reference movie was incomplete."))
            return
        }
        let owned = StageMovieFile(StageMovieFile.privateURL())
        do {
            // Multipeer removes its URL when this delegate returns.
            try FileManager.default.moveItem(at: localURL, to: owned.url)
            guard StageMovieFileFormat.accepts(owned.url, bytes: transfer.bytes) else {
                output.yield(.problem("Choose a self-contained MP4 movie."))
                return
            }
            output.yield(.movie(transfer, owned))
        } catch { output.yield(.problem("The reference movie could not be saved on this TV.")) }
    }

    func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID,
                 certificateHandler: @escaping (Bool) -> Void) {
        certificateHandler(lock.withLock { !closed && (peer == nil || peer == peerID) })
    }
}

#if os(iOS)
struct StageMonitorBrowser: UIViewControllerRepresentable {
    let link: StageMonitorLink
    let done: @MainActor (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done) }
    func makeUIViewController(context: Context) -> MCBrowserViewController {
        let browser = MCBrowserViewController(serviceType: StageMonitorLink.service, session: link.socket)
        browser.minimumNumberOfPeers = 2
        browser.maximumNumberOfPeers = 2
        browser.delegate = context.coordinator
        return browser
    }
    func updateUIViewController(_ controller: MCBrowserViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @preconcurrency MCBrowserViewControllerDelegate {
        let done: @MainActor (Bool) -> Void
        init(_ done: @escaping @MainActor (Bool) -> Void) { self.done = done }
        func browserViewControllerDidFinish(_ browserViewController: MCBrowserViewController) { done(true) }
        func browserViewControllerWasCancelled(_ browserViewController: MCBrowserViewController) { done(false) }
    }
}
#endif
