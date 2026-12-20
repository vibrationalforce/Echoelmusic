import EchoelCore
import EchoelEngine
import SwiftUI

/// The external device supplies tempo and transport. Recording remains an explicit action.
struct MPCSyncMenu: View {
    @Environment(MIDIInput.self) private var midi
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(JamSession.self) private var jam: JamSession?

    var body: some View {
        Menu("MPC Sync", systemImage: "metronome") {
            if midi.usesLocalClock {
                Text("Turn off the local clock bridge first.")
            } else if jam?.followsJam == true {
                Text("Leave the Jam before choosing an external clock.")
            } else {
                if midi.isExternalTransportFollower {
                    Text(midi.transportDescription)
                    Button("Stop Following · Restore Clock Outputs") { midi.follow(nil) }
                        .disabled(engine.isPlaying || recording.isRecording)
                }
                if engine.isPlaying || recording.isRecording {
                    Text("Stop playback and song recording to change the source.")
                } else {
                    Text("On the MPC, send MIDI Clock and enable Sync for this port.")
                    Text("Clock outputs pause. Start and Stop control playback only.")
                    if midi.transportSources.isEmpty {
                        Text("Connect a MIDI input or the MIDI router carrying the MPC clock.")
                    }
                    ForEach(midi.transportSources) { source in
                        Button { midi.followExternalTransport(source.id) } label: {
                            if midi.isExternalTransportFollower && source.id == midi.followedSource {
                                Label(source.name, systemImage: "checkmark")
                            } else {
                                Text(source.name)
                            }
                        }
                    }
                }
            }
        }
    }
}

extension MIDIInput {
    var transportDescription: String {
        switch transportState {
        case .waiting: "Waiting for MIDI clock"
        case .measuring: "Measuring tempo"
        case .receiving: "Receiving MIDI clock"
        case .stopped: "External transport stopped"
        case .lost: "Clock lost · send Start or song position"
        case .disconnected: "MIDI input disconnected"
        }
    }
}

/// A small leaf updates when transport changes, never per pulse.
struct MPCClockStatus: View {
    @Environment(MIDIInput.self) private var midi
    @Environment(AudioEngine.self) private var engine

    private var warning: Bool {
        engine.externalTransportHeld || midi.transportState == .lost || midi.transportState == .disconnected
    }

    private var status: String {
        if engine.externalTransportHeld { return "Audio interrupted · press Play locally to resume sync" }
        return midi.transportDescription
    }

    var body: some View {
        if midi.isExternalTransportFollower {
            Text(status)
                .font(Theme.Font.caption)
                .foregroundStyle(warning ? Theme.Color.warning : Theme.Color.textSecondary)
                .padding(.bottom, Theme.Space.xxs)
                .onChange(of: status) { _, value in
                    if warning { Theme.Accessibility.announce(Announcement(value, priority: .urgent)) }
                }
        }
    }
}
