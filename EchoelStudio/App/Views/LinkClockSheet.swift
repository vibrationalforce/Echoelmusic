import Foundation
import SwiftUI

/// The app owns the clock for as long as it is selected, even after the sheet closes.
struct LinkClockLifecycle: View {
    @Environment(MIDIInput.self) private var midi
    @Environment(AudioEngine.self) private var engine
    @Environment(JamSession.self) private var jam: JamSession?

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: midi.usesLocalClock) { _, selected in
                if !selected { disconnect() }
            }
            .onChange(of: jam?.followsJam) { _, follows in
                if follows == true { disconnect() }
            }
            .onChange(of: engine.timecodeChase.chased) { _, source in
                if source != nil { disconnect() }
            }
    }

    private func disconnect() {
        if LinkClockBridge.shared.listening { LinkClockBridge.shared.close() }
        #if ECHOEL_LINKKIT
        if NativeLinkClock.shared.active { NativeLinkClock.shared.stop() }
        #endif
    }
}

struct LinkClockSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MIDIInput.self) private var midi
    @Environment(AudioEngine.self) private var engine
    @Environment(JamSession.self) private var jam: JamSession?
    private let bridge = LinkClockBridge.shared

    private var canStart: Bool {
        !engine.isPlaying && !engine.followsExternalClock && !engine.externalTransportHeld
            && engine.hasRecordingIntent?() != true && engine.timecodeChase.chased == nil
            && jam?.followsJam != true && midi.followedSource == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                #if ECHOEL_LINKKIT
                NativeLinkControls(canStart: canStart)
                #endif
                Section {
                    if bridge.listening {
                        LabeledContent("Clock", value: midi.transportDescription)
                        if let bpm = midi.clockTempo {
                            LabeledContent("BPM", value: bpm.formatted(.number.precision(.fractionLength(0...2))))
                        }
                        Button("Close Clock In") { bridge.close() }
                    } else {
                        Button("Open Echoelmusic Clock In") { bridge.open(midi) }
                            .disabled(!canStart || midi.usesLocalClock)
                        if let issue = bridge.issue { Text(issue) }
                        if !canStart {
                            Text("Stop playback and recording. Turn off other clock sources and timecode chase.")
                        }
                    }
                } header: {
                    Text("Local MIDI bridge")
                } footer: {
                    Text("While open, a local app can control tempo, position and playback. Use a single sender. Clock output is paused.")
                }
                Section("Optional MIDI routing via AUM") {
                    Text("Enable Ableton Link in AUM and on the MPC on the same local network. For shared playback, enable Start/Stop Sync on both.")
                    Text("In AUM, send MIDI Clock to Echoelmusic Clock In. Start from the top and check the tempo here.")
                    Text("AUM handles Link. This input receives MIDI only. It cannot verify peers or start recording.")
                }
            }
            #if ECHOEL_LINKKIT
            .navigationTitle("Ableton Link")
            #else
            .navigationTitle("Link via MIDI")
            #endif
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
