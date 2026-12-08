import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(FoundationModels)
import FoundationModels
#endif

private enum FilmDirectorError: String, LocalizedError {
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
@MainActor private func writeFilm(_ brief: String) async throws -> FilmStoryboard {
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

struct FilmDirectorView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(StudioRouter.self) private var router

    @State private var film = FilmStoryboard(title: "Untitled Film", continuity: "", shots: [
        .init(title: "Opening", visual: "", narration: "", durationSeconds: 5)
    ])
    @State private var selected: [Int: MediaID] = [:]
    @State private var offsets: [Int: Int] = [:]
    @State private var brief = ""
    @State private var importingTake = false
    @State private var subtitles = true
    @State private var score = false
    @State private var feedback = ""
    @State private var work: Task<Void, Never>?
    @State private var lastRange: ClosedRange<Tick>?
    @State private var appliedGeneration: Int?
    @State private var saving = false
    @State private var opening = false
    private var takes: [MediaFile] { store.project.media.filter { $0.kind == .video } }

    var body: some View {
        Form {
            Group {
                #if canImport(FoundationModels)
                if #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability {
                    Section("Film brief") {
                        TextField("Describe your film", text: $brief, axis: .vertical)
                        Button("Draft Storyboard with EchoelAI") {
                            launch {
                                let draft = try await writeFilm(brief)
                                try Task.checkCancellation()
                                clearSelection()
                                film = draft
                                feedback = "Review the storyboard before rendering."
                            }
                        }.disabled(brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Text("The local language model is unavailable. You can write and edit the storyboard here.")
                }
                #else
                Text("Write your storyboard below. Rendering takes place on this device.")
                #endif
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
                        TextField("Subtitle or narration script", text: $film.shots[index].narration, axis: .vertical)
                        Stepper("\(film.shots[index].durationSeconds) seconds", value: $film.shots[index].durationSeconds, in: 1...30)
                        Picker("Project take", selection: Binding<MediaID?>(get: { selected[index] }, set: { selected[index] = $0 })) {
                            Text("Choose footage").tag(Optional<MediaID>.none)
                            ForEach(takes, id: \.id) { take in Text(take.name).tag(Optional(take.id)) }
                        }
                        Stepper("Start in take · \(offsets[index] ?? 0) s", value: Binding(get: { offsets[index] ?? 0 }, set: { offsets[index] = $0 }), in: 0...604_800)
                    }
                }
                Section {
                    Button("Add Shot") {
                        film.shots.append(.init(title: "Shot \(film.shots.count + 1)", visual: "", narration: "", durationSeconds: 5))
                    }.disabled(film.shots.count >= 8)
                    Button("Remove Last Shot") {
                        selected.removeValue(forKey: film.shots.count - 1)
                        offsets.removeValue(forKey: film.shots.count - 1)
                        film.shots.removeLast()
                    }.disabled(film.shots.count < 2)
                }
                Section("Sound and edit") {
                    Button("Import Video into Song") { importingTake = true }
                    Toggle("Create editable subtitles", isOn: $subtitles)
                    Toggle("Add a MIDI score in the song key", isOn: $score)
                    Button("Apply Cut at Playhead") { applyCut() }
                        .disabled((try? film.validate()) == nil || film.shots.indices.contains { selected[$0] == nil })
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
                                router.share(url)
                                feedback = "Film ready to share."
                            }
                        }
                    }
                }
            }.disabled(work != nil)
            if work != nil { Button("Cancel") { work?.cancel() } }
            if !feedback.isEmpty { Text(feedback) }
        }
        .navigationTitle("Film Director")
        .onDisappear { work?.cancel() }
        .sheet(isPresented: $importingTake) {
            FilmMediaPicker { url in
                let tick = max(0, engine.playheadTick(in: store.project))
                await documents.importVideo(url, onto: nil, at: tick)
                feedback = documents.lastError ?? "Take available in the project."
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
                clearSelection()
                film = read
            } catch { feedback = error.localizedDescription }
        }
    }

    private func launch(_ action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        feedback = ""
        work = Task { @MainActor in
            defer { work = nil }
            do { try await action() }
            catch is CancellationError { feedback = "Cancelled." }
            catch { feedback = error.localizedDescription }
        }
    }

    private func clearSelection() {
        selected = [:]
        offsets = [:]
    }

    private func applyCut() {
        do {
            let original = store.project
            let start = max(0, engine.playheadTick(in: original))
            let media = try film.shots.indices.map { index in
                guard let id = selected[index], let take = original.mediaFile(id) else { throw FilmStoryboard.Failure.material }
                return FilmStoryboard.Media(picture: take, voice: nil, sourceSecond: offsets[index] ?? 0)
            }
            let commands = try film.placement(in: original, at: start, media: media, subtitles: subtitles, score: score)
            let times = try film.boundaries(in: original, startingAt: start)
            try store.perform(commands, title: "Add Film Storyboard")
            lastRange = times[0]...times[times.count - 1]
            appliedGeneration = store.documentGeneration
            feedback = "Added \(media.count) editable shots. Undo removes the film edit."
        } catch { feedback = error.localizedDescription }
    }
}

private struct FilmMediaPicker: View {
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
