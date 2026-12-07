import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// The document operations shared by the window and the native command-line renderer.
enum MacSong {
    enum Problem: LocalizedError {
        case filesChanged, hostedUnits, missingAudio(String), emptySong, waveRequired

        var errorDescription: String? {
            switch self {
            case .filesChanged: "The song changed on disk. Reopen it before saving your mix."
            case .hostedUnits: "This song uses an Audio Unit or an unrecognized instrument. Open it in the full Studio to render its mix."
            case .missingAudio(let name): "The song cannot load \(name). Check its Media folder and the available memory."
            case .emptySong: "Place notes or audio on the timeline before exporting."
            case .waveRequired: "Choose a WAV file for the output."
            }
        }
    }

    static func open(_ url: URL) throws -> Project {
        try ProjectLibrary(directory: url.deletingLastPathComponent()).read(url)
    }

    /// Coordinate with Files and other document clients before replacing the song document.
    static func save(_ project: Project, replacing original: Project, at url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
            do {
                guard try open(target) == original else { throw Problem.filesChanged }
                try ProjectLibrary(directory: target.deletingLastPathComponent()).write(project, to: target)
            } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    /// Publish the destination only after the last block and WAV header have been written.
    static func render(_ project: Project, package: URL, to output: URL) throws {
        guard output.pathExtension.lowercased() == "wav" else { throw Problem.waveRequired }
        let usesHostedInstrument = project.tracks.contains {
            $0.kind == .instrument && ($0.instrument.device == .plugin || $0.instrument.device == .unrecognized)
        }
        guard !usesHostedInstrument, !project.masterInserts.contains(where: { !$0.isBypassed }),
              !project.tracks.contains(where: { $0.inserts.contains { !$0.isBypassed } }) else { throw Problem.hostedUnits }
        var buffers: [MediaID: SampleBuffer] = [:]
        var remaining = AudioFileImport.songBudgetBytes
        for id in project.audibleMedia where buffers[id] == nil {
            guard let file = project.mediaFile(id), let location = file.url(in: package) else { throw Problem.missingAudio("audio") }
            do {
                let buffer = try AudioFileImport.decode(location, maximumSeconds: .infinity, maximumFrames: .max,
                                                        maximumValues: remaining / MemoryLayout<Float>.stride)
                buffers[id] = buffer
                remaining = max(0, remaining - buffer.heldBytes)
            } catch { throw Problem.missingAudio(file.name) }
        }
        let rate = 48_000.0
        let frames = OfflineRender.fixedFrameCount(project, sampleRate: rate, samples: buffers)
        guard frames > 0 else { throw Problem.emptySong }
        guard frames <= Int64(WAVFile.maximumFrames(.twentyFour)) else { throw WAVWriter.WriteError.tooLong }
        let temporary = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        let writer = try WAVWriter(url: temporary, sampleRate: rate)
        _ = try OfflineRender.render(project, sampleRate: rate, samples: buffers) { left, right, count in
            try writer.append(left: left, right: right, count: count)
        }
        try writer.finish(cues: WAVFile.cues(for: project, sampleRate: rate))
        if files.fileExists(atPath: output.path) {
            _ = try files.replaceItemAt(output, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: output)
        }
    }
}
