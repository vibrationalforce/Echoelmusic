import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation

@MainActor enum DocumentExportAcceptance {
    /// The app's actual save-on-leave and rename paths, including a replacement in Files.
    static func recovery(in root: URL) async throws {
        let directory = root.appendingPathComponent("Document recovery", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        let original = library.newURL(for: "Original")
        let other = library.newURL(for: "Other")
        let primary = original.appendingPathComponent(ProjectLibrary.documentName)
        let broken = Data("{".utf8)
        let first = Project(name: "Original", tempo: 100)
        let second = Project(name: "Other")
        try library.write(first, to: original)
        try library.write(Project(name: "Original", tempo: 130), to: original)
        try library.write(second, to: other)
        try broken.write(to: primary)
        let store = ProjectStore(project: Project(name: "Empty"))
        let documents = DocumentController(store: store, directory: directory)
        guard documents.open(original), store.project == first, documents.open(other),
              try Data(contentsOf: primary) == broken, documents.open(original) else {
            throw NSError(domain: "MediaAcceptance.ReadOnlyRecovery", code: 1)
        }
        let moved = try library.rename(original, to: "Relocated")
        let replacement = Project(name: "Replacement", tempo: 87)
        try library.write(replacement, to: original)
        documents.renameSong(to: "Restored")
        guard let restored = documents.currentURL,
              !FileManager.default.fileExists(atPath: moved.path),
              try library.read(original) == replacement,
              try library.read(restored).name == "Restored",
              try library.read(restored).tempo == 100 else {
            throw NSError(domain: "MediaAcceptance.IdentityOnRename", code: 2)
        }
        let entries = try FileManager.default.contentsOfDirectory(at: restored, includingPropertiesForKeys: nil)
        guard let copy = entries.first(where: { $0.lastPathComponent.hasPrefix("project.unreadable-") }),
              try Data(contentsOf: copy) == broken else {
            throw NSError(domain: "MediaAcceptance.OriginalRetained", code: 3)
        }
        try await oversizedRecovery(in: root)
    }

    /// The same saveNow() used when the scene leaves the foreground. An unedited
    /// fallback must be a read-only visit. The first edit survives switching songs.
    private static func oversizedRecovery(in root: URL) async throws {
        let folder = root.appendingPathComponent("Oversized document recovery", isDirectory: true)
        let library = ProjectLibrary(directory: folder)
        let song = library.newURL(for: "Large")
        let other = library.newURL(for: "Next")
        try library.write(Project(name: "Large", tempo: 100), to: song)
        try library.write(Project(name: "Large", tempo: 130), to: song)
        try library.write(Project(name: "Next"), to: other)
        let primary = song.appendingPathComponent(ProjectLibrary.documentName)
        let handle = try FileHandle(forWritingTo: primary)
        try handle.truncate(atOffset: UInt64(ProjectCodec.maximumDocumentBytes) + 1)
        try handle.close()
        let store = ProjectStore(project: Project(name: "Empty"))
        let documents = DocumentController(store: store, directory: folder)
        let previous = song.appendingPathComponent(ProjectLibrary.previousDocumentName)
        let spare = try Data(contentsOf: previous)
        guard let original = ProjectLibrary.identity(of: primary),
              documents.open(song), store.project.tempo == 100, documents.saveNow(),
              documents.open(other), try library.list().count == 2, documents.open(song),
              ProjectLibrary.identity(of: primary) == original else {
            throw NSError(domain: "MediaAcceptance.OversizeReadOnly", code: 1)
        }
        try store.perform(.setTempo(bpm: 116))
        guard !documents.saveNow(), !documents.open(other) else {
            throw NSError(domain: "MediaAcceptance.OversizePendingSwitch", code: 2)
        }
        // No suspension yet. This edit lands while the first snapshot is in flight.
        try store.perform(.setTempo(bpm: 117))
        await documents.recoverySettled()
        guard documents.saveError == nil, documents.saveNow(), let copy = documents.currentURL,
              copy != song, try library.list().count == 3, try library.read(copy).tempo == 117,
              documents.open(other), documents.open(copy), store.project.tempo == 117 else {
            throw NSError(domain: "MediaAcceptance.OversizeSave", code: 2)
        }
        try store.perform(.setTempo(bpm: 118))
        guard documents.saveNow(), documents.currentURL == copy, try library.read(copy).tempo == 118,
              try library.list().count == 3, ProjectLibrary.identity(of: primary) == original,
              try Data(contentsOf: previous) == spare, try library.readRecovering(song).project.tempo == 100 else {
            throw NSError(domain: "MediaAcceptance.OversizeNextSave", code: 3)
        }
        guard documents.open(song) else { throw NSError(domain: "MediaAcceptance.OversizeReopen", code: 4) }
        documents.renameSong(to: "New name")
        await documents.recoverySettled()
        guard let named = documents.currentURL, named != song, try library.read(named).name == "New name",
              ProjectLibrary.identity(of: primary) == original, try Data(contentsOf: previous) == spare,
              documents.open(song), documents.newTakeTarget() == nil else {
            throw NSError(domain: "MediaAcceptance.OversizeNoOriginalRecording", code: 5)
        }
        await documents.recoverySettled()
        guard let target = documents.newTakeTarget(), let recording = documents.currentURL, recording != song,
              target.url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
                == recording.standardizedFileURL.path else {
            throw NSError(domain: "MediaAcceptance.OversizeFirstWriter", code: 5)
        }
        documents.takeAbandoned(target)
        guard documents.open(song) else { throw NSError(domain: "MediaAcceptance.OversizeRetry", code: 6) }
        try store.perform(.setTempo(bpm: 119))
        let moved = folder.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: song, to: moved)
        guard !documents.saveNow(), documents.saveError != nil, !documents.open(other),
              store.project.tempo == 119 else {
            throw NSError(domain: "MediaAcceptance.OversizeUnsafeSwitch", code: 7)
        }
        try FileManager.default.moveItem(at: moved, to: song)
        guard !documents.saveNow() else { throw NSError(domain: "MediaAcceptance.OversizePending", code: 8) }
        await documents.recoverySettled()
        guard documents.saveError == nil, let retried = documents.currentURL,
              retried != song, try library.read(retried).tempo == 119,
              ProjectLibrary.identity(of: primary) == original, try Data(contentsOf: previous) == spare else {
            throw NSError(domain: "MediaAcceptance.OversizeRetry", code: 8)
        }
    }

    /// Reopen a real package, then use the document export that supplies the iOS share sheet.
    /// 48,137 source frames plus Studio's two-second tail give a 137-frame final packet.
    static func immersive(in root: URL) async throws {
        let directory = root.appendingPathComponent("IAMF library", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        let frames = 48_137
        let media = MediaFile(name: "Tone", path: "Media/input.wav", frameCount: frames, sampleRate: 48_000)
        let track = Track(name: "Moving source", kind: .audio,
                          regions: [AudioRegion(media: media.id, start: 0, length: frames)])
        let chart = MediaFile(name: "Chart", path: "Media/chart.mp4", frameCount: 96_000,
                              sampleRate: 48_000, kind: .video)
        let picture = Track(name: "Picture", kind: .video,
                            regions: [AudioRegion(media: chart.id, start: 0, length: chart.frameCount)])
        var song = Project(name: "Directional", tempo: 120, tracks: [track, picture], media: [media, chart])
        let points = [AutomationPoint(tick: 0, value: -1), .init(tick: 900, value: -1),
                      .init(tick: 1_020, value: 1), .init(tick: 2_000, value: 1)]
        try Command.setAutomation(.pan(track.id), points: points).apply(to: &song)
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let input = package.appendingPathComponent(media.path)
        try FileManager.default.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("source.mp4"),
                                         to: package.appendingPathComponent(chart.path))
        var tone = (0..<frames).map { Float(sin(Double($0) * 2 * .pi * 500 / 48_000)) * 0.28 }
        // Five complete periods at double amplitude align with the first picture cue (frame 12).
        for i in 19_200..<19_680 { tone[i] *= 2 }
        try WAVFile.data(left: tone, right: tone, sampleRate: 48_000).write(to: input)
        let store = ProjectStore(project: Project(name: "Empty"))
        let documents = DocumentController(store: store, directory: directory)
        let plugins = PluginHost()
        guard documents.open(package), store.project == song,
              let url = await documents.exportImmersive(.iamf, plugins: plugins) else {
            throw NSError(domain: "MediaAcceptance.IAMF", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Could not reopen and export the IAMF song."])
        }
        let raw = root.appendingPathComponent("Directional.iamf")
        try FileManager.default.copyItem(at: url, to: raw)

        // Same project, different delivery. The raw export keeps its trim. The movie must
        // render to 93 video frames / 155 whole IAMF units and preserve the first share.
        var options = VideoExport.Options()
        options.immersive = true
        options.shape = .landscape
        options.fit = .fit
        options.loudness = .off
        // Unsupported combinations must fail before rendering. Never return an AAC fallback.
        var hevc = options, sphere = options, excerpt = options, normalized = options
        hevc.codec = .hevc
        sphere.shape = .spherical
        excerpt.range = 0...960
        normalized.loudness = .minus14
        for rejected in [hevc, sphere, excerpt, normalized] {
            guard await documents.exportVideo(plugins: plugins, options: rejected) == nil,
                  documents.lastError != nil, !documents.isExporting else {
                throw NSError(domain: "MediaAcceptance.IAMFMovie", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Unsupported immersive settings did not fail cleanly."])
            }
        }
        guard let movie = await documents.exportVideo(plugins: plugins, options: options),
              movie.pathExtension == "mp4", !documents.isExporting, documents.lastError == nil,
              FileManager.default.contentsEqual(atPath: url.path, andPath: raw.path) else {
            throw NSError(domain: "MediaAcceptance.IAMFMovie", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Missing movie or changed IAMF share."])
        }
        try FileManager.default.copyItem(at: movie, to: root.appendingPathComponent("Directional.mp4"))
    }

    /// The public stereo-movie entry point must not read the edited tempo after its mix snapshot.
    /// Keep a separately shared WAV alive while the movie uses and discards its temporary mix.
    static func stereoSnapshot(in root: URL) async throws {
        let directory = root.appendingPathComponent("Stereo movie library", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        let frames = 96_000
        let media = MediaFile(name: "Tone", path: "Media/input.wav", frameCount: frames, sampleRate: 48_000)
        let chart = MediaFile(name: "Chart", path: "Media/chart.mp4", frameCount: frames,
                              sampleRate: 48_000, kind: .video)
        let tracks = [
            Track(name: "Tone", kind: .audio,
                  regions: [AudioRegion(media: media.id, start: 0, length: frames)]),
            Track(name: "Picture", kind: .video,
                  regions: [AudioRegion(media: chart.id, start: 0, length: frames)])
        ]
        let song = Project(name: "Snapshot " + UUID().uuidString, tempo: 150, tracks: tracks, media: [media, chart])
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        let audioPath = package.appendingPathComponent(media.path)
        try FileManager.default.createDirectory(at: audioPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("source.mp4"),
                                         to: package.appendingPathComponent(chart.path))
        let tone = (0..<frames).map { Float(sin(Double($0) * 2 * .pi * 750 / 48_000)) * 0.25 }
        try WAVFile.data(left: tone, right: tone, sampleRate: 48_000).write(to: audioPath)
        let store = ProjectStore(project: Project())
        let documents = DocumentController(store: store, directory: directory)
        let plugins = PluginHost()
        guard documents.open(package), store.project == song,
              let wav = await documents.exportWAV(plugins: plugins, loudness: .off) else {
            throw NSError(domain: "MediaAcceptance.StereoSnapshot", code: 1)
        }
        let originalWAV = try Data(contentsOf: wav)
        defer { try? FileManager.default.removeItem(at: wav) }
        var options = VideoExport.Options()
        options.range = 0...960
        options.shape = .landscape
        options.loudness = .off
        let expected = VideoExportPlan.seconds(of: 0...960, in: song).to
        var edit: Result<Void, Error>?
        documents.didCaptureStereoMixForAcceptance = {
            edit = Result { try store.perform(.setTempo(bpm: 75)) }
        }
        defer { documents.didCaptureStereoMixForAcceptance = nil }
        guard let output = await documents.exportVideo(plugins: plugins, options: options) else {
            throw NSError(domain: "MediaAcceptance.StereoSnapshot", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "No stereo movie."])
        }
        defer { try? FileManager.default.removeItem(at: output) }
        guard let edit, store.project.tempo == 75,
              try Data(contentsOf: wav) == originalWAV else {
            throw NSError(domain: "MediaAcceptance.StereoSnapshot", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "No mid-mix edit or the original WAV changed."])
        }
        try edit.get()
        let movie = AVURLAsset(url: output)
        let duration = try await movie.load(.duration).seconds
        let sound = try await movie.loadTracks(withMediaType: .audio)
        let picture = try await movie.loadTracks(withMediaType: .video)
        guard duration.isFinite, abs(duration - expected) <= 1 / 30.0 + 1 / 48_000.0,
              sound.count == 1, picture.count == 1 else {
            throw NSError(domain: "MediaAcceptance.StereoSnapshot", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "The movie did not keep the original mix tempo."])
        }
    }

    /// Reopen real sampler slices in a project with no camera or picture tracks.
    /// The local export must render its own Field, keep the mix spatial when selected,
    /// ignore live breath and pass a full decode before accepting the staged movie.
    static func layerReel(in root: URL) async throws {
        let directory = root.appendingPathComponent("Layer Reel library", isDirectory: true)
        let library = ProjectLibrary(directory: directory)
        var song = Project(name: "Eight bars", tempo: 150)
        let kit = try WorldRhythmRender(tone: -0.07, breakBeat: true)
        let clip = WorldRhythm.breakBeat.clip(part: .phrase, seed: 155, strength: 0.65)
        let commands = try kit.commands(clip: clip, at: 0, track: TrackID(), body: true,
                                        spatial: true, expression: true)
        for command in commands { try command.apply(to: &song) }
        let package = library.newURL(for: song.name)
        try library.write(song, to: package)
        try kit.write(in: package)
        let store = ProjectStore(project: Project())
        let documents = DocumentController(store: store, directory: directory)
        guard documents.open(package), store.project == song else { throw CocoaError(.fileReadCorruptFile) }
        let cut = try LayerReelPlan.clip(in: song, playhead: 480, picture: .field)
        let options = VideoExport.Options.reel(cut, picture: .field, headphones: true, framing: .fit, look: .prism)
        let plugins = PluginHost()
        guard cut.shots == 0, abs(cut.seconds - 12.8) < 1e-8,
              let movie = await documents.exportVideo(plugins: plugins, options: options, approvedProject: song),
              !documents.isExporting, store.project == song else {
            throw NSError(domain: "MediaAcceptance.LayerReel", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Eight-bar reel failed."])
        }
        defer { try? FileManager.default.removeItem(at: movie) }
        try FileManager.default.copyItem(at: movie, to: root.appendingPathComponent("LayerReel.mp4"))
        let id = try await VideoPadImport.resampleReel(movie, clip: cut, project: song,
                                                        generation: store.documentGeneration, documents: documents)
        let expected = (0..<8).map { $0 * 76_800 }
        guard let pads = store.project.track(id),
              pads.instrument.slices?.map(\.start) == expected,
              VideoPadPlan.source(for: pads, in: store.project) != nil else {
            throw NSError(domain: "MediaAcceptance.LayerReel", code: 3)
        }
        store.undo()
        guard store.project == song else { throw NSError(domain: "MediaAcceptance.LayerReel", code: 4) }
        try await FilmDirectorAcceptance.checkReels(in: root, store: store, documents: documents, plugins: plugins)
        guard store.project == song else { throw NSError(domain: "MediaAcceptance.BeatReels", code: 5) }
        var invalid = options
        invalid.range = 0...3_840
        guard await documents.exportVideo(plugins: plugins, options: invalid, approvedProject: song) == nil,
              await documents.exportVideo(plugins: plugins, options: options) == nil else {
            throw NSError(domain: "MediaAcceptance.LayerReel", code: 2)
        }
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
              !documents.lastWAVIsSilent,
              let stems = await documents.exportStems(plugins: plugins), documents.lastError == nil else {
            throw NSError(domain: "MediaAcceptance.Stems", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: documents.lastError ?? "Missing stereo or stem export."])
        }
        try FileManager.default.copyItem(at: mix, to: root.appendingPathComponent("premaster.wav"))
        try FileManager.default.copyItem(at: stems, to: root.appendingPathComponent("stems"))
        // A second export must leave every earlier URL and its contents intact,
        // even while the first set is pending in a share sheet.
        let files = FileManager.default
        let originalStems = root.appendingPathComponent("stems")
        guard let again = await documents.exportStems(plugins: plugins), again != stems,
              again.lastPathComponent == stems.lastPathComponent,
              files.contentsEqual(atPath: stems.path, andPath: originalStems.path) else {
            throw NSError(domain: "MediaAcceptance.PendingStems", code: 1)
        }
        let reader = try AVAudioFile(forReading: mix)
        var frames = 0
        try MixLoudness.forEachBlock(of: reader, from: 0, to: reader.length) { _, _, count in
            frames += count
        }
        guard frames > 0, Int64(frames) == reader.length else { throw CocoaError(.fileReadCorruptFile) }
        do {
            try MixLoudness.forEachBlock(of: reader, from: 0, to: reader.length + 1) { _, _, _ in }
            throw NSError(domain: "MediaAcceptance.ShortMix", code: 1)
        } catch is MixLoudness.UnreadableMix {}
        for track in tracks { try store.perform(.setMute(track.id, true)) }
        guard let silent = await documents.exportWAV(plugins: plugins, loudness: .off),
              documents.lastWAVIsSilent, let message = documents.lastError, message.contains("WAV is silent") else {
            throw NSError(domain: "MediaAcceptance.SilentMix", code: 1)
        }
        guard silent != mix, silent.lastPathComponent == mix.lastPathComponent,
              files.contentsEqual(atPath: mix.path, andPath: root.appendingPathComponent("premaster.wav").path) else {
            throw NSError(domain: "MediaAcceptance.PendingMix", code: 1)
        }
        let muted = try AVAudioFile(forReading: silent)
        guard muted.length > 0, muted.processingFormat.channelCount == 2 else {
            throw NSError(domain: "MediaAcceptance.SilentMix", code: 2)
        }
        try MixLoudness.forEachBlock(of: muted, from: 0, to: muted.length) { left, right, count in
            for i in 0..<count where left[i] != 0 || right[i] != 0 {
                throw NSError(domain: "MediaAcceptance.SilentMix", code: 3)
            }
        }
    }
}
