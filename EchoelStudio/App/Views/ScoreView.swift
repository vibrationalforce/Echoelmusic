import EchoelCore
import SwiftUI

/// The song as written music (Song menu → Compose → Score…): the full score or one part, how a
/// part is written, and the way out as a PDF or MusicXML. It reads the song and changes no note;
/// a part's transposition and clefs are one undoable command each (`Command.setNotation`).
struct ScoreView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @AppStorage("score.finest") private var finest: Score.Finest = .sixteenth
    @State private var part: TrackID?
    @State private var failure: String?

    private var instruments: [Track] { store.project.tracks.filter { $0.kind == .instrument } }
    /// The part shown; nil for the full score, also once the chosen track is deleted.
    private var shown: Track? { instruments.first { $0.id == part } }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    choices
                    if let track = shown, track.instrument.device != .drums { PartNotationFields(track: track) }
                    if let line = failure ?? (documents.isExporting ? "Writing the score…" : nil) {
                        NoteText(line, tone: failure == nil ? .note : .problem)
                    }
                }
                .padding(.horizontal, Theme.Space.m)
                .padding(.vertical, Theme.Space.s)
                ScorePaper(part: shown?.id, finest: finest)
            }
            .background(Theme.Color.background)
            .navigationTitle("Score")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(DocumentController.ScoreFormat.allCases, id: \.self) { format in
                            Button(format.title) { export(format) }
                        }
                    } label: { Label(StudioPlace.exportScore.title, systemImage: "square.and.arrow.up") }
                    .disabled(documents.isExporting || instruments.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(documents.isExporting)
                }
            }
        }
        .interactiveDismissDisabled(documents.isExporting)
        .preferredColorScheme(.dark)
    }

    private var choices: some View {
        HStack(spacing: Theme.Space.m) {
            Picker(StudioPlace.scorePart.title, selection: $part) {
                Text("Full Score").tag(TrackID?.none)
                ForEach(instruments) { Text($0.name).tag(TrackID?.some($0.id)) }
            }
            .pickerStyle(.menu)
            Spacer()
            Picker("Shortest note", selection: $finest) {
                Text("1/8").tag(Score.Finest.eighth)
                Text("1/16").tag(Score.Finest.sixteenth)
                Text("1/32").tag(Score.Finest.thirtySecond)
            }
            .pickerStyle(.menu)
            .accessibilityHint("Loosely played notes are read on this value. The song keeps them as played.")
        }
    }

    private func export(_ format: DocumentController.ScoreFormat) {
        failure = nil
        let part = shown?.id, finest = self.finest
        Task {
            if let url = await documents.exportScore(format, part: part, finest: finest) {
                router.share(url)
                dismiss()
            } else {
                failure = documents.lastError
            }
        }
    }
}

/// How one part is written: the instrument it is transposed for and its clefs.
private struct PartNotationFields: View {
    @Environment(ProjectStore.self) private var store
    let track: Track

    private var notation: PartNotation { track.notation ?? PartNotation() }

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Menu(StudioPlace.writtenFor.title) {
                ForEach(PartNotation.transpositions, id: \.semitones) { choice in
                    Button(choice.name) { change { $0.transposition = choice.semitones } }
                }
            }
            SettingField(title: "Sounds", value: notation.transposition, range: PartNotation.transpositionRange, unit: "st", standard: 0,
                         spokenUnit: "semitones from the written note",
                         commit: { semitones in change(coalescing: "notation.\(track.id)") { $0.transposition = semitones } },
                         ended: { store.endGesture() })
            Picker(StudioPlace.scoreClef.title, selection: Binding(get: { notation.staves }, set: { staves in change { $0.staves = staves } })) {
                Text("Automatic").tag(PartNotation.Staves.automatic)
                Text("Treble").tag(PartNotation.Staves.treble)
                Text("Bass").tag(PartNotation.Staves.bass)
                Text("Alto").tag(PartNotation.Staves.alto)
                Text("Tenor").tag(PartNotation.Staves.tenor)
                Text("Piano").tag(PartNotation.Staves.grand)
            }
            .pickerStyle(.menu)
        }
    }

    private func change(coalescing key: String? = nil, _ edit: (inout PartNotation) -> Void) {
        var next = notation
        edit(&next)
        try? store.perform(.setNotation(track.id, next), coalescingKey: key)
    }
}

/// The pages of the score one under the other. Reading and laying out run off the main thread; the
/// page before stays until the new one is ready.
struct ScorePaper: View {
    @Environment(ProjectStore.self) private var store
    let part: TrackID?
    let finest: Score.Finest
    /// Notes marked on the page, and what a tap on one does; nil where the score is only read.
    var selected: Set<NoteID> = []
    var tap: ((ScorePages.HeadSpot) -> Void)?

    @ScaledMetric(relativeTo: .body) private var staffSpace: CGFloat = 7
    @State private var page: Result<Engraved, Score.Failure>?

    struct Engraved: Sendable {
        let score: Score
        let pages: ScorePages
    }

    private struct Request: Equatable {
        let project: Project
        let part: TrackID?
        let finest: Score.Finest
        let width: Double
        let staffSpace: Double
    }

    var body: some View {
        GeometryReader { geometry in
            let width = Double(geometry.size.width)
            Group {
                switch page {
                case .success(let engraved): scroll(engraved)
                case .failure(let failure):
                    NoteText(failure == .tooLong ? "This song is too long for a score. Shorten the arrangement or show one part."
                             : "Add an instrument track to see its notes here.")
                        .padding(Theme.Space.m)
                case nil: Color.clear
                }
            }
            .task(id: Request(project: store.project, part: part, finest: finest, width: width, staffSpace: Double(staffSpace))) {
                await engrave(width: width)
            }
        }
    }

    private func scroll(_ engraved: Engraved) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let note = Self.note(on: engraved.score) {
                    NoteText(note).padding(.horizontal, Theme.Space.m).padding(.top, Theme.Space.s)
                }
                ForEach(engraved.pages.pages.indices, id: \.self) { index in
                    ScorePageView(page: engraved.pages.pages[index], score: engraved.score, part: part, width: engraved.pages.layout.width,
                                  staffSpace: engraved.pages.staffSpace, selected: selected, tap: tap)
                }
            }
        }
    }

    /// What the page shows differently from what the song plays.
    private static func note(on score: Score) -> String? {
        let rounded = score.parts.reduce(0) { $0 + $1.roundedNotes }
        let read = rounded == 0 ? [] : [rounded == 1 ? "One note is written simpler than played." : "\(rounded) notes are written simpler than played."]
        let lines = read + score.missing
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private func engrave(width: Double) async {
        guard width > 40 else { return }
        let project = store.project, part = self.part, finest = self.finest
        // A line holds at least 40 staff spaces, so large type cannot leave a page without music.
        let layout = ScorePages.Layout(width: width, height: 1200, margin: 12, staffSpace: Swift.min(Double(staffSpace), (width - 24) / 40))
        let working = Task.detached(priority: .userInitiated) { () throws -> Engraved in
            let score = try Score(project, track: part, finest: finest, checkpoint: { try Task.checkCancellation() })
            return Engraved(score: score, pages: try ScorePages(score, of: project, layout: layout, checkpoint: { try Task.checkCancellation() }))
        }
        let result = await withTaskCancellationHandler { await working.result } onCancel: { working.cancel() }
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let engraved): page = .success(engraved)
        case .failure(let error): if let failure = error as? Score.Failure { page = .failure(failure) }
        }
    }
}

/// One page, drawn in the text colour, with the song position over it.
private struct ScorePageView: View {
    let page: ScorePages.Page
    let score: Score
    let part: TrackID?
    let width: Double
    let staffSpace: Double
    let selected: Set<NoteID>
    let tap: ((ScorePages.HeadSpot) -> Void)?

    var body: some View {
        let height = CGFloat((page.systems.last?.bottom ?? 0) + 16)
        Canvas { context, _ in
            let ink = Theme.Color.text.resolve(in: context.environment).cgColor
            let mark = Theme.Color.accent.resolve(in: context.environment).cgColor
            context.withCGContext { cg in
                cg.setFillColor(mark)
                let radius = staffSpace * 1.1
                for head in page.heads where head.note.map(selected.contains) ?? false {
                    cg.fillEllipse(in: CGRect(x: head.x - radius, y: head.y - radius, width: 2 * radius, height: 2 * radius))
                }
                ScoreInk.draw(page, in: cg, ink: ink)
            }
        }
        .frame(width: CGFloat(width), height: height)
        .overlay(alignment: .topLeading) { ScorePlayhead(systems: page.systems) }
        .contentShape(Rectangle())
        .onTapGesture { place in
            guard let tap, let head = page.head(nearX: Double(place.x), y: Double(place.y), within: 22) else { return }
            tap(head)
        }
        .accessibilityChildren { spoken }
    }

    /// Bar by bar for VoiceOver, each part's bar one element; where notes can be chosen, each note too.
    @ViewBuilder private var spoken: some View {
        ZStack(alignment: .topLeading) {
            ForEach(page.bars(of: score)) { bar in
                Color.clear
                    .frame(width: CGFloat(bar.width), height: CGFloat(bar.height))
                    .accessibilityElement()
                    .accessibilityLabel(score.parts.indices.map { index in
                        (score.parts.count > 1 ? score.parts[index].name + ". " : "") + score.spoken(bar: bar.bar, part: index)
                    }.joined(separator: " "))
                    .offset(x: CGFloat(bar.x), y: CGFloat(bar.y))
            }
            if let tap {
                ForEach(Array(page.heads.enumerated()), id: \.offset) { _, head in
                    if let note = head.note, !head.isContinuation {
                        Color.clear
                            .frame(width: 24, height: 24)
                            .accessibilityElement()
                            .accessibilityLabel("\(NoteEditing.name(of: head.sounding)) Note")
                            .accessibilityAddTraits(selected.contains(note) ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { tap(head) }
                            .offset(x: CGFloat(head.x) - 12, y: CGFloat(head.y) - 12)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The song position over a page, the only view here that polls it (as `PlayheadLine` in Arrange).
private struct ScorePlayhead: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    let systems: [ScorePages.System]

    var body: some View {
        let playing = engine.isPlaying
        let resting = Double(engine.restingTick)
        let project = store.project
        ForegroundTimeline(.animation(minimumInterval: 1.0 / 30.0, paused: !playing)) { _ in
            let at = playing ? engine.heardTick(in: project) : resting
            if at.isFinite, abs(at) < Double(MusicalTime.maximumTick), let place = place(at: Tick(at)) {
                Rectangle()
                    .fill(Theme.Color.accent)
                    .frame(width: 1, height: place.height)
                    .offset(x: place.x, y: place.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The end of a line is the start of the next one, so the last system that holds the tick has it.
    private func place(at tick: Tick) -> (x: CGFloat, y: CGFloat, height: CGFloat)? {
        for system in systems.reversed() {
            if let x = system.x(at: tick) { return (CGFloat(x), CGFloat(system.top), CGFloat(system.bottom - system.top)) }
        }
        return nil
    }
}

/// A clip's notes in the score of their track, chosen and edited there: the same notes, the same
/// selection and the same undo as the piano roll.
struct ScoreEditor: View {
    @Environment(ProjectStore.self) private var store
    @AppStorage("score.finest") private var finest: Score.Finest = .sixteenth
    let track: Track
    let clip: Clip
    /// The magnet's step for earlier and later.
    let step: Tick
    let audition: (Int, Int) -> Void
    @Binding var selected: Set<NoteID>

    private var chosen: [Note] { clip.notes.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScorePaper(part: track.id, finest: finest, selected: selected, tap: choose)
            if !track.placements.contains(where: { $0.clip == clip.id }) {
                NoteText("This clip is not in the arrangement, so the score does not show it.").padding(Theme.Space.m)
            }
            if !chosen.isEmpty { actions }
        }
    }

    private var actions: some View {
        HStack(spacing: Theme.Space.s) {
            action("Up a Semitone", "arrow.up") { nudge(semitones: 1) }
            action("Down a Semitone", "arrow.down") { nudge(semitones: -1) }
            action("Earlier by One Step", "arrow.left") { nudge(ticks: -step) }
            action("Later by One Step", "arrow.right") { nudge(ticks: step) }
            Spacer()
            action("Delete", "trash") { delete() }
        }
        .padding(.horizontal, Theme.Space.m)
    }

    private func action(_ title: String, _ image: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: image).frame(width: Theme.Size.touch, height: Theme.Size.touch) }
            .accessibilityLabel(title)
    }

    private func choose(_ head: ScorePages.HeadSpot) {
        guard let id = head.note, let note = clip.notes.first(where: { $0.id == id }) else {
            return announce(head.note == nil ? "The arpeggiator plays this note. Change it in the piano roll."
                            : "This note is in another clip. Open that clip to edit it.")
        }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        audition(note.pitch, note.velocity)
    }

    /// All chosen notes together or none, and the reason said.
    private func nudge(semitones: Int = 0, ticks: Tick = 0) {
        let notes = chosen
        let moved = notes.compactMap { NoteEditing.nudged($0, byTicks: ticks, semitones: semitones, in: clip) }
        guard moved.count == notes.count, let first = moved.first else {
            return announce(semitones != 0 ? "End of the keyboard." : ticks > 0 ? "End of the clip." : "Start of the clip.")
        }
        do {
            try store.perform(.updateNotes(clip.id, moved))
            if semitones != 0 { audition(first.pitch, first.velocity) }
            announce(moved.count == 1 ? NoteEditing.name(of: first.pitch) : "\(moved.count) notes moved.")
        } catch {
            announce("The note could not be moved.", urgent: true)
        }
    }

    private func delete() {
        let notes = chosen
        do {
            try store.perform(.removeNotes(clip.id, notes.map(\.id)))
            selected = []
            announce(notes.count == 1 ? "Note deleted." : "\(notes.count) notes deleted.")
        } catch {
            announce("The note could not be deleted.", urgent: true)
        }
    }

    private func announce(_ text: String, urgent: Bool = false) {
        Theme.Accessibility.announce(Announcement(text, priority: urgent ? .urgent : .normal))
    }
}
