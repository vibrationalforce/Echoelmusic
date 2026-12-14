import EchoelCore
import Observation
import SwiftUI


/// The note editor for an instrument track's clip.
struct ClipEditorView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(JamSession.self) private var jam: JamSession?
    @Environment(\.dismiss) private var dismiss
    let trackID: TrackID
    /// The clip to edit; nil edits the track's first clip.
    var clipID: ClipID?
    /// The one magnet, shared with the arrangement and kept on this device (`SnapGrid`).
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("clipEditor.hearNotes") private var hearNotes = true
    @State private var alternateEditor = false
    @State private var rollSelection: Set<NoteID> = []
    @State private var stepSelection: StepEditing.Cell?
    @State private var compositionTarget: ClipComposition.Target?
    @State private var page: Page = .notes
    enum Page: Hashable { case notes, sound }

    private static let newClipBars: Tick = 4

    /// The magnet's step in this clip's own meter; 0 with it off.
    private func grid(for clip: Clip) -> Tick {
        snap.editorStep(meter: store.project.clipMeter(clip.id))
    }

    private func stepLengthPicker(meter: MeterMap) -> some View {
        let choice = snap.stepGridChoice(meter: meter)
        let selection = Binding(get: { snap.stepGridChoice(meter: meter) }, set: { snap = $0 })
        return Menu {
            Picker("Step length", selection: selection) {
                ForEach(SnapGrid.allCases.filter { $0.stepGridChoice(meter: meter) == $0 }, id: \.self) { value in
                    Text(value.title).tag(value).accessibilityLabel(value.spokenTitle)
                }
            }
        } label: {
            Text("Step \(choice.title)")
        }
        .accessibilityLabel("Step length")
        .accessibilityValue(choice.spokenTitle)
    }

    private func editedClip(_ track: Track) -> Clip? {
        guard let clipID else { return track.clips.first }
        return track.clipIndex(clipID).map { track.clips[$0] }
    }

    /// Whether the page shows the piano roll, the one view the zoom is for.
    private func showsPianoRoll(_ track: Track?) -> Bool {
        guard page == .notes, let track, (track.instrument.device != .drums) != alternateEditor else { return false }
        return editedClip(track) != nil
    }

    /// The jam's host pressed Play and waits for the next bar line: Stop calls the start off.
    private var countsIn: Bool { jam?.startIsPending == true }

    /// Play and Stop as at the transport: with phones in a jam this phone hosts, Play waits for
    /// the jam's next bar line, so everyone starts together.
    private func playOrStop() {
        if countsIn {
            jam?.cancelPendingStart()
        } else if engine.isPlaying {
            // A running take ends with the song, as at the transport's Stop.
            Task { await recording.stopTransport() }
        } else if jam?.playOnTheNextBar() != true {
            engine.play()
        }
    }

    var body: some View {
        let track = store.project.track(trackID)
        let showsRoll = showsPianoRoll(track)
        NavigationStack {
            editorContent(for: track, showsRoll: showsRoll)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Color.background)
                .navigationTitle(track?.name ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { editorToolbar(for: track, showsRoll: showsRoll) }
                .toolbar(showsLengthMenu(track) ? .visible : .hidden, for: .bottomBar)
                .navigationDestination(item: $compositionTarget) { target in
                    ClipCompositionView(target: target, audition: compositionAudition)
                }
        }
        // VoiceOver's Magic Tap does what the editor's Play does, while audio runs.
        .accessibilityAction(.magicTap) { if engine.isRunning { playOrStop() } }
        .onChange(of: track.flatMap { editedClip($0)?.id }) { _, _ in
            rollSelection.removeAll()
            stepSelection = nil
        }
        .onDisappear { engine.stopAudition() }
        .onChange(of: store.documentGeneration) { _, _ in
            compositionTarget = nil
            rollSelection.removeAll()
            stepSelection = nil
        }
        .onChange(of: alternateEditor) { _, _ in stepSelection = nil }
        .onChange(of: page) { _, _ in
            engine.stopAudition()
            stepSelection = nil
        }
        .onChange(of: recording.isRecording) { _, active in if active { engine.stopAudition() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { engine.stopAudition() } }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func editorContent(for track: Track?, showsRoll: Bool) -> some View {
        if let track, page == .sound {
            SoundPanel(track: track)
        } else if let track, let clip = editedClip(track), !showsRoll && clip.audio == nil {
            let meter = store.project.clipMeter(clip.id)
            let choice = snap.stepGridChoice(meter: meter)
            StepGridView(clip: clip, color: Theme.Color.track(track.colorIndex), step: choice.editorStep(meter: meter),
                         drumKit: track.instrument.device == .drums, audition: audition, selected: $stepSelection)
        } else if let track, let clip = editedClip(track) {
            PianoRoll(clip: clip, color: Theme.Color.track(track.colorIndex), grid: grid(for: clip),
                      snap: snap, audition: audition, auditionChord: auditionChord,
                      canAuditionChord: hearNotes && !recording.isRecording && !engine.isPlaying,
                      stopAudition: engine.stopAudition,
                      selected: $rollSelection)
        } else if let track, clipID == nil {
            emptyState(track)
        } else if track != nil {
            Text("This clip was deleted.")
                .foregroundStyle(Theme.Color.textSecondary)
        } else {
            Text("This track was deleted.")
                .foregroundStyle(Theme.Color.textSecondary)
        }
    }

    @ToolbarContentBuilder
    private func editorToolbar(for track: Track?, showsRoll: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                playOrStop()
            } label: {
                Image(systemName: engine.isPlaying || countsIn ? "stop.fill" : "play.fill")
            }
            .accessibilityLabel(engine.isPlaying || countsIn ? "Stop" : "Play")
            .accessibilityValue(countsIn ? "Starts on the next bar" : "")
            .disabled(!engine.isRunning)
        }
        // Undo and Redo in the editor itself (audit A3 #1): before, a wrong drag here was
        // undone only after closing the editor.
        ToolbarItem(placement: .topBarLeading) {
            Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .shortcut(.undo)
                .disabled(!store.canUndo)
                .accessibilityLabel(store.undoTitle.map { "Undo \($0)" } ?? "Undo")
        }
        ToolbarItem(placement: .topBarLeading) {
            Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .shortcut(.redo)
                .disabled(!store.canRedo)
                .accessibilityLabel(store.redoTitle.map { "Redo \($0)" } ?? "Redo")
        }
        ToolbarItem(placement: .principal) {
            Picker("Page", selection: $page) {
                Text((track?.instrument.device == .drums) != alternateEditor ? "Steps" : "Notes").tag(Page.notes)
                Text("Sound").tag(Page.sound)
            }
            .pickerStyle(.segmented)
            .fixedSize()
        }
        ToolbarItem(placement: .topBarTrailing) {
            if page == .notes, !showsRoll, let track, let clip = editedClip(track), clip.audio == nil {
                stepLengthPicker(meter: store.project.clipMeter(clip.id))
            } else if page == .notes {
                Picker("Snap", selection: $snap) {
                    ForEach(SnapGrid.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice).accessibilityLabel(choice.spokenTitle)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityLabel("Snap")
                .accessibilityValue(snap.spokenTitle)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            if let track, let clip = editedClip(track) {
                lengthMenu(clip)
            }
            Spacer()
            if showsLengthMenu(track), let track, let clip = editedClip(track) {
                Button("Compose", systemImage: "music.note.list") {
                    openComposition(for: track, clip: clip, showsRoll: showsRoll)
                }
                .accessibilityLabel("Composition tools and style")
                .accessibilityIdentifier("clip.compose")

                Button(showsRoll ? "Steps" : "Piano Roll") { alternateEditor.toggle() }
                Button {
                    hearNotes.toggle()
                    if !hearNotes { engine.stopAudition() }
                } label: { Image(systemName: hearNotes ? "speaker.wave.2" : "speaker.slash") }
                .accessibilityLabel("Hear edited notes")
                .accessibilityValue(hearNotes ? "On" : "Off")
            }
        }
    }

    private func openComposition(for track: Track, clip: Clip, showsRoll: Bool) {
        let meter = store.project.clipMeter(clip.id)
        let step = snap.stepGridChoice(meter: meter).editorStep(meter: meter)
        let selectedNotes: Set<NoteID> = showsRoll ? rollSelection.intersection(clip.notes.map(\.id)) : []
        compositionTarget = ClipComposition.Target(track: track.id, clip: clip.id, selection: selectedNotes,
                                                   cell: showsRoll ? nil : stepSelection, step: step, in: store)
    }

    private var compositionAudition: ((Int, Int) -> Void)? {
        guard hearNotes, engine.isRunning, !recording.isRecording else { return nil }
        return audition
    }

    private func audition(_ pitch: Int, _ velocity: Int) {
        guard hearNotes, !recording.isRecording else { return }
        engine.audition(track: trackID, pitch: pitch, velocity: velocity)
    }

    private func auditionChord(_ pitches: [Int]) {
        guard hearNotes, !recording.isRecording, !engine.isPlaying else { return }
        engine.audition(track: trackID, pitches: pitches, velocity: 86, duration: .milliseconds(520))
    }

    /// Whether the bottom bar shows: on the Notes or Steps page of a note clip (not audio).
    private func showsLengthMenu(_ track: Track?) -> Bool {
        guard page == .notes, let track, let clip = editedClip(track) else { return false }
        return clip.audio == nil
    }

    private static func barsTitle(_ bars: Int) -> String {
        bars == 1 ? "1 Bar" : "\(bars) Bars"
    }

    /// The clip's length (`ClipLength`): repeat what it holds up to a longer length, or set a
    /// length outright (longer adds empty bars, shorter drops what starts past the end). A length
    /// that would run into the next clip on the track is dimmed, and the menu says why.
    private func lengthMenu(_ clip: Clip) -> some View {
        let project = store.project
        let current = ClipLength.bars(of: clip, in: project)
        let longer = ClipLength.choices.filter { ClipLength.ticks(bars: $0, of: clip.id, in: project) > clip.length }
        let refused: (Int) -> ClipLength.Refusal? = { bars in
            if case .failure(let refusal) = ClipLength.commands(for: clip.id, bars: bars, repeating: false, in: project) {
                return refusal
            }
            return nil
        }
        let blocked = ClipLength.choices.compactMap(refused).first
        let title: String = current.map { "Length " + Self.barsTitle($0) } ?? "Length"
        return Menu {
            if !clip.notes.isEmpty, !longer.isEmpty {
                Section("Repeat the Clip to") {
                    ForEach(longer, id: \.self) { bars in
                        Button(Self.barsTitle(bars)) { setLength(of: clip.id, bars: bars, repeating: true) }
                            .disabled(refused(bars) != nil)
                    }
                }
            }
            Section("Set the Length to") {
                ForEach(ClipLength.choices, id: \.self) { bars in
                    Button {
                        setLength(of: clip.id, bars: bars, repeating: false)
                    } label: {
                        if bars == current {
                            Label(Self.barsTitle(bars), systemImage: "checkmark")
                        } else {
                            Text(Self.barsTitle(bars))
                        }
                    }
                    .disabled(refused(bars) != nil)
                }
            }
            if let blocked {
                Text(blocked.text)
            }
        } label: {
            Label(title, systemImage: "arrow.left.and.right")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Clip Length")
        .accessibilityValue(current.map(Self.barsTitle) ?? "not whole bars")
    }

    private func setLength(of clip: ClipID, bars: Int, repeating: Bool) {
        guard case .success(let commands) = ClipLength.commands(for: clip, bars: bars, repeating: repeating,
                                                                in: store.project) else { return }
        do {
            try store.perform(commands, title: repeating ? "Repeat Clip" : "Clip Length")
        } catch {
            Theme.Accessibility.announce(Announcement("The clip's length could not be changed.", priority: .urgent))
        }
    }

    private func emptyState(_ track: Track) -> some View {
        VStack(spacing: Theme.Space.m) {
            Text("No clip on this track yet.")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.textSecondary)
            Button {
                newClip(on: track)
            } label: {
                Label("New \(Self.newClipBars)-Bar Clip", systemImage: "plus")
                    .padding(.horizontal, Theme.Space.m)
            }
            .buttonStyle(ToolButtonStyle(isActive: true))
        }
    }

    private func newClip(on track: Track) {
        let clip = ClipID()
        // Four bars of the song's meter from bar 1, where the clip is placed.
        let length = Swift.max(Arranging.ticks(movingBars: Self.newClipBars, from: 0, meter: store.project.meterMap), 1)
        try? store.perform([
            .createClip(track: track.id, id: clip, name: track.nextClipName(), length: length),
            .placeClip(track: track.id, id: PlacementID(), clip: clip, start: 0),
        ], title: "New Clip")
    }
}

/// Keys on the left, the note grid on the right. Tap empty space to add a note, tap a note to
/// choose it, double-tap it (or Delete Note) to remove it, drag a note to move it, drag its right edge to change its length. Drags on
/// empty space scroll. One drag is one undo step. With VoiceOver the grid's Add Note writes the
/// note after the last one, each note is said in bars and beats and is edited from its actions,
/// and every action says what it did (accessibility audit 2026-11-01, B1/M4/m1).
/// Where the song stands inside the edited clip, as a line over the notes: while it plays, at the
/// heard position under the placement that plays the clip (`Arranging.position`); nothing while it
/// plays elsewhere or stands still. A leaf of its own, so the clock redraws only the line (Law 6).
struct ClipPlayheadLine: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let clip: ClipID
    let pointsPerTick: CGFloat

    var body: some View {
        let playing = engine.isPlaying
        let project = store.project
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { _ in
            if playing, let at = Arranging.position(inClip: clip, of: project, atSongTick: engine.heardTick(in: project)) {
                Rectangle()
                    .fill(Theme.Color.accent)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .offset(x: CGFloat(at) * pointsPerTick)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PianoRoll: View {
    @Environment(ProjectStore.self) private var store
    let clip: Clip
    let color: Color
    /// The magnet's step in ticks; 0 with it off (stepless).
    let grid: Tick
    /// The magnet itself, for Quantize.
    var snap: SnapGrid = .standard
    var canvas = EditorCanvasZoom(.notes)
    let audition: (Int, Int) -> Void
    let auditionChord: ([Int]) -> Void
    let canAuditionChord: Bool
    let stopAudition: () -> Void

    @ScaledMetric(relativeTo: .caption) private var baseRowHeight: CGFloat = 18
    @ScaledMetric(relativeTo: .caption) private var keyWidth: CGFloat = 52
    /// Points per sixteenth note at the base zoom.
    private static let basePointsPerSixteenth: CGFloat = 28
    /// The notes the taps chose. Rows are 18 pt at the base zoom, under a fingertip, so a
    /// single tap never deletes (a slip took a note away, CI audit 2026-10-31): a tap chooses, a
    /// double tap or Delete Note removes. A tap replaces the choice; with Select More on, a tap
    /// adds a note to it or takes it out — a switch to see, never a hidden hold.
    @Binding var selected: Set<NoteID>
    @State private var preview: [NoteID: Note] = [:]
    @State private var addsToSelection = false
    @State private var lassoOn = false
    @State private var lasso = NoteLasso()
    @GestureState private var drawing = false
    @State private var showsNoteDetails = false
    /// What the last Revoice said, with the notes it left: shown above the tools while the clip
    /// still holds exactly those notes, so it never describes an edit since.
    @State private var revoiceNote: (text: String, notes: [Note])?
    private struct ChordComparison: Identifiable {
        let chord: ChordSuggest.Chord
        var id: [Int] { chord.pitchClasses }
    }
    @State private var chordComparison: ChordComparison?
    @State private var inversionChoice: ChordSuggest.Inversion = .root
    /// Quantize's swing, kept on this device: 0, 0.25, 0.5 or 0.75.
    @AppStorage(PianoRoll.swingKey) private var swing = 0.0
    /// The last Idea on the chosen notes, so Again can replace it with the next seed's.
    @State private var lastIdea: NoteIdea?

    nonisolated static let swingKey = "pianoRoll.quantizeSwing"
    /// The steps Quantize and VoiceOver count in: the magnet's, or a sixteenth with it off.
    private var step: Tick { grid > 0 ? grid : NoteEditing.freeNoteLength }

    private var rowHeight: CGFloat { baseRowHeight * CGFloat(canvas.scale.y) }
    private var pointsPerSixteenth: CGFloat { Self.basePointsPerSixteenth * CGFloat(canvas.scale.x) }
    private var pointsPerTick: CGFloat { pointsPerSixteenth / 240 }
    private var gridWidth: CGFloat { CGFloat(clip.length) * pointsPerTick }
    private var gridHeight: CGFloat { CGFloat(Note.pitchRange.count) * rowHeight }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    keys
                    ScrollView(.horizontal) {
                        noteGrid
                    }
                    .canvasColumns(canvas)
                }
            }
            .canvasRows(canvas)
            .scrollDisabled(lassoOn)
            .background { canvas.observer(gutter: keyWidth) }
            .environment(canvas.contacts)
            .onAppear { proxy.scrollTo(72, anchor: .top) }   // C5 near the top: the middle octaves in view
        }
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                if let text = shownRevoiceNote { revoiceStatus(text) }
                if let first = clip.notes.first(where: { selected.contains($0.id) }) {
                    HStack(spacing: Theme.Space.s) {
                        if chosen.count > 1 {
                            Text("\(chosen.count) notes")
                                .font(Theme.Font.caption)
                            if clip.notes.contains(where: { selected.contains($0.id) && $0.velocity != first.velocity }) {
                                Text("Mixed velocities").font(Theme.Font.caption)
                            }
                        }
                        velocityField(first)
                    }
                }
                HStack(spacing: Theme.Space.s) {
                    chordMenu
                    timingMenu
                    selectionBar
                }
            }
            .padding(Theme.Space.m)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsNoteDetails, selected.count == 1, let note = clip.notes.first(where: { selected.contains($0.id) }) {
                HStack {
                    noteField("Pitch", note, \.pitch, Note.pitchRange)
                    noteField("Start", note, \.start, 0...max(0, Int(clip.length - note.length)))
                    noteField("Length", note, \.length, 1...max(1, Int(clip.length - note.start)))
                    Button("Done") { showsNoteDetails = false }
                }.padding(Theme.Space.s).background(Theme.Color.surface)
            }
        }
        .sheet(item: $chordComparison, onDismiss: stopAudition) { comparison in
            inversionSheet(comparison.chord)
        }
        // Delete, the arrows, Copy and Paste on a hardware keyboard; inside the pad's host, so the
        // keys stand still while it types.
        .background {
            NoteKeys(hasChosen: !chosen.isEmpty, canPaste: NoteClipboard.shared.source != nil,
                     delete: { deleteChosen() }, move: { moveChosen(steps: $0) },
                     resize: { resizeChosen(steps: $0) }, copy: { copyChosen() }, paste: { paste() })
        }
        // Velocity typed in opens Echoel's number pad at the editor's bottom edge.
        .numberPadHost()
    }

    /// A keyboard on its side: white keys in the light text colour, black keys as shorter black
    /// bars over them, as on an instrument — the two told apart by shade and by length (device
    /// video 10021 showed only grey bars). Each C is named.
    private var keys: some View {
        VStack(spacing: 0) {
            ForEach(Note.pitchRange.reversed(), id: \.self) { pitch in
                key(pitch)
            }
        }
    }

    private func key(_ pitch: Int) -> some View {
        let black = NoteEditing.isBlackKey(pitch)
        let mark = store.project.context.keyMark(of: pitch)
        return ZStack(alignment: .leading) {
            Rectangle().fill(Theme.Color.keyWhite)
            if black {
                Rectangle()
                    .fill(Theme.Color.keyBlack)
                    .frame(width: keyWidth * 0.6)
            }
            HStack(spacing: Theme.Space.xs) {
                Spacer(minLength: 0)
                if pitch % 12 == 0 {
                    Text(NoteEditing.name(of: pitch))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.keyLabel)
                }
                keyMarkDot(mark)
            }
            .padding(.trailing, Theme.Space.xs)
        }
        .frame(width: keyWidth, height: rowHeight)
        // The line between two white keys: under B (above C) and under E (above F) a full key
        // ends; elsewhere a black key sits between them.
        .overlay(alignment: .bottom) {
            if pitch % 12 == 0 || pitch % 12 == 5 {
                Rectangle().fill(Theme.Color.textSecondary).frame(height: Theme.Space.hairline)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !canvas.contacts.blocksEdits { audition(pitch, StepEditing.normalVelocity) } }
        .id(pitch)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NoteEditing.name(of: pitch))
        .accessibilityHint("Preview this pitch.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { audition(pitch, StepEditing.normalVelocity) }
    }

    private var noteGrid: some View {
        let meter = store.project.clipMeter(clip.id)
        // Two or more chosen notes move together when one of them is dragged.
        let together = clip.notes.filter { selected.contains($0.id) }
        return ZStack(alignment: .topLeading) {
            gridCanvas
            ForEach(clip.notes) { note in
                NoteBlock(note: note, clip: clip, color: color, grid: grid, meter: meter,
                          pointsPerTick: pointsPerTick, rowHeight: rowHeight, preview: $preview,
                          isSelected: selected.contains(note.id), select: { audition(note.pitch, note.velocity); choose(note.id) },
                          group: together.count > 1 && selected.contains(note.id) ? together : [])
                    // VoiceOver reads the notes in time, a chord from its lowest note, after the grid.
                    .accessibilitySortPriority(-(Double(note.start) * 128 + Double(note.pitch)))
            }
        }
        .overlay(alignment: .topLeading) { ClipPlayheadLine(clip: clip.id, pointsPerTick: pointsPerTick) }
        .frame(width: gridWidth, height: gridHeight, alignment: .topLeading)
        .overlay {
            if lassoOn { lassoSurface }
        }
        .coordinateSpace(.named(NoteBlock.gridSpace))
        .accessibilityElement(children: .contain)
    }

    private var lassoSurface: some View {
        Canvas { context, _ in
            guard let first = lasso.points.first else { return }
            var path = Path()
            path.move(to: CGPoint(x: first.x, y: first.y))
            for point in lasso.points.dropFirst() { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
            path.closeSubpath()
            context.fill(path, with: .color(color.opacity(0.18)), style: FillStyle(eoFill: true))
            context.stroke(path, with: .color(Theme.Color.text), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        }
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 2)
            .updating($drawing) { _, active, _ in active = true }
            .onChanged { value in
                guard !canvas.contacts.blocksEdits else { lasso = NoteLasso(); return }
                if lasso.points.isEmpty { lasso.append(.init(x: value.startLocation.x, y: value.startLocation.y)) }
                lasso.append(.init(x: value.location.x, y: value.location.y))
            }
            .onEnded { value in
                defer { lasso = NoteLasso() }
                guard !canvas.contacts.blocksEdits else { return }
                lasso.append(.init(x: value.location.x, y: value.location.y))
                guard let group = lasso.selection(in: clip.notes, frame: { note in
                    NoteLasso.Bounds(x: CGFloat(note.start) * pointsPerTick,
                           y: CGFloat(Note.pitchRange.upperBound - note.pitch) * rowHeight,
                           width: max(NoteBlock.minimumWidth, CGFloat(note.length) * pointsPerTick), height: rowHeight - 1)
                }) else { return }
                selected = addsToSelection ? selected.union(group) : group
                announce("\(selected.count) notes chosen.")
            })
        .onChange(of: drawing) { _, active in if !active { lasso = NoteLasso() } }
        .onDisappear { lasso = NoteLasso() }
        .accessibilityHidden(true)
    }

    /// The grid a finger taps to add a note. VoiceOver's double tap there is Add Note — never a
    /// tap in the middle of the grid, which would add or remove a note no one chose (B1).
    private var gridCanvas: some View {
        Canvas { context, size in drawGrid(in: &context, size: size) }
            .frame(width: gridWidth, height: gridHeight)
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard !canvas.contacts.blocksEdits else { return }
                selected = []
                addsToSelection = false
                tap(at: location)
            }
            .accessibilityLabel("Note Grid")
            .accessibilityValue(noteCount)
            .accessibilityHint("Adds a note one step after the last one.")
            .accessibilityAction { addNote() }
            .accessibilityAction(named: "Add Note") { addNote() }
            .accessibilitySortPriority(1)
            .canvasZoomActions(canvas)
    }

    private var noteCount: String {
        clip.notes.count == 1 ? "1 note" : "\(clip.notes.count) notes"
    }

    /// Lasso is reachable before any note is selected. Select More also works one note at a time.
    @ViewBuilder private var selectionBar: some View {
        let notes = clip.notes.filter { selected.contains($0.id) }
        if !clip.notes.isEmpty {
            Button("Lasso", systemImage: "lasso") { lassoOn.toggle() }
                .buttonStyle(ToolButtonStyle(isActive: lassoOn))
                .labelStyle(.iconOnly)
                .accessibilityValue(lassoOn ? "On" : "Off")
                .accessibilityHint("Draw around notes with one finger. Turn off to draw or move notes.")
        }
        if let first = notes.first {
            Button("Select More", systemImage: "plus.circle") { addsToSelection.toggle() }
                .buttonStyle(ToolButtonStyle(isActive: addsToSelection))
                .labelStyle(.iconOnly)
                .accessibilityLabel("Select More")
                .accessibilityValue(addsToSelection ? "On" : "Off")
                .accessibilityHint("While on, a tap on a note adds it to the chosen notes or takes it out.")
            Button(notes.count == 1 ? "Delete Note" : "Delete \(notes.count) Notes", systemImage: "trash",
                   role: .destructive) {
                deleteChosen()
            }
            .buttonStyle(ToolButtonStyle())
            selectionEdits(notes)
        } else if !clip.notes.isEmpty {
            Button("Select All", systemImage: "checkmark.circle") {
                selected = Set(clip.notes.map(\.id))
                announce("All \(clip.notes.count) notes chosen.")
            }
            .buttonStyle(ToolButtonStyle())
            .labelStyle(.iconOnly)
            .accessibilityLabel("Select All")
            .keyboardShortcut("a", modifiers: .command)
        }
    }

    /// The chosen notes moved a semitone or an octave, copied right after themselves, or joined
    /// legato: each one undo step, whole or not at all (`NoteSelection`).
    @ViewBuilder private func selectionEdits(_ notes: [Note]) -> some View {
        // One menu, so the bar still fits a phone held upright beside the chord and timing menus.
        Menu {
            if notes.count == 1, let note = notes.first {
                Button("Edit Pitch and Timing") { showsNoteDetails = true }
            }
            Menu(notes.count == 1 ? "Repeat within Note" : "Repeat Each Note") {
                ForEach(2...8, id: \.self) { count in
                    Button("\(count) hits") {
                        guard let commands = NoteSelection.repeated(notes, count: count, in: clip) else { return }
                        do { try store.perform(commands, title: "Repeat Notes") }
                        catch { announce("The notes could not be repeated.", urgent: true) }
                    }.disabled(notes.contains { Tick(count) > $0.length })
                }
            }
            Section("Transpose") {
                Button("Up an Octave", systemImage: "arrow.up.to.line") { transpose(notes, by: 12) }
                Button("Up a Semitone", systemImage: "arrow.up") { transpose(notes, by: 1) }
                    .keyboardShortcut(.upArrow, modifiers: .option)
                Button("Down a Semitone", systemImage: "arrow.down") { transpose(notes, by: -1) }
                    .keyboardShortcut(.downArrow, modifiers: .option)
                Button("Down an Octave", systemImage: "arrow.down.to.line") { transpose(notes, by: -12) }
            }
            Button(notes.count == 1 ? "Duplicate Note" : "Duplicate \(notes.count) Notes", systemImage: "plus.square.on.square") {
                duplicate(notes)
            }
            .keyboardShortcut("d", modifiers: .command)
            if notes.count > 1 {
                Button("Legato", systemImage: "arrow.right.to.line") { legato(notes) }
            }
            Menu("Idea", systemImage: "dice") {
                Button("New Pitches") { rollIdea(.pitch, on: notes) }
                Button("New Rhythm") { rollIdea(.rhythm, on: notes) }
                Button("New Pitches and Rhythm") { rollIdea(.both, on: notes) }
                if let idea = lastIdea, idea.stands(in: clip, selection: notes) {
                    Button("Again (Idea \(idea.seed &+ 1))", systemImage: "arrow.clockwise") { rollAgain(idea) }
                }
            }
        } label: {
            Label("Edit Notes", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .labelStyle(.iconOnly)
        .accessibilityLabel("Edit Notes")
        .accessibilityHint("Transpose, duplicate, join or roll an idea for the chosen notes.")
    }

    private func transpose(_ notes: [Note], by semitones: Int) {
        guard let moved = NoteSelection.transposed(notes, by: semitones) else {
            announce("Not moved: a note would leave the keyboard.", urgent: true)
            return
        }
        do {
            try store.perform([.updateNotes(clip.id, moved)], title: "Transpose")
            announce(semitones > 0 ? "Moved up." : "Moved down.")
        } catch {
            announce("The notes could not be moved.", urgent: true)
        }
    }

    /// The chosen notes, in the clip's order.
    private var chosenNotes: [Note] { clip.notes.filter { selected.contains($0.id) } }

    /// Removes the chosen notes, one undo step, and chooses none (Delete Note, or the Delete key).
    private func deleteChosen() {
        let notes = chosenNotes
        guard let first = notes.first else { return }
        do {
            try store.perform(.removeNotes(clip.id, notes.map(\.id)))
            announce(notes.count == 1 ? "\(NoteEditing.name(of: first.pitch)) deleted."
                     : "\(notes.count) notes deleted.")
        } catch {
            announce(notes.count == 1 ? "The note could not be deleted." : "The notes could not be deleted.",
                     urgent: true)
        }
        selected = []
        addsToSelection = false
    }

    /// The chosen notes `steps` of the magnet's step later (earlier when negative), one undo step
    /// per key press (← and →).
    private func moveChosen(steps: Int) {
        let notes = chosenNotes
        guard !notes.isEmpty else { return }
        guard let moved = NoteSelection.moved(notes, by: Tick(steps) * step, in: clip) else {
            announce(steps < 0 ? "Not moved: a note would start before the clip." : "Not moved: a note would end past the clip.",
                     urgent: true)
            return
        }
        do {
            try store.perform([.updateNotes(clip.id, moved)], title: "Move Notes")
            announce(steps < 0 ? "Moved earlier." : "Moved later.")
        } catch {
            announce("The notes could not be moved.", urgent: true)
        }
    }

    /// The chosen notes `steps` of the magnet's step longer (shorter when negative), one undo step
    /// per key press (⇧← and ⇧→).
    private func resizeChosen(steps: Int) {
        let notes = chosenNotes
        guard !notes.isEmpty else { return }
        guard let resized = NoteSelection.lengthened(notes, by: Tick(steps) * step, in: clip) else {
            announce(steps < 0 ? "Not shortened: a note would have no length left." : "Not lengthened: a note would end past the clip.",
                     urgent: true)
            return
        }
        do {
            try store.perform([.updateNotes(clip.id, resized)], title: steps < 0 ? "Shorten Notes" : "Lengthen Notes")
            announce(steps < 0 ? "Shorter." : "Longer.")
        } catch {
            announce("The notes could not be changed.", urgent: true)
        }
    }

    /// ⌘C: the chosen notes to the app's own clipboard (`NoteClipboard`).
    private func copyChosen() {
        let notes = chosenNotes
        guard !notes.isEmpty else { return }
        NoteClipboard.shared.hold(notes, from: clip.id)
        announce(notes.count == 1 ? "Note copied." : "\(notes.count) notes copied.")
    }

    /// ⌘V: the copied notes into this clip, right after themselves in the clip they came from and
    /// at the same places in another (`NoteSelection.pasted`), one undo step. The pasted notes are
    /// chosen and become what the next paste copies, so pasting again goes on after them.
    private func paste() {
        let board = NoteClipboard.shared
        guard let source = board.source else { return }
        guard let copies = NoteSelection.pasted(board.notes, from: source, in: clip) else {
            announce("Not pasted: the notes do not fit in this clip. Make the clip longer first.", urgent: true)
            return
        }
        do {
            try store.perform([.addNotes(clip.id, copies)], title: "Paste Notes")
            selected = Set(copies.map(\.id))
            board.hold(copies, from: clip.id)
            announce(copies.count == 1 ? "Note pasted." : "\(copies.count) notes pasted.")
        } catch {
            announce("The notes could not be pasted.", urgent: true)
        }
    }

    private func duplicate(_ notes: [Note]) {
        guard let copies = NoteSelection.duplicated(notes, in: clip) else {
            announce("Not copied: there is no room after the notes in this clip. Make the clip longer first.", urgent: true)
            return
        }
        do {
            try store.perform([.addNotes(clip.id, copies)], title: "Duplicate Notes")
            selected = Set(copies.map(\.id))
            announce(copies.count == 1 ? "Note copied after it." : "\(copies.count) notes copied after them.")
        } catch {
            announce("The notes could not be copied.", urgent: true)
        }
    }

    /// Idea: the chosen notes with new pitches from the song's scale, a new rhythm on the magnet's
    /// steps, or both, from a numbered seed (`NoteDice`); one undo step back to what was there.
    private func rollIdea(_ part: NoteDice.Part, on notes: [Note]) {
        let idea = NoteIdea(part: part, seed: UInt64.random(in: 1...9_999), original: notes,
                            undoKey: "noteIdea.\(UUID().uuidString)")
        roll(idea)
    }

    /// Again: the last idea's notes as they were, rolled with the next seed, in place of the last
    /// idea inside the same undo step.
    private func rollAgain(_ idea: NoteIdea) {
        var next = idea
        next.seed &+= 1
        roll(next)
    }

    private func roll(_ idea: NoteIdea) {
        guard let rolled = NoteDice.rolled(idea.original, part: idea.part, seed: idea.seed,
                                           context: store.project.context, step: step, in: clip) else {
            announce(idea.part == .pitch ? "No other pitches fit these notes."
                     : "Not enough steps between these notes for a new rhythm.", urgent: true)
            return
        }
        do {
            try store.perform([.updateNotes(clip.id, rolled)], title: "Idea", coalescingKey: idea.undoKey)
            var done = idea
            done.result = rolled
            lastIdea = done
            announce("Idea \(idea.seed).")
        } catch {
            announce("The idea could not be applied.", urgent: true)
        }
    }

    private func legato(_ notes: [Note]) {
        guard let joined = NoteSelection.legato(notes) else {
            announce("Already legato.")
            return
        }
        do {
            try store.perform([.updateNotes(clip.id, joined)], title: "Legato")
            announce("Legato.")
        } catch {
            announce("The notes could not be joined.", urgent: true)
        }
    }

    /// A tap on a note: the only chosen note, or with Select More on, in or out of the chosen ones.
    private func choose(_ id: NoteID) {
        guard addsToSelection else {
            selected = [id]
            return
        }
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
        let count = chosen.count
        announce(count == 1 ? "1 note chosen." : "\(count) notes chosen.")
    }

    private func noteField<T: BinaryInteger>(_ title: String, _ note: Note, _ field: WritableKeyPath<Note, T>,
                                             _ range: ClosedRange<Int>) -> some View {
        SettingField(title: title, value: Int(note[keyPath: field]), range: range, standard: Int(note[keyPath: field]),
                     commit: { value in
                         guard var current = store.project.clip(clip.id)?.notes.first(where: { $0.id == note.id }),
                               let exact = T(exactly: value) else { return }
                         current[keyPath: field] = exact
                         do {
                             try store.perform(.updateNotes(clip.id, [current]), coalescingKey: "note.\(title).\(note.id)")
                             if title == "Pitch" { audition(current.pitch, current.velocity) }
                         } catch { announce("That value is outside the clip.", urgent: true) }
                     }, ended: { store.endGesture() })
    }

    private func velocityField(_ first: Note) -> some View {
        let ids = chosen
        return SettingField(title: "Velocity", value: first.velocity, range: Note.velocityRange, standard: 100, canvasContacts: canvas.contacts,
                            commit: { velocity in
                                guard let current = store.project.clip(clip.id),
                                      let edit = NoteSelection.velocity(velocity, ids: ids, in: current) else { return }
                                do { try store.perform(edit, coalescingKey: "notes.velocity.\(clip.id)") }
                                catch { announce("Velocity could not be changed.", urgent: true) }
                            }, ended: { store.endGesture() })
            .frame(width: 112)
            .accessibilityHint("Sets the velocity of all \(ids.count) chosen notes.")
    }

    /// The magnet Quantize uses: the chosen one, a sixteenth with it off.
    private var quantizeSnap: SnapGrid { snap == .off ? .sixteenth : snap }

    /// Quantize and Humanize, on the chosen note or, with none chosen, on every note of the clip.
    /// Each is one undo step; Humanize draws a new seed each time and redo replays its notes. The
    /// button says Quantize, as its first section and Learn do (`StudioPlace.quantize`); it said
    /// "Timing" until the simplify audit of 2026-11-27 (SIMP-10b: one word per function).
    private var timingMenu: some View {
        Menu {
            Section("Quantize to \(quantizeSnap.title)") {
                ForEach([1.0, 0.75, 0.5, 0.25], id: \.self) { strength in
                    Button("Quantize \(Int(strength * 100)) %") { quantize(strength: strength) }
                }
                Picker("Swing", selection: $swing) {
                    ForEach([0.0, 0.25, 0.5, 0.75], id: \.self) { Text("\(Int($0 * 100)) %").tag($0) }
                }
                .pickerStyle(.menu)
            }
            Section("Humanize") {
                Button("Humanize Light") { humanize(timing: 10, velocity: 6) }
                Button("Humanize Medium") { humanize(timing: 30, velocity: 12) }
                Button("Humanize Strong") { humanize(timing: 60, velocity: 24) }
            }
        } label: {
            Label(StudioPlace.quantize.title, systemImage: "metronome")
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(StudioPlace.quantize.title)
        .accessibilityHint(chosen.isEmpty ? "Quantize or humanize every note." : "Quantize or humanize the chosen notes.")
    }

    /// Chords that fit next, best first (ECHOELTOOLS D5): ranked by harmonic function in the song's
    /// key, without a model. A pick places the chord after the last note, one bar long; nothing is
    /// written until one is picked. A borrowed chord names the notes it brings from outside the scale.
    private var chordMenu: some View {
        let context = store.project.context
        let place = ChordSuggest.position(in: clip, context: context)
        let chords = Array(ChordSuggest.ranked(after: place.previous, sounding: place.sounding, in: context)
            .prefix(Self.suggestedChords))
        return Menu {
            if chords.isEmpty {
                Text("Set a key and scale in the Song menu to get chord suggestions.")
            } else if place.start >= clip.length {
                Text("No room after the last note.")
            } else {
                Section(place.previous.map { "After \($0.name)" } ?? "To open") {
                    ForEach(chords, id: \.pitchClasses) { chord in
                        Button(chordTitle(chord, in: context)) { insert(chord) }
                    }
                    Menu("Compare Inversions") {
                        ForEach(chords, id: \.pitchClasses) { chord in
                            Button(chordTitle(chord, in: context)) {
                                inversionChoice = .root
                                chordComparison = ChordComparison(chord: chord)
                            }
                        }
                    }
                }
            }
            Section("Your chords — three or more notes together") {
                Button("Revoice by Octaves") { revoice() }
                voicingMenu
                strumMenu
            }
        } label: {
            Label("Chords", systemImage: "pianokeys")
        }
        .menuStyle(.button)
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel("Chords")
        .accessibilityHint("Suggests chords that fit after the last note, or revoices or strums your chords.")
    }

    private static let suggestedChords = 6

    private func inversionSheet(_ chord: ChordSuggest.Chord) -> some View {
        let context = store.project.context
        let current = store.project.clip(clip.id)
        let place = current.map { ChordSuggest.position(in: $0, context: context) }
        let hasRoom = current.map { target in place.map { $0.start < target.length } ?? false } ?? false
        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(chordTitle(chord, in: context))
                    .font(.title2)
                    .accessibilityAddTraits(.isHeader)
                Text(canAuditionChord
                     ? "Tap a voicing to hear and select it. Only Insert adds notes."
                     : "To hear the choices, stop the transport and turn on Hear Notes.")
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(ChordSuggest.Inversion.allCases) { choice in
                    if let place, let pitches = ChordSuggest.inversion(choice, of: chord, after: place.sounding) {
                        let bass = pitches.first.flatMap { chord.spelledTone($0) }
                        let bassName = bass.map { NoteNaming.english.name(of: $0) }
                        let bassSpoken = bass.map { NoteNaming.english.spokenName(of: $0) }
                        Button {
                            inversionChoice = choice
                            auditionChord(pitches)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(choice.title)
                                    if let bassName { Text("Bass: \(bassName)").font(.caption) }
                                }
                                Spacer()
                                Image(systemName: inversionChoice == choice ? "checkmark.circle.fill" : "speaker.wave.2")
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(choice.title)
                        .accessibilityValue(bassSpoken.map { "Bass: \($0)" } ?? "")
                        .accessibilityHint(canAuditionChord ? "Previews and selects this voicing." : "Selects this voicing.")
                        .accessibilityAddTraits(inversionChoice == choice ? .isSelected : [])
                    }
                }
                if !hasRoom { Text("No room after the last note.").font(.caption) }
                Button("Insert \(inversionChoice.title)") {
                    stopAudition()
                    if insert(chord, inversion: inversionChoice) { chordComparison = nil }
                }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
                .disabled(!hasRoom)
                Button("Close") { chordComparison = nil }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
            .padding(Theme.Space.m)
        }
    }

    /// Strum: the chords' notes one after another, lowest first (down) or highest first (up), over
    /// a 1/128, 1/64 or 1/32 note; each note still ends where it ended (`Strum`). On the chosen
    /// note's chord, or with none chosen, on every chord. One undo step; Together undoes the spread.
    private var strumMenu: some View {
        Menu("Strum") {
            Section("Down, lowest note first") {
                ForEach(Self.strumSpans, id: \.self) { span in
                    Button("Down \(Self.strumName(span))") { strum(.down, span: span) }
                }
            }
            Section("Up, highest note first") {
                ForEach(Self.strumSpans, id: \.self) { span in
                    Button("Up \(Self.strumName(span))") { strum(.up, span: span) }
                }
            }
            Button("Together") { strum(.down, span: 0) }
        }
        .accessibilityHint(chosen.isEmpty ? "Spreads every chord of this clip." : "Spreads the chosen note's chord.")
    }

    /// One note of each chord moved by an octave, as a player re-voices it (`ChordVoicing`): on the
    /// chosen note's chord, or with none chosen, on every chord. One undo step each.
    private var voicingMenu: some View {
        Menu("Voicing") {
            ForEach(ChordVoicing.Kind.allCases, id: \.self) { kind in
                Button(kind.title) { voice(kind) }
            }
        }
        .accessibilityHint(chosen.isEmpty ? "Re-voices every chord of this clip." : "Re-voices the chosen note's chord.")
    }

    private func voice(_ kind: ChordVoicing.Kind) {
        let result = ChordVoicing.voiced(clip, chosen: chosen, kind: kind)
        let text = ChordVoicing.message(result, kind: kind)
        guard let command = result.command else { return announce(text) }
        do {
            try store.perform([command], title: kind.title)
            announce(text)
        } catch {
            announce("The chords could not be re-voiced.", urgent: true)
        }
    }

    /// A 1/128, a 1/64 and a 1/32 note.
    private static let strumSpans: [Tick] = [MusicalTime.ticksPerQuarter / 32, MusicalTime.ticksPerQuarter / 16,
                                             Strum.maximumSpan]

    private static func strumName(_ span: Tick) -> String {
        switch span {
        case ..<(MusicalTime.ticksPerQuarter / 16): "Tight"
        case ..<Strum.maximumSpan: "Medium"
        default: "Wide"
        }
    }

    private func strum(_ direction: Strum.Direction, span: Tick) {
        let result = Strum.strummed(clip, chosen: chosen, direction: direction, span: span)
        let text = Strum.message(result, direction: direction, span: span)
        guard let command = result.command else { return announce(text) }
        do {
            try store.perform([command], title: "Strum")
            announce(text)
        } catch {
            announce("The chords could not be strummed.", urgent: true)
        }
    }

    /// The last Revoice's words while the clip holds the notes it left (one comparison, which
    /// stops at the first note that differs).
    private var shownRevoiceNote: String? {
        guard let revoiceNote, revoiceNote.notes == clip.notes else { return nil }
        return revoiceNote.text
    }

    private func revoiceStatus(_ text: String) -> some View {
        Text(text)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.text)
            .multilineTextAlignment(.trailing)
            .padding(.horizontal, Theme.Space.s)
            .padding(.vertical, Theme.Space.xs)
            .background(Theme.Color.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(Theme.Color.border, lineWidth: 1))
            .frame(maxWidth: 320, alignment: .trailing)
            .allowsHitTesting(false)   // the notes under it stay at hand
    }

    /// Revoice: the upper notes of the chords in this clip moved by octaves so the voices travel
    /// as few semitones as the placements allow (`Revoice`); one undo step.
    private func revoice() {
        let result = Revoice.revoiced(clip)
        let text = Revoice.message(result)
        guard let command = result.command else {
            revoiceNote = (text, clip.notes)
            return announce(text)
        }
        do {
            try store.perform([command], title: "Revoice")
            revoiceNote = (text, store.project.clip(clip.id)?.notes ?? [])
            announce(text)
        } catch {
            revoiceNote = nil
            announce("The chords could not be revoiced.", urgent: true)
        }
    }

    /// "D♭ — borrowed, D♭ outside the scale": the notes a borrowed chord brings, spelled as the
    /// chord and its name spell them (`ChordSuggest.outsideNames`), so one line never writes a
    /// pitch two ways.
    private func chordTitle(_ chord: ChordSuggest.Chord, in context: MusicalContext) -> String {
        let outside = ChordSuggest.outsideNames(of: chord, in: context)
        return outside.isEmpty ? chord.name : "\(chord.name) — borrowed, \(outside.joined(separator: " ")) outside the scale"
    }

    @discardableResult
    private func insert(_ chord: ChordSuggest.Chord, inversion: ChordSuggest.Inversion? = nil) -> Bool {
        let context = store.project.context
        guard let current = store.project.clip(clip.id) else {
            announce("This clip was deleted.", urgent: true)
            return false
        }
        let meter = store.project.clipMeter(current.id)
        let start = ChordSuggest.position(in: current, context: context).start
        guard let command = ChordSuggest.insert(chord, in: current, context: context,
                                                length: meter.ticksPerBar(at: start), inversion: inversion) else {
            announce("No room after the last note.")
            return false
        }
        do {
            try store.perform([command], title: "Chord")
            let place = NoteEditing.spokenPosition(start, meter: meter, grid: NoteEditing.spokenStep(for: grid))
            announce("Added \(chord.name), \(place).")
            return true
        } catch {
            announce("The chord could not be added.", urgent: true)
            return false
        }
    }

    /// The chosen notes the clip still holds.
    private var chosen: Set<NoteID> {
        Set(clip.notes.lazy.map(\.id).filter { selected.contains($0) })
    }

    private var scope: String {
        switch chosen.count {
        case 0: "All notes"
        case 1: "The note"
        default: "The \(chosen.count) notes"
        }
    }

    private func quantize(strength: Double) {
        let meter = store.project.clipMeter(clip.id)
        guard let command = NoteTiming.quantized(clip, chosen: chosen, snap: quantizeSnap, meter: meter,
                                                 strength: strength, swing: swing) else {
            return announce("\(scope) already on the grid.")
        }
        do {
            try store.perform([command], title: "Quantize")
            announce("\(scope) quantized to \(quantizeSnap.spokenTitle).")
        } catch {
            announce("The notes could not be quantized.", urgent: true)
        }
    }

    private func humanize(timing: Tick, velocity: Int) {
        let seed = UInt64.random(in: .min ... .max)
        guard let command = NoteTiming.humanized(clip, chosen: chosen, timing: timing, velocity: velocity, seed: seed) else {
            return announce("No notes to humanize.")
        }
        do {
            try store.perform([command], title: "Humanize")
            announce("\(scope) humanized.")
        } catch {
            announce("The notes could not be humanized.", urgent: true)
        }
    }

    private func tap(at location: CGPoint) {
        let pitch = Note.pitchRange.upperBound - Int(location.y / rowHeight)
        let tick = Tick(location.x / pointsPerTick)
        if let hit = NoteEditing.note(in: clip, pitch: pitch, tick: tick) {
            audition(hit.pitch, hit.velocity)
            choose(hit.id)
            return
        }
        guard let command = NoteEditing.tap(in: clip, pitch: pitch, tick: tick, grid: grid),
              case .addNotes(_, let notes) = command, let note = notes.first else { return }
        do {
            try store.perform(command)
            selected = [note.id]
            audition(note.pitch, note.velocity)
        } catch { announce("The note could not be added.", urgent: true) }
    }

    /// Add Note: a note one grid step after the last one at its pitch (C4 at the start of an empty
    /// clip), said with its place; at the clip's end, said instead of silence.
    private func addNote() {
        guard let command = NoteEditing.addAfterLast(in: clip, grid: grid),
              case let .addNotes(_, notes) = command, let note = notes.first else {
            announce("No room after the last note.")
            return
        }
        do {
            try store.perform(command)
            selected = [note.id]
            audition(note.pitch, note.velocity)
            let place = NoteEditing.spokenPosition(note.start, meter: store.project.clipMeter(clip.id),
                                                   grid: NoteEditing.spokenStep(for: grid))
            announce("Added \(NoteEditing.name(of: note.pitch)), \(place).")
        } catch {
            announce("The note could not be added.", urgent: true)
        }
    }

    /// What an action did, for VoiceOver: its focus stays on the grid, so nothing else says it.
    /// Said the app's one way (`Theme.Accessibility`); a failure urgently.
    private func announce(_ text: String, urgent: Bool = false) {
        Theme.Accessibility.announce(Announcement(text, priority: urgent ? .urgent : .normal))
    }

    /// The key's place in the song's key on the side keyboard, as the play keys mark it: a filled
    /// dot for the root, a ring for another tone of the scale — told apart by shape, not by colour.
    /// A chromatic song marks nothing (`MusicalContext.keyMark`).
    @ViewBuilder private func keyMarkDot(_ mark: KeyMark) -> some View {
        switch mark {
        case .root: Circle().fill(Theme.Color.keyLabel).frame(width: 6, height: 6)
        case .scaleTone: Circle().stroke(Theme.Color.keyLabel, lineWidth: 1.2).frame(width: 5, height: 5)
        case .unmarked: EmptyView()
        }
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        for pitch in Note.pitchRange where NoteEditing.isBlackKey(pitch) {
            let y = CGFloat(Note.pitchRange.upperBound - pitch) * rowHeight
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: rowHeight)), with: .color(Theme.Color.surface))
        }
        // The rows of the song's scale lit a little, its root's a little more, so a note outside
        // the key shows where it sits; the keyboard's dots say the same by shape.
        let songKey = store.project.context
        for pitch in Note.pitchRange {
            let opacity: Double
            switch songKey.keyMark(of: pitch) {
            case .root: opacity = 0.14
            case .scaleTone: opacity = 0.06
            case .unmarked: continue
            }
            let y = CGFloat(Note.pitchRange.upperBound - pitch) * rowHeight
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: rowHeight)),
                         with: .color(Theme.Color.accent.opacity(opacity)))
        }
        for pitch in Note.pitchRange where pitch % 12 == 0 {
            let y = CGFloat(Note.pitchRange.upperBound - pitch + 1) * rowHeight
            context.fill(Path(CGRect(x: 0, y: y - 1, width: size.width, height: 1)), with: .color(Theme.Color.border))
        }
        // Bar and beat lines of the clip's own meter: the song's from where the clip is placed.
        let meter = store.project.clipMeter(clip.id)
        var tick: Tick = 0
        // The magnet's lines (a sixteenth's with it off), thinned to at least 4 pt apart.
        var lineStep = Swift.max(step, 1)
        while CGFloat(lineStep) * pointsPerTick < 4 { lineStep *= 2 }
        while tick <= clip.length {
            let x = CGFloat(tick) * pointsPerTick
            let color = meter.isBarLine(tick) ? Theme.Color.textTertiary
                : (meter.beatStart(at: tick) == tick ? Theme.Color.border : Theme.Color.surfaceRaised)
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(color))
            tick += lineStep
        }
    }
}

/// One note: a block in its pitch's light (`ToneLight.noteFill`, the colour the Field and the
/// lamp give that pitch), muted, brighter with velocity, outlined in the track colour, and named
/// where it has room — colour is never the only cue. A tap chooses it (outlined in
/// the accent), a double tap removes it, dragging moves it, dragging the right edge resizes it.
/// Its VoiceOver actions edit it in steps of a named size and say the result; VoiceOver's own
/// double tap chooses it, as a tap does, and never removes it.
struct NoteBlock: View {
    @Environment(ArrangeContacts.self) private var contacts
    @Environment(ProjectStore.self) private var store
    let note: Note
    let clip: Clip
    let color: Color
    let grid: Tick
    /// The clip's meter (`Project.clipMeter`), for saying where the note is in bars and beats.
    let meter: MeterMap
    let pointsPerTick: CGFloat
    let rowHeight: CGFloat
    @Binding var preview: [NoteID: Note]
    var isSelected = false
    var select: () -> Void = {}
    /// The chosen notes this one moves with, itself among them; empty when it moves alone.
    var group: [Note] = []

    @GestureState private var dragging = false

    /// The right edge a drag lengthens or shortens by; never more than half the note
    /// (`NoteEditing.dragTakesTheEnd`), so a short note still moves from its body.
    private static let edgeWidth: CGFloat = 22
    fileprivate static let minimumWidth: CGFloat = 6
    /// The least room a block needs to show its name.
    private static let labelWidth: CGFloat = 30
    private static let labelRowHeight: CGFloat = 16
    static let gridSpace = "pianoRoll.grid"

    var body: some View {
        spoken(block)
            .onChange(of: dragging) { _, active in if !active { preview.removeAll() } }
            .onChange(of: contacts.blocksEdits) { _, blocked in if blocked && !preview.isEmpty { preview.removeAll() } }
    }

    private var block: some View {
        let drawn = preview[note.id] ?? note
        let width = Swift.max(CGFloat(drawn.length) * pointsPerTick, Self.minimumWidth)
        let tint = ToneLight.noteFill(forToneHz: ToneLight.hertz(ofPitch: note.pitch,
                                                                 concertPitch: store.project.context.concertPitch),
                                      velocity: note.velocity)
        return RoundedRectangle(cornerRadius: Theme.Radius.small)
            .fill(Theme.Color.linear(tint))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.small)
                    .stroke(isSelected ? Theme.Color.accent : color, lineWidth: isSelected ? 2 : 1)
            )
            .overlay(alignment: .leading) {
                if width >= Self.labelWidth && rowHeight >= Self.labelRowHeight {
                    // Black or white, whichever reads on this fill (at least 4.5:1, ToneLightTests).
                    Text(NoteEditing.name(of: drawn.pitch))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.linear(ToneLight.label(on: tint)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.leading, Theme.Space.xs)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .trailing) {
                // The resize handle, visible so the edge is findable.
                Rectangle()
                    .fill(Theme.Color.background.opacity(0.35))
                    .frame(width: 2)
                    .padding(.vertical, Theme.Space.xxs)
                    .padding(.trailing, Theme.Space.xxs)
                    .accessibilityHidden(true)
            }
            .frame(width: width, height: rowHeight - 1)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if !contacts.blocksEdits { perform(.removeNotes(clip.id, [note.id])) } }
            .onTapGesture { if !contacts.blocksEdits { select() } }
            .highPriorityGesture(drag)
            .offset(x: CGFloat(drawn.start) * pointsPerTick,
                    y: CGFloat(Note.pitchRange.upperBound - drawn.pitch) * rowHeight)
    }

    /// The note for VoiceOver: its name, its place in bars and beats (never ticks, M4), and its
    /// actions. The explicit default action is what keeps VoiceOver's double tap from reaching
    /// the double-tap-to-delete gesture (the double-tap trap).
    private func spoken(_ content: some View) -> some View {
        content
            .accessibilityElement()
            .accessibilityLabel("\(NoteEditing.name(of: note.pitch)) Note")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityValue(NoteEditing.spokenDetails(of: note, meter: meter, grid: NoteEditing.spokenStep(for: grid)))
            .accessibilityAction { choose() }
            .accessibilityAction(named: "Up a Semitone") { nudge(semitones: 1) }
            .accessibilityAction(named: "Down a Semitone") { nudge(semitones: -1) }
            .accessibilityAction(named: "Up an Octave") { nudge(semitones: 12) }
            .accessibilityAction(named: "Down an Octave") { nudge(semitones: -12) }
            .accessibilityAction(named: "Later by One Step") { nudge(ticks: step) }
            .accessibilityAction(named: "Earlier by One Step") { nudge(ticks: -step) }
            .accessibilityAction(named: "Later by One Bar") { nudge(ticks: bar) }
            .accessibilityAction(named: "Earlier by One Bar") { nudge(ticks: -bar) }
            .accessibilityAction(named: "Longer by One Step") { resize(steps: 1) }
            .accessibilityAction(named: "Shorter by One Step") { resize(steps: -1) }
            .accessibilityAction(named: "Delete") { delete() }
    }

    private var name: String { NoteEditing.name(of: note.pitch) }

    /// A step of the note's actions: the magnet's, or a sixteenth with it off.
    private var step: Tick { grid > 0 ? grid : NoteEditing.freeNoteLength }

    /// One bar of the meter where the note starts.
    private var bar: Tick { meter.ticksPerBar(at: note.start) }

    /// Keep a move or resize in the editor until the finger lifts. A second contact drops
    /// the preview without issuing a command or creating an undo entry.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.gridSpace))
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard !contacts.blocksEdits else { return }
                preview = Dictionary(uniqueKeysWithValues: moved(value).map { ($0.id, $0) })
            }
            .onEnded { value in
                preview.removeAll()
                guard !contacts.blocksEdits else { return }
                let changes = moved(value)
                if changes.contains(where: { changed in clip.notes.first { $0.id == changed.id } != changed }) {
                    perform(.updateNotes(clip.id, changes))
                }
            }
    }

    private func moved(_ value: DragGesture.Value) -> [Note] {
        let ticks = Tick(value.translation.width / pointsPerTick)
        if NoteEditing.dragTakesTheEnd(of: note, startX: Double(value.startLocation.x),
                                       pointsPerTick: Double(pointsPerTick), edgeWidth: Double(Self.edgeWidth),
                                       minimumWidth: Double(Self.minimumWidth)) {
            return [NoteEditing.resized(note, toEnd: note.start + note.length + ticks, grid: grid, in: clip)]
        }
        let semitones = -Int((value.translation.height / rowHeight).rounded())
        if group.isEmpty { return [NoteEditing.moved(note, byTicks: ticks, semitones: semitones, grid: grid, in: clip)] }
        return NoteEditing.movedTogether(group, leader: note, byTicks: ticks, semitones: semitones, grid: grid, in: clip)
    }

    /// VoiceOver's double tap: chosen, as by a tap, so Delete Note appears.
    /// Already chosen, the editor announces the new count itself (Select More takes it out).
    private func choose() {
        let wasChosen = isSelected
        select()
        if !wasChosen { announce("\(name) selected.") }
    }

    /// Exactly a semitone, an octave, a step or a bar — or, where that would leave the keyboard or
    /// the clip, nothing, and the reason said (`NoteEditing.nudged`).
    private func nudge(semitones: Int = 0, ticks: Tick = 0) {
        guard let moved = NoteEditing.nudged(note, byTicks: ticks, semitones: semitones, in: clip) else {
            if semitones != 0 {
                announce(semitones > 0 ? "Top of the keyboard." : "Bottom of the keyboard.")
            } else {
                announce(ticks > 0 ? "End of the clip." : "Start of the clip.")
            }
            return
        }
        guard perform(.updateNotes(clip.id, [moved])) else {
            return announce("The note could not be moved.", urgent: true)
        }
        announce(semitones != 0 ? NoteEditing.name(of: moved.pitch)
                                : NoteEditing.spokenPosition(moved.start, meter: meter, grid: NoteEditing.spokenStep(for: grid)))
    }

    private func resize(steps: Int) {
        guard let resized = NoteEditing.resized(note, bySteps: steps, grid: step, in: clip) else {
            announce(steps > 0 ? "End of the clip." : "Shortest length.")
            return
        }
        guard perform(.updateNotes(clip.id, [resized])) else {
            return announce("The note could not be resized.", urgent: true)
        }
        announce("\(NoteEditing.spokenLength(resized.length, grid: NoteEditing.spokenStep(for: grid))) long")
    }

    private func delete() {
        guard perform(.removeNotes(clip.id, [note.id])) else {
            return announce("The note could not be deleted.", urgent: true)
        }
        announce("\(name) deleted.")
    }

    /// Whether the store took the edit.
    @discardableResult
    private func perform(_ command: Command) -> Bool {
        do {
            try store.perform(command)
            return true
        } catch {
            return false
        }
    }

    /// What an action did, for VoiceOver, which stays on the note and would say nothing. Said
    /// the app's one way (`Theme.Accessibility`); a failure urgently.
    private func announce(_ text: String, urgent: Bool = false) {
        Theme.Accessibility.announce(Announcement(text, priority: urgent ? .urgent : .normal))
    }
}

/// The note editor's hardware keys, on buttons nobody sees (as the transport's locate keys):
/// Delete removes the chosen notes, ← and → move them a step of the magnet, ⇧← and ⇧→ change
/// their length by a step, ⌘C copies them and ⌘V pastes. Off while the number pad types, so a key
/// meant for a number never edits the notes behind it. A text field that has the keyboard keeps
/// its keys: a shortcut never takes a key from the system's own text editing.
private struct NoteKeys: View {
    @Environment(NumberPadController.self) private var pad: NumberPadController?
    let hasChosen: Bool
    let canPaste: Bool
    let delete: () -> Void
    let move: (Int) -> Void
    let resize: (Int) -> Void
    let copy: () -> Void
    let paste: () -> Void

    var body: some View {
        let typing = pad?.request != nil
        HStack(spacing: 0) {
            Group {
                Button(action: delete) { EmptyView() }
                    .keyboardShortcut(.delete, modifiers: [])
                Button { move(-1) } label: { EmptyView() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button { move(1) } label: { EmptyView() }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button { resize(-1) } label: { EmptyView() }
                    .keyboardShortcut(.leftArrow, modifiers: .shift)
                Button { resize(1) } label: { EmptyView() }
                    .keyboardShortcut(.rightArrow, modifiers: .shift)
                Button(action: copy) { EmptyView() }
                    .keyboardShortcut("c", modifiers: .command)
            }
            .disabled(typing || !hasChosen)
            Button(action: paste) { EmptyView() }
                .keyboardShortcut("v", modifiers: .command)
                .disabled(typing || !canPaste)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// The notes ⌘C copied in the note editor, and the clip they came from, for ⌘V there or in
/// another clip. The app's own, not the system pasteboard, so no note leaves the app; gone when
/// the app quits.
@MainActor
@Observable
final class NoteClipboard {
    static let shared = NoteClipboard()

    private(set) var notes: [Note] = []
    private(set) var source: ClipID?

    func hold(_ notes: [Note], from clip: ClipID) {
        self.notes = notes
        source = clip
    }
}
