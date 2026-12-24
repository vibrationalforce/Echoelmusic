import EchoelCore
import EchoelEngine
import Foundation
import UIKit

@MainActor enum FilmDirectorAcceptance {
    /// Two locally drawn reference stills and a MIDI cue exercise the same shot renderer,
    /// document transaction, reopen and video exporter that the film editor uses.
    static func run(in root: URL) async throws {
        try await MotionWriterAcceptance.run(in: root)
        let fm = FileManager.default
        let staging = root.appendingPathComponent("StagedFilm.echoel")
        let libraryURL = root.appendingPathComponent("Film library")
        let library = ProjectLibrary(directory: libraryURL)
        let initial = Project(name: "Film rehearsal", tempo: 120)
        let package = library.newURL(for: initial.name)
        try library.write(initial, to: package)
        let store = ProjectStore(project: Project())
        let documents = DocumentController(store: store, directory: libraryURL)
        guard documents.open(package) else { throw CocoaError(.fileReadCorruptFile) }

        let film = FilmStoryboard(title: "Harbour", continuity: "Quiet evening", shots: [
            .init(title: "Quay", visual: "Hold on the quay", narration: "Low tide.", durationSeconds: 1),
            .init(title: "Ferry", visual: "Follow the ferry", narration: "", durationSeconds: 1)
        ])
        var pictures: [MediaFile] = []
        for (index, shot) in film.shots.enumerated() {
            let still = root.appendingPathComponent("film-still-\(index).png")
            let color = index == 0 ? UIColor(red: 0.62, green: 0.38, blue: 0.21, alpha: 1)
                                   : UIColor(red: 0.20, green: 0.39, blue: 0.63, alpha: 1)
            let size = CGSize(width: 128, height: 72)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: still)
            let movie = root.appendingPathComponent("film-shot-\(index).mp4")
            try await FilmShotRenderer.render([shot], to: movie, stills: [0: still])
            pictures.append(try await VideoFileImport.importFile(movie, into: staging))
        }
        var devices = [String: String]()
        if let voice = FilmNarrationRenderer.availableVoices().first(where: { $0.language.hasPrefix("en") }) {
            do {
                let audio = try await FilmNarrationRenderer.render("Low tide at the quay.", voiceID: voice.id,
                    to: root.appendingPathComponent("film-voice.wav"))
                devices["speech"] = "rendered \(audio.frameCount) frames at \(audio.sampleRate) Hz"
            } catch { devices["speech"] = "Voice unavailable for offline rendering: \(error.localizedDescription)" }
        } else { devices["speech"] = "No suitable installed voice" }
        let lines = "A gull at the quay.\nThe ferry reaches the pier."
        let typed = try FilmBriefDraft.make(from: lines)
        guard typed.origin == .typedText, typed.storyboard.shots.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let draft = try await prepareFilmStoryboard(lines)
        try draft.board.validate()
        devices["storyboard"] = draft.usedModel ? "on-device language model" : "author's words, local text layout"
        devices["languageModel"] = draft.modelStatus
        try JSONEncoder().encode(devices).write(to: root.appendingPathComponent("film-capabilities.json"))
        let source = store.project
        let range = try documents.addFilm(film, picture: pictures, narration: [nil, nil], sourceAudio: [nil, nil],
            offsets: [0, 0], from: staging, at: 0, in: source, generation: store.documentGeneration,
            subtitles: true, score: true)
        let placed = store.project
        store.undo()
        guard store.project == source else { throw CocoaError(.fileReadCorruptFile) }
        store.redo()
        guard store.project == placed, documents.saveNow(), documents.open(package), store.project == placed,
              store.project.subtitles.first?.text == "Low tide." else { throw CocoaError(.fileReadCorruptFile) }
        var options = VideoExport.Options()
        options.shape = .landscape
        options.range = range
        guard let exported = await documents.exportVideo(plugins: PluginHost(), options: options) else {
            throw NSError(domain: "MediaAcceptance.FilmDirector", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Film export failed."])
        }
        let copy = root.appendingPathComponent("film-director.mp4")
        try fm.copyItem(at: exported, to: copy)
        try await MusicClipCheck.verify(copy, shape: .landscape, seconds: 2, requireAudio: true)
        do {
            try await MusicClipCheck.verify(copy, shape: .vertical, seconds: 2, requireAudio: true)
            throw NSError(domain: "MediaAcceptance.ClipFrame", code: 1)
        } catch MusicClipCheck.Failure.picture {}
        do {
            try await MusicClipCheck.verify(copy, shape: .landscape, seconds: 1, requireAudio: true)
            throw NSError(domain: "MediaAcceptance.ClipDuration", code: 1)
        } catch MusicClipCheck.Failure.duration {}
        let beforeImport = store.project.tracks
        guard let take = await documents.importVideoFile(copy, placement: nil),
              store.project.media.contains(where: { $0.id == take.id }), store.project.tracks == beforeImport else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let stage = try await FilmHapExport.render(copy, to: root.appendingPathComponent("film-stage", isDirectory: true))
        guard stage.soundtrack != nil, fm.fileExists(atPath: stage.movie.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let sound = try await FilmLocationSound.extract(copy, start: 1, duration: 1, in: root) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try fm.copyItem(at: sound, to: root.appendingPathComponent("film-location.m4a"))
    }
}
