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
struct GenesisPage: View {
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
    @State private var generation: Genesis.Generation?
    @State private var variantTask: Task<Void, Never>?
    @State private var layeredSound = false
    @State private var soundDNA = GenesisSoundDNA(seed: 0)
    @State private var mapping: MappingPreset?
    @State private var savingRecipe = false
    @State private var openingRecipe = false
    @State private var recipeDocument: GenesisRecipeFile?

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
        let request = Genesis.request(in: project, dna: shown, fallback: fallback)
        let ready: Genesis.Generation? = generation?.request == request ? generation : nil
        let score = ready?.score
        return List {
            EchoelSection("Result", footer: "Written from seeds in the song's key, on this device; no model runs here. The key, the tempo and the sounds stay yours.") {
                if let score { result(score) } else { ProgressView("Preparing result") }
                if project.context.scale == .chromatic {
                    Picker("Scale for Genesis", selection: $fallback) {
                        ForEach(CreativeSketch.KeyChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    NoteText("The song has no key yet, so Genesis uses its root with this scale. The song's key stays as it is.")
                }
            }
            EchoelSection("Explore", footer: "Find sounds, rhythms and slices by feel. Try them with the current parts and add the result in one edit.") {
                if let ready, !ready.score.isEmpty, !chosen.isEmpty {
                    NavigationLink {
                        GenesisLandscapePage(generation: ready, chosen: chosen, fallback: fallback,
                                             sound: layeredSound ? soundDNA : nil, mapping: mapping)
                    } label: {
                        Label(StudioPlace.soundLandscape.title, systemImage: "point.3.filled.connected.trianglepath.dotted")
                            .frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityHint("Browse by touch, a list, body signals or a MIDI controller.")
                    .accessibilityIdentifier("studio.genesis.landscape")
                } else {
                    NoteText("Prepare a result and select at least one part to explore sounds.")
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
            variationSection(context: request.context, meter: request.meter)
            soundSection
            EchoelSection("Mapping", footer: "Optional routes are applied only to primary tracks using the song's existing modulation table. No sensor is started. Listening plays the base sound.") {
                Picker("Mapping", selection: $mapping) {
                    Text("None").tag(MappingPreset?.none)
                    ForEach(MappingPreset.allCases, id: \.self) { preset in
                        Text(preset.rawValue).tag(Optional(preset))
                    }
                }
            }
            EchoelSection("Recipe", footer: "Save the seeds, locks, sound morph and original musical context as a local recipe. The song itself keeps the editable notes and actual sound settings.") {
                Button("Save Recipe", systemImage: "square.and.arrow.up") { saveRecipe(request) }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(chosen.isEmpty || score?.isEmpty != false)
                Button("Open Recipe", systemImage: "folder") { openingRecipe = true }
                    .buttonStyle(EchoelRowButtonStyle())
            }
            EchoelSection("Add", footer: "Listen plays up to 12 seconds of the base sound. Add Tracks adds the chosen parts and sound layers after the song; one Undo removes the entire edit.") {
                Button(isRendering ? "Preparing Audio…" : StudioPlace.listen.title, systemImage: "speaker.wave.2") { if let ready { listen(generation: ready) } }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(!canListen || isRendering || score?.isEmpty != false || chosen.isEmpty)
                if take != nil || isRendering {
                    Button("Stop Listening", systemImage: "stop") { stopListening() }
                        .buttonStyle(EchoelRowButtonStyle())
                }
                if !canListen { NoteText("Stop playback, recording or streaming to listen to the result on its own.") }
                Button(StudioPlace.addTracks.title, systemImage: "plus") { if let ready { add(generation: ready) } }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(recording.isRecording || score?.isEmpty != false || chosen.isEmpty)
                    .accessibilityHint("Adds editable tracks for the chosen parts and sound layers.")
                if let feedback { NoteText(feedback) }
            }
        }
        .echoelList()
        .task(id: request) {
            let value = await Genesis.generationWorker.generate(request)
            guard !Task.isCancelled else { return }
            generation = value
        }
        .onChange(of: store.documentGeneration) { reset() }
        .onChange(of: request.context) { stopVariants(); variants = []; stopListening() }
        .onChange(of: request.meter) { stopVariants(); variants = []; stopListening() }
        .onChange(of: chosen) { stopListening() }
        .onChange(of: shown) { stopListening() }
        .onChange(of: soundDNA) { stopListening() }
        .onChange(of: layeredSound) { stopListening() }
        .onChange(of: mapping) { stopListening() }
        .onChange(of: canListen) { _, allowed in if !allowed { stopListening() } }
        .onDisappear { stopVariants(); stopListening() }
        .fileExporter(isPresented: $savingRecipe, document: recipeDocument, contentType: .json,
                      defaultFilename: "Genesis Recipe") { result in
            if case .failure(let error) = result { feedback = error.localizedDescription }
            recipeDocument = nil
        }
        .fileImporter(isPresented: $openingRecipe, allowedContentTypes: [.json]) { result in
            openRecipe(result)
        }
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
                NoteText("Composition Morph: \(morph.amount.formatted(.percent.precision(.fractionLength(0...6)))).")
            }
        }
    }

    private func partRow(_ part: Genesis.Part, score: Genesis.Score?) -> some View {
        let locked = dna.parts[part]?.locked ?? false
        let included = chosen.contains(part)
        let count = score?.events(part).count
        return HStack(spacing: Theme.Space.s) {
            Toggle(isOn: Binding(get: { included }, set: { on in
                if on { chosen.insert(part) } else { chosen.remove(part) }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.title).foregroundStyle(Theme.Color.text)
                    Text((count.map { "\($0) notes" } ?? "Preparing notes") + " · seed \(dna.parts[part]?.seed ?? 0)")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            }
            .accessibilityLabel(part.title)
            .accessibilityValue(included ? "included, " + (count.map { "\($0) notes" } ?? "preparing notes") : "left out")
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

    @ViewBuilder private func variationSection(context: MusicalContext, meter: TimeSignature) -> some View {
        EchoelSection("Variations", footer: "Up to eight different results around this one. Choosing one makes it the result; Morph blends towards it bar by bar instead.") {
            Button("Show Variations", systemImage: "square.grid.2x2") {
                startVariants(context: context, meter: meter)
            }
            .buttonStyle(EchoelRowButtonStyle())
            .disabled(variantTask != nil)
            .accessibilityHint("Offers up to eight results without changing the song.")
            if variantTask != nil {
                ProgressView("Preparing variations")
                Button("Cancel Variations") { stopVariants() }
            }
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
            if variants.count == 1 { NoteText("Only one distinct result is available with this DNA and its locks.") }
            if morphTarget != nil {
                Picker("Morph Amount", selection: $morphPercent) {
                    ForEach(Self.morphChoices, id: \.self) { Text("\($0) %").tag($0) }
                }
                .pickerStyle(.menu)
                Button("Keep Morph", systemImage: "checkmark") { change(shown) }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Keeps the blended result. Evolve changes it further; Randomize starts a new one.")
            } else if let morph = dna.morph {
                // A saved or kept composition morph already owns its target. Preserve any
                // fractional amount in the recipe rather than rebuilding the target or rounding.
                let choices = Array(Set(Self.morphChoices.map { Double($0) / 100 } + [morph.amount])).sorted()
                Picker("Morph Amount", selection: Binding(get: { dna.morph?.amount ?? 0 }, set: { amount in
                    change(dna.withMorphAmount(amount), keepVariants: true)
                })) {
                    ForEach(choices, id: \.self) { amount in
                        Text(amount.formatted(.percent.precision(.fractionLength(0...6)))).tag(amount)
                    }
                }
                .pickerStyle(.menu)
                Button("Clear Morph") { change(dna.withoutMorph, keepVariants: true) }
                    .buttonStyle(EchoelRowButtonStyle())
            }
        }
    }

    @ViewBuilder private var soundSection: some View {
        EchoelSection("Sound DNA", footer: "Layered sound uses up to eight ordinary synth tracks, with independent sound seeds and locks. Morph is a control-path timbre interpolation; a locked layer keeps its base sound.") {
            Toggle("Layered Sound", isOn: $layeredSound)
            if layeredSound {
                ForEach(Genesis.Part.allCases.filter(chosen.contains), id: \.self) { part in
                    ForEach(0..<GenesisSoundDNA.layerCount(for: part), id: \.self) { index in
                        let state = soundDNA.state(for: part, layer: index)
                        let locked = state?.locked ?? false
                        Button {
                            soundDNA = soundDNA.locking(part, layer: index, !locked)
                        } label: {
                            Label("\(part.title) \(index + 1) · \(locked ? "Locked" : "Free")",
                                  systemImage: locked ? "lock.fill" : "lock.open")
                                .frame(minHeight: Theme.Size.touch)
                        }
                        .buttonStyle(EchoelRowButtonStyle())
                        .accessibilityLabel("Lock sound layer \(part.title) \(index + 1)")
                        .accessibilityValue(locked ? "locked" : "free")
                        .accessibilityAddTraits(locked ? .isSelected : [])
                    }
                }
                Button("Randomize Sound", systemImage: "dice") {
                    soundDNA = soundDNA.randomized(entropy: UInt64.random(in: 0...Genesis.maximumSeed))
                }
                .buttonStyle(EchoelRowButtonStyle())
                Button("Evolve Sound", systemImage: "arrow.forward.circle") { soundDNA = soundDNA.evolved() }
                    .buttonStyle(EchoelRowButtonStyle())
                Button("New Sound Morph Target", systemImage: "arrow.triangle.branch") {
                    let target = GenesisSoundDNA(seed: UInt64.random(in: 0...Genesis.maximumSeed))
                    let amount = soundDNA.hasMorphTarget ? soundDNA.morphPercent : 50
                    soundDNA = soundDNA.morphing(towards: target, percent: amount)
                }
                .buttonStyle(EchoelRowButtonStyle())
                if soundDNA.hasMorphTarget {
                    // A recipe can contain any integer percentage, not only the picker presets.
                    let choices = Array(Set(Self.morphChoices + [soundDNA.morphPercent])).sorted()
                    Picker("Sound Morph Amount", selection: Binding(get: { soundDNA.morphPercent }, set: { amount in
                        soundDNA = soundDNA.withMorphPercent(amount)
                    })) {
                        ForEach(choices, id: \.self) { Text("\($0) %").tag($0) }
                    }
                    NoteText("Sound Morph: \(soundDNA.morphPercent) %")
                    Button("Clear Sound Morph") { soundDNA = soundDNA.withoutMorph }
                }
            }
        }
    }

    private func startVariants(context: MusicalContext, meter: TimeSignature) {
        guard variantTask == nil else { return }
        stopListening()
        let input = Genesis.GenerationRequest(dna: dna.withoutMorph, context: context, meter: meter)
        variantTask = Task { @MainActor in
            let choices = await Genesis.generationWorker.variants(input)
            guard !Task.isCancelled else { return }
            variantTask = nil
            variants = choices ?? []
        }
    }

    private func stopVariants() {
        variantTask?.cancel()
        variantTask = nil
    }

    private func saveRecipe(_ request: Genesis.GenerationRequest) {
        do {
            let recipe = try GenesisRecipe(request: request, sound: layeredSound ? soundDNA : nil,
                                           parts: chosen, mapping: mapping)
            recipeDocument = GenesisRecipeFile(recipe)
            savingRecipe = true
        } catch { feedback = error.localizedDescription }
    }

    private func openRecipe(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: GenesisRecipe.maximumBytes + 1) ?? Data()
            let recipe = try GenesisRecipe.read(bytes)
            let key: CreativeSketch.KeyChoice = recipe.context.scale == .minor ? .minor : .major
            let input = Genesis.request(in: store.project, dna: recipe.dna, fallback: key)
            guard recipe.matches(input) else { throw Genesis.Failure.recipe }
            reset()
            dna = recipe.dna
            fallback = key
            chosen = Set(recipe.parts)
            layeredSound = recipe.sound != nil
            soundDNA = recipe.sound ?? GenesisSoundDNA(seed: 0)
            mapping = recipe.mapping
            feedback = "Recipe loaded. Listen or Add Tracks; the song has not changed."
        } catch { feedback = error.localizedDescription }
    }

    // MARK: - Actions

    private func change(_ next: GenesisDNA, keepVariants: Bool = false) {
        stopVariants()
        stopListening()
        feedback = nil
        dna = next
        morphTarget = nil
        if !keepVariants { variants = [] }
    }

    private func reset() {
        stopVariants()
        stopListening()
        variants = []
        morphTarget = nil
        feedback = nil
    }

    private func add(generation: Genesis.Generation) {
        stopListening()
        do {
            let proposal = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback,
                                               sound: layeredSound ? soundDNA : nil, mapping: mapping, generation: generation)
            try proposal.apply(to: store)
            let names = proposal.parts.map(\.title).joined(separator: ", ")
            feedback = "Added \(proposal.layerCount) tracks: \(names). One Undo removes the entire edit."
            Theme.Accessibility.announce(Announcement("Genesis added \(names)", priority: .normal))
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func listen(generation: Genesis.Generation) {
        guard canListen, !isRendering, engine.canPlay() else { return }
        stopListening()
        feedback = nil
        let song: Project
        let start: Tick
        do {
            let proposal = try Genesis.preview(in: store, dna: shown, parts: chosen, fallback: fallback,
                                               sound: layeredSound ? soundDNA : nil, mapping: mapping, generation: generation)
            song = proposal.isolatedSong
            start = proposal.auditionStart
        } catch {
            feedback = error.localizedDescription
            return
        }
        let auditionToken = auditionGeneration
        isRendering = true
        // The shared worker serializes auditions; a cancelled or stale render never plays.
        auditionTask = Task { @MainActor in
            let buffer = await SketchAudition.worker.render(song, arrangementSwingOrigin: start)
            guard !Task.isCancelled, auditionGeneration == auditionToken else { return }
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
        guard let bytes = configuration.file.regularFileContents else { throw Genesis.Failure.recipe }
        recipe = try GenesisRecipe.read(bytes)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try recipe.data())
    }
}
