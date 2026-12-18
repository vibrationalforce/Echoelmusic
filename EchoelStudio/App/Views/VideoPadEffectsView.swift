import EchoelCore
import EchoelKernels
import SwiftUI

/// The pair is linked by the IDs just created, never by component or slot number.
/// Leaving this page leaves ordinary inserts, including any automation, in the mixer.
struct VideoPadEffectsView: View {
    let track: TrackID
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(ParameterWriter.self) private var writer
    @State private var style = VideoPadEffects.dub
    @State private var rack: [VideoPadEffects.Stage] = []
    @State private var message = ""

    private var canInstall: Bool {
        !engine.isPlaying && !engine.streamReserved && streaming?.isOn != true
        && !recording.isRecording && !recording.isCommitting && !documents.packageIsBusy
    }

    private var description: String {
        switch style {
        case .dub: "Dotted eighth ping-pong through a dark room. Below 22.5 BPM it uses a dotted sixteenth."
        case .glass: "Ring modulation tuned to the song root, softened by a slow stereo chorus."
        case .mist: "Grains one octave up with a long, filtered reverb."
        case .relay: "A four-beat phaser sweep with a triplet echo."
        }
    }

    var body: some View {
        DisclosureGroup("Performance FX") {
            if let current = store.project.track(track), let sample = current.instrument.sample {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if !rack.isEmpty && rack.allSatisfy({ stage in
                        current.inserts.contains { $0.id == stage.id && $0.plugin == stage.effect.component }
                    }) {
                        liveControls(current)
                    } else {
                        installControls(current, sample: sample, generation: store.documentGeneration)
                    }
                    if !message.isEmpty {
                        Text(message).font(Theme.Font.caption)
                    }
                }
            }
        }
        .onChange(of: store.documentGeneration) { _, _ in reset() }
        .onChange(of: store.project.track(track)?.instrument.sample) { _, _ in reset() }
    }

    private func reset() {
        rack = []
        message = ""
    }

    @ViewBuilder private func installControls(_ current: Track, sample: MediaID, generation: Int) -> some View {
        Picker("Effect pair", selection: $style) {
            ForEach(VideoPadEffects.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        .frame(minHeight: Theme.Size.touch)
        Text(description).font(Theme.Font.body)
        Text("Adds two inserts after existing effects. Timing and tuning are set when you add them. Undo removes the pair.")
            .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
        if current.inserts.count + 2 > Insert.maximumPerTrack {
            Text("Free two insert slots in Mixer first.").font(Theme.Font.caption)
        } else if canInstall {
            Button("Add " + style.rawValue) {
                guard canInstall, generation == store.documentGeneration else { return }
                do {
                    let tick = engine.playheadTick(in: store.project)
                    rack = try style.append(to: track, sample: sample, at: tick, in: store) { values, effect in
                        StandardEffectSettings.state(values, for: effect)
                    }
                    message = ""
                } catch CommandError.invalidValue(_, let reason) { message = reason }
                catch let error as CommandError { message = error.sentence }
                catch { message = error.localizedDescription }
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityIdentifier("studio.videoSampler.addEffects")
        } else {
            Text("Stop playback, recording or streaming before adding effects.").font(Theme.Font.caption)
        }
    }

    @ViewBuilder private func liveControls(_ current: Track) -> some View {
        let active = rack.allSatisfy { stage in
            engine.plugins.isLoaded(.insert(stage.id)) &&
            current.inserts.contains { $0.id == stage.id && !$0.isBypassed }
        }
        Text(style.rawValue).font(Theme.Font.label)
        Text("Set both Mix controls. With automation write on, playback records the changes. The individual effects stay in Mixer when you leave.")
            .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], spacing: Theme.Space.s) {
            ForEach([0, 30, 60, 100], id: \.self) { amount in
                Button(amount == 0 ? "Dry" : "\(amount)%") { move(Double(amount) / 100) }
                    .buttonStyle(ToolButtonStyle())
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityLabel("Effect depth \(amount) percent")
            }
        }
        .disabled(!active || documents.isExporting || recording.isCommitting)
        if !active { Text("Both effects must be loaded and active.").font(Theme.Font.caption) }
        BodyMappingMenu(target: ParameterAddress(.track(track), SynthParameter.samplerAttack.key),
                        prompt: "Map body to the sampler attack")
        ForEach(rack) { stage in
            DisclosureGroup(stage.effect.title) {
                StandardEffectPanel(owner: .track(track), insert: stage.id, effect: stage.effect)
            }
        }
    }

    /// The normal parameter writer handles both automation and unit edits. Coalesce
    /// captures of only these two units so an unrelated live edit never joins the gesture.
    private func move(_ depth: Double) {
        guard let first = rack.first, let current = store.project.track(track),
              !documents.isExporting, !recording.isCommitting else { return }
        var moves: [(ParameterAddress, Double)] = []
        for stage in rack {
            guard current.inserts.contains(where: {
                $0.id == stage.id && $0.plugin == stage.effect.component && !$0.isBypassed
            }), let row = EffectKernel.parameters(for: stage.effect).first(where: { $0.identifier == "mix" }),
                  row.range == 0...1 else { return }
            let key = PluginParameter(.insert(stage.id), address: UInt64(row.address))
            let target = ParameterAddress(.track(track), .plugin(key))
            guard engine.plugins.position(of: target) != nil else { return }
            moves.append((target, Double(stage.mix(at: depth))))
        }
        writer.endGesture()
        defer { writer.endGesture() }
        message = ""
        for stage in rack {
            guard engine.plugins.store(into: store, only: .insert(stage.id)) else {
                message = "Could not capture the current effects."
                return
            }
        }
        store.withGesture(key: "video.mix." + first.id.description) {
            for (target, value) in moves { writer.set(target, to: value, coalescingKey: nil) }
            for stage in rack {
                if !engine.plugins.store(into: store, only: .insert(stage.id), title: "Video Effect Depth") {
                    message = "Check the effect settings in Mixer before saving."
                }
            }
        }
    }
}
