import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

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
    private struct ScoreRequest: Equatable, Sendable {
        let dna: GenesisDNA
        let frame: Genesis.Frame
    }
    @State private var cachedScore: Genesis.Score?
    @State private var scoreRequest: ScoreRequest?
    @State private var variantRequest: ScoreRequest?
    @State private var variants: [Genesis.Variant] = []
    @State private var sound = GenesisSoundDNA()
    @State private var soundTarget: GenesisSoundDNA?
    @State private var soundMorphPercent = 50
    @State private var exportDocument: GenesisRecipeFile?
    @State private var savingRecipe = false
    @State private var openingRecipe = false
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
        let frame = Genesis.frame(in: project, fallback: fallback)
        let request = ScoreRequest(dna: shown, frame: frame)
        let score = scoreRequest == request ? cachedScore : nil
        return List {
            EchoelSection("Result", footer: "Written from seeds in the song's key, on this device; no model runs here. The key, the tempo and the sounds stay yours.") {
                if let score { result(score) } else { ProgressView("Preparing notes…") }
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
            variationSection(frame: frame)
            soundSection
            recipeSection(frame: frame)
            EchoelSection("Add", footer: "Listen plays the result on its own, the first 12 seconds. Add Tracks adds one track per ticked part after the song; one Undo takes them all back.") {
                Button(isRendering ? "Preparing Audio…" : StudioPlace.listen.title, systemImage: "speaker.wave.2") { listen() }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(!canListen || isRendering || score?.isEmpty != false || chosen.isEmpty)
                if take != nil || isRendering {
                    Button("Stop Listening", systemImage: "stop") { stopListening() }
                        .buttonStyle(EchoelRowButtonStyle())
                }
                if !canListen { NoteText("Stop playback, recording or streaming to listen to the result on its own.") }
                Button(StudioPlace.addTracks.title, systemImage: "plus") { add() }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(recording.isRecording || score?.isEmpty != false || chosen.isEmpty)
                    .accessibilityHint("Adds one track for each ticked part, with the part's notes.")
                if let feedback { NoteText(feedback) }
            }
        }
        .echoelList()
        .onChange(of: store.documentGeneration) { reset() }
        .task(id: request) {
            let score = await Genesis.worker.score(request.dna, context: request.frame.context, meter: request.frame.meter)
            guard !Task.isCancelled else { return }
            cachedScore = score
            scoreRequest = request
        }
        .task(id: variantRequest) {
            guard let request = variantRequest else { return }
            let choices = await Genesis.worker.variations(request.dna, context: request.frame.context, meter: request.frame.meter)
            guard !Task.isCancelled, variantRequest == request else { return }
            variants = choices
            variantRequest = nil
        }
        .fileExporter(isPresented: $savingRecipe, document: exportDocument, contentType: .json,
                      defaultFilename: "Genesis") { result in
            if case .failure(let error) = result { feedback = error.localizedDescription }
        }
        .fileImporter(isPresented: $openingRecipe, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: GenesisRecipe.maximumBytes + 1) ?? Data()
                let recipe = try GenesisRecipe.read(bytes)
                let current = Genesis.frame(in: store.project, fallback: fallback)
                guard recipe.context == current.context, recipe.meter == current.meter else {
                    feedback = "Match the recipe's key, tuning, swing and destination meter before opening it."
                    return
                }
                change(recipe.dna)
                sound = recipe.sound
                chosen = Set(recipe.parts)
                soundTarget = nil
                feedback = "Recipe opened. Nothing has been added to the song."
            } catch { feedback = error.localizedDescription }
        }
        .onChange(of: frame) { reset() }
        .onChange(of: shown) { stopListening() }
        .onChange(of: chosen) { stopListening() }
        .onChange(of: sound) { stopListening() }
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

    private func partRow(_ part: Genesis.Part, score: Genesis.Score?) -> some View {
        let locked = dna.parts[part]?.locked ?? false
        let included = chosen.contains(part)
        let count = score?.events(part).count ?? 0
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
            .accessibilityAddTraits(locked ? .isSelected : [])
        }
        .frame(minHeight: Theme.Size.touch)
    }

    @ViewBuilder private func variationSection(frame: Genesis.Frame) -> some View {
        EchoelSection("Variations", footer: "Up to eight different results around this one. Choosing one makes it the result; Morph blends towards it bar by bar instead.") {
            Button("Show Variations", systemImage: "square.grid.2x2") {
                stopListening()
                variants = []
                variantRequest = ScoreRequest(dna: dna.withoutMorph, frame: frame)
            }
            .buttonStyle(EchoelRowButtonStyle())
            .accessibilityHint("Offers up to eight results without changing the song.")
            .disabled(variantRequest != nil)
            if variantRequest != nil { ProgressView("Preparing variations…") }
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

    @ViewBuilder private var soundSection: some View {
        EchoelSection("Sound DNA", footer: "The existing Echoelmusic synths play these settings. Sound locks are independent of note locks. Morph is a new sound proposal, not a live effect.") {
            ForEach(Genesis.Part.allCases, id: \.self) { part in
                let tone = sound.tone(for: part)
                VStack(alignment: .leading) {
                    Text("\(part.title) · \(tone.preset)")
                    Text("Brightness \(tone.brightness)% · Release \(tone.release)% · Character \(tone.character)%")
                        .font(Theme.Font.caption)
                    Button {
                        sound = sound.locking(part, !tone.locked)
                    } label: {
                        Label(tone.locked ? "Sound locked" : "Sound free", systemImage: tone.locked ? "lock.fill" : "lock.open")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Lock \(part.title) sound")
                    .accessibilityValue(tone.locked ? "locked" : "free")
                    .frame(minHeight: Theme.Size.touch)
                }
            }
            Button("Randomize Sound", systemImage: "dice") {
                sound = sound.randomized(entropy: UInt64.random(in: 0...Genesis.maximumSeed))
            }.buttonStyle(EchoelRowButtonStyle())
            Button("Evolve Sound", systemImage: "arrow.forward.circle") {
                sound = sound.evolved()
            }.buttonStyle(EchoelRowButtonStyle())
            Button("Remember Sound as Morph Target", systemImage: "square.on.square") {
                soundTarget = sound
            }.buttonStyle(EchoelRowButtonStyle())
            if let target = soundTarget {
                Picker("Sound Morph Amount", selection: $soundMorphPercent) {
                    ForEach(Self.morphChoices, id: \.self) { Text("\($0) %").tag($0) }
                }.pickerStyle(.menu)
                Button("Morph Sound", systemImage: "arrow.triangle.merge") {
                    sound = sound.morphed(towards: target, amount: Double(soundMorphPercent) / 100)
                }.buttonStyle(EchoelRowButtonStyle())
            }
        }
    }

    @ViewBuilder private func recipeSection(frame: Genesis.Frame) -> some View {
        EchoelSection("Recipe", footer: "Save or open a local JSON recipe with the notes' seeds, sound DNA, locks, key and meter. No audio, body readings or account data are included.") {
            Button("Save Recipe", systemImage: "square.and.arrow.up") {
                do {
                    exportDocument = GenesisRecipeFile(try GenesisRecipe(dna: shown, sound: sound,
                        context: frame.context, meter: frame.meter, parts: chosen))
                    savingRecipe = true
                } catch { feedback = error.localizedDescription }
            }.buttonStyle(EchoelRowButtonStyle())
            .disabled(chosen.isEmpty)
            Button("Open Recipe", systemImage: "folder") { openingRecipe = true }
                .buttonStyle(EchoelRowButtonStyle())
        }
    }

    // MARK: - Actions

    private func change(_ next: GenesisDNA, keepVariants: Bool = false) {
        stopListening()
        feedback = nil
        dna = next
        variantRequest = nil
        morphTarget = nil
        if !keepVariants { variants = [] }
    }

    private func reset() {
        stopListening()
        variantRequest = nil
        variants = []
        morphTarget = nil
        feedback = nil
    }

    private func add() {
        stopListening()
        do {
            let proposal = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback, sound: sound)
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
            song = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback, sound: sound).isolatedSong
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

private struct GenesisRecipeFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let recipe: GenesisRecipe
    init(_ recipe: GenesisRecipe) { self.recipe = recipe }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw GenesisRecipe.Failure.invalid }
        recipe = try GenesisRecipe.read(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try recipe.encoded())
    }
}
