import EchoelCore
import EchoelEngine
import Foundation

@MainActor enum NoteAndImpulseAcceptance {
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "MediaAcceptance.MusicDocument", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// The selected clip starts inside the arrangement. A second clip must sound in the WAV
    /// and must be absent from the single-clip MIDI transfer.
    static func tunedClip(in root: URL) async throws {
        let selected = Clip(name: "Lead A4", length: 3_840, notes: [
            Note(pitch: 69, velocity: 93, start: 0, length: 2_400),
            Note(pitch: 81, velocity: 78, start: 2_880, length: 480)
        ], controls: [ControlChange(kind: .controller(number: 11), start: 3_600, value: 102)])
        let other = Clip(name: "Bass answer", length: 1_920, notes: [Note(pitch: 57, start: 0, length: 1_920)])
        let track = Track(name: "Lead", kind: .instrument, clips: [selected, other], placements: [
            Placement(clip: selected.id, start: 960), Placement(clip: other.id, start: 4_800)
        ])
        var song = Project(name: "Tuning transfer", tempo: 120, tracks: [track])
        for (parameter, value): (SynthParameter, Double) in [(.waveform, 0), (.cutoff, 18_000), (.filterAmount, 0)] {
            try Command.setInstrumentParameter(track.id, key: parameter.key.rawValue, value: value).apply(to: &song)
        }
        let library = ProjectLibrary(directory: root.appendingPathComponent("Tuning library", isDirectory: true))
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let store = ProjectStore()
        let documents = DocumentController(store: store, directory: library.directory)
        guard documents.open(package), store.project == song, let hertz = MusicalContext.typedConcertPitch("437,25") else {
            throw failure("Could not open the reference song and enter 437,25 Hz.")
        }
        try store.perform(.setConcertPitch(hertz: hertz))
        let edited = store.project
        guard documents.saveNow(), try library.read(package) == edited, documents.open(package),
              store.project == edited, store.project.context.concertPitch == 437.25 else {
            throw failure("The saved and reopened song lost its tuning or notes.")
        }
        let transfer = try ClipMIDITransfer(clip: selected.id, project: store.project).exportedFile()
        guard transfer.lastPathComponent == "Lead A4.mid" else { throw failure("Clip MIDI used the wrong filename.") }
        try FileManager.default.copyItem(at: transfer, to: root.appendingPathComponent("selected.mid"))
        try await copyMix(documents, to: root.appendingPathComponent("tuned.wav"))
    }

    /// Use the same two file-picker actions as the insert panel, then render the first,
    /// replaced, undone and saved/reopened responses against an independently prepared pluck.
    static func replaceImpulse(in root: URL) async throws {
        let track = Track(name: "Guitar", kind: .audio)
        let song = Project(name: "Cabinet change", tracks: [track])
        let library = ProjectLibrary(directory: root.appendingPathComponent("IR library", isDirectory: true))
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let store = ProjectStore()
        let documents = DocumentController(store: store, directory: library.directory)
        guard documents.open(package) else { throw failure("Could not open the cabinet reference song.") }
        await documents.importAudio(root.appendingPathComponent("pluck.wav"), placingOn: track.id, at: 0)
        await documents.importConvolution(root.appendingPathComponent("cab-a.wav"), onto: track.id)
        let original = store.project
        guard original.track(track.id)?.regions.count == 1, let insert = original.track(track.id)?.inserts.first,
              let first = ConvolutionInsert.media(of: insert) else { throw failure("Could not import the first cabinet.") }
        try await copyMix(documents, to: root.appendingPathComponent("ir-first.wav"))
        let steps = store.undoStack.count
        await documents.importConvolution(root.appendingPathComponent("cab-b.wav"), onto: track.id, replacing: insert)
        let replaced = store.project
        guard let inserts = replaced.track(track.id)?.inserts, inserts.map(\.id) == [insert.id],
              let second = ConvolutionInsert.media(of: inserts[0]), second != first, store.undoStack.count == steps + 1 else {
            throw failure("Replacing the cabinet lost its insert, response or single undo step.")
        }
        try await copyMix(documents, to: root.appendingPathComponent("ir-second.wav"))
        store.undo()
        guard store.project == original else { throw failure("Undo failed to restore the first cabinet and media.") }
        try await copyMix(documents, to: root.appendingPathComponent("ir-undo.wav"))
        store.redo()
        guard store.project == replaced, documents.saveNow(), documents.open(package), store.project == replaced else {
            throw failure("The replacement cabinet did not survive Redo, Save and Open.")
        }
        try await copyMix(documents, to: root.appendingPathComponent("ir-reopened.wav"))
    }

    private static func copyMix(_ documents: DocumentController, to target: URL) async throws {
        guard let mix = await documents.exportWAV(plugins: PluginHost(), loudness: .off), documents.lastError == nil else {
            throw failure(documents.lastError ?? "The iOS WAV export produced no file.")
        }
        try FileManager.default.copyItem(at: mix, to: target)
    }
}
