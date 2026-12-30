import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI

/// The monitor and audio snapshot share the same order. Only the local monitor
/// sees the optional body contribution. A new selection creates a new bus.
@MainActor
final class VideoPadLayerMix {
    let tracks: [TrackID]
    let bus: VideoPadMixBus
    let opened = ContinuousClock.now
    let generation: Int
    // Only the local control surface reads this gesture, after optional pan.
    var localPose = VideoPadBlend.corner(0)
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var display = DisplayFlickerPreference()
    @State private var wireframe = false
    @State private var selected: [TrackID] = []
    @State private var expanded = false
    @State private var message = ""
    @State private var work: Task<Void, Never>?
    @State private var pass = VideoPadMixPass()
    /// The blend is over and the faders play again; the owner stays for the pass that waits.
    @Binding var blendEnded: Bool
    @State private var followNote = false
    @State private var followBody = false
    @State private var x = 0.0
    @State private var y = 0.0
    @State private var z = 0.0
    @State private var lastBreak: UInt64 = 0

    init(track: TrackID, mix: Binding<VideoPadLayerMix?>, blendEnded: Binding<Bool>, resumeHeld: Bool, busy: Bool) {
        self.track = track
        self._mix = mix
        self._blendEnded = blendEnded
        self.resumeHeld = resumeHeld
        self.busy = busy
    }

    private var available: Bool {
        phase != .background && !engine.streamReserved && streaming?.isOn != true && engine.isRunning
    }

    private var wireAllowed: Bool {
        !reduced && !display.holdsPicture() && !display.lowFlicker && !ExternalFieldStage.shared.isShowing
    }

    private var candidates: [Track] {
        store.project.tracks.filter { $0.id != track && VideoPadMixSource($0, in: store.project) != nil }
    }

    var body: some View {
        DisclosureGroup(mix == nil ? "Echoel Layer" : blendEnded ? "Echoel Layer · Take waiting" : "Echoel Layer · Live",
                        isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let mix, blendEnded {
                    passControls(mix)
                } else if let mix {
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
        .onChange(of: available) { _, flag in if !flag { endBlend() } }
        .onChange(of: engine.isPlaying) { _, running in
            if !running, pass.isRecording { finish() }
            if running { work?.cancel() }
        }
        .onChange(of: store.documentGeneration) { _, _ in
            let lost = pass.clear()
            close()
            if lost { report("Another song opened, so the layer take was not kept.") }
        }
        .task(id: mix.map { ObjectIdentifier($0) }) {
            guard let mix, !blendEnded else { return }
            while !Task.isCancelled {
                guard self.mix === mix else { return }
                guard available, engine.ownsPadMix(mix.bus), mix.generation == store.documentGeneration,
                      lastBreak == engine.outputBreaks else { endBlend(); return }
                update(mix)
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var setup: some View {
        NavigationLink("Break Beat and World Rhythms") { WorldRhythmView(source: track) }
            .frame(minHeight: Theme.Size.touch)
            .disabled(!available || busy || engine.isPlaying || recording.isRecording || recording.isCommitting)
            .accessibilityIdentifier("studio.videoSampler.mix.rhythms")
            .accessibilityHint("Choose Break Beat, preview it and add a percussion sampler. Return here to blend it.")
        if candidates.isEmpty {
            Text("Add a percussion sampler above or make another Video Sampler. Record a clip on each instrument.")
        } else {
            Text("Choose up to seven more samplers in playing order. Percussion changes the sound while the first playing video continues at a percussion corner. For layer recording, keep level mappings off. You can still map pan.")
                .font(Theme.Font.caption)
            ForEach(candidates) { item in
                let label = WorldKit.isExpressive(track: item, in: store.project) ? "Percussion · " : "Video · "
                Toggle(label + item.name, isOn: Binding(get: { selected.contains(item.id) }, set: { on in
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
                followBody = false; followNote = false; wireframe = false
                lastBreak = engine.outputBreaks
                pass = VideoPadMixPass()
                blendEnded = false
                message = ""
                mix = opened
            }
            .disabled(!available || selected.isEmpty || busy || recording.isRecording || recording.isCommitting)
            .accessibilityIdentifier("studio.videoSampler.mix.start")
        }
    }

    @ViewBuilder private func live(_ layer: VideoPadLayerMix) -> some View {
        Text("Play Arrange or launch clips separately. Start on the first layer. Choose Center blend to hear all layers or tap a name to isolate it. Pads and MIDI play the selected instrument.")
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
                        .disabled(pass.phase != .none || busy || work != nil)
                    }
                }
                if layer.bus.sources[index].movie == nil {
                    DisclosureGroup("Percussion · " + source.name) {
                        VideoPadControls(track: source, rhythm: true)
                    }
                    .disabled(pass.isWaiting || busy || work != nil)
                }
            }
        }
        wireControls(layer)
        axis("X · Pair", $x)
        if layer.tracks.count > 2 { axis("Y · Row", $y) }
        if layer.tracks.count > 4 { axis("Z · Bank", $z) }
        Button("Center blend") { x = 0.5; y = 0.5; z = 0.5 }
        Toggle("Follow played notes", isOn: $followNote)
        Text("While held, bend moves X, slide moves Y and pressure moves Z. On a pair, pressure also moves X.")
            .font(Theme.Font.caption)
        Toggle("Use mapped body pan locally", isOn: $followBody)
            .disabled(pass.phase != .none)
        Text("Map pan under Space and body on the live instrument. It offsets X on this device only. Body control is off during a mix take. Starting a stream ends this blend.")
            .font(Theme.Font.caption)
        passControls(layer)
        Button("End Mix and Restore Faders") { close() }
            .disabled(pass.phase != .none || work != nil)
    }

    @ViewBuilder private func passControls(_ layer: VideoPadLayerMix) -> some View {
        if pass.isRecording {
            Button("End Layer Take") { finish() }
        } else if pass.isWaiting {
            if work != nil {
                ProgressView("Preparing layer take…")
                Button("Cancel") { work?.cancel() }
            } else {
                Button("Keep Mix and Cut Film") { keep(layer, film: true) }
                    .disabled(!canKeep)
                    .accessibilityIdentifier("studio.videoSampler.mix.film")
                Button("Keep Mix Only") { keep(layer, film: false) }.disabled(!canKeep)
                Button("Discard Layer Take") { discard(layer) }
                Text("Stop playback to keep, before you leave this page. The mix writes volume lanes. The film cuts to the strongest visible layer. One undo restores both.")
                    .font(Theme.Font.caption)
            }
        } else {
            Button("Record Layer Moves") { begin(layer) }
                .disabled(!engine.isPlaying || busy || recording.isRecording || recording.isCommitting)
            Text("Start Arrange playback first. The pass ends at Stop or the first loop. Capture uses the song clock and preserves existing fader lanes.")
                .font(Theme.Font.caption)
        }
    }

    private var canKeep: Bool {
        available && !engine.isPlaying && !busy && !recording.isRecording && !recording.isCommitting
    }

    @ViewBuilder private func wireControls(_ layer: VideoPadLayerMix) -> some View {
        Toggle("Local 3D wireframe", isOn: $wireframe)
            .frame(minHeight: Theme.Size.touch)
            .disabled(!wireAllowed && !wireframe)
            .accessibilityIdentifier("studio.videoSampler.mix.wireframe")
            .accessibilityHint("Show the blend after touch, played notes and any mapped body pan. Only on this screen.")
        if !wireAllowed {
            Text("Wireframe pauses with Still, Low Flicker, Reduce Motion or an active stage display.")
                .font(Theme.Font.caption)
        } else if wireframe {
            Text("The dot follows your finger. The braid follows the resulting mix. To move it with breath, map breath to pan and switch on local body pan.")
                .font(Theme.Font.caption)
        }
        if layer.tracks.count > 2 || wireframe { surface(layer) }
    }

    /// The sliders below provide full single-axis and VoiceOver alternatives.
    private func surface(_ layer: VideoPadLayerMix) -> some View {
        let pair = layer.tracks.count == 2
        return GeometryReader { proxy in
            let w = max(1, proxy.size.width - 30), h = max(1, proxy.size.height - 30)
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised)
                Rectangle().fill(Theme.Color.borderStrong).frame(width: 1)
                Rectangle().fill(Theme.Color.borderStrong).frame(height: 1)
                if wireframe && wireAllowed {
                    VideoPadLayerWireframe(layer: layer)
                        .id(ObjectIdentifier(layer))
                        .allowsHitTesting(false)
                }
                Circle().fill(Theme.Color.accent).frame(width: 28, height: 28)
                    .position(x: 15 + w * CGFloat(x), y: 15 + h * CGFloat(pair ? 0.5 : y))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let pose = VideoPadBlend(x: Double((event.location.x - 15) / w), y: Double((event.location.y - 15) / h))
                x = pose.x
                if !pair { y = pose.y }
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
        let played = engine.liveTrackID(in: store.project).flatMap { layer.tracks.contains($0) ? $0 : nil }
        if followNote, played != nil,
           let note = engine.live.videoPadSignal(), note.began >= layer.opened, note.held {
            pose = VideoPadBlend(x: x + note.bend + (layer.tracks.count == 2 ? note.pressure : 0),
                                 y: y + note.slide - 0.5, z: z + note.pressure)
        }
        layer.publicWeights = pose.weights(count: layer.tracks.count)
        if pass.isRecording {
            guard engine.isPlaying, !recording.isRecording, !recording.isCommitting,
                  usesArrangement(layer), !busy,
                  layer.take?.add(pose, at: engine.playheadTick(in: store.project)) == true else { finish(); return }
        }
        if followBody && pass.phase == .none && !engine.streamReserved,
           let pan = VideoPadControls.picturePan(track: played ?? track, project: store.project, engine: engine) {
            pose = VideoPadBlend(x: pose.x + pan, y: pose.y, z: pose.z)
        }
        layer.localPose = pose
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
            pass.record()
            message = ""
            update(layer)
        } catch { report(error.localizedDescription) }
    }

    private func finish() {
        guard !pass.end(canKeep: mix?.take?.canKeep == true) else { return }
        mix?.take = nil
        report("Play forward for a little longer.")
    }

    private func discard(_ layer: VideoPadLayerMix) {
        layer.take = nil
        pass.clear()
        message = ""
        if blendEnded { close() }
    }

    /// The app left the screen, a stream began or the output changed: the faders play again. What
    /// was performed needs neither the screen nor the output, so a pass still waits for Keep.
    private func endBlend() {
        guard let mix, !blendEnded else { return }
        engine.endPadMix(mix.bus)
        let kept = pass.end(canKeep: mix.take?.canKeep == true)
        guard pass.isWaiting else {
            close()
            report(kept ? "The layer mix ended because the app or its audio changed. The faders play again."
                   : "The layer mix ended because the app or its audio changed. The layer take was too short to keep.")
            return
        }
        blendEnded = true
        report("The layer mix ended because the app or its audio changed. The layer take waits for Keep.")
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
                      store.project == song else { throw FilmDirectorError.changed }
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
        pass = VideoPadMixPass()
        blendEnded = false
        message = ""
    }

    private func report(_ value: String) {
        message = value
        Theme.Accessibility.announce(Announcement(value, priority: .normal))
    }
}

/// Display-only smoothing. The bus and the recorded lane still receive the original
/// gesture. This leaf reads the local pose, never a sensor or the external feed.
@MainActor
private struct VideoPadLayerWireframe: View {
    let layer: VideoPadLayerMix
    @State private var easing = Easing()

    @MainActor private final class Easing {
        private var previous: Date?
        private var pose = VideoPadBlend.corner(0)

        func read(_ target: VideoPadBlend, at date: Date) -> VideoPadBlend {
            defer { previous = date }
            guard let previous else { pose = target; return pose }
            // Bound motion after a missed display frame. No idle spin or brightness pulses.
            let dt = min(1.0 / 24, max(0, date.timeIntervalSince(previous)))
            func next(_ a: Double, _ b: Double) -> Double {
                let step = (b - a) * (1 - exp(-10 * dt))
                return a + min(2.2 * dt, max(-2.2 * dt, step))
            }
            pose = VideoPadBlend(x: next(pose.x, target.x), y: next(pose.y, target.y), z: next(pose.z, target.z))
            return pose
        }
    }

    var body: some View {
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 30)) { date in
            let pose = easing.read(layer.localPose, at: date)
            Canvas { canvas, size in
                Self.draw(pose, in: &canvas, size: size)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    /// Three ribbons threaded around a torus, projected in perspective. X turns
    /// the winding, Y tilts its axis and Z opens the strands toward the player.
    private static func draw(_ pose: VideoPadBlend, in canvas: inout GraphicsContext, size: CGSize) {
        let width = Double(size.width), height = Double(size.height)
        let radius = min(width * 0.31, height * 0.35)
        guard radius > 0 else { return }
        let cx = width / 2 + (pose.x - 0.5) * max(0, width - 3 * radius)
        let cy = height / 2 + (pose.y - 0.5) * 0.12 * height
        let tilt = 0.38 + 0.76 * pose.y
        let cosine = cos(tilt), sine = sin(tilt)
        let spread = 0.20 + 0.13 * pose.z
        let yaw = 1.9 * (pose.x - 0.5)
        for strand in 0..<3 {
            let ink = Theme.Color.track(5 + strand * 2)
            let phase = Double(strand) * 2 * Double.pi / 3
            for line in -2...2 {
                var curve = Path()
                for step in 0...96 {
                    let t = Double(step) * Double.pi / 48
                    let twist = 3 * t + phase + Double(line) * 0.13 + yaw * 0.5
                    let ring = 0.76 + spread * cos(twist)
                    let x = ring * cos(2 * t + yaw)
                    let y = ring * sin(2 * t + yaw)
                    let z = spread * sin(twist)
                    let depth = y * sine + z * cosine
                    let scale = radius / (1 - 0.15 * depth)
                    let point = CGPoint(x: cx + x * scale, y: cy + (y * cosine - z * sine) * scale)
                    if step == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                let edge = abs(line) == 2
                canvas.stroke(curve, with: .color(ink.opacity(edge ? 0.64 : 0.32)), lineWidth: edge ? 1 : 0.65)
            }
        }
    }
}
