import EchoelCore
import SwiftUI

/// The same controls on Instrument and on a track's Sound page. All song edits go through
/// the normal store or automation writer. The port and sensor switches stay on this device.
struct ZetaControls: View {
    @Environment(ProjectStore.self) private var store
    let track: Track

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            ZetaField(track: track.id, base: Float(track.instrument.value(.character)))
            ZetaMorph(track: track)
            DisclosureGroup {
                ZetaInputPicker(track: track)
            } label: {
                Label("Seaboard · per-note input", systemImage: "pianokeys")
                    .frame(minHeight: Theme.Size.touch)
            }
            DisclosureGroup {
                ZetaBodyControls(track: track.id)
            } label: {
                Label("Body modulation", systemImage: "waveform.path.ecg")
                    .frame(minHeight: Theme.Size.touch)
            }
            DisclosureGroup {
                NoteText("The partials spread across stereo. Place the whole track as one 3D object.")
                InstrumentSpace(track: track, source: .zeta)
            } label: {
                Label("Stereo and 3D position", systemImage: "headphones")
                    .frame(minHeight: Theme.Size.touch)
            }
        }
        .id(store.documentGeneration)
        .accessibilityIdentifier("studio.instrument.zeta")
    }
}

private struct ZetaMorph: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ParameterWriter.self) private var writer
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var passed: Double?
    @State private var dragging = false
    let track: Track

    private var address: ParameterAddress { ParameterAddress(.track(track.id), SynthParameter.character.key) }

    var body: some View {
        VStack(spacing: Theme.Space.xs) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            layout {
                Button("Harmonic") { select(0) }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button("Hear A2", systemImage: "play.fill") {
                    engine.audition(track: track.id, pitch: 45, velocity: 94)
                }
                .accessibilityHint("Plays a short note using this track and the song tuning.")
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Button("Zeta") { select(1) }
            }
            .font(Theme.Font.label)
            .buttonStyle(ToolButtonStyle())
            Slider(value: Binding(get: { passed ?? track.instrument.value(.character) }, set: { value in
                passed = writer.set(address, normalized: value, gesture: dragging)
            }), in: 0...1, onEditingChanged: { active in
                if active { dragging = true } else { finish() }
            })
            .frame(minHeight: Theme.Size.touch)
            .accessibilityLabel("Harmonic to Zeta")
            .accessibilityValue(ParameterFormat.spoken(passed ?? track.instrument.value(.character), unit: .amount))
            .accessibilityIdentifier("studio.zeta.morph")
            if writer.isWriting && engine.isPlaying {
                // Both readouts follow the same write pass while the stored value stays put.
                let current = passed ?? track.instrument.value(.character)
                LabeledContent("Character", value: ParameterFormat.text(current, unit: .amount))
                    .accessibilityValue(ParameterFormat.spoken(current, unit: .amount))
            } else {
                ParameterField(address: address)
            }
        }
        .onDisappear { finish() }
        .onChange(of: writer.isWriting && engine.isPlaying) { _, writing in
            if !writing { passed = nil }
        }
    }

    private func select(_ value: Double) {
        finish()
        passed = writer.set(address, normalized: value, gesture: false)
        writer.endGesture()
    }

    private func finish() {
        guard dragging else { return }
        dragging = false
        writer.endGesture()
    }
}

private struct ZetaBodyControls: View {
    @Environment(ProjectStore.self) private var store
    @State private var issue: String?
    let track: TrackID

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            VoiceSceneBody()
            ForEach(ZetaBodyMapping.allCases, id: \.self) { mapping in
                action(mapping)
            }
            if let issue { NoteText(issue) }
            NoteText("Without a reading, the song value plays. These mappings leave tempo alone. Edit depth and polarity in Modulation.")
        }
    }

    @ViewBuilder private func action(_ mapping: ZetaBodyMapping) -> some View {
        let generation = store.documentGeneration
        let status = mapping.availability(in: store.project, track: track)
        if let selection = mapping.removable(in: store, track: track) {
            Button("Remove " + mapping.title) {
                do { try selection.remove(from: store); issue = nil }
                catch { issue = error.localizedDescription }
            }
            .buttonStyle(ToolButtonStyle(isActive: true))
        } else if status == .available {
            Button("Add " + mapping.title) {
                do { try mapping.add(in: store, track: track, generation: generation); issue = nil }
                catch { issue = error.localizedDescription }
            }
            .buttonStyle(ToolButtonStyle())
        } else {
            NoteText(mapping.title + " · " + description(status))
        }
    }

    private func description(_ status: ZetaBodyMapping.Availability) -> String {
        switch status {
        case .mapped: "Mapped"
        case .muted: "Muted"
        case .preserved: "Kept from another version"
        case .full: "Mapping limit reached"
        case .unavailable, .available: "Unavailable"
        }
    }
}

private struct ZetaInputPicker: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(MIDIInput.self) private var midi
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    let track: Track

    private var busy: Bool { recording.isRecording || recording.isCommitting || documents.packageIsBusy }
    private var live: Bool { engine.liveTrackID(in: store.project) == track.id }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if !live {
                Button("Play on " + track.name) {
                    Task { await recording.chooseLiveInstrument(track.id) }
                }
                .buttonStyle(ToolButtonStyle())
                .disabled(busy)
            }
            if track.playingArpeggio != nil {
                NoteText("Turn off the arpeggiator to address individual voices.")
            } else if midi.midi2Enabled {
                NoteText("For a MIDI 1.0 lower zone, switch off MIDI 2.0 In under Connections.")
            } else if live {
                sourcePicker
            }
            NoteText("Lower zone · master 1, members 2–16. Glide ±48 semitones. Press for level, slide for Character and cutoff. Lift quickly for a shorter release. The selected port follows the live Zeta track until disconnected.")
            Toggle("Keep original MIDI performance", isOn: Binding(
                get: { recording.keepsMPEPerformance }, set: { recording.keepsMPEPerformance = $0 }
            ))
            .disabled(busy)
            NoteText("The piano roll keeps notes and velocities. Keep the original performance for the hardware gestures.")
        }
    }

    @ViewBuilder private var sourcePicker: some View {
        let inputs = midi.mpeInputs.filter { midi.canMonitor($0) }
        if inputs.isEmpty {
            NoteText("Connect the Seaboard and select its MIDI input here.")
        } else {
            Menu {
                Button("Off") { midi.selectZetaInput(nil) }
                ForEach(inputs) { input in
                    Button(input.name) { midi.selectZetaInput(input) }
                }
            } label: {
                Label(midi.zetaInput?.name ?? "Choose input · Off", systemImage: "pianokeys")
                    .frame(minHeight: Theme.Size.touch)
            }
            .disabled(busy)
            .accessibilityLabel("Per-note input")
            .accessibilityValue(midi.zetaInput?.name ?? "Off")
            .accessibilityIdentifier("studio.zeta.input")
        }
    }
}
