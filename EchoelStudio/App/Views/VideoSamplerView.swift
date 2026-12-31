import EchoelCore
import SwiftUI

/// The Sound editor binds to its existing sampler. Film Director can create a new
/// instrument or reopen a linked one. The two entrances share the entire performance.
struct VideoSamplerView: View {
    let destination: TrackID?
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(StudioRouter.self) private var router
    @Environment(\.scenePhase) private var phase
    @State private var selected: TrackID?
    @State private var video: MediaID?
    @State private var mode = VideoPadPlan.Mode.hits
    @State private var count = 8
    @State private var channel = VideoPadPCM.Channel.both
    @State private var task: Task<Void, Never>?
    @State private var picker: PickerRequest?
    @State private var message = ""
    @State private var limitToLoop = false
    @State private var resumeHeld = false
    @State private var layers: VideoPadLayerMix?
    /// A finished layer take waits: the faders play again, so the picture follows them too.
    @State private var layersEnded = false
    @State private var expanded = false

    private enum PickerSource { case photos, files }
    private struct PickerRequest: Identifiable {
        let id = UUID()
        let choice: PickerSource
        let generation: Int
    }

    private var target: TrackID? { destination ?? selected }
    private var sampler: Track? { target.flatMap(store.project.track) }
    private var hasPicture: Bool {
        store.project.tracks.contains { $0.kind == .video && !$0.mixer.isMuted && !$0.regions.isEmpty }
    }
    private var busy: Bool { task != nil || documents.packageIsBusy }
    private var performing: Bool {
        recording.isRecording || recording.isCommitting || engine.isPlaying || engine.streamReserved || streaming?.isOn == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if destination == nil { trackMenu }
                if let target, sampler?.instrument.device != .sampler {
                    Text("This sampler is no longer in the song.")
                        .onAppear { if selected == target { selected = nil } }
                } else {
                    if let track = sampler, let source = VideoPadPlan.source(for: track, in: store.project),
                       let sample = track.instrument.sample, let audio = store.project.mediaFile(sample) {
                        instrument(track, audio: audio, source: source)
                        DisclosureGroup("Replace video or change slices", isExpanded: $expanded) {
                            sourceControls
                        }
                        .disabled(performing || busy || layers != nil)
                    } else {
                        sourceControls.disabled(performing || busy)
                    }
                }
                if task != nil {
                    ProgressView("Preparing media…")
                    Button("Cancel") { task?.cancel() }.buttonStyle(ToolButtonStyle())
                }
                if !message.isEmpty {
                    Text(message).font(Theme.Font.body)
                        .accessibilityIdentifier("studio.videoSampler.feedback")
                }
            }
            .padding(Theme.Space.l)
        }
        .background(Theme.Color.background)
        .navigationTitle("Video Sampler")
        .navigationBarTitleDisplayMode(.inline)
        .numberPadHost()
        .onAppear { if video == nil { followSelection() } }
        .onChange(of: engine.loopRegion) { _, value in if value == nil { limitToLoop = false } }
        .onChange(of: video.flatMap(store.project.mediaFile)) { _, file in
            if file == nil { video = nil; message = "" }
        }
        .onChange(of: selected) { _, _ in closeLayers(); followSelection() }
        .onChange(of: sampler?.instrument.sample) { _, _ in closeLayers(); followSelection() }
        .onChange(of: store.documentGeneration) { _, _ in
            task?.cancel()
            closeLayers()
            resumeHeld = false
            picker = nil
            video = nil
            selected = nil
            message = ""
            expanded = false
        }
        .onChange(of: performing) { _, active in if active { task?.cancel() } }
        .onChange(of: phase) { _, state in if state == .background { task?.cancel() } }
        .onDisappear { task?.cancel(); closeLayers() }
        .sheet(item: $picker) { request in
            switch request.choice {
            case .photos:
                VideoLibraryPicker(pick: { url in
                    guard picker?.id == request.id else {
                        try? FileManager.default.removeItem(at: url)
                        return
                    }
                    picker = nil
                    Task {
                        defer { try? FileManager.default.removeItem(at: url) }
                        await addSource(url, for: request.generation)
                    }
                }, cancel: { if picker?.id == request.id { picker = nil } })
            case .files:
                FilmMediaPicker { url in
                    guard picker?.id == request.id else { return }
                    await addSource(url, for: request.generation)
                }
            }
        }
    }

    private func closeLayers() {
        if let layers { engine.endPadMix(layers.bus) }
        layers = nil
        layersEnded = false
    }

    private func followSelection() {
        video = sampler.flatMap { VideoPadPlan.source(for: $0, in: store.project) }?.id
        expanded = false
    }

    private var trackMenu: some View {
        Picker("Instrument", selection: $selected) {
            Text("New video sampler").tag(TrackID?.none)
            ForEach(store.project.tracks.filter { track in
                track.id == selected || VideoPadPlan.source(for: track, in: store.project) != nil
            }) { item in
                Text(item.name).tag(Optional(item.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(busy || layers != nil || recording.isRecording || recording.isCommitting)
        .frame(minHeight: Theme.Size.touch)
    }

    private var sourceControls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            Text("Use the first 30 seconds of a movie with sound. The original stays in this song.")
                .font(Theme.Font.body)
            VideoPadCameraButton { url, song in await addSource(url, for: song) }
            HStack(spacing: Theme.Space.m) {
                Button("Photos", systemImage: "photo.on.rectangle") { open(.photos) }
                Button("Files", systemImage: "folder") { open(.files) }
            }.buttonStyle(ToolButtonStyle())
            Picker("Movie", selection: $video) {
                Text("Choose a take").tag(MediaID?.none)
                ForEach(store.project.media.filter { $0.kind == .video }) { file in
                    Text(file.name).tag(Optional(file.id))
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: Theme.Size.touch)
            Picker("Source audio", selection: $channel) {
                Text("Both channels").tag(VideoPadPCM.Channel.both)
                Text("Left only").tag(VideoPadPCM.Channel.left)
                Text("Right only").tag(VideoPadPCM.Channel.right)
            }.frame(minHeight: Theme.Size.touch)
            Picker("Split by", selection: $mode) {
                Text("Audio hits").tag(VideoPadPlan.Mode.hits)
                Text("Picture cuts").tag(VideoPadPlan.Mode.cuts)
                Text("Equal parts").tag(VideoPadPlan.Mode.grid)
                Text("Quarter notes").tag(VideoPadPlan.Mode.beat)
            }
            .pickerStyle(.menu)
            .frame(minHeight: Theme.Size.touch)
            Stepper("Up to \(count) pads", value: $count, in: 1...SampleSlice.maximumCount)
            Text(mode == .beat ? "Uses the opening tempo. The final pad plays the remaining tail."
                 : "Without detected cuts or hits the file is split evenly.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            if let file = video.flatMap(store.project.mediaFile), file.kind == .video {
                Button(target == nil ? "Make Video Pads" : "Replace Sample and Pads") { install(file) }
                    .buttonStyle(ToolButtonStyle(isActive: true))
                    .accessibilityIdentifier("studio.videoSampler.install")
                    .accessibilityHint("Prepare an audio sample and playable movie slices in one undo step.")
            }
        }
        .padding(.vertical, Theme.Space.s)
    }

    @ViewBuilder private func instrument(_ track: Track, audio: MediaFile, source: MediaFile) -> some View {
        if let url = documents.mediaURL(source) {
            VideoPadMonitorView(track: track.id, audio: audio, url: url, layers: layersEnded ? nil : layers)
                .id(audio.id).id(track.id).id(store.documentGeneration)
        } else {
            Text("The original movie is missing. Restore the source to see a picture.")
        }
        VideoPadControls(track: track).id(audio.id).id(track.id).id(store.documentGeneration)
        VideoPadLayerView(track: track.id, mix: $layers, blendEnded: $layersEnded, resumeHeld: resumeHeld, busy: busy)
            .id(audio.id).id(track.id).id(store.documentGeneration)
        VideoPadGrooveView(track: track.id)
            .id(audio.id).id(track.id).id(store.documentGeneration)
            .disabled(performing || busy || layers != nil)
        VideoPadAnalysisView(track: track.id)
            .id(track.id).id(store.documentGeneration)
            .disabled(performing || busy || layers != nil)
        VideoPadEffectsView(track: track.id)
            .id(audio.id).id(track.id).id(store.documentGeneration)
            .disabled(busy)
        DisclosureGroup("Trim, tune and reverse") {
            SliceSection(track: track, file: audio)
        }.disabled(performing || busy || layers != nil)
        DisclosureGroup("Granular Freeze") {
            grainPanel(track)
        }
        Divider()
        Text("Film Director").font(Theme.Font.label)
        if engine.loopRegion != nil {
            Toggle("Only the arrangement loop", isOn: $limitToLoop)
        }
        Toggle("Return to held pads", isOn: $resumeHeld)
            .accessibilityHint("Resume the earlier pad at its running position after a shorter hit. Release tails remain audio only.")
        Button("Create Film from Pads", systemImage: "film.stack") { makeFilm(track.id) }
            .buttonStyle(ToolButtonStyle(isActive: true))
            .disabled(performing || busy || layers != nil)
            .accessibilityIdentifier("studio.videoSampler.film")
        Text("Record a pad take, then stop. The latest hit cuts the picture. Gate ends on release. This adds an editable video track from arranged notes. Undo it before rebuilding after edits. Live picture effects stay off the recording.")
            .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
        NavigationLink("Music Clips · Echoel Layer") { MusicClipsView() }
            .frame(minHeight: Theme.Size.touch).disabled(performing || busy || layers != nil)
            .accessibilityHint("Export eight arranged bars with Field visuals, with or without a film.")
        Button("Export Arrangement · Stereo or IAMF") { router.sheet = .exportVideo }
            .buttonStyle(ToolButtonStyle()).disabled(performing || busy || !hasPicture || layers != nil)
            .accessibilityHint("Export all arranged picture tracks and the song mix, including the Pad Film track if created.")
        NavigationLink("Light Show") { LightShowView() }
            .frame(minHeight: Theme.Size.touch).disabled(performing || busy || layers != nil)
    }

    @ViewBuilder private func grainPanel(_ track: Track) -> some View {
        let grain = StandardEffect.granularFreeze
        if let insert = track.inserts.first(where: { $0.plugin == grain.component }) {
            Button(insert.isBypassed ? "Enable Freeze Insert" : "Bypass Freeze Insert") {
                do { try store.perform(.setInsertBypass(track: track.id, insert.id, !insert.isBypassed)) }
                catch { report(error.localizedDescription) }
            }.buttonStyle(ToolButtonStyle())
            StandardEffectPanel(owner: .track(track.id), insert: insert.id, effect: grain)
        } else {
            Button("Add Granular Freeze to Sampler") {
                do { try store.perform(.addInsert(track: track.id, id: InsertID(), plugin: grain.component, index: nil)) }
                catch { report(error.localizedDescription) }
            }
            .buttonStyle(ToolButtonStyle())
            .disabled(busy || performing || track.inserts.count >= Insert.maximumPerTrack)
        }
    }

    private func open(_ choice: PickerSource) {
        picker = PickerRequest(choice: choice, generation: store.documentGeneration)
    }

    /// Adds the movie to the song it was chosen for (`generation`), never to one opened since.
    @discardableResult
    private func addSource(_ url: URL, for generation: Int) async -> Bool {
        // A film that was just made waits for the import before it; returning would delete it.
        while busy, !performing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, generation == store.documentGeneration else { return false }
        guard !performing else { report("Stop before adding a movie."); return false }
        let source = await documents.importVideoFile(url, placement: nil, for: generation)
        guard generation == store.documentGeneration else { return source != nil }
        guard let source else { report(documents.lastError ?? "Could not import this movie."); return false }
        video = source.id
        report("Selected " + source.name)
        return true
    }

    private func install(_ file: MediaFile) {
        guard !busy, !performing, target == nil || sampler?.instrument.device == .sampler else { return }
        message = ""
        let original = target, generation = store.documentGeneration
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let id = try await VideoPadImport.install(source: file, track: original, mode: mode,
                                                          count: count, channel: channel, store: store, documents: documents)
                if destination == nil { selected = id }
                expanded = false
                if let pads = store.project.track(id)?.instrument.slices {
                    report("\(pads.count) pads ready. Play with touch or MIDI from note 36.")
                }
            } catch is CancellationError {
                if generation == store.documentGeneration { report("Preparation cancelled.") }
            } catch {
                if generation == store.documentGeneration { report(error.localizedDescription) }
            }
        }
    }

    private func makeFilm(_ id: TrackID) {
        guard !busy, !performing else { return }
        let original = store.project
        let generation = store.documentGeneration
        let range = limitToLoop ? engine.loopRegion : nil
        let resume = resumeHeld
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let work = Task.detached(priority: .userInitiated) {
                    try VideoPadPerformance.commands(for: id, in: original, range: range, resumeHeldPads: resume)
                }
                let commands = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard original == store.project, store.documentGeneration == generation, !performing,
                      !documents.packageIsBusy else { throw FilmDirectorError.changed }
                try store.perform(commands, title: "Create Film from Pads")
                report("Added a Pad Film track to Arrange. Review the picture before export.")
            } catch is CancellationError {
                if generation == store.documentGeneration { report("Film cancelled.") }
            } catch {
                if generation == store.documentGeneration { report(error.localizedDescription) }
            }
        }
    }

    private func report(_ text: String) {
        message = text
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }
}
