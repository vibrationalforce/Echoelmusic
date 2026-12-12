import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// The document operations shared by the window and the native command-line renderer.
enum MacSong {
    enum Problem: LocalizedError {
        case missingAudio(String), emptySong, waveRequired

        var errorDescription: String? {
            switch self {
            case .missingAudio(let name): "The song cannot load \(name). Check its Media folder and the available memory."
            case .emptySong: "Place notes or audio on the timeline before exporting."
            case .waveRequired: "Choose a WAV file for the output."
            }
        }
    }

    /// Publish the destination only after the last block and WAV header have been written.
    static func render(_ project: Project, package: URL, to output: URL) async throws {
        guard output.pathExtension.lowercased() == "wav" else { throw Problem.waveRequired }
        let rate = 48_000.0
        let units = try await MacSongUnits.prepare(project, rate: rate)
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
        guard OfflineRender.unavailableImpulseResponses(in: project, samples: buffers).isEmpty else {
            throw MacSongUnits.Failure.invalidImpulse
        }
        let frames = OfflineRender.fixedFrameCount(project, sampleRate: rate, samples: buffers)
        guard frames > 0 else { throw Problem.emptySong }
        guard frames <= Int64(WAVFile.maximumFrames(.twentyFour)) else { throw WAVWriter.WriteError.tooLong }
        let temporary = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let files = FileManager.default
        defer { try? files.removeItem(at: temporary) }
        let writer = try WAVWriter(url: temporary, sampleRate: rate)
        _ = try OfflineRender.render(project, sampleRate: rate, samples: buffers, units: units.instruments,
                                     effects: units.effects, masterEffects: units.master) { left, right, count in
            try writer.append(left: left, right: right, count: count)
        }
        try units.verifyRendered()
        try writer.finish(cues: WAVFile.cues(for: project, sampleRate: rate))
        if files.fileExists(atPath: output.path) {
            _ = try files.replaceItemAt(output, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: output)
        }
    }
}
