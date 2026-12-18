import EchoelCore
import EchoelEngine
import SwiftUI

/// The monitor and audio snapshot share the same order. Only the local monitor
/// sees the optional body contribution. A new selection creates a new bus.
@MainActor
final class VideoPadLayerMix {
    let tracks: [TrackID]
    let bus: VideoPadMixBus
    let opened = ContinuousClock.now
    let generation: Int
    var weights: [Double]
    var publicWeights: [Double]
    var take: VideoPadMixTake?

    init?(tracks: [TrackID], store: ProjectStore) {
        let start = VideoPadBlend.corner(0)
        guard let bus = VideoPadMixBus(tracks: tracks, project: store.project, pose: start) else { return nil }
        self.tracks = tracks
        self.bus = bus
        generation = store.documentGeneration
        weights = start.weights(count: tracks.count)
        publicWeights = weights
    }
}

struct VideoPadLayerView: View {
    let track: TrackID
    @Binding var mix: VideoPadLayerMix?
    let resumeHeld: Bool
    let busy: Bool
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase
    @State private var selected: [TrackID] = []
    @State private var expanded = false
    @State private var message = ""
    @State private var work: Task<Void, Never>?
    @State private var capturing = false
    @State private var pending = false
    @State private var followNote = false
    @State private var followBody = false
    @State private var x = 0.0
    @State private var y = 0.0
    @State private var z = 0.0
    @State private var lastBreak: UInt64 = 0

    private var available: Bool {
        phase == .active && !engine.streamReserved && streaming?.isOn != true && engine.isRunning
    }

    private var candidates: [Track] {
        store.project.tracks.filter { $0.id != track && VideoPadPlan.source(for: $0, in: store.project) != nil }
    }

    var body: some View {
        DisclosureGroup(mix == nil ? "Layer mix" : "Layer mix · Live", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let mix {
                    live(mix)
                } else {
                    setup
                }
                if !message.isEmpty {
                    Text(message).font(Theme.Font.caption).accessibilityIdentifier("studio.videoSampler.mix.status")
                }
            }
            .padding(.vertical, Theme.Space.s)
            .buttonStyle(ToolButtonStyle())
        }
        .onChange(of: available) { _, flag in if !flag { close() } }
        .onChange(of: engine.isPlaying) { _, running in
            if !running, capturing { finish() }
            if running { work?.cancel() }
        }
        .onChange(of: store.documentGeneration) { _, _ in close() }
        .task(id: mix.map { ObjectIdentifier($0) }) {
            guard let mix else { return }
            while !Task.isCancelled {
                guard self.mix === mix else { return }
                guard available, engine.ownsPadMix(mix.bus), mix.generation == store.documentGeneration,
                      lastBreak == engine.outputBreaks else { close(); return }
                update(mix)
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var setup: some View {
        if candidates.isEmpty {
            Text("Make a second Video Sampler in Film Director. Record a clip on each instrument to blend pictures and sound.")
        } else {
            Text("Start with this instrument. Choose up to seven more in the order you want to play them. Other tracks keep their mix.")
                .font(Theme.Font.caption)
            ForEach(candidates) { item in
                Toggle(item.name, isOn: Binding(get: { selected.contains(item.id) }, set: { on in
                    selected.removeAll { $0 == item.id }
                    if on && selected.count < VideoPadBlend.limit - 1 { selected.append(item.id) }
                }))
                .disabled(!selected.contains(item.id) && selected.count >= VideoPadBlend.limit - 1)
            }
            Button("Start Layer Mix") {
                let ids = [track] + selected.filter { id in candidates.contains { $0.id == id } }
                guard available, !busy, let opened = VideoPadLayerMix(tracks: ids, store: store),
                      engine.usePadMix(opened.bus) else {
                    selected = []
                    report("Check the selected tracks and close any other active layer mix.")
                    return
                }
                x = 0; y = 0; z = 0
                followBody = false; followNote = false
                lastBreak = engine.outputBreaks
                message = ""
                mix = opened
            }
            .disabled(!available || selected.isEmpty || busy || recording.isRecording || recording.isCommitting)
            .accessibilityIdentifier("studio.videoSampler.mix.start")
        }
    }

    @ViewBuilder private func live(_ layer: VideoPadLayerMix) -> some View {
        Text("Play Arrange or launch clips separately. Pads and MIDI play the selected instrument. Touch a name to isolate its layer.")
            .font(Theme.Font.caption)
        ForEach(layer.tracks, id: \.self) { id in
            if let source = store.project.track(id), let index = layer.tracks.firstIndex(of: id) {
                HStack {
                    Button("\(index + 1) · " + source.name) {
                        let corner = VideoPadBlend.corner(index)
                        x = corner.x; y = corner.y; z = corner.z
                    }
                    .accessibilityHint("Move the layer mix to this corner.")
                    if !source.clips.isEmpty {
                        Menu("Clips") {
                            ForEach(source.clips) { clip in
                                Button(clip.name) { engine.launch(clip.id, on: id) }
                            }
                            Button("Stop clip") { engine.stopClip(on: id) }
                            Button("Return to Arrange") { engine.returnPadTrackToArrangement(id) }
                        }
                        .frame(minHeight: Theme.Size.touch)
                        .accessibilityLabel("Clips on " + source.name)
                        .disabled(capturing || pending || busy || work != nil)
                    }
                }
            }
        }
        if layer.tracks.count > 2 {
            surface
        }
        axis("X · Pair", $x)
        if layer.tracks.count > 2 { axis("Y · Row", $y) }
        if layer.tracks.count > 4 { axis("Z · Bank", $z) }
        Button("Center blend") { x = 0.5; y = 0.5; z = 0.5 }
        Toggle("Follow played notes", isOn: $followNote)
        Text("While held, bend moves X, slide moves Y and pressure moves Z. On a pair, pressure also moves X.")
            .font(Theme.Font.caption)
        Toggle("Use mapped body pan locally", isOn: $followBody)
            .disabled(capturing || pending)
        Text("Map a source under Space and body. It offsets X on this device only. Body control is off during a mix take. Starting a stream ends this blend.")
            .font(Theme.Font.caption)
        if capturing {
            Button("End Layer Take") { finish() }
        } else if pending {
            if work != nil {
                ProgressView("Preparing layer take…")
                Button("Cancel") { work?.cancel() }
            } else {
                Button("Keep Mix and Cut Film") { keep(layer, film: true) }
                    .disabled(!canKeep)
                    .accessibilityIdentifier("studio.videoSampler.mix.film")
                Button("Keep Mix Only") { keep(layer, film: false) }.disabled(!canKeep)
                Button("Discard Layer Take") { layer.take = nil; pending = false; message = "" }
                Text("Stop playback to keep. The mix writes volume lanes. The film cuts to the strongest visible layer. One undo restores both.")
                    .font(Theme.Font.caption)
            }
        } else {
            Button("Record Layer Moves") { begin(layer) }
                .disabled(!engine.isPlaying || busy || recording.isRecording || recording.isCommitting)
            Text("Start Arrange playback first. The pass ends at Stop or the first loop. Capture uses the song clock and preserves existing fader lanes.")
                .font(Theme.Font.caption)
        }
        Button("End Mix and Restore Faders") { close() }
            .disabled(capturing || pending || work != nil)
    }

    private var canKeep: Bool {
        available && !engine.isPlaying && !busy && !recording.isRecording && !recording.isCommitting
    }

    /// The sliders below provide full single-axis and VoiceOver alternatives.
    private var surface: some View {
        GeometryReader { proxy in
            let w = max(1, proxy.size.width - 30), h = max(1, proxy.size.height - 30)
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised)
                Rectangle().fill(Theme.Color.borderStrong).frame(width: 1)
                Rectangle().fill(Theme.Color.borderStrong).frame(height: 1)
                Circle().fill(Theme.Color.accent).frame(width: 28, height: 28)
                    .position(x: 15 + w * CGFloat(x), y: 15 + h * CGFloat(y))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let pose = VideoPadBlend(x: Double((event.location.x - 15) / w), y: Double((event.location.y - 15) / h))
                x = pose.x; y = pose.y
            })
        }
        .frame(height: 144)
        .accessibilityHidden(true)
    }

    private func axis(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title) { Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))) }
            Slider(value: value, in: 0...1).accessibilityLabel(title).frame(minHeight: Theme.Size.touch)
        }
    }

    private func update(_ layer: VideoPadLayerMix) {
        var pose = VideoPadBlend(x: x, y: y, z: z)
        if followNote, engine.liveTrackID(in: store.project) == track,
           let note = engine.live.videoPadSignal(), note.began >= layer.opened, note.held {
            pose = VideoPadBlend(x: x + note.bend + (layer.tracks.count == 2 ? note.pressure : 0),
                                 y: y + note.slide - 0.5, z: z + note.pressure)
        }
        layer.publicWeights = pose.weights(count: layer.tracks.count)
        if capturing {
            guard engine.isPlaying, !recording.isRecording, !recording.isCommitting,
                  usesArrangement(layer), !busy,
                  layer.take?.add(pose, at: engine.playheadTick(in: store.project)) == true else { finish(); return }
        }
        if followBody && !capturing && !pending && !engine.streamReserved,
           let pan = VideoPadControls.picturePan(track: track, project: store.project, engine: engine) {
            pose = VideoPadBlend(x: pose.x + pan, y: pose.y, z: pose.z)
        }
        layer.weights = pose.weights(count: layer.tracks.count)
        layer.bus.move(pose)
    }

    private func usesArrangement(_ layer: VideoPadLayerMix) -> Bool {
        !layer.tracks.contains { engine.session.detached.contains($0) || engine.session.queued[$0] != nil }
    }

    private func begin(_ layer: VideoPadLayerMix) {
        guard usesArrangement(layer) else { report("Return the selected clips to Arrange first."); return }
        do {
            layer.take = try VideoPadMixTake(tracks: layer.tracks, in: store.project)
            followBody = false
            capturing = true
            message = ""
            update(layer)
        } catch { report(error.localizedDescription) }
    }

    private func finish() {
        capturing = false
        pending = mix?.take?.canKeep == true
        if !pending { mix?.take = nil; report("Play forward for a little longer.") }
    }

    private func keep(_ layer: VideoPadLayerMix, film: Bool) {
        guard canKeep, work == nil, let take = layer.take else { return }
        let song = store.project, resume = resumeHeld
        work = Task { @MainActor in
            defer { work = nil }
            let worker = Task.detached(priority: .userInitiated) {
                try take.commands(in: song, film: film, resumeHeldPads: resume)
            }
            do {
                let commands = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard mix === layer, layer.generation == store.documentGeneration, canKeep,
                      engine.ownsPadMix(layer.bus), store.project == song else { throw FilmDirectorError.changed }
                try store.perform(commands, title: film ? "Layer Mix and Film" : "Layer Mix")
                close()
                report(film ? "Added volume lanes and Layer Film to Arrange." : "Added volume lanes to Arrange.")
            } catch is CancellationError {
                return
            } catch { report(error.localizedDescription) }
        }
    }

    private func close() {
        work?.cancel()
        if let mix { engine.endPadMix(mix.bus) }
        mix = nil
        pending = false
        capturing = false
        message = ""
    }

    private func report(_ value: String) {
        message = value
        Theme.Accessibility.announce(Announcement(value, priority: .normal))
    }
}
