import EchoelCore
import SwiftUI

/// The picture the song is written to (Song menu → Compose → Film Timing…): how it counts frames,
/// the timecode at the song's start, and the cue and hit points locked to it. Every change is one
/// undoable command (`Command.setFilm`).
struct FilmView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var start = ""
    @State private var problem: String?
    @FocusState private var editsStart: Bool

    private var film: Film? { store.project.film }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Space.l) {
                    ratePicker
                    if let film {
                        if film.rate.hasDropFrame {
                            Toggle("Drop-Frame", isOn: Binding(get: { film.dropFrame }, set: { count(at: film.rate, dropFrame: $0) }))
                                .tint(Theme.Color.accent)
                                .accessibilityHint("Leaves out frame numbers so the timecode keeps up with the clock. No picture is dropped.")
                        }
                        startField(film)
                        if let problem { NoteText(problem, tone: .problem) }
                        HStack(spacing: Theme.Space.m) {
                            Button(StudioPlace.addHit.title) { add(isHit: true) }
                            Button(StudioPlace.addFilmCue.title) { add(isHit: false) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(film.points.count >= Film.maximumPoints)
                        ForEach(film.points, id: \.frame) { point in
                            FilmPointRow(point: point, film: film)
                        }
                    } else {
                        NoteText("Choose the frame rate of your picture. Points you add then keep their frame when the tempo changes; markers keep their bar.", tone: .note)
                    }
                }
                .padding(Theme.Space.l)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Theme.Color.background)
            .navigationTitle("Film Timing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: showStart)
        .onChange(of: film) { if !editsStart { showStart() } }
    }

    private var ratePicker: some View {
        Picker("Frame Rate", selection: Binding(get: { film?.rate }, set: { rate in
            guard let rate else { return set(nil) }
            count(at: rate, dropFrame: film?.dropFrame ?? false)
        })) {
            Text("No Picture").tag(FilmRate?.none)
            ForEach(rates, id: \.self) { Text($0.title).tag(FilmRate?.some($0)) }
        }
        .pickerStyle(.menu)
    }

    /// The standard rates, and the song's own when a later build stored another.
    private var rates: [FilmRate] {
        FilmRate.standard + [film?.rate].compactMap { $0 }.filter { !FilmRate.standard.contains($0) }
    }

    private func startField(_ film: Film) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("Timecode at the Song's Start").font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            TextField("01:00:00:00", text: $start)
                .font(Theme.Font.body.monospacedDigit())
                .foregroundStyle(Theme.Color.text)
                .focused($editsStart)
                .submitLabel(.done)
                .onSubmit(commitStart)
                .onChange(of: editsStart) { _, now in if !now { commitStart() } }
                .padding(Theme.Space.s)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small).stroke(Theme.Color.border, lineWidth: 1))
                .accessibilityLabel("Timecode at the song's start")
        }
    }

    private func showStart() { start = film.map { $0.timecode(ofFrame: 0) } ?? "" }

    private func commitStart() {
        guard var film else { return }
        guard let frame = film.rate.frame(ofTimecode: start, dropFrame: film.dropFrame) else {
            problem = "\(start) is no timecode at \(film.rate.title). Type hours, minutes, seconds and frames, such as 01:00:00:00."
            return showStart()
        }
        problem = nil
        guard frame != film.start else { return showStart() }
        film.start = frame
        set(film)
    }

    private func count(at rate: FilmRate, dropFrame: Bool) {
        set(film?.counted(at: rate, dropFrame: dropFrame) ?? Film(rate: rate, dropFrame: dropFrame && rate.hasDropFrame))
    }

    private func set(_ film: Film?) { documents.attempt(.setFilm(film)) }

    private func add(isHit: Bool) {
        let project = store.project
        guard let film, let frame = film.rate.frame(nearest: project.tempoMap.seconds(at: engine.playheadTick(in: project))) else { return }
        guard !film.points.contains(where: { $0.frame == frame }) else {
            problem = "A point already stands on \(film.timecode(ofFrame: frame))."
            return
        }
        problem = nil
        set(film.adding(FilmPoint(frame: frame, name: film.nextPointName(isHit: isHit), isHit: isHit)))
    }
}

/// One point: its timecode, its name, and what it can do.
private struct FilmPointRow: View {
    @Environment(DocumentController.self) private var documents
    let point: FilmPoint
    let film: Film
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(film.timecode(ofFrame: point.frame)).font(Theme.Font.label.monospacedDigit()).foregroundStyle(Theme.Color.text)
                Text(point.isHit ? "Hit" : "Cue").font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            }
            TextField("Name", text: $draft)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(commit)
                .onChange(of: focused) { _, now in if !now { commit() } }
            Menu {
                FilmPointActions(point: point, film: film)
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch).contentShape(Rectangle())
            }
            .accessibilityLabel("Actions for \(point.name)")
        }
        .onAppear { draft = point.name }
        .onChange(of: point.name) { _, name in if !focused { draft = name } }
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != point.name else { return draft = point.name }
        var next = point
        next.name = name
        if !documents.attempt(.setFilm(film.changing(frame: point.frame, to: next))) { draft = point.name }
    }
}

/// What a point can do, in the sheet's menu and on its flag over the ruler.
struct FilmPointActions: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let point: FilmPoint
    let film: Film

    var body: some View {
        if let landing = store.project.landing(of: point) {
            // The tempo that puts the bar line on this frame; video and subtitles stay on theirs.
            let tempo = landing.bpm.formatted(.number.precision(.fractionLength(0...2)))
            let release = landing.releases.map { ", Takes \($0.name) off Its Bar" } ?? ""
            Button("Land Bar \(landing.bar + 1) Here (\(tempo) BPM)\(release)", systemImage: "metronome") {
                guard let commands = store.project.landingCommands(for: point) else { return }
                documents.attempt(commands, title: "Land Bar on Hit")
            }
        }
        Button("One Frame Earlier", systemImage: "arrow.left") { move(by: -1) }.disabled(point.frame == 0)
        Button("One Frame Later", systemImage: "arrow.right") { move(by: 1) }
        Button(point.isHit ? "Change to Cue" : "Change to Hit", systemImage: "arrow.triangle.2.circlepath") {
            var next = point
            next.isHit.toggle()
            set(next)
        }
        Button("Delete Point", systemImage: "trash", role: .destructive) { set(nil) }
    }

    private func move(by frames: Int) {
        var next = point
        next.frame += frames
        guard !film.points.contains(where: { $0.frame == next.frame }) else {
            return documents.refuse(because: "a point already stands on \(film.timecode(ofFrame: next.frame))")
        }
        set(next)
    }

    private func set(_ next: FilmPoint?) { documents.attempt(.setFilm(film.changing(frame: point.frame, to: next))) }
}
