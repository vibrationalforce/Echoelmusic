import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI

/// "Layers…" from the Song menu: a start from three roles — Pulse, Motif, Texture — each holding
/// one idea that Echoelmusic's own instruments play (`LayerCatalog`), or for Texture an audio file
/// the song already holds. Listen to one role or to all of them, mute, pin; Recombine draws new
/// ideas for the roles not pinned, from a seed (`LayerSet`). Add writes the layers as new tracks —
/// notes as a clip to edit, a file as an audio region — from the chosen bar, one undo step. Cancel
/// closes the page and the song is as it was. No model runs here, which is why the page never says
/// AI.
///
/// Listening plays what Add would write: `LayerSet.previewProject` rendered by the export's own
/// renderer (`OfflineRender`) away from the main thread, then played once through the preview
/// player the browser listens with. No second engine; the render thread meets only that player's
/// one atomic hand-over.
struct LayersView: View {
    var body: some View {
        NavigationStack {
            LayersPage()
                .navigationTitle("Layers")
                .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }
}

/// The page. Reads the song where an edit changes it — its media, meter and what it places — never
/// the clock (Law 6); whether a preview still sounds is asked by the Listen buttons, leaf views.
private struct LayersPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    /// The listening level and output the Browser sets — a device setting, not the song's. Layers
    /// listens through the same player, so it listens the way the musician chose there.
    @AppStorage("browser.listeningLevelDB") private var listeningLevel = -6
    @AppStorage("browser.listensOnCue") private var listensOnCue = false

    /// The roles and their ideas, set from the song when the page opens.
    @State private var layers: LayerSet?
    /// The bar the layers go to, counted from 1; nil follows the first free bar after the song.
    @State private var chosenBar: Int?
    /// What was asked to sound, and the player's take once it is rendered.
    @State private var listening: Listening?
    /// A preview being rendered; the next Listen, Stop or closing the page cancels it.
    @State private var running: BakeCancellation?
    /// Why the last Listen did not sound.
    @State private var listenProblem: String?
    /// Why the last Add was refused.
    @State private var addProblem: String?

    /// What a Listen button plays: every role not muted, or one role alone, muted or not.
    enum Heard: Equatable {
        case all
        case role(LayerRole)
    }

    struct Listening: Equatable {
        let heard: Heard
        /// Nil while it renders.
        var take: UInt64?
    }

    /// Where every page starts: the same song opens on the same first combination, and the same
    /// Recombines lead to the same ideas (`LayerSet.recombine`).
    private static let firstSeed: UInt64 = 1
    nonisolated private static let rate = 48_000.0
    private static let streamLine = "Listening is off while the stream is live: the stream would carry it."

    var body: some View {
        let project = store.project
        let firstFree = LayerSet.firstFreeBar(in: project)
        let bar = Swift.min(chosenBar ?? firstFree, LayerSet.lastBar)
        List {
            if let layers {
                ForEach(layers.slots) { (slot: LayerSet.Slot) in
                    roleSection(slot, bar: bar, in: project)
                }
                combinationSection(layers, bar: bar, in: project)
                arrangementSection(layers, bar: bar, firstFree: firstFree)
            }
        }
        .echoelList()
        .numberPadHost()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { add(at: bar, in: project) }
                    .disabled(layers?.slots.allSatisfy(\.isMuted) ?? true)
                    .accessibilityLabel("Add to Arrangement")
                    .accessibilityHint("Adds the layers that are not muted as new tracks from bar \(bar).")
            }
        }
        .onAppear {
            if layers == nil { layers = LayerSet(in: project, seed: Self.firstSeed) }
            engine.preview.setLevel(decibels: Double(listeningLevel))
            engine.preview.setCueOutput(listensOnCue)
        }
        .onDisappear(perform: stop)
        .onChange(of: streaming.isOn) { _, on in if on { stop() } }
        // As in the Browser: a preview never sounds, or starts, while the app is in the background.
        .onChange(of: scenePhase) { _, phase in if phase != .active { stop() } }
    }

    // MARK: Sections

    @ViewBuilder private func roleSection(_ slot: LayerSet.Slot, bar: Int, in project: Project) -> some View {
        let role = slot.role
        let candidates = LayerCatalog.candidates(for: role, in: project)
        EchoelSection(role.name) {
            Picker("Idea", selection: Binding(get: { slot.idea.id }, set: { choose($0, from: candidates, bar: bar) })) {
                ForEach(candidates) { (idea: LayerIdea) in
                    Text("\(idea.name) · \(idea.sound)").tag(idea.id)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("\(role.name) idea")
            HStack(spacing: Theme.Space.s) {
                listenButton(.role(role), title: "Listen", spoken: role.name, bar: bar, enabled: true)
                Button {
                    setMuted(role, !slot.isMuted, bar: bar)
                } label: {
                    Label("Mute", systemImage: slot.isMuted ? "speaker.slash.fill" : "speaker.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ToolButtonStyle(isActive: slot.isMuted))
                .accessibilityLabel("Mute \(role.name)")
                .accessibilityValue(slot.isMuted ? "On" : "Off")
                .accessibilityHint("A muted role is not heard in Listen to All and not added.")
                Button {
                    layers?.setPinned(role, !slot.isPinned)
                } label: {
                    Label("Pin", systemImage: slot.isPinned ? "pin.fill" : "pin")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(ToolButtonStyle(isActive: slot.isPinned))
                .accessibilityLabel("Pin \(role.name)")
                .accessibilityValue(slot.isPinned ? "Pinned" : "Not pinned")
                .accessibilityHint("A pinned role keeps its idea when you recombine.")
            }
        }
    }

    @ViewBuilder private func combinationSection(_ layers: LayerSet, bar: Int, in project: Project) -> some View {
        EchoelSection("Combination", footer: "Pulse carries the time, Motif plays on top, Texture holds underneath — or plays an audio file the song holds. Recombine draws new ideas for the roles not pinned; listening never changes the song.") {
            Button("Recombine", systemImage: "shuffle") { recombine(bar: bar, in: project) }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(layers.allPinned)
                .accessibilityHint("Draws new ideas for the roles that are not pinned.")
            listenButton(.all, title: "Listen to All", spoken: "the layers", bar: bar,
                         enabled: layers.slots.contains { !$0.isMuted })
            if layers.allPinned {
                NoteText("Every role is pinned, so Recombine keeps them all.")
            }
            if streaming.isOn {
                NoteText(Self.streamLine)
            } else if let listenProblem {
                NoteText(listenProblem, tone: .problem)
            }
        }
    }

    @ViewBuilder private func arrangementSection(_ layers: LayerSet, bar: Int, firstFree: Int) -> some View {
        let added = layers.slots.filter { !$0.isMuted }.map(\.role.name)
        EchoelSection("Arrangement", footer: "Each layer becomes a new track: notes as a clip to edit, a file as an audio region. One Undo takes them all back.") {
            SettingField(title: "Bar", value: bar, range: 1...LayerSet.lastBar, standard: firstFree, drags: false) {
                chosenBar = $0
                addProblem = nil
            }
            if let addProblem {
                NoteText(addProblem, tone: .problem)
            } else if added.isEmpty {
                NoteText("Every layer is muted, so Add has nothing to write.")
            } else {
                NoteText("Add puts \(Self.joined(added)) on new tracks from bar \(bar).")
            }
        }
    }

    private func listenButton(_ heard: Heard, title: String, spoken: String, bar: Int, enabled: Bool) -> some View {
        let mine = listening?.heard == heard ? listening : nil
        return LayerListenButton(title: title, spoken: spoken, take: mine?.take,
                                 isPreparing: mine != nil && mine?.take == nil && running != nil,
                                 player: engine.preview, enabled: enabled && !streaming.isOn) {
            toggle(heard, bar: bar)
        }
    }

    /// "Pulse", "Pulse and Motif", "Pulse, Motif and Texture".
    private static func joined(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    // MARK: Choosing

    private func choose(_ id: String, from candidates: [LayerIdea], bar: Int) {
        guard let idea = candidates.first(where: { $0.id == id }) else { return }
        layers?.choose(idea)
        addProblem = nil
        replay(bar: bar)
    }

    private func setMuted(_ role: LayerRole, _ muted: Bool, bar: Int) {
        layers?.setMuted(role, muted)
        addProblem = nil
        // Listen to All follows the mutes; a role heard alone stays as it is.
        if listening?.heard == .all { replay(bar: bar) }
    }

    private func recombine(bar: Int, in project: Project) {
        guard let before = layers else { return }
        var next = before
        guard next.recombine(in: project) else { return }
        layers = next
        addProblem = nil
        let changed = next.slots.filter { before.slot($0.role)?.idea != $0.idea }
        let line = changed.map { "\($0.role.name): \($0.idea.name)" }.joined(separator: ", ")
        Theme.Accessibility.announce(Announcement(line.isEmpty ? "Recombined." : line, priority: .normal))
        replay(bar: bar)
    }

    // MARK: Adding

    private func add(at bar: Int, in project: Project) {
        guard let layers else { return }
        stop()
        let commands: [Command]
        do {
            commands = try layers.commands(in: project, atBar: bar, readable: Set(documents.samples.keys))
        } catch {
            let line = (error as? LayerRefusal)?.sentence ?? "Nothing was added."
            addProblem = line
            Theme.Accessibility.announce(Announcement(line, priority: .normal))
            return
        }
        guard documents.attempt(commands, title: "Add Layers") else {
            addProblem = documents.lastError ?? "Nothing was added."
            return
        }
        Theme.Accessibility.announce(Announcement("Layers added from bar \(bar). Undo takes them back.", priority: .normal))
        dismiss()
    }

    // MARK: Listening

    private func rolesHeard(_ heard: Heard) -> [LayerRole] {
        switch heard {
        case .all: layers?.slots.filter { !$0.isMuted }.map(\.role) ?? []
        case .role(let role): [role]
        }
    }

    /// Whether what was asked to sound still renders or plays.
    private var isSounding: Bool {
        guard let listening else { return false }
        if let take = listening.take { return engine.preview.isPlaying(take) }
        return running != nil
    }

    private func toggle(_ heard: Heard, bar: Int) {
        if listening?.heard == heard, isSounding {
            stop()
        } else {
            listen(heard, bar: bar)
        }
    }

    /// After a change: what sounded sounds again with it; silence stays silence.
    private func replay(bar: Int) {
        guard isSounding, let heard = listening?.heard else { return }
        listen(heard, bar: bar)
    }

    private func listen(_ heard: Heard, bar: Int) {
        stop()
        listenProblem = nil
        let roles = rolesHeard(heard)
        guard let layers, !roles.isEmpty, !streaming.isOn else { return }
        guard engine.isUp || engine.canPlay() else {
            listenProblem = "Audio output is unavailable."
            return
        }
        let held = documents.samples
        let preview: Project
        do {
            preview = try layers.previewProject(roles, from: store.project, atBar: bar, readable: Set(held.keys))
        } catch {
            listenProblem = (error as? LayerRefusal)?.reason ?? "These layers cannot be heard."
            return
        }
        let needed = Set(preview.media.map(\.id))
        let samples = held.filter { needed.contains($0.key) }
        let flag = BakeCancellation()
        running = flag
        listening = Listening(heard: heard, take: nil)
        let player = engine.preview
        Task {
            let buffer = await Task.detached(priority: .userInitiated) { () -> SampleBuffer? in
                Self.render(preview, samples: samples, cancellation: flag)
            }.value
            guard running === flag, !flag.isCancelled else { return }
            running = nil
            guard let buffer else {
                listening = nil
                listenProblem = "These layers could not be rendered."
                return
            }
            listening = Listening(heard: heard, take: player.play(buffer))
        }
    }

    /// Ends a render under way and what plays; the song never changed.
    private func stop() {
        running?.cancel()
        running = nil
        if let take = listening?.take, engine.preview.isPlaying(take) { engine.preview.stop() }
        listening = nil
    }

    /// The layers as the song would play them, block by block, stopping as soon as the page no
    /// longer wants them. Off the main thread; nil when cancelled or empty.
    nonisolated private static func render(_ preview: Project, samples: [MediaID: SampleBuffer],
                                           cancellation: BakeCancellation) -> SampleBuffer? {
        var left: [Float] = [], right: [Float] = []
        do {
            _ = try OfflineRender.render(preview, sampleRate: rate, tailSeconds: 0.25, ringOutSeconds: 2,
                                         samples: samples) { (l: UnsafePointer<Float>, r: UnsafePointer<Float>, count: Int) in
                if cancellation.isCancelled { throw CancellationError() }
                left.append(contentsOf: UnsafeBufferPointer(start: l, count: count))
                right.append(contentsOf: UnsafeBufferPointer(start: r, count: count))
            }
        } catch {
            return nil
        }
        guard !left.isEmpty else { return nil }
        return SampleBuffer(left: left, right: right, sampleRate: rate)
    }
}

/// Listen and Stop for one role or for all of them. Whether the take still sounds is asked of the
/// player here, in this leaf, a few times a second — never in the page's body.
private struct LayerListenButton: View {
    let title: String
    /// Who is heard, as VoiceOver says it: "Listen to Pulse".
    let spoken: String
    let take: UInt64?
    let isPreparing: Bool
    let player: PreviewPlayer
    let enabled: Bool
    let toggle: () -> Void

    var body: some View {
        if let take {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                button(playing: player.isPlaying(take))
            }
        } else {
            button(playing: isPreparing)
        }
    }

    private func button(playing: Bool) -> some View {
        Button(action: toggle) {
            Label(playing ? "Stop" : title, systemImage: playing ? "stop.fill" : "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(ToolButtonStyle(isRunning: playing))
        .disabled(!enabled && !playing)
        .accessibilityLabel(playing ? "Stop \(spoken)" : "Listen to \(spoken)")
    }
}
