import EchoelCore
import EchoelEngine
import SwiftUI

/// "Genesis…" from the Song menu: chords, bass, melody, arpeggio and texture for the song's key,
/// written on the device from seeds (`Genesis`). No model runs, which is why the page never says AI.
/// Nothing is written until Add Tracks, one undo step; Listen plays the result on its own first.
struct GenesisView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GenesisPage()
                .navigationTitle("Genesis")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

/// The page. Reads the song where an edit changes it — its key, meter and tracks — never the clock
/// (Law 6).
private struct GenesisPage: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    @State private var dna = GenesisDNA(seed: 0)
    @State private var chosen = Set(Genesis.Part.allCases)
    @State private var variants: [Genesis.Variant] = []
    /// The variation a morph blends towards; nil for none.
    @State private var morphTarget: GenesisDNA?
    @State private var morphPercent = 50
    @State private var fallback = CreativeSketch.KeyChoice.major
    @State private var feedback: String?
    @State private var auditionGeneration: UInt64 = 0
    @State private var isRendering = false
    @State private var auditionTask: Task<Void, Never>?
    @State private var take: UInt64?

    private static let barChoices = [2, 4, 8, 16]
    private static let morphChoices = [0, 25, 50, 75, 100]

    private var canListen: Bool {
        !recording.isRecording && !streaming.isOn && !engine.isPlaying && scenePhase == .active
    }

    /// The DNA the page shows: the musician's, blended towards the chosen variation when one is.
    private var shown: GenesisDNA {
        guard let morphTarget else { return dna }
        return dna.morphing(towards: morphTarget, amount: Double(morphPercent) / 100)
    }

    var body: some View {
        let project = store.project
        var context = project.context
        if context.scale == .chromatic { context.scale = fallback == .minor ? .minor : .major }
        let score = Genesis.compose(shown, context: context, meter: project.timeSignature)
        return List {
            EchoelSection("Result", footer: "Written from seeds in the song's key, on this device; no model runs here. The key, the tempo and the sounds stay yours.") {
                result(score)
                if project.context.scale == .chromatic {
                    Picker("Scale for Genesis", selection: $fallback) {
                        ForEach(CreativeSketch.KeyChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    NoteText("The song has no key yet, so Genesis uses its root with this scale. The song's key stays as it is.")
                }
            }
            EchoelSection("Parts", footer: "A locked part keeps its notes through Randomize, Evolve, variations and Morph. Only the ticked parts are added.") {
                ForEach(Genesis.Part.allCases, id: \.self) { part in partRow(part, score: score) }
            }
            EchoelSection("Shape") {
                Picker("Bars", selection: Binding(get: { dna.bars }, set: { change(dna.resized(bars: $0)) })) {
                    ForEach(Self.barChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Density", selection: Binding(get: { dna.density }, set: { change(dna.withDensity($0)) })) {
                    ForEach(Genesis.Density.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            EchoelSection("Change", footer: "Randomize draws new seeds; Evolve changes one bar of each free part per tap. Both are kept in the result, so it can be made again.") {
                Button(StudioPlace.randomize.title, systemImage: "dice") {
                    change(dna.randomized(entropy: UInt64.random(in: 0...Genesis.maximumSeed)))
                }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Gives every part that is not locked a new seed.")
                Button(StudioPlace.evolve.title, systemImage: "arrow.forward.circle") { change(dna.evolved()) }
                    .buttonStyle(EchoelRowButtonStyle())
                    .accessibilityHint("Changes one bar of every part that is not locked.")
            }
            variationSection(context: context, meter: project.timeSignature)
            EchoelSection("Add", footer: "Listen plays the result on its own, the first 12 seconds. Add Tracks adds one track per ticked part after the song; one Undo takes them all back.") {
                Button(isRendering ? "Preparing Audio…" : StudioPlace.listen.title, systemImage: "speaker.wave.2") { listen() }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(!canListen || isRendering || score.isEmpty || chosen.isEmpty)
                if take != nil || isRendering {
                    Button("Stop Listening", systemImage: "stop") { stopListening() }
                        .buttonStyle(EchoelRowButtonStyle())
                }
                if !canListen { NoteText("Stop playback, recording or streaming to listen to the result on its own.") }
                Button(StudioPlace.addTracks.title, systemImage: "plus") { add() }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(recording.isRecording || score.isEmpty || chosen.isEmpty)
                    .accessibilityHint("Adds one track for each ticked part, with the part's notes.")
                if let feedback { NoteText(feedback) }
            }
        }
        .echoelList()
        .onChange(of: store.documentGeneration) { reset() }
        .onChange(of: store.project.context) { variants = []; stopListening() }
        .onChange(of: canListen) { _, allowed in if !allowed { stopListening() } }
        .onDisappear { stopListening() }
    }

    @ViewBuilder private func result(_ score: Genesis.Score) -> some View {
        if score.isEmpty {
            ForEach(score.remarks, id: \.self) { ParagraphText($0.sentence) }
        } else {
            Text(score.chords.map(\.name).joined(separator: "  ·  "))
                .font(Theme.Font.valueLarge)
                .foregroundStyle(Theme.Color.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
                .accessibilityLabel(score.chords.map(\.spokenName).joined(separator: ", "))
            if let morph = shown.morph, morph.amount > 0 {
                NoteText("Morph: \(morphPercent) % of the bars come from the chosen variation.")
            }
        }
    }

    private func partRow(_ part: Genesis.Part, score: Genesis.Score) -> some View {
        let locked = dna.parts[part]?.locked ?? false
        let included = chosen.contains(part)
        let count = score.events(part).count
        return HStack(spacing: Theme.Space.s) {
            Toggle(isOn: Binding(get: { included }, set: { on in
                if on { chosen.insert(part) } else { chosen.remove(part) }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.title).foregroundStyle(Theme.Color.text)
                    Text("\(count) notes · seed \(dna.parts[part]?.seed ?? 0)")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            }
            .accessibilityLabel(part.title)
            .accessibilityValue(included ? "added, \(count) notes" : "left out")
            Button {
                change(dna.locking(part, !locked))
            } label: {
                // The state is said in words and drawn as a shape, never by colour alone.
                Label(locked ? "Locked" : "Free", systemImage: locked ? "lock.fill" : "lock.open")
                    .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Lock \(part.title)")
            .accessibilityValue(locked ? "locked" : "free")
            .accessibilityHint("A locked part keeps its own notes through Randomize, Evolve, Variations and Morph.")
            .accessibilityAddTraits(locked ? .isSelected : [])
        }
        .frame(minHeight: Theme.Size.touch)
    }

    @ViewBuilder private func variationSection(context: MusicalContext, meter: TimeSignature) -> some View {
        EchoelSection("Variations", footer: "Up to eight different results around this one. Choosing one makes it the result; Morph blends towards it bar by bar instead.") {
            Button("Show Variations", systemImage: "square.grid.2x2") {
                stopListening()
                variants = Genesis.variants(of: dna.withoutMorph, context: context, meter: meter)
            }
            .buttonStyle(EchoelRowButtonStyle())
            .accessibilityHint("Offers up to eight results without changing the song.")
            ForEach(variants.indices, id: \.self) { index in
                let variant = variants[index]
                let current = variant.dna == dna.withoutMorph
                let target = variant.dna == morphTarget
                HStack(spacing: Theme.Space.s) {
                    Button {
                        change(variant.dna, keepVariants: true)
                    } label: {
                        Label("Variation \(index + 1): " + variant.score.chords.map(\.name).joined(separator: " · "),
                              systemImage: current ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(EchoelRowButtonStyle())
                    .accessibilityLabel("Variation \(index + 1), " + variant.score.chords.map(\.spokenName).joined(separator: ", "))
                    .accessibilityAddTraits(current ? .isSelected : [])
                    Button {
                        morphTarget = target ? nil : variant.dna
                    } label: {
                        Label(target ? "Morph target" : StudioPlace.morph.title,
                              systemImage: target ? "arrow.triangle.merge" : "arrow.triangle.branch")
                    }
                    .buttonStyle(.bordered)
                    .disabled(current)
                    .accessibilityLabel("Morph towards variation \(index + 1)")
                    .accessibilityValue(target ? "chosen" : "not chosen")
                }
            }
            if variants.count == 1 { NoteText("Every part is locked, so there is only this result.") }
            if morphTarget != nil {
                Picker("Morph Amount", selection: $morphPercent) {
                    ForEach(Self.morphChoices, id: \.self) { Text("\($0) %").tag($0) }
                }
                .pickerStyle(.menu)
                Button("Keep Morph", systemImage: "checkmark") { change(shown) }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Keeps the blended result. Evolve changes it further; Randomize starts a new one.")
            }
        }
    }

    // MARK: - Actions

    private func change(_ next: GenesisDNA, keepVariants: Bool = false) {
        stopListening()
        feedback = nil
        dna = next
        morphTarget = nil
        if !keepVariants { variants = [] }
    }

    private func reset() {
        stopListening()
        variants = []
        morphTarget = nil
        feedback = nil
    }

    private func add() {
        stopListening()
        do {
            let proposal = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback)
            try proposal.apply(to: store)
            let names = proposal.parts.map(\.title).joined(separator: ", ")
            feedback = "Added: \(names). Play the arrangement to hear it; one Undo removes all of it."
            Theme.Accessibility.announce(Announcement("Genesis added \(names)", priority: .normal))
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func listen() {
        guard canListen, !isRendering, engine.canPlay() else { return }
        stopListening()
        feedback = nil
        let song: Project
        do {
            song = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback).isolatedSong
        } catch {
            feedback = error.localizedDescription
            return
        }
        let generation = auditionGeneration
        isRendering = true
        // The shared worker serializes auditions; a cancelled or stale render never plays.
        auditionTask = Task { @MainActor in
            let buffer = await SketchAudition.worker.render(song)
            guard !Task.isCancelled, auditionGeneration == generation else { return }
            auditionTask = nil
            isRendering = false
            guard canListen else { return }
            guard let buffer else { feedback = "The result could not be rendered."; return }
            engine.stopAudition()
            take = engine.preview.play(buffer)
        }
    }

    private func stopListening() {
        auditionGeneration &+= 1
        auditionTask?.cancel()
        auditionTask = nil
        isRendering = false
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
    }
}
