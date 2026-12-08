import EchoelCore
import EchoelEngine
import Foundation

@MainActor enum DocumentExportAcceptance {
    /// Reopen a real package, then use the document export that supplies the iOS share sheet.
    /// 48,137 source frames plus Studio's two-second tail give a 137-frame final packet.
    static func immersive(in root: URL) async throws {
        let directory = root.appendingPathComponent("IAMF library", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        let frames = 48_137
        let media = MediaFile(name: "Tone", path: "Media/input.wav", frameCount: frames, sampleRate: 48_000)
        let track = Track(name: "Moving source", kind: .audio,
                          regions: [AudioRegion(media: media.id, start: 0, length: frames)])
        var song = Project(name: "Directional", tempo: 120, tracks: [track], media: [media])
        let points = [AutomationPoint(tick: 0, value: -1), .init(tick: 900, value: -1),
                      .init(tick: 1_020, value: 1), .init(tick: 2_000, value: 1)]
        try Command.setAutomation(.pan(track.id), points: points).apply(to: &song)
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let input = package.appendingPathComponent(media.path)
        try FileManager.default.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tone = (0..<frames).map { Float(sin(Double($0) * 2 * .pi * 500 / 48_000)) * 0.28 }
        try WAVFile.data(left: tone, right: tone, sampleRate: 48_000).write(to: input)
        let store = ProjectStore(project: Project(name: "Empty"))
        let documents = DocumentController(store: store, directory: directory)
        guard documents.open(package), store.project == song,
              let url = await documents.exportImmersive(.iamf, plugins: PluginHost()) else {
            throw NSError(domain: "MediaAcceptance.IAMF", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Could not reopen and export the IAMF song."])
        }
        try FileManager.default.copyItem(at: url, to: root.appendingPathComponent("Directional.iamf"))
    }

    /// Import independent stereo recordings at song start, save, reopen, and export a dry
    /// mix and the four synchronized stems through the same actions as the iOS document.
    static func stems(in root: URL) async throws {
        let directory = root.appendingPathComponent("Stem library", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        let tracks = (1...4).map { Track(name: "Source " + String($0), kind: .audio) }
        let song = Project(name: "Four inputs", tracks: tracks)
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let store = ProjectStore(project: Project())
        let documents = DocumentController(store: store, directory: directory)
        guard documents.open(package) else { throw CocoaError(.fileReadCorruptFile) }
        for (i, track) in tracks.enumerated() {
            let source = root.appendingPathComponent("input-\(i).wav")
            await documents.importAudio(source, placingOn: track.id, at: 0)
            guard store.project.track(track.id)?.regions.count == 1 else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let recorded = store.project
        guard documents.saveNow(), documents.open(package), store.project == recorded else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let plugins = PluginHost()
        guard let mix = await documents.exportWAV(plugins: plugins, loudness: .off),
              let stems = await documents.exportStems(plugins: plugins), documents.lastError == nil else {
            throw NSError(domain: "MediaAcceptance.Stems", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Missing stereo or stem export."])
        }
        try FileManager.default.copyItem(at: mix, to: root.appendingPathComponent("premaster.wav"))
        try FileManager.default.copyItem(at: stems, to: root.appendingPathComponent("stems"))
    }
}
