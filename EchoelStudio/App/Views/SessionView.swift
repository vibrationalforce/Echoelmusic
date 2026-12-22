import EchoelCore
import Observation
import SwiftUI

/// The session: instrument and audio tracks as columns, scenes as rows. Tap a clip to launch it
/// on the next bar, a scene to launch its row, an empty slot to make a clip — a MIDI clip, or on
/// an audio track a loop from a file. Launch state comes from the engine; every document change
/// is a command.
struct SessionView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @State private var displayClock = SessionDisplayClock()
    var canvas = EditorCanvasZoom(.session)
    /// Opens a clip in the editor.
    let open: (TrackID, ClipID) -> Void
    /// Picks a file for an audio track's empty slot.
    let importClip: (TrackID, SceneID) -> Void

    /// Wide enough for a track's name of about twelve letters beside its stop button (device
    /// video 10021: "Instr…").
    static let columnWidth: CGFloat = 152
    static let sceneWidth: CGFloat = 112

    var body: some View {
        let tracks = store.project.tracks.filter { $0.kind == .instrument || $0.kind == .audio }
        VStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: Theme.Space.hairline * canvas.scale.y) {
                    // Nothing to launch yet says where to start, as Arrange does (audit 2026-11-19, UX #15).
                    if tracks.isEmpty {
                        Text("Add an instrument or audio track to launch clips here.")
                            .font(Theme.Font.body)
                            .foregroundStyle(Theme.Color.textSecondary)
                            .padding(Theme.Space.l)
                    }
                    header(tracks)
                    ForEach(store.project.scenes) { scene in
                        row(scene, tracks)
                    }
                    HStack(spacing: Theme.Space.s) {
                        addScene
                        AddTrackMenu().frame(width: 144).padding(.top, Theme.Space.s)
                    }
                }
                .padding(Theme.Space.s)
            }
            // Anchored top left, where a grid starts, rather than floating small in the middle
            // of the screen while it is smaller than the view (device video 10021).
            .defaultScrollAnchor(.topLeading)
            .canvasGrid(canvas)
            .background { canvas.observer(gutter: Theme.Space.s, header: Theme.Space.s + Theme.Size.touch) }
            .environment(\.sessionZoom, canvas.scale)
            .environment(canvas.contacts)
            .environment(displayClock)
            .background { SessionClockDriver(clock: displayClock) }
            Divider().overlay(Theme.Color.border)
            SessionFooter()
        }
        .background(Theme.Color.background)
    }

    private func header(_ tracks: [Track]) -> some View {
        HStack(spacing: Theme.Space.hairline * canvas.scale.x) {
            Color.clear.frame(width: Self.sceneWidth * canvas.scale.x, height: 1)
            ForEach(tracks) { track in
                SessionTrackHeader(track: track)
            }
        }
    }

    private func row(_ scene: EchoelCore.Scene, _ tracks: [Track]) -> some View {
        HStack(spacing: Theme.Space.hairline * canvas.scale.x) {
            SceneButton(scene: scene)
            ForEach(tracks) { track in
                SessionCell(track: track, scene: scene, open: open, importClip: importClip)
            }
        }
    }

    private var addScene: some View {
        Button("Add Scene", systemImage: "plus") {
            guard !canvas.contacts.blocksEdits else { return }
            createScene()
        }
        .buttonStyle(ToolButtonStyle())
        .padding(.top, Theme.Space.s)
        .canvasZoomActions(canvas)
        .accessibilityAction { createScene() }
    }

    private func createScene() {
        let name = store.project.nextSceneName()
        documents.attempt(.addScene(id: SceneID(), name: name, index: nil))
    }
}

/// A track's name and the button that stops its clip.
struct SessionTrackHeader: View {
    @Environment(\.sessionZoom) private var zoom
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(AudioEngine.self) private var engine
    let track: Track

    var body: some View {
        let isPlaying = engine.session.playing[track.id] != nil
        let isQueued = engine.session.queued[track.id] != nil
        HStack(spacing: Theme.Space.xs) {
            RoundedRectangle(cornerRadius: Theme.Radius.small)
                .fill(Theme.Color.track(track.colorIndex))
                .frame(width: 4, height: 20)
                .accessibilityHidden(true)
            Text(track.name)
                .font(Theme.Font.label)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { if !contacts.blocksEdits { engine.stopClip(on: track.id) } } label: { Image(systemName: "stop.fill") }
                // A clip sounds on this track: the glyph turns green, as Play's does.
                .buttonStyle(ToolButtonStyle(isRunning: isPlaying))
                .disabled(!isPlaying && !isQueued)
                .accessibilityLabel(isQueued && !isPlaying ? "Cancel launch on \(track.name)" : "Stop clip on \(track.name)")
                .accessibilityAction { if isPlaying || isQueued { engine.stopClip(on: track.id) } }
        }
        .padding(.horizontal, Theme.Space.xs)
        .frame(width: SessionView.columnWidth * zoom.x)
        .frame(minHeight: Theme.Size.touch)
        .background(Theme.Color.surface)
    }
}

/// Launches every clip of its row.
struct SceneButton: View {
    @Environment(MIDIInput.self) private var midi
    @Environment(\.sessionZoom) private var zoom
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(StudioRouter.self) private var router
    let scene: EchoelCore.Scene

    var body: some View {
        Button { if !contacts.blocksEdits { engine.launch(scene.id, in: store.project) } } label: {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: "play.fill").font(Theme.Font.caption)
                // Shrunk before it is cut at the largest text sizes, where the cell keeps its 56 pt
                // (audit 2026-11-19, UX #11).
                Text(midi.learningScene == scene.id ? "Press MIDI button…" : scene.name)
                    .font(Theme.Font.label).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.Color.text)
            .padding(.horizontal, Theme.Space.s)
            .frame(width: SessionView.sceneWidth * zoom.x, height: Theme.Size.trackRowHeight * zoom.y)
            .background(Theme.Color.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if midi.learningScene == scene.id {
                Button("Cancel MIDI Button Learn") { midi.learnScene(nil) }
            } else {
                Button("Learn MIDI CC Button…", systemImage: "switch.2") { midi.learnScene(scene.id) }
            }
            if let binding = midi.sceneBindings.first(where: { $0.scene == scene.id }) {
                Button("Forget \(binding.button.control.description)") { midi.forgetScene(scene.id) }
            }
            Button("Rename Scene…", systemImage: "pencil") { router.sheet = .rename(.scene(scene.id)) }
            Button("Delete Scene", systemImage: "trash", role: .destructive) {
                documents.attempt(.removeScene(scene.id))
            }
        }
        .accessibilityLabel("Launch \(scene.name)")
        .accessibilityValue(midi.learningScene == scene.id ? "Waiting for a MIDI CC button" : "")
        .accessibilityAction { engine.launch(scene.id, in: store.project) }
        .accessibilityAction(named: "Rename Scene") { router.sheet = .rename(.scene(scene.id)) }
    }
}

/// One slot: a clip to launch, or an empty slot that makes one.
struct SessionCell: View {
    @Environment(\.sessionZoom) private var zoom
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(StudioRouter.self) private var router
    let track: Track
    let scene: EchoelCore.Scene
    let open: (TrackID, ClipID) -> Void
    let importClip: (TrackID, SceneID) -> Void

    var body: some View {
        if let id = track.clipInSlot(scene.id), let index = track.clipIndex(id) {
            filled(track.clips[index])
        } else {
            empty
        }
    }

    private func filled(_ clip: Clip) -> some View {
        let isPlaying = engine.session.playing[track.id] == clip.id
        let isQueued = engine.session.queued[track.id] == clip.id
        let color = Theme.Color.track(track.colorIndex)
        return Button { if !contacts.blocksEdits { engine.launch(clip.id, on: track.id) } } label: {
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                HStack(spacing: Theme.Space.xs) {
                    Image(systemName: isPlaying ? "play.fill" : clip.audio != nil ? "waveform" : "play")
                        .font(Theme.Font.caption)
                        .foregroundStyle(isPlaying ? Theme.Color.play : Theme.Color.textSecondary)
                    Text(clip.name)
                        .font(Theme.Font.label)
                        .foregroundStyle(Theme.Color.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    if isQueued, let launch = engine.session.launchTicks[track.id] {
                        LaunchCountdownLabel(launch: launch, meter: engine.playedMeterMap(of: store.project))
                    }
                }
                if isPlaying, let origin = engine.session.playingSince[track.id] {
                    SessionLoopStrip(origin: origin, length: clip.length, meter: store.project.clipMeter(clip.id))
                }
            }
            .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
            .padding(.horizontal, Theme.Space.s)
            .frame(width: SessionView.columnWidth * zoom.x, height: Theme.Size.trackRowHeight * zoom.y)
            .background(color.opacity(isPlaying ? 0.45 : 0.22))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .stroke(isQueued ? Theme.Color.accent : Color.clear, lineWidth: 2)
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if clip.audio == nil {
                Button("Edit Notes", systemImage: "pianokeys") { open(track.id, clip.id) }
            } else {
                loopMenu(clip)
                Button("Loop Points…", systemImage: "arrow.left.and.right") { router.sheet = .loopPoints(clip.id) }
            }
            Button("Rename Clip…", systemImage: "pencil") { router.sheet = .rename(.clip(clip.id)) }
            if isQueued, let boundary = engine.session.launchTicks[track.id] {
                Button("Cancel Launch", systemImage: "xmark.circle") {
                    engine.cancelLaunch(clip.id, on: track.id, at: boundary)
                }
            }
            Button("Remove from Slot", systemImage: "minus.circle") {
                removeFromSlot(clip.id)
            }
            // The clip itself: out of every slot and every place in the arrangement (undoable).
            Button("Delete Clip Everywhere", systemImage: "trash", role: .destructive) {
                documents.attempt(.deleteClip(clip.id))
            }
        }
        .accessibilityLabel("\(clip.name) on \(track.name), \(scene.name)")
        .accessibilityValue(isPlaying ? (isQueued ? "Playing, restart queued" : "Playing") : isQueued ? "Queued" : "Stopped")
        .accessibilityHint("Launches the clip.")
        .accessibilityAction { engine.launch(clip.id, on: track.id) }
        .accessibilityActions {
            if isPlaying {
                Button("Read Loop Position") { readPosition(clip) }
            }
            if isQueued, let boundary = engine.session.launchTicks[track.id] {
                Button("Cancel Launch") { engine.cancelLaunch(clip.id, on: track.id, at: boundary) }
            }
            if isPlaying {
                Button("Stop Clip") { engine.stopClip(on: track.id) }
            }
            if clip.audio == nil {
                Button("Edit Notes") { open(track.id, clip.id) }
            } else {
                Button("Loop Points") { router.sheet = .loopPoints(clip.id) }
            }
            Button("Rename Clip") { router.sheet = .rename(.clip(clip.id)) }
            Button("Remove from Slot") { removeFromSlot(clip.id) }
            Button("Delete Clip Everywhere", role: .destructive) { documents.attempt(.deleteClip(clip.id)) }
        }
    }

    /// A menu may still be open when the slot is reassigned. Never unlink the replacement.
    private func removeFromSlot(_ clip: ClipID) {
        guard store.project.track(track.id)?.clipInSlot(scene.id) == clip else { return }
        documents.attempt(.setSlot(track: track.id, scene: scene.id, clip: nil))
    }

    private func readPosition(_ clip: Clip) {
        guard engine.isPlaying, engine.session.playing[track.id] == clip.id,
              let origin = engine.session.playingSince[track.id],
              let point = SessionLoopPosition(heard: engine.heardTick(in: store.project), origin: origin,
                                              length: clip.length, meter: store.project.clipMeter(clip.id)) else { return }
        let text = "Bar \(point.bar) of \(point.bars), beat \(point.beat)"
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }

    /// An audio clip's loop, in whole bars.
    private func loopMenu(_ clip: Clip) -> some View {
        // Bars of the clip's own meter: the song's from where the clip is placed, else the first
        // bar's signature (a session-only clip has no place in the song).
        let meter = store.project.clipMeter(clip.id)
        return Menu("Loop", systemImage: "repeat") {
            ForEach([1, 2, 4, 8, 16], id: \.self) { bars in
                let length = Swift.max(Arranging.ticks(movingBars: Int64(bars), from: 0, meter: meter), 1)
                Button {
                    documents.attempt(.setClipLength(clip.id, length: length))
                } label: {
                    let title = bars == 1 ? "1 Bar" : "\(bars) Bars"
                    if clip.length == length { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        }
    }

    private var empty: some View {
        Button {
            guard !contacts.blocksEdits else { return }
            activateEmptySlot()
        } label: {
            Image(systemName: "plus")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textTertiary)
                .frame(width: SessionView.columnWidth * zoom.x, height: Theme.Size.trackRowHeight * zoom.y)
                .background(Theme.Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
        }
        .buttonStyle(.plain)
        .accessibilityAction { activateEmptySlot() }
        .accessibilityLabel("Empty Slot, \(track.name), \(scene.name)")
        .accessibilityHint(track.kind == .audio ? "Picks an audio file to loop here." : "Makes a new clip here and opens it.")
    }

    private func activateEmptySlot() {
        if track.kind == .audio { importClip(track.id, scene.id) } else { makeClip() }
    }

    /// A one-bar clip in this slot, as one undo step, then the editor.
    private func makeClip() {
        let clip = ClipID()
        let length = MusicalTime.ticksPerBar(store.project.timeSignature)
        let name = track.nextClipName()
        do {
            try store.perform([.createClip(track: track.id, id: clip, name: name, length: length),
                               .setSlot(track: track.id, scene: scene.id, clip: clip)], title: "New Clip")
            open(track.id, clip)
        } catch {}
    }
}

/// One clock per visible grid. Only the two leaves below observe the tick. Its first
/// sample comes from the current engine anchor even after a long time in another view.
@MainActor
@Observable
private final class SessionDisplayClock {
    var tick: Double?
}

private struct SessionClockDriver: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let clock: SessionDisplayClock

    var body: some View {
        let active = phase == .active && engine.isPlaying &&
            (!engine.session.playing.isEmpty || !engine.session.queued.isEmpty)
        let interval = active ? (reduceMotion ? 250 : 42) : 0
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: interval) { @MainActor in
                guard interval > 0 else { clock.tick = nil; return }
                while !Task.isCancelled {
                    clock.tick = engine.heardTick(in: store.project)
                    do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                }
            }
    }
}

private struct SessionLoopStrip: View {
    @Environment(SessionDisplayClock.self) private var clock
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let origin: Tick
    let length: Tick
    let meter: MeterMap

    var body: some View {
        if let heard = clock.tick,
           let point = SessionLoopPosition(heard: heard, origin: origin, length: length, meter: meter) {
            HStack(spacing: Theme.Space.xs) {
                Text("\(point.bar).\(point.beat)")
                    .font(Theme.Font.caption.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                if reduceMotion {
                    Text(point.bars == 1 ? "of 1 bar" : "of \(point.bars) bars")
                        .font(Theme.Font.caption).lineLimit(1).minimumScaleFactor(0.7)
                } else {
                    GeometryReader { area in
                        Capsule().fill(Theme.Color.text.opacity(0.28))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Theme.Color.text)
                                    .frame(width: area.size.width * CGFloat(point.fraction))
                            }
                    }
                    .frame(height: 4)
                }
            }
            .foregroundStyle(Theme.Color.text)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
        }
    }
}

/// Keep pending launch time separate from the position of a clip already playing.
private struct LaunchCountdownLabel: View {
    @Environment(SessionDisplayClock.self) private var clock
    let launch: Tick
    let meter: MeterMap

    var body: some View {
        if let heard = clock.tick,
           let text = LaunchCountdown.text(LaunchCountdown.remaining(until: launch, from: heard, meter: meter)) {
            Text(text)
                .font(Theme.Font.caption.monospacedDigit())
                .foregroundStyle(Theme.Color.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .accessibilityLabel("Starts in \(text)")
        }
    }
}

/// Stop all, back to the arrangement, and the launch quantization.
struct SessionFooter: View {
    @Environment(AudioEngine.self) private var engine

    private struct Choice: Hashable {
        let name: String
        let ticks: Tick?
    }

    private static let choices = [
        Choice(name: "1 Bar", ticks: nil), Choice(name: "1/4", ticks: MusicalTime.ticksPerQuarter),
        Choice(name: "None", ticks: 0),
    ]

    var body: some View {
        // One row where it fits; on a phone in portrait the launch choice takes a row of its own
        // rather than squeezing the buttons (device video 10021).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.s) {
                buttons
                Spacer(minLength: Theme.Space.s)
                quantization
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.s) { buttons }
                quantization
            }
            // Even the pair can outgrow a portrait phone. Keep both touch targets and
            // the launch setting visible, with full spoken labels for the two icons.
            HStack(spacing: Theme.Space.s) {
                buttons.labelStyle(.iconOnly)
                Spacer(minLength: Theme.Space.s)
                quantization
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: Theme.Space.s) { buttons.labelStyle(.iconOnly) }
                quantization
            }
        }
        .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, Theme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Color.surface)
    }

    private var buttons: some View {
        Group {
            Button("Stop All", systemImage: "stop.fill") { engine.stopAllClips() }
                .buttonStyle(ToolButtonStyle())
                .accessibilityLabel("Stop All")
                .disabled(engine.session.playing.isEmpty && engine.session.queued.isEmpty)
            Button("Back to Arrangement", systemImage: "arrow.uturn.backward.circle") { engine.backToArrangement() }
                .buttonStyle(ToolButtonStyle(isActive: !engine.session.detached.isEmpty))
                .accessibilityLabel("Back to Arrangement")
                .disabled(engine.session.detached.isEmpty && engine.session.queued.isEmpty)
                .accessibilityHint("Cancels queued clips and returns Session tracks to the timeline without stopping playback.")
        }
    }

    private var quantization: some View {
        Menu {
            ForEach(Self.choices, id: \.self) { choice in
                Button {
                    engine.setLaunchQuantum(choice.ticks)
                } label: {
                    if engine.session.quantum == choice.ticks {
                        Label(choice.name, systemImage: "checkmark")
                    } else {
                        Text(choice.name)
                    }
                }
            }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text("Launch")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.textSecondary)
                Text(Self.choices.first { $0.ticks == engine.session.quantum }?.name ?? "1 Bar")
                    .font(Theme.Font.value)
                    .foregroundStyle(Theme.Color.text)
                Image(systemName: "chevron.down")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Theme.Size.touch)
        }
        .accessibilityLabel("Launch Quantization")
        .accessibilityValue(Self.choices.first { $0.ticks == engine.session.quantum }?.name ?? "1 Bar")
    }
}

private extension EnvironmentValues {
    @Entry var sessionZoom = CanvasZoom.Scale(x: 1, y: 1)
}
