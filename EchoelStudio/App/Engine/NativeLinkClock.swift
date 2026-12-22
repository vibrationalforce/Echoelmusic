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
    private(set) var handle: ABLLinkRef?
    private(set) var enabled = false
    private(set) var transportSync = false

    private init() {}

    // LinkKit is active on creation. Do not initialize at launch, on opening the
    // MIDI bridge or while navigating other clock sources. Keep the singleton
    // alive while the SDK settings controller holds its non-owning reference.
    func prepareSettings() -> Bool {
        if handle == nil {
            guard let created = ABLLinkNew(120) else { return false }
            ABLLinkSetActive(created, false)
            handle = created
        }
        refreshSettings()
        return true
    }

    func refreshSettings() {
        guard let handle else { return }
        let optedIn = ABLLinkIsEnabled(handle)
        if enabled != optedIn { enabled = optedIn }
        let sync = ABLLinkIsStartStopSyncEnabled(handle)
        if transportSync != sync { transportSync = sync }
        if active && !optedIn { stop() }
    }

    func start(_ input: MIDIInput, engine: AudioEngine) {
        guard !active, let handle, ABLLinkIsEnabled(handle), !input.usesLocalClock,
              !engine.externalTransportHeld, engine.timecodeChase.chased == nil,
              !LinkClockBridge.shared.listening else { return }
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
        gap = false
        grid = LinkClockGrid()
        if owner?.usesLocalClock == true { owner?.setLocalClock(false) }
        owner = nil
        audio = nil
    }

    /// Align to Link's host-time timeline, independent of poll spacing. This is a follower,
    /// not an audio-thread scheduler. Rendering, latency and phase correction stay in Studio.
    private func sample() {
        guard let handle, let owner, owner.usesLocalClock, let audio else { return stop() }
        guard ABLLinkIsEnabled(handle) else { return refreshSettings() }
        let ready = ABLLinkIsConnected(handle)
        if connected && !ready { gap = true }
        if ready != connected { connected = ready }
        guard ready, !audio.externalTransportHeld else {
            grid = LinkClockGrid()
            return
        }
        let now = mach_absolute_time()
        guard let snapshot = ABLLinkCaptureAppSessionState(handle) else {
            grid = LinkClockGrid()
            gap = true
            return
        }
        let beat = ABLLinkBeatAtTime(snapshot, now, 4)
        let sendTransport = ABLLinkIsStartStopSyncEnabled(handle)
        let playing = sendTransport ? ABLLinkIsPlaying(snapshot) : nil
        let command = playing == true
            ? ABLLinkBeatAtTime(snapshot, ABLLinkTimeForIsPlaying(snapshot), 4) : nil
        let events = grid.edges(beat: beat, playing: playing, startedAt: command)
        if grid.hasGap { gap = true }
        guard !events.isEmpty else { return }
        if gap && (!sendTransport || events.contains(where: { $0.status == 0xFA })) { gap = false }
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
    @State private var showSettings = false
    @State private var unavailable = false

    var body: some View {
        Section {
            Button("Link Settings") {
                showSettings = link.prepareSettings()
                unavailable = !showSettings
            }
            .disabled(!canStart && !link.active)
            .sheet(isPresented: $showSettings, onDismiss: { link.refreshSettings() }) {
                if let handle = link.handle {
                    NavigationStack {
                        LinkPreferences(handle: handle)
                            .navigationTitle("Ableton Link")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showSettings = false }
                                }
                            }
                    }
                }
            }
            if unavailable {
                Text("Link is unavailable.")
            } else if link.active {
                LabeledContent("Link", value: link.connected ? "Connected" : "Waiting for a peer")
                if link.connected, let bpm = midi.clockTempo {
                    LabeledContent("BPM", value: bpm.formatted(.number.precision(.fractionLength(0...2))))
                }
                if link.gap && link.transportSync { Text("Timing gap. Stop and start the peer again.") }
                Button("Leave Link") { link.stop() }
            } else if link.enabled {
                Button("Follow Link") { link.start(midi, engine: engine) }
                    .disabled(!canStart || midi.usesLocalClock)
            }
        } header: {
            Text("Ableton Link")
        } footer: {
            Text("Enable Link in Link Settings, then choose Follow Link. Share tempo over the local network. Start/Stop Sync follows new starts on a four-beat grid. No audio is sent. Stop other clock sources before joining.")
        }
    }
}

private struct LinkPreferences: UIViewControllerRepresentable {
    let handle: ABLLinkRef
    func makeUIViewController(context: Context) -> UIViewController { EchoelLinkSettings(handle) }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
#endif
