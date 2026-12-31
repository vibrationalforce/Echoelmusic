import EchoelCore
import Foundation
import SwiftUI
import Observation
import UniformTypeIdentifiers
#if canImport(FoundationModels)
import FoundationModels
#endif

enum FilmDirectorError: String, LocalizedError {
    case changed = "The song changed or is busy. Render the storyboard again when the song is ready."
    case budget = "The narration would exceed this device's song memory budget."
    case voiceLength = "This narration needs more than 30 seconds. Shorten it or split the shot."
    case brief = "Use a brief from 1 to 1,200 characters."
    var errorDescription: String? { rawValue }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
private struct WrittenFilmShot {
    @Guide(description: "A short shot title") var title: String
    @Guide(description: "A single visible subject, setting, framing and camera movement") var visual: String
    @Guide(description: "One brief original line of narration in the user's language, or empty for a silent shot") var narration: String
    @Guide(description: "Duration in whole seconds from 2 to 12") var seconds: Int
}

@available(iOS 26.0, *)
@Generable
private struct WrittenFilm {
    var title: String
    @Guide(description: "A short shared reference for characters, setting and visual continuity") var continuity: String
    @Guide(description: "Two to four consecutive shots") var shots: [WrittenFilmShot]
}

@available(iOS 26.0, *)
@MainActor private func draftFilmStoryboard(_ brief: String) async throws -> FilmStoryboard {
    guard (1...1200).contains(brief.trimmingCharacters(in: .whitespacesAndNewlines).count) else { throw FilmDirectorError.brief }
    let session = LanguageModelSession(model: SystemLanguageModel.default, tools: [],
        instructions: "Write a practical short film in the user's language. Use short visual directions and short narration. The user will edit all shots before any footage is made.")
    let result = try await session.respond(to: brief, generating: WrittenFilm.self).content
    let film = FilmStoryboard(title: result.title, continuity: result.continuity,
        shots: result.shots.map { .init(title: $0.title, visual: $0.visual, narration: $0.narration, durationSeconds: $0.seconds) })
    try film.validate()
    return film
}
#endif

/// Use the on-device model when it can answer. The alternative keeps the author's words editable.
@MainActor
func prepareFilmStoryboard(
    _ brief: String, check: @escaping OnDeviceModelStatus.Check = { OnDeviceModel.readiness(audioBusy: false) }
) async throws -> (board: FilmStoryboard, usedModel: Bool, modelStatus: String) {
    try Task.checkCancellation()
    let model = check()
    switch model {
    case .audioPriority, .thermalLimit, .powerLimit, .memoryLimit, .responseTimeout:
        throw model
    default: break
    }
    var status = model.sentence
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *), model.isAvailable {
        do {
            let board = try await OnDeviceModelStatus.run(check: check) { try await draftFilmStoryboard(brief) }
            try Task.checkCancellation()
            return (board, true, "Validated model-generated storyboard.")
        } catch is CancellationError {
            throw CancellationError()
        } catch let reason as OnDeviceModelStatus {
            // An interrupted draft must leave the current shots and stills intact.
            try Task.checkCancellation()
            throw reason
        } catch {
            try Task.checkCancellation()
            status = error.localizedDescription
        }
    }
    #endif
    let typed = try FilmBriefDraft.make(from: brief)
    return (typed.storyboard, false, status)
}

private struct FilmScriptFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let film: FilmStoryboard
    init(_ film: FilmStoryboard) { self.film = film }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw FilmStoryboard.Failure.script }
        film = try FilmStoryboard.read(data)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try film.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(film))
    }
}

@MainActor @Observable private final class FilmWorkingImages {
    // Keep cleanup independent of the UI executor on the iOS 18.0 deployment target.
    private final class Storage {
        var files: [Int: URL] = [:]
        deinit { for url in files.values { try? FileManager.default.removeItem(at: url) } }
    }

    private let storage = Storage()
    var files: [Int: URL] {
        get { access(keyPath: \.files); return storage.files }
        set { withMutation(keyPath: \.files) { storage.files = newValue } }
    }
}

struct FilmDirectorView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase

    private enum DraftSource { case model, text, script(FilmStoryboard) }
    private struct DraftRequest {
        let source: DraftSource
        let original: FilmBriefDraft.Snapshot
    }
    @State private var film = FilmBriefDraft.initialStoryboard
    @State private var pendingReplacement: DraftRequest?

    @State private var images = FilmWorkingImages()
    @State private var selected: [Int: MediaID] = [:]
    @State private var offsets: [Int: Int] = [:]
    @State private var importingTake = false
    @State private var locationSound = true
    private var takes: [MediaFile] { store.project.media.filter { $0.kind == .video } }
    @State private var brief = ""
    @State private var voiceID = ""
    @State private var subtitles = true
    @State private var score = false
    @State private var feedback = ""
    @State private var work: Task<Void, Never>?
    @State private var drafting = false
    @State private var movieURL: URL?
    @State private var stageFiles: [URL] = []
    @State private var lastRange: ClosedRange<Tick>?
    @State private var appliedGeneration: Int?
    @State private var saving = false
    @State private var opening = false
    @State private var voices: [FilmNarrationRenderer.Voice] = []

    var body: some View {
        Form {
            Group {
                Section {
                    NavigationLink("Video Sampler") { VideoSamplerView(destination: nil) }
                        .accessibilityHint("Play movie slices as a sampler and cut the picture from your recorded notes.")
                        .accessibilityIdentifier("studio.film.videoSampler")
                    NavigationLink("Beat Reels") { ReelStudioView() }
                        .frame(minHeight: Theme.Size.touch)
                        .accessibilityHint("Cut a montage to the song, time lyrics and compare up to three openings.")
                        .accessibilityIdentifier("studio.film.beatReels")
                    NavigationLink("Music Clips") { MusicClipsView() }
                        .accessibilityHint("Export eight bars with Echoel Layer or find clips in the arranged video and song mix.")
                        .accessibilityIdentifier("studio.film.musicClips")
                }
                filmBrief
                Section("Storyboard") {
                    TextField("Film title", text: $film.title)
                    TextField("Continuity notes for all shots", text: $film.continuity, axis: .vertical)
                    HStack {
                        Button("Open Script") { opening = true }
                        Spacer()
                        Button("Save Script") { saving = true }.disabled((try? film.validate()) == nil)
                    }.buttonStyle(.borderless)
                }
                ForEach(film.shots.indices, id: \.self) { index in
                    Section("Shot \(index + 1)") {
                        TextField("Shot title", text: $film.shots[index].title)
                        TextField("Visual direction", text: $film.shots[index].visual, axis: .vertical)
                        TextField("Narration or subtitle", text: $film.shots[index].narration, axis: .vertical)
                        Stepper("\(film.shots[index].durationSeconds) seconds", value: $film.shots[index].durationSeconds, in: 1...30)
                        Picker("Picture source", selection: Binding<MediaID?>(get: { selected[index] }, set: { selected[index] = $0 })) {
                            Text("Generate a shot").tag(Optional<MediaID>.none)
                            ForEach(takes, id: \.id) { take in Text(take.name).tag(Optional(take.id)) }
                        }
                        if selected[index] != nil {
                            Stepper("Start in take · \(offsets[index] ?? 0) s", value: Binding(get: { offsets[index] ?? 0 }, set: { offsets[index] = $0 }), in: 0...604_800)
                        } else {
                            generatedSource(at: index)
                        }
                    }
                }
                Section {
                    Button("Import a Source Take") { importingTake = true }
                    Button("Add Shot") {
                        film.shots.append(.init(title: "Shot \(film.shots.count + 1)", visual: "", narration: "", durationSeconds: 5))
                    }.disabled(film.shots.count >= 8)
                    Button("Remove Last Shot") {
                        if let url = images.files.removeValue(forKey: film.shots.count - 1) { try? FileManager.default.removeItem(at: url) }
                        selected.removeValue(forKey: film.shots.count - 1)
                        offsets.removeValue(forKey: film.shots.count - 1)
                        film.shots.removeLast()
                    }.disabled(film.shots.count < 2)
                }
                Section("Sound and edit") {
                    Picker("Narrator", selection: $voiceID) {
                        Text("No voice").tag("")
                        ForEach(voices) { voice in Text("\(voice.name) · \(voice.language)").tag(voice.id) }
                    }
                    Toggle("Include audio from selected takes", isOn: $locationSound)
                    Toggle("Create editable subtitles", isOn: $subtitles)
                    Toggle("Add a MIDI score in the song key", isOn: $score)
                    Button("Render and Add at Playhead") { render() }.disabled((try? film.validate()) == nil)
                    if let range = lastRange, appliedGeneration == store.documentGeneration {
                        Button("Export Film with Song Mix") {
                            launch {
                                var options = VideoExport.Options()
                                options.shape = .landscape
                                options.range = range
                                guard let url = await documents.exportVideo(plugins: engine.plugins, options: options) else {
                                    feedback = documents.lastError ?? "The video export did not finish."
                                    return
                                }
                                try Task.checkCancellation()
                                clearStageFiles()
                                movieURL = url
                                feedback = "Film ready to share."
                            }
                        }
                    }
                    if let movieURL, appliedGeneration == store.documentGeneration {
                        ShareLink("Share Film", item: movieURL)
                        if stageFiles.isEmpty {
                            Button("Prepare HAP for Stage") { prepareStageMovie(movieURL) }
                        } else {
                            ShareLink(items: stageFiles) {
                                Label(stageFiles.count == 1 ? "Share HAP Movie" : "Share HAP Movie and Soundtrack", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }.disabled(work != nil)
            if work != nil { Button("Cancel") { work?.cancel() } }
            if !feedback.isEmpty { Text(feedback) }
        }
        .navigationTitle("Film Director")
        .confirmationDialog("Replace the storyboard and remove its picture selections?",
                            isPresented: Binding(get: { pendingReplacement != nil },
                                                 set: { if !$0 { pendingReplacement = nil } }),
                            titleVisibility: .visible, presenting: pendingReplacement) { request in
            switch request.source {
            case .model:
                Button("Replace with EchoelAI Draft", role: .destructive) { startDraft(request) }
            case .text:
                Button("Replace with My Text", role: .destructive) { startDraft(request) }
            case .script:
                Button("Replace with Opened Script", role: .destructive) { startDraft(request) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Replacing deletes the current generated pictures and clears take selections. Original takes are kept.")
        }
        .onAppear { voices = FilmNarrationRenderer.availableVoices() }
        .onChange(of: phase) { _, value in
            if value != .active { discardDraft() }
        }
        .onChange(of: store.documentGeneration) { discardDraft() }
        .onDisappear { pendingReplacement = nil; work?.cancel() }
        .sheet(isPresented: $importingTake) {
            FilmMediaPicker { url in
                if let take = await documents.importVideoFile(url, placement: nil) {
                    feedback = "\(take.name) is available in each shot’s Picture source menu."
                } else {
                    feedback = documents.lastError ?? "Could not import the take."
                }
            }
        }
        .fileExporter(isPresented: $saving, document: FilmScriptFile(film), contentType: .json,
                      defaultFilename: "Storyboard") { result in
            if case .failure(let error) = result { feedback = error.localizedDescription }
        }
        .fileImporter(isPresented: $opening, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let content = try handle.read(upToCount: 32_769) ?? Data()
                let read = try FilmStoryboard.read(content)
                requestDraft(.script(read))
            } catch { feedback = error.localizedDescription }
        }
    }

    @ViewBuilder private func generatedSource(at index: Int) -> some View {
        if let material = film.shots[index].voxelMaterial, images.files[index] == nil {
            LabeledContent("Voxel material", value: "\(material.surface.title) · \(material.mixPercent)%")
            Text("The title and visual direction set how the blocks move. Save Script keeps this shot’s material.")
                .font(.footnote)
            Button("Update Material from Field") { film.shots[index].voxelMaterial = .current }
                .accessibilityIdentifier("studio.film.voxel.update.\(index)")
            Button("Return to Illustration") { film.shots[index].voxelMaterial = nil }
                .accessibilityIdentifier("studio.film.voxel.reset.\(index)")
        } else {
            FilmStillGeneration(shotDescription: film.continuity + "\n" + film.shots[index].visual) { url in
                if let old = images.files.updateValue(url, forKey: index) { try? FileManager.default.removeItem(at: old) }
            }
            if images.files[index] != nil {
                Button("Remove Shot Image") {
                    if let url = images.files.removeValue(forKey: index) { try? FileManager.default.removeItem(at: url) }
                }
            } else {
                Button("Use Voxel Material from Field") { film.shots[index].voxelMaterial = .current }
                    .accessibilityHint("Copies the current Field material into this shot and animates it when rendered.")
                    .accessibilityIdentifier("studio.film.voxel.use.\(index)")
            }
        }
    }

    private var filmBrief: some View {
        Section {
            TextField("Describe your film", text: $brief, axis: .vertical)
            Button("Draft Storyboard with EchoelAI") { requestDraft(.model) }
                .disabled(brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !currentDraft.canFillAutomatically {
                Button("Use My Text") { requestDraft(.text) }
                    .disabled(brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("Film brief")
        } footer: {
            Text("If the local language model cannot draft the film, your words can fill an empty storyboard. To replace existing shots and pictures with your words, choose Use My Text.")
        }
    }

    private func discardDraft() {
        pendingReplacement = nil
        if drafting { work?.cancel() }
    }

    private var currentDraft: FilmBriefDraft.Snapshot {
        .init(document: store.documentGeneration, board: film, brief: brief,
              pictures: images.files, takes: selected, offsets: offsets)
    }

    private func requestDraft(_ source: DraftSource) {
        guard phase == .active, work == nil, pendingReplacement == nil else { return }
        let request = DraftRequest(source: source, original: currentDraft)
        if request.original.canFillAutomatically { startDraft(request) }
        else { pendingReplacement = request }
    }

    private func startDraft(_ request: DraftRequest) {
        guard phase == .active, request.original == currentDraft else { return }
        launch(storyboard: true) {
            try Task.checkCancellation()
            guard phase == .active, request.original == currentDraft else { throw CancellationError() }
            let board: FilmStoryboard, usedModel: Bool
            switch request.source {
            case .model:
                let check = OnDeviceModel.check(engine: engine, recording: recording,
                                               streaming: streaming, documents: documents)
                let draft = try await prepareFilmStoryboard(request.original.brief, check: check)
                try Task.checkCancellation()
                guard draft.usedModel || request.original.canFillAutomatically else {
                    feedback = "No model draft. Your storyboard and pictures are unchanged. Choose Use My Text to replace them."
                    return
                }
                board = draft.board
                usedModel = draft.usedModel
            case .text:
                board = try FilmBriefDraft.make(from: request.original.brief).storyboard
                usedModel = false
            case .script(let opened):
                board = opened
                usedModel = false
            }
            // A pending still can finish even while the form is disabled.
            try Task.checkCancellation()
            guard phase == .active, request.original == currentDraft else { throw CancellationError() }
            replaceStoryboard(board, usedModel: usedModel)
            if case .script = request.source { feedback = "Storyboard opened." }
        }
    }

    private func launch(storyboard: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        feedback = ""
        drafting = storyboard
        work = Task { @MainActor in
            defer { drafting = false; work = nil }
            do { try await action() }
            catch is CancellationError { feedback = "Cancelled." }
            catch let reason as OnDeviceModelStatus { feedback = reason.sentence }
            catch { feedback = error.localizedDescription }
        }
    }

    private func replaceStoryboard(_ board: FilmStoryboard, usedModel: Bool) {
        clearStills()
        film = board
        feedback = usedModel ? "Review the proposed shots before rendering."
            : "Storyboard created from your wording. Review the shot lengths and add narration if needed."
    }

    private func clearStills() {
        for url in images.files.values { try? FileManager.default.removeItem(at: url) }
        images.files = [:]
        selected = [:]
        offsets = [:]
    }

    private func clearStageFiles() {
        if let directory = stageFiles.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: directory)
        }
        stageFiles = []
    }

    private func prepareStageMovie(_ url: URL) {
        let generation = store.documentGeneration
        launch {
            feedback = "Preparing the HAP stage movie…"
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Echoel-HAP-" + UUID().uuidString, isDirectory: true)
            do {
                let output = try await FilmHapExport.render(url, to: directory)
                try Task.checkCancellation()
                guard store.documentGeneration == generation else { throw FilmDirectorError.changed }
                stageFiles = [output.movie] + (output.soundtrack.map { [$0] } ?? [])
                feedback = output.soundtrack == nil ? "Stage movie ready." : "Stage movie and synchronized WAV soundtrack ready."
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }

    private func render() {
        clearStageFiles()
        lastRange = nil
        movieURL = nil
        let project = store.project, generation = store.documentGeneration
        let start = max(0, engine.playheadTick(in: project))
        let shotImages = images.files, voice = voiceID, chosen = selected, sourceOffsets = offsets
        let keepSourceAudio = locationSound
        var plan = film
        launch {
            try plan.validate()
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let staging = folder.appendingPathComponent("Prepared.echoel", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: folder) }
            var pictures: [MediaFile] = [], narration: [AudioFileImport.Imported?] = []
            var sounds: [AudioFileImport.Imported?] = [], sourceStarts: [Int] = []
            for index in plan.shots.indices {
                try Task.checkCancellation()
                feedback = "Rendering shot \(index + 1) of \(plan.shots.count)…"
                let shot = plan.shots[index]
                var audio: AudioFileImport.Imported?
                if !voice.isEmpty, !shot.narration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let wav = folder.appendingPathComponent("Narration-\(index + 1).wav")
                    let read = try await FilmNarrationRenderer.render(shot.narration, voiceID: voice, to: wav)
                    let seconds = ceil(Double(read.frameCount) / read.sampleRate)
                    guard seconds.isFinite, seconds > 0, seconds <= 30 else { throw FilmDirectorError.voiceLength }
                    plan.shots[index].durationSeconds = max(shot.durationSeconds, Int(seconds))
                    try plan.validate()
                    audio = try await Task.detached(priority: .userInitiated) {
                        try AudioFileImport.importFile(wav, into: staging)
                    }.value
                }
                narration.append(audio)
                if let id = chosen[index] {
                    guard let picture = project.mediaFile(id), let url = documents.mediaURL(picture) else {
                        throw FilmStoryboard.Failure.material
                    }
                    let offset = sourceOffsets[index] ?? 0, length = plan.shots[index].durationSeconds
                    guard Double(offset + length) <= Double(picture.frameCount) / picture.sampleRate + 0.00001 else {
                        throw FilmStoryboard.Failure.material
                    }
                    pictures.append(picture)
                    sourceStarts.append(offset)
                    if keepSourceAudio, let sound = try await FilmLocationSound.extract(url, start: offset, duration: length, in: folder) {
                        let copy = try await Task.detached(priority: .userInitiated) { try AudioFileImport.importFile(sound, into: staging) }.value
                        sounds.append(copy)
                    } else { sounds.append(nil) }
                    continue
                }
                sourceStarts.append(0)
                sounds.append(nil)
                let movie = folder.appendingPathComponent("Shot-\(index + 1).mp4")
                let image = shotImages[index].map { [0: $0] } ?? [:]
                try await FilmShotRenderer.render([plan.shots[index]], to: movie, stills: image)
                var picture = try await VideoFileImport.importFile(movie, into: staging)
                picture.name = shot.title
                pictures.append(picture)
            }
            try Task.checkCancellation()
            lastRange = try documents.addFilm(plan, picture: pictures, narration: narration,
                sourceAudio: sounds, offsets: sourceStarts, from: staging, at: start, in: project, generation: generation,
                subtitles: subtitles, score: score)
            appliedGeneration = store.documentGeneration
            film = plan
            feedback = "Added \(pictures.count) editable shots to the song. Undo removes the film edit."
        }
    }
}
struct FilmMediaPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    let accept: @MainActor (URL) async -> Void

    var body: some View {
        Button("Choose a Video File") { choosing = true }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.movie]) { result in
                if case .success(let url) = result {
                    Task { @MainActor in await accept(url); dismiss() }
                } else { dismiss() }
            }
            .onAppear { choosing = true }
    }
}
