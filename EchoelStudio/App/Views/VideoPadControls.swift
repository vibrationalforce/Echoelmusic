import EchoelCore
import EchoelEngine
import SwiftUI

/// The pads are a live instrument surface. MIDI, hands and Record share the same router.
/// Neither opening this view nor selecting a movie arms a take, opens a sensor or sends MIDI.
@MainActor
struct VideoPadControls: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(JamSession.self) private var jam: JamSession?
    @Environment(\.dynamicTypeSize) private var typeSize
    let track: Track

    var rhythm = false

    @State private var pressure = false
    @State private var panic = 0

    private var live: Bool {
        engine.liveTrackID(in: store.project) == track.id
    }

    private var canChoose: Bool {
        !recording.isRecording && !recording.isCommitting && !documents.packageIsBusy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if !live {
                Button("Play on " + track.name) {
                    Task { await recording.chooseLiveInstrument(track.id) }
                }
                .buttonStyle(ToolButtonStyle(isActive: true))
                .disabled(!canChoose)
                .accessibilityHint("Select this track for the screen pads and MIDI keyboard.")
            } else if let slices = track.instrument.slices, !slices.isEmpty {
                if track.mixer.isMuted || (!track.mixer.isSoloed && store.project.tracks.contains(where: { $0.mixer.isSoloed })) {
                    Text("Check mute and solo in Mixer to hear this track.").font(Theme.Font.caption)
                }
                padGrid(slices)
                transport
                if let armed = recording.armedTrack, armed != track.id {
                    Button((rhythm ? "Arm percussion instead of " : "Arm video pads instead of ") + (store.project.track(armed)?.name ?? "current track")) {
                        Task {
                            guard canChoose, live, recording.armedTrack == armed else { return }
                            await recording.toggleArm(track.id)
                        }
                    }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(!canChoose)
                }
            }
            DisclosureGroup("Touch and MPE") {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Toggle("Play the full slice after release", isOn: Binding(
                        get: { track.instrument.value(.samplerMode) >= 0.5 },
                        set: { on in
                            guard canChoose, store.project.track(track.id)?.instrument.sample == track.instrument.sample else { return }
                            _ = documents.attempt(.setInstrumentParameter(track.id, key: SynthParameter.samplerMode.key.rawValue,
                                                                          value: on ? 1 : 0))
                        }
                    ))
                    .disabled(!canChoose)
                    Toggle("Slide up on a pad for pressure", isOn: $pressure)
                    Toggle("Keep original MIDI performance", isOn: Binding(
                        get: { recording.keepsMPEPerformance }, set: { recording.keepsMPEPerformance = $0 }
                    ))
                    .disabled(recording.isRecording)
                    Text("Use MIDI notes from 36. MPE member channels 2–16 control pitch, pressure and slide. Record writes pad notes. Keep the hardware performance for its original gestures. Touch pressure is live only.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            }
            DisclosureGroup("Space and body") {
                InstrumentSpace(track: track, source: rhythm ? .rhythm : .video)
                    .id(track.id)
            }
        }
        .buttonStyle(.borderless)
    }

    private func padGrid(_ pads: [SampleSlice]) -> some View {
        let columns = typeSize.isAccessibilitySize ? 2 : 4
        let rows = PlaySurface.padRows(count: pads.count, columns: columns)
        return VStack(spacing: Theme.Space.s) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: Theme.Space.s) {
                    ForEach(row, id: \.self) { index in
                        VideoPadKey(index: index, reverse: pads[index].reverse, router: engine.live,
                                    pressure: pressure, panic: panic,
                                    stroke: rhythm ? WorldRhythmView.stroke(at: index) : nil)
                    }
                    ForEach(row.count..<max(columns, row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                    }
                }
            }
        }
        .id(track.instrument.sample)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rhythm ? "Percussion pads" : "Video pads")
        .disabled(!engine.isRunning || documents.isExporting)
    }

    private var transport: some View {
        let stop = engine.isPlaying || jam?.startIsPending == true
        let label = engine.isStalled ? "Restart Audio" : stop ? "Stop" : "Play"
        let armed = recording.armedTrack
        let recordingPads = recording.isRecording && armed == track.id && !recording.isRecordingBioPan
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            Button(label) {
                PlayStopKey.press(engine: engine, recording: recording, jam: jam)
            }
            .buttonStyle(ToolButtonStyle(isRunning: stop))
            .disabled((!engine.isRunning && !engine.isStalled) || documents.isExporting)
            Button(recordingPads ? "End Take" : "Record") {
                guard live, recording.armedTrack == nil || recording.armedTrack == track.id else { return }
                if recordingPads {
                    Task { await recording.stopRecording() }
                } else if canChoose && recording.canRecord {
                    recording.record()
                }
            }
            .buttonStyle(ToolButtonStyle(isActive: recordingPads, fill: .recording))
            .disabled(!recordingPads && (!canChoose || !recording.canRecord || (armed != nil && armed != track.id)))
            .accessibilityHint("Record the pad performance as a MIDI clip on this sampler.")
            Button("Silence") {
                guard live else { return }
                panic &+= 1
                engine.live.receive(status: 0xB0, 120, 0)
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityHint("Silence all sounding notes on this sampler immediately. The song keeps playing.")
        }
    }

    /// The local picture uses only the same active pan routes as the sound. While the
    /// programme output is reserved, also enforce the two body-data egress gates.
    static func picturePan(track: TrackID, project: Project, engine: AudioEngine) -> Double? {
        // Studio plays live motion even when a motion take is enabled for offline export.
        return VideoPadPan.offset(track: track, in: project, inputs: engine.modulation,
                                  at: nil,
                                  destination: engine.streamReserved ? .outgoing(engine.bodyConsent) : .local)
    }
}

/// One independent touch per pad, with a timed, cancellable activation for assistive input.
private struct VideoPadKey: View {
    let index: Int
    let reverse: Bool
    let router: LiveRouter
    let pressure: Bool
    let panic: Int
    let stroke: String?

    @Environment(\.scenePhase) private var phase
    @GestureState private var touching = false
    @State private var held = false
    @State private var interrupted = false
    @State private var activation: Task<Void, Never>?
    @State private var lastPressure: UInt8 = 0
    @AppStorage(PlayKeysView.touchLoudnessKey) private var loudness = true

    private var pitch: UInt8 { UInt8(clamping: SampleSlice.firstNote + index) }

    private var padFace: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.medium)
            .fill(Theme.Color.surfaceRaised)
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .strokeBorder(held ? Theme.Color.accent : Theme.Color.borderStrong, lineWidth: held ? 3 : 1)
                HStack(spacing: Theme.Space.xxs) {
                    if reverse { Image(systemName: "backward.fill").font(Theme.Font.caption) }
                    Text(stroke ?? String(index + 1)).font(Theme.Font.value).minimumScaleFactor(0.75)
                }
                .foregroundStyle(held ? Theme.Color.accent : Theme.Color.text)
            }
            .contentShape(Rectangle())
    }

    private func padGesture(height: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, down, _ in down = true }
            .onChanged { drag in updateTouch(drag, height: height) }
            .onEnded { _ in release() }
    }

    private func updateTouch(_ drag: DragGesture.Value, height: Double) {
        guard phase == .active, !interrupted else { return }
        activation?.cancel()
        activation = nil
        if !held {
            let velocity = TouchVelocity.velocity(offset: Double(drag.startLocation.y), length: height)
            press(loudness ? velocity : TouchVelocity.unplaced)
        }
        let distance = -Double(drag.translation.height) / height
        let amount = pressure && distance.isFinite ? min(1.0, max(0.0, distance)) : 0.0
        let value = UInt8((127.0 * amount).rounded())
        if value != lastPressure {
            lastPressure = value
            router.receive(status: 0xA0, pitch, value)
        }
    }

    private var padLabel: String {
        let name = stroke ?? "Pad \(index + 1)"
        return name + ", MIDI \(Int(pitch))" + (reverse ? ", reverse" : "")
    }

    var body: some View {
        GeometryReader { geo in
            padFace.gesture(padGesture(height: max(1.0, Double(geo.size.height))))
        }
        .frame(maxWidth: .infinity, minHeight: max(56, Theme.Size.touch))
        .onChange(of: touching) { _, down in
            if !down { interrupted = false; release() }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { interrupted = touching; release() }
        }
        .onChange(of: panic) { interrupted = touching; release() }
        .onDisappear { release() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(padLabel)
        .accessibilityIdentifier((stroke == nil ? "studio.video.pad." : "studio.rhythm.pad.") + String(index + 1))
        .accessibilitySortPriority(Double(SampleSlice.maximumCount - index))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard phase == .active, !touching else { return }
            release()
            press(TouchVelocity.unplaced)
            activation = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                release()
            }
        }
    }

    private func press(_ velocity: UInt8) {
        held = true
        router.receive(status: 0x90, pitch, velocity)
    }

    private func release() {
        activation?.cancel()
        activation = nil
        guard held else { return }
        held = false
        lastPressure = 0
        router.receive(status: 0x80, pitch, 0)
    }
}

/// One track object editor for the sampler pads and the Zeta spectrum.
struct InstrumentSpace: View {
    enum Source { case video, rhythm, zeta }
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    let track: Track
    let source: Source
    private var rhythm: Bool { source == .rhythm }
    private var zeta: Bool { source == .zeta }
    @State private var position = SpatialPosition.from(pan: 0)
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Toggle("Headphone spatial monitor for the mix", isOn: Binding(
                get: { engine.headphoneSpatial }, set: { engine.setHeadphoneSpatial($0) }
            ))
            HStack {
                Text("Stereo pan")
                PanControl(address: .pan(track.id))
            }
            BodyMappingMenu(target: .pan(track.id), prompt: (rhythm || zeta) ? "Map body to stereo pan" : "Map body to pan and picture")
            if rhythm {
                BodyMappingMenu(target: .volume(track.id), prompt: "Map body to percussion level")
            }
            ModulateMenu(owner: .track(track.id))
                .frame(minHeight: Theme.Size.touch)
            Text((rhythm || zeta)
                 ? "Connect a sensor in Body Source. Missing signals leave the original level and pan in place."
                 : "Choose Body Source to connect a sensor. An enabled pan mapping moves the local picture with the sound. Lost signals add no movement.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
            if track.output == nil {
                Text(track.spatialObject.map { "ADM object " + String($0.number) } ?? "3D position follows pan")
                    .font(Theme.Font.label)
                axis("Azimuth", $position.azimuth, -180...180, 1)
                axis("Elevation", $position.elevation, -90...90, 1)
                axis("Distance", $position.distance, 0...1, 0.01)
                Button("Read position at playhead") { read() }
                if !zeta {
                    Button("Use last pad gesture") { gesture() }
                        .disabled(engine.liveTrackID(in: store.project) != track.id)
                        .accessibilityHint("Bend places the object left or right, slide sets height and pressure brings it closer.")
                }
                Button("Set static 3D position") { write(timed: false) }
                    .disabled(recording.isRecording)
                Button("Write 3D point at playhead") { write(timed: true) }
                    .disabled(recording.isRecording)
                Text("3D points feed the headphone spatial monitor, ADM export and connected ADM-OSC renderers. During spatial monitoring an authored 3D position takes priority over stereo pan.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                if let status { Text(status).font(Theme.Font.caption) }
            } else if zeta {
                NoteText("Route the track directly to Master to place it as a 3D object.")
            }
        }
        .buttonStyle(ToolButtonStyle())
        .onAppear { read() }
        .onChange(of: store.documentGeneration) { read() }
    }

    private func axis(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double) -> some View {
        VStack {
            LabeledContent(title) { Text(value.wrappedValue, format: .number.precision(.fractionLength(0...2))) }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .frame(minHeight: Theme.Size.touch)
        }
    }

    private func read() {
        position = store.project.spatialPosition(of: track, at: Double(engine.playheadTick(in: store.project)))
        status = nil
    }

    private func gesture() {
        guard engine.liveTrackID(in: store.project) == track.id, let note = engine.live.videoPadSignal() else {
            status = "Play a pad first."
            return
        }
        position = note.spatialPosition
        status = "Pad \(note.index + 1) preview. Set a position or write a point to keep it."
    }

    private func write(timed: Bool) {
        let project = store.project
        guard let current = project.track(track.id), current.output == nil, !recording.isRecording else { return }
        if zeta {
            guard current.instrument.isZeta else { return }
        } else {
            guard current.instrument.sample == track.instrument.sample,
                  VideoPadPlan.source(for: current, in: project) != nil
                    || WorldKit.isExpressive(track: current, in: project) else { return }
        }
        let tick = timed ? engine.playheadTick(in: project) : nil
        let commands = project.spatialCommands(track: track.id, position: position, at: tick)
        do {
            try store.perform(commands, title: timed ? "Write 3D Position" : "Place Spatial Object")
            status = timed ? "3D position written." : "Position saved. Existing automation takes precedence."
        } catch { status = error.localizedDescription }
    }
}
