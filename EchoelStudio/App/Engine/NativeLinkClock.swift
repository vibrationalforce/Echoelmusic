#if ECHOEL_LINKKIT
import Darwin
import EchoelEngine
import Observation
import SwiftUI
import UIKit

/// App-only listener. The SDK and its settings controller share one lifetime.
/// No SDK symbols in the plug-in or the standard build. No audio sharing.
@MainActor
@Observable
final class NativeLinkClock {
    static let shared = NativeLinkClock()
    private(set) var active = false
    private(set) var connected = false
    private(set) var gap = false
    @ObservationIgnored private weak var owner: MIDIInput?
    @ObservationIgnored private weak var audio: AudioEngine?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var grid = LinkClockGrid()
    let handle: ABLLinkRef?

    private init() {
        handle = ABLLinkNew(120)
        if let handle { ABLLinkSetActive(handle, false) }
    }

    func start(_ input: MIDIInput, engine: AudioEngine) {
        guard !active, let handle, !input.usesLocalClock else { return }
        input.setLocalClock(true)
        guard input.usesLocalClock else { return }
        owner = input
        audio = engine
        active = true
        gap = false
        ABLLinkSetActive(handle, true)
        worker = Task { [weak self] in
            while !Task.isCancelled, let self, self.active {
                self.sample()
                do { try await Task.sleep(for: .milliseconds(self.connected ? 5 : 100)) }
                catch { return }
            }
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        if let handle { ABLLinkSetActive(handle, false) }
        active = false
        connected = false
        grid = LinkClockGrid()
        if owner?.usesLocalClock == true { owner?.setLocalClock(false) }
        owner = nil
        audio = nil
    }

    /// Align to Link's host-time timeline, independent of poll spacing. This is a follower,
    /// not an audio-thread scheduler. Rendering, latency and phase correction stay in Studio.
    private func sample() {
        guard let handle, let owner, owner.usesLocalClock, let audio else { return stop() }
        let ready = ABLLinkIsConnected(handle)
        if ready != connected { connected = ready }
        guard ready, !audio.externalTransportHeld else {
            grid = LinkClockGrid()
            return
        }
        let now = mach_absolute_time()
        let snapshot = ABLLinkCaptureAppSessionState(handle)
        let beat = ABLLinkBeatAtTime(snapshot, now, 4)
        let sendTransport = ABLLinkIsStartStopSyncEnabled(handle)
        let playing = sendTransport ? ABLLinkIsPlaying(snapshot) : nil
        let changed = ABLLinkTimeForIsPlaying(snapshot)
        let command = playing == true ? ABLLinkBeatAtTime(snapshot, changed, 4) : nil
        let events = grid.edges(beat: beat, playing: playing, startedAt: command)
        if grid.hasGap { gap = true }
        if events.contains(where: { $0.status == 0xFA }) { gap = false }
        let batch = events.map { edge in
            ClockInbox.Message(status: edge.status, data1: 0, data2: 0,
                               hostTime: ABLLinkTimeAtBeat(snapshot, edge.beat, 4))
        }
        owner.receiveLocalClock(batch)
    }
}

struct NativeLinkControls: View {
    @Environment(MIDIInput.self) private var midi
    @Environment(AudioEngine.self) private var engine
    private let link = NativeLinkClock.shared
    let canStart: Bool

    var body: some View {
        Section("Ableton Link") {
            if let handle = link.handle {
                NavigationLink("Link settings") { LinkPreferences(handle: handle) }
                if link.active {
                    Text(link.connected ? "Peer connected" : "Waiting for a Link peer")
                    if link.gap { Text("Timing gap. Stop and start the peer again.") }
                    Button("Leave Link") { link.stop() }
                } else {
                    Button("Follow Link") { link.start(midi, engine: engine) }.disabled(!canStart)
                }
                Text("Enable Link in settings. Start/Stop Sync follows new starts on a four-beat grid. With it off only tempo follows.")
            } else {
                Text("Link is unavailable.")
            }
        }
    }
}

private struct LinkPreferences: UIViewControllerRepresentable {
    let handle: ABLLinkRef
    func makeUIViewController(context: Context) -> UIViewController { EchoelLinkSettings(handle) }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
#endif
