import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A proposal scoped to this navigation entry. Popping it discards all uncommitted choices.
struct GenesisLandscapePage: View {
    private typealias Land = GenesisLandscape
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let generation: Genesis.Generation
    let chosen: Set<Genesis.Part>
    let fallback: CreativeSketch.KeyChoice
    let sound: GenesisSoundDNA?

    private struct Choices: Equatable {
        var scene: Land.Scene
        var mapping: MappingPreset?
        var colour = GenesisAudio.Colour.clean
        var mix = 0.5
        var space = 0.0
    }

    @State private var choices: Choices
    @State private var brief = ""
    @State private var asking = false
    @State private var browser = MediaBrowserModel()
    @State private var family = Land.Kind.sound
    @State private var anchor = Land.Focus(0.5, 0.5)
    @State private var query = ""
    @State private var grooves: [Land.Point] = []
    @State private var busy = false
    @State private var listening = false
    @State private var feedback: String?
    @State private var task: Task<Void, Never>?
    @State private var take: UInt64?
    private struct Review {
        let edit: Genesis.Proposal
        let choices: Choices
    }
    @State private var reviewed: Review?
    @State private var sourceAudio: SampleBuffer?
    @State private var committed = false
    @State private var pendingAudio: String?
    @State private var needsNewSelection = false
    @State private var unavailable = false

    init(generation: Genesis.Generation, chosen: Set<Genesis.Part>, fallback: CreativeSketch.KeyChoice,
         sound: GenesisSoundDNA?, mapping: MappingPreset?) {
        self.generation = generation
        self.chosen = chosen
        self.fallback = fallback
        self.sound = sound
        let first = chosen.contains(.melody) ? Genesis.Part.melody : Genesis.Part.allCases.first(where: chosen.contains) ?? .chords
        _choices = State(initialValue: Choices(scene: Land.Scene(part: first), mapping: mapping))
    }

    private var locked: Bool { sound?.state(for: choices.scene.part, layer: 0)?.locked == true }
    private var ready: Bool {
        phase == .active && !recording.isRecording && !streaming.isOn && !engine.isPlaying && !unavailable
    }
    private var tempo: Double {
        let project = store.project
        let start = project.meterMap.nextBarLine(atOrAfter: Arranging.placedEnd(of: project))
        return project.tempoMap.bpm(at: start)
    }
    private var loop: Land.Loop? {
        switch choices.scene.rhythm {
        case .slices(let value), .drums(let value): value
        default: nil
        }
    }
    private var rhythmName: String {
        switch choices.scene.rhythm {
        case .style(let id): grooves.first { $0.id == id }?.title ?? id
        case .slices(let value): "\(value.file.name) · Slices"
        case .drums(let value): "\(value.file.name) · MIDI drums"
        case nil: "No rhythm"
        }
    }
    private var files: [MediaFile] {
        store.project.media.filter { file in
            guard let audio = documents.samples[file.id] else { return false }
            return GenesisAudio.canSlice(file, buffer: audio)
        }
    }
    private var points: [Land.Point] {
        switch family {
        case .sound: Land.sounds
        case .rhythm: grooves
        case .sample:
            files.compactMap { file in
                guard let reading = browser.readings[file.id.description], let shape = reading.fingerprint else { return nil }
                let bpm = MediaBrowser.tempo(of: file.id, in: store.project) ?? reading.bpm
                return GenesisAudio.point(file: file, fingerprint: shape, bpm: bpm)
            }
        }
    }

    var body: some View {
        let bpm = tempo
        let matches = Land.ranked(points, at: anchor, tempo: bpm, query: query)
        return List {
            proposal
            if !committed && !unavailable {
                categories
                GenesisNavigator(points: matches, tempo: bpm, allowed: ready && !busy, pin: pin)
                controls
                results(matches)
            }
        }
        .echoelList()
        .navigationTitle(StudioPlace.soundLandscape.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !committed {
                    Button {
                        if busy || listening { stop() } else { listen() }
                    } label: {
                        Image(systemName: busy || listening ? "stop.fill" : "play.fill")
                            .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
                    }
                    .disabled(!busy && !listening && (!ready || needsNewSelection))
                    .accessibilityLabel(busy ? "Cancel" : listening ? "Stop Listening" : "Listen to proposal")
                }
            }
        }
        .searchable(text: $query, prompt: "Sound, region or BPM")
        .task {
            let meter = generation.request.meter
            let rows = await Task.detached(priority: .userInitiated) { Land.rhythms(meter: meter) }.value
            if !Task.isCancelled { grooves = rows }
        }
        .task(id: family == .sample && phase == .active) {
            guard family == .sample, phase == .active else { return }
            let jobs = files.map {
                MediaBrowserModel.SoundJob(id: $0.id.description, url: nil, loaded: documents.samples[$0.id],
                                           duration: Double($0.frameCount) / $0.sampleRate)
            }
            await browser.index(jobs)
        }
        .onChange(of: family) { query = "" }
        .onChange(of: choices) {
            stop()
            reviewed = nil
            if loop == nil { sourceAudio = nil }
        }
        .onChange(of: ready) { _, can in if !can { stop() } }
        .onChange(of: store.documentGeneration) { stop(); unavailable = true; dismiss() }
        .onChange(of: store.project) { _, _ in
            if !committed {
                stop()
                unavailable = true
                inform("The song changed. Reopen Sound Landscape to refresh it.")
            }
        }
        .onDisappear { stop() }
    }

    private var proposal: some View {
        EchoelSection("Your mix", footer: "Up to 12 seconds of isolated audio. Live mappings start on song playback only. Adding creates editable tracks after the song in one Undo step.") {
            Text("\(choices.scene.part.title) · \(choices.scene.preset ?? "Current sound")")
                .font(.headline)
            Text("\(rhythmName) · \(tempo.formatted(.number.precision(.fractionLength(0...2)))) BPM")
            if choices.scene.preset != nil {
                Text("Blend \(choices.scene.blend.formatted(.percent))")
            }
            if let feedback { NoteText(feedback) }
            if committed {
                Button("Return to Genesis") { dismiss() }.buttonStyle(EchoelRowButtonStyle())
            } else {
                if !ready && !unavailable { NoteText("Stop playback, recording or streaming to listen or add tracks.") }
                if let pendingAudio { ProgressView("Reading \(pendingAudio)") }
                if busy || listening {
                    Button(busy ? "Cancel" : "Stop Listening", systemImage: "stop.fill") { stop() }
                        .buttonStyle(EchoelRowButtonStyle())
                } else {
                    Button("Listen", systemImage: "play.fill") { listen() }
                        .buttonStyle(EchoelRowButtonStyle())
                        .disabled(!ready || needsNewSelection)
                        .accessibilityIdentifier("studio.genesis.landscape.listen")
                }
                Button("Add Tracks", systemImage: "plus") { add() }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(!ready || busy || needsNewSelection)
                    .accessibilityHint("Adds the current proposal to the arrangement. Undo removes all its tracks.")
                    .accessibilityIdentifier("studio.genesis.landscape.add")
            }
        }
    }

    private var categories: some View {
        EchoelSection("Find a match") {
            Picker("Featured part", selection: Binding(get: { choices.scene.part }, set: {
                choices.scene.part = $0
                choices.scene.preset = nil
            })) {
                ForEach(Genesis.Part.allCases.filter(chosen.contains), id: \.self) { Text($0.title).tag($0) }
            }
            .frame(minHeight: Theme.Size.touch)
            if locked { NoteText("This sound layer is locked. Choose another part or change its lock in Genesis.") }
            Button("Suggest Sound and Rhythm", systemImage: "wand.and.stars") { suggest() }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(locked || busy || committed)
                .accessibilityHint("Local rules match your part, density, meter and destination tempo.")
            assistant
            Picker("Browse", selection: $family) {
                ForEach(Land.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(minHeight: Theme.Size.touch)
            if family == .sample {
                NoteText("Import audio into this song first. Loaded clips up to 30 seconds and 8–192 kHz are measured locally. Silent openings are skipped.")
                if browser.isIndexing { ProgressView("Finding local sounds") }
            } else if family == .rhythm {
                NoteText("Starting patterns in the destination meter. Only lanes the built-in kit can play are used. Search by style or region.")
            } else {
                NoteText("Darker sounds are on the left. Short, sharp attacks sit higher. Pin uses colour for the sound blend and drive for drum intensity.")
            }
        }
    }

    @ViewBuilder private var assistant: some View {
        let status = OnDeviceModel.status
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), status.isAvailable {
            TextField("Describe a sound and groove", text: $brief, axis: .vertical)
                .frame(minHeight: Theme.Size.touch)
                .disabled(busy)
            Button("Ask EchoelAI for a Match", systemImage: "sparkles") { ask() }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(!ready || busy || locked || brief.utf8.count > 512
                          || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityHint("Picks a built-in sound and an optional rhythm locally. Adds no tracks.")
            if brief.utf8.count > 512 { NoteText("Shorten the description to 512 UTF-8 bytes.") }
            if asking { ProgressView("Choosing a local match") }
        } else {
            NoteText(status.sentence + " Suggest Sound and Rhythm still works locally.")
        }
        #else
        NoteText(status.sentence + " Suggest Sound and Rhythm still works locally.")
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func ask() {
        guard ready, !busy, !locked, !committed, OnDeviceModel.status.isAvailable,
              let request = Land.MatchRequest(brief: brief, part: choices.scene.part,
                                              meter: generation.request.meter, tempo: tempo) else { return }
        stop()
        let current = choices
        busy = true
        asking = true
        feedback = nil
        task = Task { @MainActor in
            do {
                let model = LanguageModelSession(tools: [], instructions: Land.MatchRequest.instructions)
                let reply = try await model.respond(to: request.prompt).content
                guard !Task.isCancelled, ready, choices == current else { return }
                stop()
                guard let match = request.resolve(reply) else {
                    inform("No usable match. Try Suggest Sound and Rhythm.")
                    return
                }
                applySuggestion(sound: match.sound, rhythm: match.rhythm)
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                inform("The model could not choose a match. Try Suggest Sound and Rhythm.")
            }
        }
    }
    #endif

    @ViewBuilder private var controls: some View {
        if choices.scene.rhythm != nil || needsNewSelection {
            EchoelSection("Rhythm") {
                if let loop {
                    NoteText("\(loop.hits.count) attacks detected. MIDI estimates one kick, snare or hat per attack. Slices use up to 16 pads, with equal cuts for sparse audio.")
                    if !loop.audibleInMono { NoteText(Genesis.Failure.silentSlices.rawValue) }
                    Picker("Play as", selection: Binding(get: {
                        if case .drums = choices.scene.rhythm { return true }
                        return false
                    }, set: { choices.scene.rhythm = $0 ? .drums(loop) : .slices(loop) })) {
                        if loop.audibleInMono { Text("Sampler slices").tag(false) }
                        if !loop.hits.isEmpty { Text("MIDI drums").tag(true) }
                    }
                    .frame(minHeight: Theme.Size.touch)
                }
                if choices.scene.rhythm != nil {
                    Picker("Speed", selection: $choices.scene.speed) {
                        ForEach(Land.Speed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .frame(minHeight: Theme.Size.touch)
                    Picker("Rearrange", selection: $choices.scene.flip) {
                        ForEach(Land.Flip.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .frame(minHeight: Theme.Size.touch)
                    LandscapeAxis(title: "Rhythm intensity", value: $choices.scene.drive)
                    Toggle("Closing fill", isOn: $choices.scene.fill).frame(minHeight: Theme.Size.touch)
                }
                Button("Remove Rhythm") {
                    stop()
                    choices.scene.rhythm = nil
                    needsNewSelection = false
                    feedback = nil
                }.buttonStyle(EchoelRowButtonStyle())
            }
        }
        EchoelSection("Featured sound", footer: "Colour and space are editable mixer inserts. Space adds stereo motion and narrows bass below 150 Hz. Mapping applies to all primary synth parts.") {
            if choices.scene.preset != nil {
                LandscapeAxis(title: "Sound blend", value: $choices.scene.blend)
                NoteText("Blend moves the envelope, filter and character. At 100% the destination instrument replaces the original.")
                Button("Restore Genesis Sound") { choices.scene.preset = nil }
                    .buttonStyle(EchoelRowButtonStyle())
            }
            Picker("Colour rack", selection: $choices.colour) {
                ForEach(GenesisAudio.Colour.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(minHeight: Theme.Size.touch)
            if choices.colour != .clean { LandscapeAxis(title: "Colour amount", value: $choices.mix) }
            LandscapeAxis(title: "Space", value: $choices.space)
            Picker("Live mapping", selection: $choices.mapping) {
                Text("None").tag(MappingPreset?.none)
                ForEach(MappingPreset.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            .frame(minHeight: Theme.Size.touch)
        }
    }

    private func results(_ matches: [Land.Point]) -> some View {
        EchoelSection("Matches · \(matches.count)", footer: "Choose an entry to select it directly and rank the nearest alternatives first. No hovering or dragging required.") {
            if matches.isEmpty { NoteText("No matches yet. Try another category or clear the search.") }
            ForEach(matches) { point in
                let selected = isSelected(point)
                Button {
                    choose(point, at: point.position, blend: 1)
                } label: {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Label(point.title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                        Text(detail(point)).font(.subheadline).foregroundStyle(Theme.Color.textSecondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(committed || busy || (family == .sound && locked))
            }
        }
    }

    private func detail(_ point: Land.Point) -> String {
        guard let bpm = point.bpm else { return point.detail }
        let speed = Land.Speed.nearest(source: bpm, song: tempo)
        return "\(point.detail) · \(Int(bpm.rounded())) BPM · \(speed.rawValue)"
    }

    private func isSelected(_ point: Land.Point) -> Bool {
        switch point.kind {
        case .sound: return choices.scene.preset == point.id
        case .rhythm: return choices.scene.rhythm == .style(point.id)
        case .sample: return loop?.file.id == point.media
        }
    }

    private func pin(_ point: Land.Point, at focus: Land.Focus) {
        choose(point, at: focus, blend: focus.colour)
    }

    private func choose(_ point: Land.Point, at focus: Land.Focus, blend: Double) {
        guard !committed, !busy else { return }
        guard point.kind != .sound || !locked else { inform(Genesis.Failure.lockedSound.rawValue); return }
        stop()
        anchor = focus
        let speed = Land.Speed.nearest(source: point.bpm, song: tempo)
        switch point.kind {
        case .sound:
            choices.scene.preset = point.id
            choices.scene.blend = blend
            choices.scene.drive = focus.drive
        case .rhythm:
            choices.scene.rhythm = .style(point.id)
            choices.scene.speed = speed
            choices.scene.drive = focus.drive
            needsNewSelection = false
        case .sample:
            analyze(point, speed: speed, drive: focus.drive)
            return
        }
        inform("\(point.title) selected. Listen to check the mix.")
    }

    private func suggest() {
        let request = generation.request
        let match = Land.suggestion(for: choices.scene.part, density: request.dna.density, at: anchor,
                                    meter: request.meter, tempo: tempo)
        applySuggestion(sound: match.sound, rhythm: match.rhythm)
    }

    private func applySuggestion(sound: Land.Point?, rhythm: Land.Point?) {
        choices.scene.preset = sound?.title
        choices.scene.blend = 1
        choices.scene.rhythm = rhythm.map { .style($0.id) }
        choices.scene.speed = .nearest(source: rhythm?.bpm, song: tempo)
        needsNewSelection = false
        inform("\(sound?.title ?? "Current sound") · \(rhythm?.title ?? "No kit pattern in this meter").")
    }

    private func analyze(_ point: Land.Point, speed: Land.Speed, drive: Double) {
        guard let id = point.media, let file = store.project.mediaFile(id),
              let sample = documents.samples[id] else { inform(Genesis.Failure.changedAudio.rawValue); return }
        busy = true
        pendingAudio = point.title
        needsNewSelection = true
        feedback = nil
        task = Task { @MainActor in
            let work = Task.detached(priority: .userInitiated) {
                try GenesisAudio.analyze(file: file, buffer: sample, bpm: point.bpm)
            }
            let outcome = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            stop()
            do {
                let hitList = try outcome.get()
                guard documents.samples[id] === sample, store.project.mediaFile(id) == file else {
                    throw Genesis.Failure.changedAudio
                }
                guard hitList.audibleInMono || !hitList.hits.isEmpty else { throw Genesis.Failure.silentSlices }
                sourceAudio = sample
                choices.scene.rhythm = hitList.audibleInMono ? .slices(hitList) : .drums(hitList)
                choices.scene.speed = speed
                choices.scene.drive = drive
                needsNewSelection = false
                inform("\(rhythmName) selected.")
            } catch {
                needsNewSelection = true
                inform(error.localizedDescription)
            }
        }
    }

    private func plan() throws -> Genesis.Proposal {
        let input = generation.request
        guard Genesis.request(in: store.project, dna: input.dna, fallback: fallback) == input else {
            throw Genesis.Failure.recipe
        }
        try checkSource()
        var scene = choices.scene
        scene.effects = try GenesisAudio.rack(choices.colour, amount: choices.mix, space: choices.space)
        return try Genesis.preview(in: store, dna: input.dna, parts: chosen, fallback: fallback,
                                   sound: sound, mapping: choices.mapping, generation: generation, landscape: scene)
    }

    private func checkSource() throws {
        if let loop {
            guard let sourceAudio, documents.samples[loop.file.id] === sourceAudio else {
                throw Genesis.Failure.changedAudio
            }
        }
    }

    private func listen() {
        guard ready, !busy, !committed, !needsNewSelection else { return }
        stop()
        feedback = nil
        do {
            let proposal = try plan()
            let audio = proposal.isolatedSong.media.first.flatMap { documents.samples[$0.id] }
            let current = choices
            busy = true
            task = Task { @MainActor in
                let buffer = await SketchAudition.worker.landscape(proposal.isolatedSong, sample: audio,
                                                                   origin: proposal.auditionStart)
                guard !Task.isCancelled else { return }
                busy = false
                guard ready, current == choices else { return }
                guard let buffer, engine.canPlay() else { inform("Cannot play this preview. Check the audio source."); return }
                do { try checkSource() } catch { inform(error.localizedDescription); return }
                reviewed = Review(edit: proposal, choices: current)
                engine.stopAudition()
                let token = engine.preview.play(buffer)
                take = token
                listening = true
                while !Task.isCancelled, engine.preview.isPlaying(token) {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
                if !Task.isCancelled, take == token { take = nil; listening = false }
            }
        } catch { inform(error.localizedDescription) }
    }

    private func add() {
        guard ready, !busy, !committed, !needsNewSelection else { return }
        stop()
        do {
            try checkSource()
            let edit: Genesis.Proposal
            if let reviewed, reviewed.choices == choices { edit = reviewed.edit }
            else { edit = try plan() }
            try edit.apply(to: store)
            committed = true
            inform("Added \(edit.layerCount) tracks. One Undo removes the entire edit.")
        } catch { inform(error.localizedDescription) }
    }

    private func inform(_ message: String) {
        feedback = message
        Theme.Accessibility.announce(Announcement(message, priority: .normal))
    }

    private func stop() {
        task?.cancel()
        task = nil
        if pendingAudio != nil { needsNewSelection = false }
        pendingAudio = nil
        asking = false
        busy = false
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
        listening = false
    }
}
