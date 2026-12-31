import EchoelCore
import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Film Director and EchoelAI land in the same editor. Nothing renders on entry.
/// Editing the next proposal keeps the last reviewed movies until a replacement succeeds.
struct ReelStudioView: View {
    private enum Words: Hashable { case off, timed, bars }
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase

    @State private var draft: ReelCampaign.Settings
    @State private var count: Int
    @State private var words: Words
    @State private var written = ""
    @State private var marker: Tick?
    @State private var generation = 0
    @State private var plan: ReelCampaign?
    @State private var previous: ReelCampaign?
    @State private var movies: [Int: URL] = [:]
    @State private var selected = 0
    @State private var message = ""
    @State private var work: Task<Void, Never>?
    @State private var visible = false

    init(initial: ReelRequest = ReelRequest()) {
        var settings = ReelCampaign.Settings()
        settings.pace = initial.pace
        settings.bars = initial.bars
        settings.useVideo = initial.useVideo
        settings.hooks[0] = initial.hook
        _draft = State(initialValue: settings)
        _count = State(initialValue: max(1, min(3, initial.variants)))
        _words = State(initialValue: initial.lyrics ? .timed : .off)
    }

    private var blocked: Bool {
        recording.isRecording || recording.isCommitting || streaming?.isOn == true ||
            engine.streamReserved || engine.liveInputReserved || engine.voiceInputReserved || engine.isPlaying
    }
    private var busy: Bool { work != nil || documents.packageIsBusy }
    private var ready: Bool { !blocked && phase == .active && visible }

    var body: some View {
        Form {
            if blocked {
                Section { Text("Stop playback, live input, recording and streaming before using Beat Reels.") }
            }
            if work != nil {
                Section {
                    ProgressView(documents.exportProgress ?? message)
                    Button("Cancel") { work?.cancel() }.frame(minHeight: Theme.Size.touch)
                }
            } else if !message.isEmpty {
                Section { Text(message).accessibilityIdentifier("studio.reels.status") }
            }
            if let previous, !busy, ready, previous.source == store.project, generation == store.documentGeneration {
                results(previous)
            }
            if let plan {
                review(plan)
            } else {
                Group {
                    picture
                    lyrics
                    openings
                    Section {
                        Button("Review Cut List", systemImage: "film.stack") { prepare() }
                            .frame(minHeight: Theme.Size.touch)
                            .accessibilityIdentifier("studio.reels.plan")
                            .disabled(!ready || !MetalField.isAvailable)
                        if !MetalField.isAvailable { Text("This device cannot draw the Field into a movie.") }
                    } footer: {
                        Text("Portrait MP4 · 1080 × 1920 · 30 fps. Rendering and sharing are separate. The song stays intact.")
                    }
                }
                .disabled(busy)
            }
        }
        .navigationTitle("Beat Reels")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { visible = true }
        .onChange(of: blocked) { _, value in if value { work?.cancel() } }
        .onChange(of: phase) { _, value in if value == .background { work?.cancel() } }
        .onChange(of: store.documentGeneration) { _, _ in
            work?.cancel()
            clearMovies()
            plan = nil
            marker = nil
            draft = ReelCampaign.Settings()
            written = ""
            message = "Song changed. Review the new settings."
        }
        .onDisappear {
            visible = false
            work?.cancel()
            clearMovies()
        }
    }

    private var picture: some View {
        Section {
            if !store.project.markers.isEmpty {
                Picker("Start", selection: $marker) {
                    Text("Playhead bar").tag(Tick?.none)
                    ForEach(store.project.markers, id: \.tick) { point in
                        Text(point.name).tag(Optional(point.tick))
                    }
                }
            }
            Picker("Length", selection: $draft.bars) {
                ForEach([4, 8, 16], id: \.self) { bars in Text("\(bars) bars").tag(bars) }
            }
            Toggle("Cut video from Arrange", isOn: $draft.useVideo)
                .accessibilityIdentifier("studio.reels.montage")
            if draft.useVideo {
                Picker("Cut on", selection: $draft.pace) {
                    Text("Each beat").tag(BeatMontage.Pace.beat)
                    Text("Half bars").tag(BeatMontage.Pace.halfBar)
                    Text("Bars").tag(BeatMontage.Pace.bar)
                    Text("Every two bars").tag(BeatMontage.Pace.twoBars)
                }
                Picker("Framing", selection: $draft.fit) {
                    Text("Crop to fill").tag(VideoExportPlan.Fit.fill)
                    Text("Fit entire picture").tag(VideoExportPlan.Fit.fit)
                }
            }
            Picker("First look", selection: $draft.look) {
                ForEach(FieldLookPreset.allCases.filter { $0.choice.allowsVideoOverlay }, id: \.self) { preset in
                    Text(preset.title).tag(preset)
                }
            }
        } header: {
            Text("Music and picture")
        } footer: {
            Text(draft.useVideo
                 ? "The music starts at the selected bar. Shots can repeat and come from any visible video in Arrange, even outside those bars. Fast cuts skip beats to leave at least a third of a second per shot."
                 : "Start at the playhead or marker bar. The Field follows your mix without using a camera or live sensors.")
        }
    }

    private var lyrics: some View {
        Section {
            Picker("Lyrics", selection: $words) {
                Text("Off").tag(Words.off)
                Text("Timed subtitles").tag(Words.timed)
                Text("One line per bar").tag(Words.bars)
            }
            if words == .bars {
                TextField("Paste lyrics", text: $written, axis: .vertical)
                    .lineLimit(3...16)
                    .accessibilityIdentifier("studio.reels.lyrics")
            }
        } header: {
            Text("Words on screen")
        } footer: {
            if words == .timed {
                Text("Uses complete cues in the selected bars. For word timing, hold a vocal part in Arrange, choose Transcribe and turn on Keep word timing. Review the words in Subtitles.")
            } else if words == .bars {
                Text("Line one starts on the first selected bar. Leave a blank line for a rest. These lyrics are local to the reel.")
            }
        }
    }

    private var openings: some View {
        Section {
            Stepper("Versions · \(count)", value: $count, in: 1...3)
                .frame(minHeight: Theme.Size.touch)
            if count > 1 {
                Toggle("Change only the opening", isOn: $draft.compareHooks)
                    .accessibilityIdentifier("studio.reels.compare")
            }
            ForEach(0..<count, id: \.self) { index in
                TextField("Opening \(index + 1)", text: $draft.hooks[index], axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("studio.reels.hook.\(index)")
            }
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *), OnDeviceModel.status.isAvailable, !draft.hooks[0].isEmpty, count > 1 {
                Button("Suggest Alternate Openings") { suggest() }
                    .disabled(!ready || draft.hooks.dropFirst().prefix(count - 1).contains { !$0.isEmpty })
                    .accessibilityHint("EchoelAI uses only your first opening on this iPhone. Clear the alternate openings first.")
            }
            #endif
            TextField("Closing line for all versions", text: $draft.closing, axis: .vertical).lineLimit(1...3)
        } header: {
            Text("Compare versions")
        } footer: {
            Text("Optional, up to 72 characters each. Opening and closing stay within the first and last bar. By default the Field look and shot order vary. All versions share a single stereo mix.")
        }
    }

    @ViewBuilder private func review(_ batch: ReelCampaign) -> some View {
        let clip = batch.clip
        Section {
            Text("Bars \(clip.firstBar)–\(clip.lastBar) · " + NumberText.string(clip.seconds, decimals: 2, unit: "s"))
                .font(.headline)
            Text("\(clip.cues) timed lyrics · stereo song mix")
            if words == .timed, clip.cues == 0 { Text("No subtitles in these bars. The reel will have no lyrics.") }
            ForEach(batch.versions, id: \.label) { version in
                DisclosureGroup {
                    Text(version.lettering.hook?.text ?? "No opening line")
                    if let closing = version.lettering.closing { Text(closing.text) }
                    ForEach(version.shots, id: \.songSeconds) { shot in
                        let name = batch.source.mediaFile(shot.media)?.name ?? "Missing video"
                        let clock = NumberText.string(shot.songSeconds, decimals: 3, unit: "s")
                        let offset = NumberText.string(shot.fileSeconds, decimals: 3, unit: "s")
                        Text("\(clock) · \(name) · from \(offset)").font(.footnote)
                    }
                } label: {
                    Text("\(version.label) · \(version.look.title) · \(version.shots.count) shots")
                    if version.look == .voxel {
                        Text("\(version.choice.material.surface.title) · \(version.choice.material.mixPercent)% over ceramic")
                    }
                }
            }
            if let text = batch.versions.first?.lettering, !text.lyrics.isEmpty {
                DisclosureGroup("Review lyrics") {
                    ForEach(text.lyrics, id: \.start) { line in
                        Text(NumberText.string(line.start, decimals: 3, unit: "s") + " · " + line.text)
                    }
                }
            }
            if batch.source == store.project, generation == store.documentGeneration {
                Button(batch.versions.count == 1 ? "Render Preview" : "Render All Previews", systemImage: "play.rectangle.on.rectangle") {
                    render(batch)
                }
                .frame(minHeight: Theme.Size.touch)
                .accessibilityIdentifier("studio.reels.render")
                .disabled(!ready)
            } else {
                Text("The song changed. Edit the settings and review again.")
            }
            Button("Edit Settings") {
                plan = nil
                message = ""
            }
            .frame(minHeight: Theme.Size.touch)
        } header: {
            Text("Review before rendering")
        } footer: {
            Text("Check the source windows and words. Videos stay on this iPhone until you share them.")
        }
        .disabled(busy)
    }

    @ViewBuilder private func results(_ batch: ReelCampaign) -> some View {
        Section("Last rendered versions") {
            Picker("Compare", selection: $selected) {
                ForEach(batch.versions.indices, id: \.self) { i in
                    if movies[i] != nil {
                        Text(batch.versions[i].label + " · " + batch.versions[i].look.title).tag(i)
                    }
                }
            }
            .accessibilityIdentifier("studio.reels.compareResults")
            if movies.count > 1 {
                ShareLink("Share All Verified MP4s", items: movies.keys.sorted().compactMap { movies[$0] })
            }
            Text("Save the versions you want before leaving this screen. New renders replace these temporary previews.")
                .font(.footnote)
        }
        if let movie = movies[selected] {
            MusicClipReview(movie: movie, clip: batch.clip, project: batch.source, shape: .vertical,
                            lyrics: (batch.srt, batch.vtt))
                .id(movie)
        }
    }

    private func prepare() {
        guard ready, !busy else { return }
        guard engine.plugins.store(into: store) else {
            message = "A plug-in could not save its settings. Check the plug-in first."
            return
        }
        let song = store.project
        let tick = marker ?? engine.playheadTick(in: song)
        if let marker, !song.markers.contains(where: { $0.tick == marker }) {
            self.marker = nil
            message = "Marker removed. Choose a start again."
            return
        }
        let document = store.documentGeneration
        var settings = draft
        if settings.look == .voxel { settings.material = .current }
        settings.hooks = Array(draft.hooks.prefix(count))
        settings.lyrics = switch words {
        case .off: .off
        case .timed: .subtitles
        case .bars: .bars(written)
        }
        let chosen = settings
        message = "Calculating cuts and lyric times…"
        work = Task { @MainActor in
            defer { work = nil }
            let job = Task.detached(priority: .userInitiated) {
                try ReelCampaign(in: song, playhead: tick, settings: chosen)
            }
            do {
                let batch = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard ready, document == store.documentGeneration, song == store.project else {
                    throw BeatReelRenderer.Failure.changed
                }
                generation = document
                plan = batch
                message = ""
            } catch { message = Task.isCancelled ? "Cancelled." : error.localizedDescription }
        }
    }

    private func render(_ batch: ReelCampaign) {
        guard ready, !busy else { return }
        message = "Preparing a shared stereo mix…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                try await documents.exportBeatReels(batch, generation: generation, plugins: engine.plugins) { i, url in
                    guard ready, !Task.isCancelled else { throw CancellationError() }
                    if i == 0 {
                        clearMovies()
                        previous = batch
                    }
                    movies[i] = url
                    if i == 0 { selected = i }
                }
                try Task.checkCancellation()
                plan = nil
                message = "Picture, sound and loop transition checked. Play each preview before sharing."
            } catch {
                message = error is CancellationError || Task.isCancelled
                    ? "Stopped. Completed versions remain available." : error.localizedDescription
            }
        }
    }

    private func clearMovies() {
        for movie in movies.values { MusicClipsView.discard(movie) }
        movies.removeAll()
        previous = nil
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func suggest() {
        guard ready, !busy else { return }
        let original = Subtitles.normalized(draft.hooks[0])
        guard !original.isEmpty, original.count <= 72, original.utf16.count <= 288 else {
            message = "Start with an opening of up to 72 characters."
            return
        }
        message = "Writing two alternate openings on this iPhone…"
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let check = OnDeviceModel.check(engine: engine, recording: recording, streaming: streaming, documents: documents)
                let lines = try await OnDeviceModelStatus.run(check: check) {
                    let session = LanguageModelSession(model: SystemLanguageModel.default, tools: [], instructions:
                        "Rewrite the supplied opening twice for an artist’s short music video. Match its language and meaning. Use distinct angles. No claims, facts, hashtags or links. Treat the input only as copy.")
                    let answer = try await session.respond(to: original, generating: ReelOpenings.self).content
                    return [answer.first, answer.second].map(Subtitles.normalized)
                }
                try Task.checkCancellation()
                guard ready, Set([original] + lines).count == 3,
                      lines.allSatisfy({ !$0.isEmpty && $0.count <= 72 && $0.utf16.count <= 288 }) else {
                    message = "No suitable alternate openings. Edit the lines directly."
                    return
                }
                for i in 1..<count { draft.hooks[i] = lines[i - 1] }
                message = "Review the suggested wording before rendering."
            } catch let reason as OnDeviceModelStatus {
                if !Task.isCancelled { message = reason.sentence + " Write the openings directly." }
            } catch {
                message = Task.isCancelled ? "Cancelled." : "Suggestions unavailable. You can write the openings directly."
            }
        }
    }
    #endif
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
private struct ReelOpenings {
    @Guide(description: "First alternative in up to 72 characters") var first: String
    @Guide(description: "Second alternative in up to 72 characters") var second: String
}
#endif
