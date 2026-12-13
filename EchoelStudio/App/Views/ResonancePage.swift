import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI
import UIKit

/// A destination, never a project edit. No free text, history, agent context, device discovery or export.
struct ResonancePage: View {
    private typealias R = EchoelResonance
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recorder
    @Environment(ConnectionsController.self) private var connections
    @Environment(StreamingController.self) private var streaming
    @Environment(MIDIInput.self) private var midi
    @Environment(JamSession.self) private var jam
    @Environment(FlowController.self) private var flow
    @Environment(ProjectStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.isSceneCaptured) private var captured
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    private var reduced: Bool { reduceMotion || dimFlashes }
    @State private var choices = R.Options()
    @State private var target = Anchor.room
    @State private var running = false
    @State private var message: String?
    @State private var player: AVAudioPlayer?
    @State private var routeRevision: UInt64 = 0

    private enum Anchor: String, CaseIterable {
        case room = "Sounds around you"
        case hand = "Contact with a surface"
        case belly = "Lower belly, only if comfortable"
        case none = "No prompt"
    }

    private var access: R.Access {
        _ = routeRevision
        var a = R.Access()
        a.foreground = phase == .active && UIApplication.shared.connectedScenes.filter {
            $0.activationState == .foregroundActive
        }.count == 1
        a.capturing = captured || recorder.isRecording || engine.isInputOpen || streaming.isOn || engine.hasStreamOutput
        a.sharing = (choices.sound && !localOutput) || !connections.enabled.isEmpty || connections.consent.sharesBody ||
            connections.consent.sharesClinicalDetail || engine.mpe.sharesBody || StageMonitorSender.shared.sending
        a.playing = engine.isPlaying
        a.linked = jam.role != .off || JamSession.anyHosts || midi.networkEnabled || engine.clock.isSending ||
            !engine.mpe.chosen.isEmpty || flow.lock == .flow
        switch jam.role {
        case .joined: a.clockReady = jam.followPhase == .following
        case .hosting: a.clockReady = true
        case .off: a.clockReady = midi.followedSource == nil || engine.clockSourceConnected
        case .looking, .joining: a.clockReady = false
        }
        return a
    }

    private var localOutput: Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy {
            switch $0.portType {
            case .builtInSpeaker, .builtInReceiver, .headphones: true
            default: false
            }
        }
    }

    var body: some View {
        Group {
            if captured || phase != .active {
                Text("Resonance is hidden while this window is inactive or shared.")
            } else if running {
                ResonanceWave(options: choices, target: target == .none ? nil : target.rawValue,
                              player: $player, access: { running ? access : R.Access() }, finish: stop)
                    .safeAreaInset(edge: .bottom) {
                        Button { stop("Stopped. Choices cleared.") } label: {
                            Label("Stop", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity, minHeight: 52)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("resonance.stop")
                        .keyboardShortcut(.cancelAction)
                        .padding()
                        .background(.bar)
                    }
                    .accessibilityAction(.magicTap) { stop("Stopped. Choices cleared.") }
            } else {
                setup
            }
        }
        .navigationTitle("Echoel Resonance")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onChange(of: reduced, initial: true) {
            if reduced && !running && choices.picture == .wave { choices.picture = .still }
        }
        .onChange(of: phase) { if phase != .active { stop(nil) } }
        .onChange(of: captured) { if captured { stop(nil) } }
        .onChange(of: access.allows(choices)) { if running && !access.allows(choices) { stop("Session interrupted.") } }
        .onChange(of: jam.role) { if running { stop("Jam changed. Start again when ready.") } }
        .onChange(of: store.documentGeneration) { stop(nil) }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
            routeRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
            routeRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if running { stop("Audio interrupted.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            routeRevision &+= 1
            if running { stop("Audio output changed. Check the volume before starting again.") }
        }
        .onDisappear { stop(nil) }
    }

    private var setup: some View {
        List {
            if let message { Text(message).accessibilityAddTraits(.isHeader) }
            EchoelSection("Timing") {
                choice("Private solo", .solo)
                choice("World wave · UTC", .world)
                choice("Follow Studio or Jam", .transport)
                NoteText(modeHelp)
            }
            pictureChoices
            if choices.mode == .solo {
                EchoelSection("Where to place your attention") {
                    ForEach(Anchor.allCases, id: \.self) { item in
                        pick(item.rawValue, selected: target == item) { target = item }
                    }
                    NoteText("Simply notice. Skip any area that feels sensitive. No touch or pressure needed.")
                }
            }
            if choices.mode != .transport {
                EchoelSection("Optional cues") {
                    pick("Breathe naturally", selected: choices.pace == .free) { choices.pace = .free }
                    if choices.mode == .solo {
                        pick("3 seconds in, 4 out", selected: choices.pace == .short) { choices.pace = .short }
                    }
                    pick("4 seconds in, 6 out", selected: choices.pace == .long) { choices.pace = .long }
                    Toggle("Quiet local sound", isOn: $choices.sound).frame(minHeight: 52)
                    if choices.sound {
                        musicChoices
                        NoteText("Check the output and start at low volume. People nearby may hear the sound.")
                    }
                }
            }
            EchoelSection("Duration") {
                ForEach(R.Length.allCases, id: \.self) { length in
                    pick("\(length.rawValue) minutes", selected: choices.length == length) { choices.length = length }
                }
            }
            EchoelSection {
                Text("Use while stationary. Follow your own comfortable breathing. Never force or hold it. Stop if dizzy, breathless or uneasy.")
                NoteText("A listening exercise only. No health assessment or treatment. Seek care for symptoms.")
                NoteText("Resonance saves no history and sends no choices to EchoelAI, the song or other players. Stop clears all choices.")
                if let block = reason { Text(block) }
                Button { start() } label: {
                    Label("Start", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("resonance.start")
                .disabled(reason != nil)
            }
        }
        .echoelList()
    }

    private var pictureChoices: some View {
        EchoelSection("Picture") {
            pick("Still colour", selected: choices.picture == .still) { choices.picture = .still }
            pick("Text only", selected: choices.picture == .text) { choices.picture = .text }
            if reduced {
                NoteText("Your display settings keep this picture still.")
            } else {
                pick("Slow movement", selected: choices.picture == .wave) { choices.picture = .wave }
            }
            if choices.picture != .text {
                Text("Colour reference").accessibilityAddTraits(.isHeader)
                ForEach(R.Reference.allCases, id: \.self) { tone in
                    pick(tone.label, selected: choices.reference == tone) { choices.reference = tone }
                }
                NoteText("A fixed note from Stereo wave sets the colour. The wavelength is calculated. The screen mixes RGB. This choice changes only the picture.")
            }
            if !reduced && choices.picture == .wave && choices.mode == .solo {
                Toggle("Colour from live pulse", isOn: $choices.pulseColour).frame(minHeight: 52)
                NoteText("Uses an already active strap or camera on this screen only. Colour glides back to your reference when the signal drops. This control never starts a sensor.")
            }
        }
    }

    @ViewBuilder private var musicChoices: some View {
        pick("Stereo wave", selected: choices.accompaniment == nil) { choices.accompaniment = nil }
        ForEach(AcousticArc.allCases, id: \.self) { arc in
            pick(arc.rawValue, selected: choices.accompaniment?.arc == arc) {
                var music = choices.accompaniment ?? R.Accompaniment(arc: arc)
                music.arc = arc
                choices.accompaniment = music
            }
        }
        if let music = choices.accompaniment {
            NoteText("Acoustic Morph XY follows this wave. Your pulse never drives the sound. These choices stay here.")
            Text("Timbre movement").accessibilityAddTraits(.isHeader)
            ForEach(AcousticArc.Depth.allCases, id: \.self) { depth in
                pick(depth.rawValue, selected: music.depth == depth) {
                    choices.accompaniment?.depth = depth
                }
            }
            Stepper("A4 · \(music.tuning) Hz", value: Binding(
                get: { choices.accompaniment?.tuning ?? 440 },
                set: { choices.accompaniment?.tuning = $0 }
            ), in: 400...480)
            .frame(minHeight: 52)
            Button("Restore 440 Hz") { choices.accompaniment?.tuning = 440 }
                .frame(minHeight: 52)
        }
    }

    private var reason: String? {
        let a = access
        if a.capturing { return "Stop recording, input monitoring, screen capture and streaming first." }
        if choices.sound && !localOutput { return "Use the device speaker or wired headphones, or switch off the wave sound." }
        if a.sharing { return "Turn off body sharing, outgoing connections and the stage monitor first." }
        if choices.mode == .transport {
            if !a.playing || !a.clockReady { return "Start playback and wait for a steady Studio or Jam clock." }
        } else {
            if a.linked { return "Leave Jam and switch off Flow, network MIDI, outgoing MIDI clock and MPE destinations first." }
            if a.playing { return "Stop song playback first." }
        }
        return a.allows(choices) ? nil : "Use one active Studio window with no external display."
    }

    private var modeHelp: String {
        switch choices.mode {
        case .solo: "Local timer. No connection or sensor required."
        case .world: "Agree on a time, then start just before it. Each device joins the next ten-second UTC boundary. Accuracy depends on device clocks. No server, attendance or messages."
        case .transport: "Watch a 16-beat phrase on the current playhead. Keep breathing freely. Existing Jam and MIDI connections stay on. Stop ends only this view."
        }
    }

    private func choice(_ label: String, _ mode: R.Mode) -> some View {
        pick(label, selected: choices.mode == mode) {
            choices.select(mode)
            target = .none
            message = nil
        }
    }

    private func pick(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: selected ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func start() {
        guard reason == nil else { return }
        message = nil
        running = true
    }

    private func stop(_ notice: String?) {
        player?.stop()
        player = nil
        running = false
        choices = R.Options()
        target = .room
        message = notice
        if let notice { Theme.Accessibility.announce(Announcement(notice, priority: .normal)) }
    }
}
