import AVFoundation
import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Excerpts from the current arrangement. A brief only populates the controls.
/// Echoel Layer renders an eight-bar clip on one explicit tap. A brief never
/// starts it. Playback and sending any file remain separate user actions.
struct MusicClipsView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(VideoHits.self) private var hits: VideoHits?
    @Environment(\.scenePhase) private var phase

    @State private var brief = MusicClipPlan.Brief()
    @State private var fit = VideoExportPlan.Fit.fit
    @State private var field = false
    @State private var stage = AvatarStage()
    @State private var opening = false
    @State private var arranged = false
    @State private var headphones = false
    @State private var reelFit = VideoExportPlan.Fit.fit
    @State private var look: FieldLookPreset? = .prism
    @State private var reelOptions: VideoExport.Options?
    @State private var plan: [MusicClipPlan.Clip] = []
    @State private var source: Project?
    @State private var generation = 0
    @State private var work: Task<Void, Never>?
    @State private var message = ""
    @State private var movies: [Tick: URL] = [:]
    @State private var selected: Tick?

    private var blocked: Bool {
        recording.isRecording || recording.isCommitting || streaming?.isOn == true || engine.streamReserved || engine.isPlaying
    }
    private var busy: Bool { work != nil || documents.packageIsBusy }
    private var current: Bool { generation == store.documentGeneration && source == store.project }

    var body: some View {
        Form {
            if work != nil {
                Section {
                    ProgressView(documents.exportProgress ?? message)
                    Button("Cancel") { work?.cancel() }
                }
            } else if !message.isEmpty {
                Section { Text(message).accessibilityIdentifier("studio.clips.status") }
            }
            if blocked {
                Section { Text("Stop playback, recording or streaming to prepare and listen to clips.") }
            }
            layerReel.disabled(busy || blocked)
            if reelOptions == nil { settings.disabled(busy) }
            if MetalField.isAvailable {
                AvatarStageEditor(stage: $stage, shape: brief.frame).disabled(busy || blocked)
            }
            if !plan.isEmpty {
                if current {
                    proposals
                    if let selected, let url = movies[selected], let source,
                       let clip = plan.first(where: { $0.range.lowerBound == selected }), !blocked, work == nil {
                        MusicClipReview(movie: url, clip: clip, project: source, shape: reelOptions?.shape ?? brief.frame)
                            .id(url)
                        if reelOptions != nil && clip.seconds <= VideoPadPlan.maximumSeconds {
                            Section {
                                Button("Resample to 8 Video Pads") { resample(url, clip: clip, song: source) }
                                    .frame(minHeight: Theme.Size.touch)
                                    .disabled(busy || blocked || !source.canAddTrack(.instrument))
                                    .accessibilityIdentifier("studio.clips.resampleReel")
                            } footer: {
                                Text("One pad per bar on a new sampler. This uses the rendered movie’s stereo audio. One Undo removes the edit.")
                            }
                        }
                    }
                } else {
                    Section { Text("The song changed. Find clips again to review this arrangement.") }
                }
            }
            if reelOptions != nil { settings.disabled(busy) }
        }
        .navigationTitle("Music Clips")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hits?.find(in: store.project) { documents.mediaURL($0) }
        }
        .onChange(of: store.documentGeneration) { _, _ in
            work?.cancel()
            arranged = false
            headphones = false
            reset()
        }
        .onChange(of: brief) { _, _ in reset() }
        .onChange(of: fit) { _, _ in reset() }
        .onChange(of: field) { _, _ in reset() }
        .onChange(of: stage) { _, _ in reset() }
        .onChange(of: blocked) { _, value in if value { work?.cancel() } }
        .onChange(of: phase) { _, value in if value == .background { work?.cancel() } }
        .onDisappear { work?.cancel(); reset() }
        .fileImporter(isPresented: $opening, allowedContentTypes: [.json]) { result in
            guard !busy else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: MusicClipPlan.Brief.byteLimit + 1) ?? Data()
                let request = try MusicClipPlan.Brief.read(bytes)
                reset()
                brief = request
            } catch {
                if (error as? CocoaError)?.code != .userCancelled { message = error.localizedDescription }
            }
        }
    }

    private var layerReel: some View {
        Section {
            Toggle("Include arranged video", isOn: $arranged)
            if arranged {
                Picker("Film framing", selection: $reelFit) {
                    Text("Fit entire picture").tag(VideoExportPlan.Fit.fit)
                    Text("Crop to fill").tag(VideoExportPlan.Fit.fill)
                }
            }
            Picker("Field look", selection: $look) {
                Text("Current Field").tag(FieldLookPreset?.none)
                ForEach(FieldLookPreset.allCases.filter { $0.choice.allowsVideoOverlay }, id: \.self) { preset in
                    Text(preset.title).tag(Optional(preset))
                }
            }
            Toggle("Spatial headphone mix", isOn: $headphones)
                .accessibilityHint("Render the headphone positions into two channels of audio.")
            Button("Render 8-bar Reel", systemImage: "film.stack") { makeReel() }
                .frame(minHeight: Theme.Size.touch)
                .accessibilityHint("Start at the playhead’s bar. Create and check a local portrait MP4.")
                .accessibilityIdentifier("studio.clips.layerReel")
                .disabled(!MetalField.isAvailable)
        } header: {
            Text("Echoel Layer · 9:16")
        } footer: {
            Text(MetalField.isAvailable
                 ? "Place the playhead in the first bar. Field draws the mix and highlights up to three arranged parts. The music keeps playing together. Saved automation can affect the result. Live sensor readings stay out. Review before sharing."
                 : "This device cannot draw the Field into a movie.")
        }
    }

    private var settings: some View {
        Section {
            Button("Open Clip Brief") { opening = true }
                .accessibilityHint("Load duration, frame and number of clips from a local JSON file.")
            Picker("Target length", selection: $brief.seconds) {
                ForEach(VideoExportPlan.shortFormSeconds, id: \.self) { seconds in
                    Text("About \(Int(seconds)) seconds").tag(Int(seconds))
                }
            }
            Stepper("Up to \(brief.variants) \(brief.variants == 1 ? "clip" : "clips")", value: $brief.variants, in: 1...3)
            Picker("Frame", selection: $brief.frame) {
                ForEach(MusicClipPlan.Brief.shapes, id: \.self) { shape in
                    Text("\(shape.title) · \(shape.width) × \(shape.height)").tag(shape)
                }
            }
            Picker("Picture", selection: $fit) {
                Text("Fit entire picture").tag(VideoExportPlan.Fit.fit)
                Text("Crop to fill").tag(VideoExportPlan.Fit.fill)
            }
            if MetalField.isAvailable {
                Toggle("Add Field visuals", isOn: $field)
                if field { Text("Blends the current Field look with the picture. Recorded automation can affect it. No live reading is used.") }
            }
            if let hits, store.project.media.contains(where: { $0.kind == .video && hits.files[$0.id] == nil }) {
                Text("Camera analysis is incomplete. You can find clips now and try again later for more timing cues.")
                    .font(.footnote)
            }
            Button("Find Clips") { find() }
                .frame(minHeight: Theme.Size.touch)
                .accessibilityIdentifier("studio.clips.find")
                .disabled(blocked)
        } header: {
            Text("Arranged video and song mix")
        } footer: {
            Text("Start with a Drop, Break or Hook marker, the playhead or a camera cut. Each proposal keeps whole bars, rests and complete subtitles. The original arrangement stays intact.")
        }
    }

    private var proposals: some View {
        Section {
            ForEach(plan, id: \.range.lowerBound) { clip in
                let start = clip.range.lowerBound
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bars \(clip.firstBar)–\(clip.lastBar) · " + NumberText.string(clip.seconds, decimals: 2, unit: "s"))
                        .font(.headline)
                    Text(reason(clip.anchor))
                    Text("Shots · \(clip.shots)    Subtitles · \(clip.cues)")
                    Button(movies[start] == nil ? "Render Preview" : "Review Clip") {
                        if movies[start] == nil { render(clip) } else { selected = start }
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityLabel("Preview bars \(clip.firstBar) through \(clip.lastBar)")
                    .accessibilityIdentifier("studio.clips.preview.\(start)")
                }
            }
            if plan.count > 1, movies.count < plan.count {
                Button("Render Remaining Previews") { render(nil) }
                    .accessibilityHint("Check each proposal in turn. No file is shared.")
            }
        } header: {
            Text("Review the cuts")
        } footer: {
            if let reelOptions {
                Text((reelOptions.layerReel == .field ? "Field only" : "Field and film")
                     + (reelOptions.headphoneSpatial ? " · Spatial headphone mix in stereo" : " · Stereo song mix")
                     + " · 1080 × 1920 · 30 fps")
            } else {
                Text("Each MP4 keeps the stereo song mix with no loudness adjustment. Subtitles are available as separate files.")
            }
        }
        .disabled(busy || blocked)
    }

    private func reason(_ anchor: MusicClipPlan.Anchor) -> String {
        switch anchor {
        case .marker(let name): "Marker · " + name
        case .playhead: "Playhead"
        case .pictureCut: "Picture cut"
        case .onset: "Sound onset in the camera take"
        case .footage: "Continuous footage"
        }
    }

    private func reset() {
        for url in movies.values { Self.discard(url) }
        movies = [:]
        reelOptions = nil
        selected = nil
        plan = []
        source = nil
        message = ""
    }

    static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        for ext in ["srt", "vtt"] {
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension(ext))
        }
    }

    private func find() {
        guard !busy, !blocked else { return }
        reset()
        guard engine.plugins.store(into: store) else {
            message = "A plug-in could not save its current settings. Check the plug-in and try again."
            return
        }
        let song = store.project
        let tick = engine.playheadTick(in: song)
        let request = brief
        let analysis = hits?.files ?? [:]
        generation = store.documentGeneration
        message = "Checking markers, captions and picture coverage…"
        work = Task { @MainActor in
            defer { work = nil }
            let search = Task.detached(priority: .userInitiated) {
                try MusicClipPlan.propose(in: song, brief: request, playhead: tick, hits: analysis)
            }
            do {
                let proposals = try await withTaskCancellationHandler { try await search.value } onCancel: { search.cancel() }
                try Task.checkCancellation()
                guard generation == store.documentGeneration, song == store.project else { throw FilmDirectorError.changed }
                source = song
                plan = proposals
                if proposals.isEmpty {
                    message = "No complete excerpt fits. Check for an unmuted video in Arrange, choose a shorter target or check subtitle boundaries."
                } else {
                    message = "\(proposals.count) of \(request.variants) requested. Review the bars below before rendering."
                }
            } catch { message = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    private func resample(_ url: URL, clip: MusicClipPlan.Clip, song: Project) {
        guard current, !busy, !blocked, phase == .active else { return }
        let document = generation
        message = "Preparing eight video pads…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                _ = try await VideoPadImport.resampleReel(url, clip: clip, project: song,
                                                          generation: document, documents: documents)
                reset()
                message = "Added Layer Reel Video Pads. Play notes 36–43 in Video Sampler."
            } catch { message = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    private func makeReel() {
        guard !busy, !blocked, phase == .active, MetalField.isAvailable else { return }
        guard engine.plugins.store(into: store) else {
            message = "A plug-in could not save its current settings. Check the plug-in and try again."
            return
        }
        let song = store.project, tick = engine.playheadTick(in: song)
        let document = store.documentGeneration
        let mode: LayerReelPlan.Picture = arranged ? .arranged : .field
        let spatial = headphones, framing = reelFit, preset = look
        message = "Checking eight bars…"
        work = Task { @MainActor in
            defer { work = nil }
            let search = Task.detached(priority: .userInitiated) {
                try LayerReelPlan.clip(in: song, playhead: tick, picture: mode)
            }
            do {
                let clip = try await withTaskCancellationHandler { try await search.value } onCancel: { search.cancel() }
                try Task.checkCancellation()
                guard document == store.documentGeneration, song == store.project, phase == .active, !blocked
                else { throw FilmDirectorError.changed }
                let options = VideoExport.Options.reel(clip, picture: mode, headphones: spatial, framing: framing, look: preset)
                message = "Rendering bars \(clip.firstBar)–\(clip.lastBar)…"
                guard let url = await documents.exportVideo(plugins: engine.plugins, options: options, approvedProject: song)
                else {
                    message = Task.isCancelled ? "Cancelled." : documents.lastError ?? "Could not render the reel."
                    return
                }
                guard !Task.isCancelled, document == store.documentGeneration, song == store.project,
                      phase == .active, !blocked else {
                    Self.discard(url)
                    message = "Stopped."
                    return
                }
                // Do not discard a previously verified clip if a new render fails.
                reset()
                source = song
                generation = document
                plan = [clip]
                reelOptions = options
                movies[clip.range.lowerBound] = url
                selected = clip.range.lowerBound
                message = "Reel ready. Picture and audio decoded. Play it below or share the MP4."
            } catch { message = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    /// The offline mix and GPU have one owner. A batch checks one clip at a time
    /// and keeps already verified previews if the next one fails or is cancelled.
    private func render(_ choice: MusicClipPlan.Clip?) {
        guard !busy, !blocked, current, let source else { return }
        let queue = choice.map { [$0] } ?? plan.filter { movies[$0.range.lowerBound] == nil }
        work = Task { @MainActor in
            defer { work = nil }
            for (index, clip) in queue.enumerated() {
                guard !Task.isCancelled, !blocked, current else { message = "Stopped."; return }
                message = "Preparing clip \(index + 1) of \(queue.count)…"
                var options = VideoExport.Options()
                options.shape = brief.frame
                options.stage = stage
                options.fit = fit
                options.range = clip.range
                options.loudness = .off
                if field { options.fieldLayer = FieldLayer(blend: .screen, opacity: 0.3) }
                guard let url = await documents.exportVideo(plugins: engine.plugins, options: options, approvedProject: source) else {
                    message = Task.isCancelled ? "Cancelled." : documents.lastError ?? "Could not render the clip."
                    return
                }
                guard !Task.isCancelled, current, !blocked else {
                    Self.discard(url)
                    message = "Stopped."
                    return
                }
                selected = clip.range.lowerBound
                movies[clip.range.lowerBound] = url
            }
            message = "Picture and sound decoded. Review the result below before sharing."
        }
    }
}

/// Display only through the same measured-frame path as Video Window. No
/// autoplay, no looping, and no display on an external player during review.
struct MusicClipReview: View {
    let movie: URL
    let clip: MusicClipPlan.Clip
    let project: Project
    let shape: VideoExportPlan.Shape
    let lyrics: (srt: String, vtt: String)?
    @Environment(AudioEngine.self) private var engine
    private var display = DisplayFlickerPreference()
    @Environment(\.scenePhase) private var phase
    @State private var monitor = VideoMonitor()
    @State private var files: [URL] = []
    @State private var problem: String?
    @State private var visuals: VisualRequest?

    private struct VisualRequest: Identifiable {
        let id = UUID()
        let srt: String
    }

    init(movie: URL, clip: MusicClipPlan.Clip, project: Project, shape: VideoExportPlan.Shape,
         lyrics: (srt: String, vtt: String)? = nil) {
        self.lyrics = lyrics
        self.movie = movie
        self.clip = clip
        self.project = project
        self.shape = shape
    }

    var body: some View {
        Section("Preview · Bars \(clip.firstBar)–\(clip.lastBar)") {
            if display.holdsPicture() {
                Text("Picture held. You can listen to the clip.")
            } else {
                CheckedPlayerPicture(monitor: monitor, lowFlicker: display.lowFlicker)
                    .aspectRatio(CGFloat(shape.width) / CGFloat(shape.height), contentMode: .fit)
                    .frame(maxHeight: 380)
                    .accessibilityLabel("Video preview")
            }
            Button("Play from Start", systemImage: "play.fill") {
                monitor.stop()
                guard phase == .active, !engine.streamReserved, !engine.isPlaying else { return }
                monitor.player.allowsExternalPlayback = false
                monitor.player.isMuted = false
                monitor.player.replaceCurrentItem(with: AVPlayerItem(url: movie))
                monitor.player.play()
            }
            Button("Stop", systemImage: "stop.fill") { monitor.stop() }
            ShareLink("Share MP4", item: movie)
            Button(clip.cues > 0 ? "Visuals · captions from first 12.8 s" : "Visuals") {
                monitor.stop()
                let text = clip.cues > 0 ? Subtitles.srt(for: project, within: clip.range) : ""
                visuals = VisualRequest(srt: text)
            }
            .accessibilityHint("Open a silent visual draft. Only complete captions are offered. The movie and song stay here.")
            .accessibilityIdentifier("studio.clips.visuals")
            if clip.cues > 0 {
                if files.isEmpty {
                    Button("Prepare Subtitle Files") { prepareText() }
                }
                ForEach(files, id: \.self) { file in
                    ShareLink("Share " + file.pathExtension.uppercased(), item: file)
                }
            }
            if let problem { Text(problem) }
        }
        .onChange(of: phase) { _, next in if next != .active { monitor.stop() } }
        .onDisappear { monitor.stop() }
        // A push would trigger the parent’s onDisappear and discard its verified previews.
        .sheet(item: $visuals) { request in
            NavigationStack {
                DirectorVisualsView(brief: "", srt: request.srt)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { visuals = nil }
                        }
                    }
            }
        }
    }

    private func prepareText() {
        problem = nil
        let name = movie.deletingPathExtension()
        let srt = lyrics?.srt ?? Subtitles.srt(for: project, within: clip.range)
        let vtt = lyrics?.vtt ?? Subtitles.vtt(for: project, within: clip.range)
        guard !srt.isEmpty, vtt != "WEBVTT\n\n" else {
            problem = "No complete subtitles fit this clip."
            return
        }
        do {
            let a = name.appendingPathExtension("srt"), b = name.appendingPathExtension("vtt")
            try srt.write(to: a, atomically: true, encoding: .utf8)
            try vtt.write(to: b, atomically: true, encoding: .utf8)
            files = [a, b]
        } catch { problem = "Could not save subtitles. Check the available space and try again." }
    }
}
