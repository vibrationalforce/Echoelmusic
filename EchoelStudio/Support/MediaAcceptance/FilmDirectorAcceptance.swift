import AVFoundation
import CoreVideo
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import Metal
import UIKit

@MainActor enum FilmDirectorAcceptance {
    /// Two locally drawn reference stills and a MIDI cue exercise the same shot renderer,
    /// document transaction, reopen and video exporter that the film editor uses.
    static func run(in root: URL) async throws {
        try checkFrameGate()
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
            // The supplied still must win even when a material is saved, including without Metal.
            .init(title: "Quay", visual: "Hold on the quay", narration: "Low tide.", durationSeconds: 1,
                  voxelMaterial: .init(surface: .copper, mixPercent: 70)),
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
        devices["voxel"] = try await checkVoxel(in: root, film: film)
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
        try await MusicClipCheck.verify(copy, shape: .landscape, seconds: 2, requireAudio: true, checkFlash: true)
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
        try await checkVideoPads(root: root, take: take, silent: pictures[0], store: store, documents: documents, package: package)
    }

    /// Decode the reopened script's first shot without its still. The ordinary film above should
    /// keep the still's warm colour, while this silent 720p source must move on its own 24 Hz clock.
    private static func checkVoxel(in root: URL, film: FilmStoryboard) async throws -> String {
        let script = try FilmStoryboard.read(JSONEncoder().encode(film))
        let movie = root.appendingPathComponent("film-voxel.mp4")
        let metal = MTLCreateSystemDefaultDevice() != nil
        do {
            try await FilmShotRenderer.render([script.shots[0]], to: movie)
        } catch FilmShotRenderer.RenderError.voxelUnavailable where !metal {
            guard !FileManager.default.fileExists(atPath: movie.path) else { throw MusicClipCheck.Failure.picture }
            return "Metal unavailable. Checked refusal only."
        }
        let asset = AVURLAsset(url: movie)
        guard metal, let track = try await asset.loadTracks(withMediaType: .video).first,
              var clock = MusicClipTiming(seconds: 1, framesPerSecond: 24) else { throw MusicClipCheck.Failure.picture }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw MusicClipCheck.Failure.picture }
        reader.add(output)
        guard reader.startReading() else { throw MusicClipCheck.Failure.picture }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var cells = VideoFlashCells(), guardPicture = MusicClipCheck.FinalPicture()
        var openingLight = [Double](), changed = false, count = 0
        while let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard clock.acceptPicture(at: time), let frame = CMSampleBufferGetImageBuffer(sample),
                  CVPixelBufferGetWidth(frame) == 1280, CVPixelBufferGetHeight(frame) == 720
            else { throw MusicClipCheck.Failure.picture }
            try guardPicture.check(frame, at: time)
            if count == 0 || count == 23 {
                guard VideoExport.measure(frame, into: &cells) else { throw MusicClipCheck.Failure.picture }
                if count == 0 { openingLight = cells.luminance }
                else { changed = zip(openingLight, cells.luminance).contains { abs($0.0 - $0.1) > 0.001 } }
            }
            count += 1
        }
        guard reader.status == .completed, count == 24, clock.pictureComplete, changed else {
            throw MusicClipCheck.Failure.picture
        }
        try guardPicture.checkRepeat(after: 1)
        return "Decoded 24 frames at 1280 × 720, detected motion and checked the loop."
    }

    private static func plate(width: Int, height: Int, level: UInt8 = 0) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made) == kCVReturnSuccess,
              let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        guard let address = CVPixelBufferGetBaseAddress(made) else { throw CocoaError(.fileReadCorruptFile) }
        memset(address, Int32(level), CVPixelBufferGetBytesPerRow(made) * height)
        return made
    }

    /// The alternating fixture is only measured in memory. Its first two and
    /// last three reversals must be counted together when playback repeats.
    private static func checkFrameGate() throws {
        let dark = try plate(width: 128, height: 128), bright = try plate(width: 128, height: 128, level: 255)
        var gate = MusicClipCheck.FinalPicture()
        for i in 0..<60 {
            let high = i == 1 || i == 57 || i == 59
            try gate.check(high ? bright : dark, at: Double(i) / 30)
        }
        do {
            try gate.checkRepeat(after: 2)
            throw NSError(domain: "MediaAcceptance.LoopFlash", code: 1)
        } catch MusicClipCheck.Failure.flash {}
    }

    /// Exercise the title and lyric together, an empty bar, a closing line and
    /// a reverse seek. Sample bright glyphs independently of the dark backing.
    private static func checkLettering(_ track: ReelTextTrack) throws {
        var lettering = ReelLettering(track: track)
        func ink(at time: Double, overScore: Bool = false) throws -> [Int] {
            let frame = try plate(width: 1080, height: 1920)
            guard lettering.draw(at: time, overScore: overScore, into: frame),
                  CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else {
                throw NSError(domain: "MediaAcceptance.ReelText", code: 1)
            }
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(frame) else { throw CocoaError(.fileReadCorruptFile) }
            let bytes = UnsafeRawBufferPointer(start: base, count: CVPixelBufferGetDataSize(frame))
            var counts = [0, 0]
            for y in stride(from: 0, to: 1920, by: 4) {
                let row = CVPixelBufferGetBytesPerRow(frame) * y
                for x in stride(from: 0, to: 1080, by: 4) where bytes[row + 4 * x + 1] > 170 {
                    guard (112..<895).contains(x), (418..<(overScore ? 1190 : 1335)).contains(y) else {
                        throw NSError(domain: "MediaAcceptance.ReelText", code: 2)
                    }
                    counts[y < 800 ? 0 : 1] += 1
                }
            }
            return counts
        }
        let start = try ink(at: 0), rest = try ink(at: 2), end = try ink(at: 6)
        guard start.allSatisfy({ $0 > 0 }), rest == [0, 0], end[0] > 0, end[1] == 0,
              try ink(at: 0) == start, try ink(at: 0, overScore: true).allSatisfy({ $0 > 0 }) else {
            throw NSError(domain: "MediaAcceptance.ReelText", code: 3)
        }
    }

    /// Recut the two-second film over four bars of the reopened eight-bar
    /// sampler fixture. Export two hooks without touching the actual song.
    static func checkReels(in root: URL, store: ProjectStore, documents: DocumentController,
                           plugins: PluginHost) async throws {
        let picture = root.appendingPathComponent("film-director.mp4")
        guard await documents.importVideoFile(picture, placement: (nil, 0)) != nil else {
            throw NSError(domain: "MediaAcceptance.BeatReels", code: 1)
        }
        defer { store.undo() }
        var settings = ReelCampaign.Settings()
        settings.useVideo = true
        settings.bars = 4
        settings.compareHooks = true
        settings.hooks = ["Hinter dem Hafen", ""]
        settings.lyrics = .bars("Über den Dächern 🌙")
        settings.closing = "Harbour"
        let batch = try ReelCampaign(in: store.project, playhead: 0, settings: settings)
        guard let first = batch.versions.first, first.shots.count == 4 else {
            throw NSError(domain: "MediaAcceptance.BeatReels", code: 2)
        }
        try checkLettering(first.lettering)
        var movies: [Int: URL] = [:]
        defer { for url in movies.values { try? FileManager.default.removeItem(at: url) } }
        try await documents.exportBeatReels(batch, generation: store.documentGeneration, plugins: plugins) { index, url in
            movies[index] = url
        }
        guard let a = movies[0], let b = movies[1], a != b, !documents.isExporting,
              store.project == batch.source else { throw NSError(domain: "MediaAcceptance.BeatReels", code: 3) }
        let title = try await opening(a), control = try await opening(b)
        let band = 16..<24 // y 480..<720 in the decoded 1080 × 1920 frame
        guard band.contains(where: { abs(title[$0] - control[$0]) > 0.01 }) else {
            throw NSError(domain: "MediaAcceptance.BeatReels", code: 4)
        }
    }

    private static func opening(_ movie: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: movie)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var cells = VideoFlashCells()
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
              let frame = CMSampleBufferGetImageBuffer(sample),
              VideoExport.measure(frame, into: &cells) else { throw CocoaError(.fileReadCorruptFile) }
        return cells.luminance
    }

    /// One inaccessible layer between two tracks sharing a movie must not slide
    /// either surviving cursor to another mixer slot or decode the movie twice.
    private static func checkLayerProxies(root: URL, source: URL, track: TrackID, sample: MediaID) async throws {
        let missing = root.appendingPathComponent("no-such-pad-movie.mp4")
        let mix = try await VideoPadFrames.prepareMix([
            .init(index: 0, track: track, sample: sample, url: source, rate: 48_000, duration: 1),
            .init(index: 1, track: TrackID(), sample: MediaID(), url: missing, rate: 48_000, duration: 2),
            .init(index: 2, track: TrackID(), sample: MediaID(), url: source, rate: 48_000, duration: 2)
        ])
        guard mix.map({ $0.source.index }) == [0, 2],
              let a = mix[0].proxy.image(at: 0.25), let b = mix[1].proxy.image(at: 0.25), a === b,
              let end = mix[1].proxy.image(at: 1.25), end !== b else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Layers", code: 1)
        }
    }

    /// The rendered two-second film carries its score. The still-only take
    /// does not. Exercise the app's reader, sampler, undo and package reload.
    private static func checkVideoPads(root: URL, take: MediaFile, silent: MediaFile, store: ProjectStore,
                                       documents: DocumentController, package: URL) async throws {
        let before = store.project
        do {
            _ = try await VideoPadImport.install(source: silent, track: nil, mode: .grid, count: 4,
                                                 store: store, documents: documents)
            throw NSError(domain: "MediaAcceptance.VideoPads.Silent", code: 1)
        } catch VideoPadImportError.silent {}
        guard store.project == before else { throw NSError(domain: "MediaAcceptance.VideoPads.Silent", code: 2) }
        let id = try await VideoPadImport.install(source: take, track: nil, mode: .beat, count: 4,
                                                  store: store, documents: documents)
        let installed = store.project
        guard let track = installed.track(id), let audio = track.instrument.sample,
              let pads = track.instrument.slices, pads.map(\.start) == [0, 24_000, 48_000, 72_000],
              let pcm = documents.samples[audio], pcm.sampleRate == 48_000,
              pcm.frameCount == take.frameCount, VideoPadPlan.source(for: track, in: installed) == take
        else { throw NSError(domain: "MediaAcceptance.VideoPads.Install", code: 1) }

        guard let source = documents.mediaURL(take) else { throw CocoaError(.fileReadNoSuchFile) }
        let preview = try await VideoPadFrames.prepare(source, seconds: installed.mediaFile(audio)?.duration ?? 0)
        guard preview.image(at: -1) == nil, preview.image(at: .nan) == nil,
              let first = preview.image(at: 0.25), let second = preview.image(at: 1.25), first !== second,
              first.width > first.height, second.width == first.width else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Preview", code: 1)
        }
        try await checkLayerProxies(root: root, source: source, track: id, sample: audio)
        var sampler = EchoelDSP.Sampler()
        sampler.setSample(pcm)
        var slices = SampleSlices(starts: pads.map(\.start), frameCount: pcm.frameCount)
        slices.videoPads = true
        sampler.setSlices(slices)
        sampler.noteOn(pitch: 36, velocity: 127)
        var signal = [Float](repeating: 0, count: 24_000)
        signal.withUnsafeMutableBufferPointer { sampler.render(into: $0) }
        guard signal.allSatisfy({ $0.isFinite }), signal.contains(where: { abs($0) > 0.00001 }) else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Play", code: 1)
        }
        guard let voice = sampler.startNote(pitch: 38, velocity: 110) else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Voice", code: 1)
        }
        sampler.expressVideoPad(voice, semitones: 12, pressure: 0.6, slide: -0.5)
        var bent = [Float](repeating: 0, count: 2_400)
        bent.withUnsafeMutableBufferPointer { sampler.render(into: $0) }
        guard let cursor = sampler.videoPadPosition, cursor.index == 2, cursor.frame == 52_800,
              bent.allSatisfy({ $0.isFinite }) else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Cursor", code: 1)
        }
        store.undo()
        guard store.project == before else { throw NSError(domain: "MediaAcceptance.VideoPads.Undo", code: 1) }
        store.redo()
        guard store.project == installed, documents.saveNow(), documents.open(package) else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Save", code: 1)
        }
        for _ in 0..<200 {
            if !documents.packageIsBusy { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard store.project == installed, let reopened = store.project.track(id),
              VideoPadPlan.source(for: reopened, in: store.project) == take,
              documents.samples[audio]?.copyFrames() == pcm.copyFrames()
        else { throw NSError(domain: "MediaAcceptance.VideoPads.Reopen", code: 1) }

        // At 120 BPM the third pad starts at the second picture. Cut it first,
        // then the opening shot. Verify the app can render those ordinary edits.
        let clip = ClipID()
        try store.perform([
            .createClip(track: id, id: clip, name: "Reorder", length: 3_840),
            .addNotes(clip, [Note(pitch: 38, start: 0, length: 960), Note(pitch: 36, start: 960, length: 960)]),
            .placeClip(track: id, id: PlacementID(), clip: clip, start: 0)
        ], title: "Pad rehearsal")
        let recorded = store.project
        try store.perform(VideoPadPerformance.commands(for: id, in: recorded), title: "Create Film from Pads")
        guard let a = VideoPlan.shot(in: store.project, atSeconds: 0.25),
              let b = VideoPlan.shot(in: store.project, atSeconds: 0.75),
              a.media == take.id, b.media == take.id,
              abs(a.fileSeconds - 1.25) < 0.0001, abs(b.fileSeconds - 0.25) < 0.0001 else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Cuts", code: 1)
        }
        var rendering = VideoExport.Options()
        rendering.shape = .landscape
        rendering.range = 0...3_840
        guard let movie = await documents.exportVideo(plugins: PluginHost(), options: rendering) else {
            throw NSError(domain: "MediaAcceptance.VideoPads.Export", code: 1)
        }
        try await MusicClipCheck.verify(movie, shape: .landscape, seconds: 2, requireAudio: true)
        try FileManager.default.copyItem(at: movie, to: root.appendingPathComponent("film-video-pads.mp4"))
        store.undo()
        guard store.project == recorded else { throw NSError(domain: "MediaAcceptance.VideoPads.Undo", code: 2) }
    }
}
