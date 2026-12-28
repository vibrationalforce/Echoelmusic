import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sample and media browser (Recovery 7): the open song's files, the library's other songs'
/// files, the sounds in the Samples folder (Files › Echoelmusic › Samples, subfolders included) and
/// files picked into the browser — filtered by kind, searched by name, sorted, heard (a tap on a
/// sound's name or its Listen button), and placed on a track, into a sampler or into a wavetable.
/// Local only, no network.
///
/// Placing goes through the commands the imports already send: a file of the open song through
/// `MediaBrowser.commands` and the store, a file from elsewhere through the document controller's
/// imports, which copy it into the song first. Opened from the Song menu through the one sheet
/// slot; its own file picker is the one presentation a sheet may own (Law 7).
struct MediaBrowserView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming
    @Environment(RecordController.self) private var recording
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MediaBrowserModel()
    @State private var kind: MediaBrowser.Kind?
    @State private var category: MediaBrowser.Category?
    @State private var query = ""
    @State private var sort: MediaBrowser.Sort = .name
    @State private var similarTo: String?
    private enum FileAction: Identifiable {
        case pick, destination(URL), share(URL), remove(MediaBrowser.Item)
        var id: String {
            switch self {
            case .pick: "pick"
            case .destination: "destination"
            case .share: "share"
            case .remove(let item): "remove/" + item.id
            }
        }
    }

    @State private var action: FileAction?
    @State private var pickedArchive: URL?
    @State private var archiveURL: URL?
    @State private var transfer = MediaCopyModel()
    @State private var checkTask: Task<Void, Never>?
    @State private var checkResult: String?
    @State private var savedRule: MediaBrowser.Rule?
    @State private var previousRule: MediaBrowser.Rule?

    private var canReview: Bool {
        !streaming.isOn && !engine.streamReserved && !engine.liveInputReserved && !engine.voiceInputReserved &&
        !engine.liveSet.opening && !engine.liveSet.busy && !engine.liveSet.stopping &&
        !recording.isRecording && !recording.isCommitting && !documents.packageIsBusy
    }

    private var currentRule: MediaBrowser.Rule {
        MediaBrowser.Rule(query: query, kind: kind, category: category, sort: sort, window: model.sampleWindow)
    }

    /// The listening level, the browser's own — never the master's (a device setting, not the song's).
    @AppStorage("browser.listeningLevelDB") private var listeningLevel = -6
    /// Listening on outputs 3/4, where the interface has them.
    @AppStorage("browser.listensOnCue") private var listensOnCue = false
    /// The video or picture shown at the top of the list, until Stop or another one.
    @State private var watching: MediaBrowser.Item?
    private var display = DisplayFlickerPreference()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var autoplay = UIAccessibility.isVideoAutoplayEnabled
    @State private var replay = 0

    var body: some View {
        NavigationStack {
            list
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, folder, category, pitch or BPM")
                .onChange(of: query) { _, _ in
                    if model.checkingName != nil { model.clearComparison() }
                }
                .navigationTitle("Browser")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .navigationDestination(item: $archiveURL) { url in ArchiveContentsView(url: url) }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $action, onDismiss: showPickedArchive) { selected in
            fileAction(selected)
        }
        .onChange(of: engine.isPlaying) { _, playing in
            if playing { checkTask?.cancel(); checkTask = nil }
        }
        .onChange(of: canReview) { _, available in
            if available {
                reloadWhenReady()
            } else {
                stopFileTasks()
                model.stopWork()
                watching = nil
                pickedArchive = nil
                archiveURL = nil
            }
        }
        .onAppear {
            reloadWhenReady()
            engine.preview.setLevel(decibels: Double(listeningLevel))
            engine.preview.setCueOutput(listensOnCue)
        }
        // Back from the Files app with new samples: read again.
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.videoAutoplayStatusDidChangeNotification)) { _ in
            autoplay = UIAccessibility.isVideoAutoplayEnabled
            if !autoplay { watching = nil }
        }
        .onChange(of: reduceMotion) { _, reduced in if reduced { watching = nil } }
        .onChange(of: display.holdsPicture()) { _, held in
            // Re-enabling previews must not restart a previously playing video.
            if held { watching = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.stopListening(engine.preview) }
            if phase == .background { stopFileTasks(); model.stopWork(); watching = nil; archiveURL = nil }
            if phase == .active { reloadWhenReady() }
        }
        .onChange(of: streaming.isOn) { _, on in if on { model.stopListening(engine.preview) } }
        .onChange(of: kind) { _, next in
            if let next, next != .audio { category = nil; similarTo = nil }
        }
        .onChange(of: listeningLevel) { _, level in engine.preview.setLevel(decibels: Double(level)) }
        .onChange(of: listensOnCue) { _, on in engine.preview.setCueOutput(on) }
        .task(id: indexInput) {
            guard indexInput.active else { return }
            await model.index(soundJobs)
        }
        .onDisappear {
            stopFileTasks()
            model.stopWork()
            model.stopListening(engine.preview)
        }
    }

    private func reloadWhenReady() {
        guard scenePhase == .active, canReview, archiveURL == nil else { return }
        model.reload(songs: documents.songs, current: documents.currentURL)
    }

    private func stopFileTasks() {
        transfer.stop()
        checkTask?.cancel()
        checkTask = nil
    }

    private func runCheck() {
        guard checkTask == nil, !transfer.isRunning, canReview, !engine.isPlaying else { return }
        model.stopListening(engine.preview)
        checkResult = nil
        checkTask = Task {
            let worker = Task.detached(priority: .utility) { try MediaFileCheck.run() }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            checkTask = nil
            switch result {
            case .success(let bytes):
                checkResult = "Test files passed. Offline WAV preview, search, filters, exact copies, ZIP list, removal protection and resume from \(bytes) bytes verified in temporary storage. External drives and AirDrop require separate checks."
            case .failure:
                checkResult = "File check incomplete. Check free space and try again. No song files were used."
            }
        }
    }

    private func showPickedArchive() {
        defer { pickedArchive = nil }
        guard let pickedArchive, canReview, scenePhase != .background else { return }
        archiveURL = pickedArchive
    }

    @ViewBuilder private func fileAction(_ selected: FileAction) -> some View {
        switch selected {
        case .pick:
            AudioFilePicker(pick: { url in
                action = nil
                guard canReview, scenePhase != .background else { return }
                if url.pathExtension.lowercased() == "zip" {
                    pickedArchive = url
                } else {
                    model.importFile(url, songs: documents.songs, current: documents.currentURL)
                }
            }, cancel: { action = nil }, types: [.audio, .movie, .image, .zip])
            .ignoresSafeArea()
        case .remove(let item):
            NavigationStack {
                List {
                    EchoelSection("Remove imported copy?") {
                        Text(verbatim: item.location?.lastPathComponent ?? item.name)
                        NoteText("This permanently removes the copy in Browser Imports. Files in songs and the original in Files stay where they are.")
                        Button("Cancel") { action = nil }
                        Button("Remove Imported Copy", role: .destructive) {
                            action = nil
                            guard canRemove, scenePhase == .active else { return }
                            model.remove(item, songs: documents.songs, current: documents.currentURL)
                        }
                        .disabled(!canRemove || !model.items.contains(item))
                    }
                }
                .echoelList()
                .navigationTitle("Browser Imports")
                .navigationBarTitleDisplayMode(.inline)
            }
        case .share(let file):
            ShareSheet(url: file).ignoresSafeArea()
        case .destination(let file):
            AudioFilePicker(pick: { folder in
                action = nil
                guard canReview, scenePhase != .background else { return }
                transfer.start(source: file, folder: folder)
            }, cancel: { action = nil }, types: [.folder])
            .ignoresSafeArea()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Import", systemImage: "square.and.arrow.down") {
                model.stopListening(engine.preview)
                action = .pick
            }
                .disabled(!canReview || transfer.isRunning || checkTask != nil || model.checkingName != nil)
                .accessibilityHint("Adds media from Files or previews a ZIP without extracting it")
        }
        ToolbarItem(placement: .principal) { sortMenu }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                model.stopListening(engine.preview)
                dismiss()
            }.keyboardShortcut(.cancelAction)
        }
    }

    private var sortMenu: some View {
        Menu {
            Button("Check File Tools", systemImage: "checkmark.circle") { runCheck() }
                .accessibilityIdentifier("studio.browser.check")
                .accessibilityHint("Checks temporary test files only. Stop playback before starting.")
                .disabled(!canReview || engine.isPlaying || checkTask != nil || transfer.isRunning || model.checkingName != nil)
            Section("Filter for this session") {
                Button("Save Current Filter") { savedRule = currentRule }
                if let savedRule {
                    Button("Apply Saved Filter") {
                        previousRule = currentRule
                        apply(savedRule)
                    }
                    .disabled(savedRule == currentRule)
                    Button("Forget Saved Filter") { self.savedRule = nil }
                }
                if let previousRule {
                    Button("Undo Filter Change") {
                        apply(previousRule)
                        self.previousRule = nil
                    }
                }
            }
            .disabled(!canReview || transfer.isRunning || checkTask != nil)
            Picker("Sort by", selection: $sort) {
                ForEach(MediaBrowser.Sort.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            Label("Sort: \(sort.title)", systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
                .font(Theme.Font.label)
        }
        .accessibilityLabel("Sort by \(sort.title), filters and file check")
        .accessibilityIdentifier("studio.browser.tools")
    }

    private func apply(_ rule: MediaBrowser.Rule) {
        model.clearComparison()
        similarTo = nil
        kind = rule.kind
        query = rule.query
        category = rule.category
        sort = rule.sort
        openWindow(rule.window)
    }

    private func openWindow(_ window: MediaBrowser.SampleWindow) {
        model.stopListening(engine.preview)
        similarTo = nil
        model.show(window, songs: documents.songs, current: documents.currentURL)
    }

    @ViewBuilder private var sampleControls: some View {
        let window = model.sampleWindow
        if model.samplesCapped || window.page > 0 || !window.search.isEmpty {
            NoteText("Samples · Page \(window.page + 1) · up to \(MediaBrowser.SampleWindow.limit) sounds. Filters work on this page.")
            if !window.search.isEmpty {
                NoteText("Sample folders and names matching “\(window.search)”")
            }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Search All Sample Names and Folders") {
                    let next = MediaBrowser.SampleWindow(search: query)
                    previousRule = currentRule
                    query = ""
                    category = nil
                    kind = .audio
                    openWindow(next)
                }.disabled(model.isLoading)
            }
            if window.page > 0 {
                Button("Previous Samples") {
                    openWindow(.init(search: window.search, page: window.page - 1))
                }.disabled(model.isLoading)
            }
            if model.samplesCapped {
                Button("Next Samples") {
                    openWindow(.init(search: window.search, page: window.page + 1))
                }.disabled(model.isLoading)
            }
            if !window.search.isEmpty || window.page > 0 {
                Button("Reset Sample Folders") { openWindow(.init()) }
            }
        }
    }

    @ViewBuilder private var comparison: some View {
        if let source = model.checkingName {
            EchoelSection("Identical files") {
                if let copies = model.copies {
                    NoteText("Copies of \(source) on this page: \(copies.ids.count). Unavailable: \(copies.unavailable). Nothing was removed.")
                    Button("Show All Files") { model.clearComparison() }
                } else {
                    ProgressView("Comparing bytes with \(source)…")
                    Button("Stop Comparing") { model.clearComparison() }
                }
            }
        }
    }

    /// Everything the browser knows: the open song's files as the store has them now, then the rest.
    private var allItems: [MediaBrowser.Item] {
        MediaBrowser.items(of: store.project, origin: .song, package: documents.currentURL) + model.items
    }

    private struct IndexInput: Equatable {
        let revision: Int
        let media: [MediaID]
        let active: Bool
    }

    private var indexInput: IndexInput {
        IndexInput(revision: model.indexRevision, media: store.project.media.map(\.id),
                   active: scenePhase == .active && canReview && !model.isLoading && archiveURL == nil &&
                   checkTask == nil && !transfer.isRunning && model.checkingName == nil)
    }

    private var soundJobs: [MediaBrowserModel.SoundJob] {
        allItems.filter { $0.kind == .audio }.map { item in
            MediaBrowserModel.SoundJob(id: item.id, url: url(of: item), loaded: item.media.flatMap { documents.samples[$0] },
                                       duration: item.duration)
        }
    }

    private func visible(all: [MediaBrowser.Item], filtered: [MediaBrowser.Item]) -> [MediaBrowser.Item] {
        if let copies = model.copies { return all.filter { copies.ids.contains($0.id) } }
        return similarTo.map { matching(filtered, reference: $0) } ?? filtered
    }

    private var list: some View {
        let all = allItems
        let analysis = model.readings.mapValues { MediaBrowser.Analysis(pitch: $0.pitch?.note, bpm: $0.bpm) }
        let filtered = currentRule.apply(to: all, analysis: analysis)
        let shown = visible(all: all, filtered: filtered)
        return List {
            if checkTask != nil {
                ProgressView("Checking temporary files…")
            } else if let checkResult {
                EchoelSection("File Check") {
                    NoteText(checkResult).accessibilityIdentifier("studio.browser.checkResult")
                    Button("Dismiss Check") { self.checkResult = nil }
                }
            }
            MediaCopySection(model: transfer)
            comparison
            if model.checkingName == nil {
                browserFilters(all)
            }
            listeningSection
            if !display.holdsPicture(), let watching, let file = url(of: watching) {
                if watching.kind == .image {
                    EchoelSection("Picture") {
                        BrowserStill(url: file, name: watching.name).id(file)
                        Button("Close Picture") { self.watching = nil }
                    }
                } else {
                    watchingSection(watching, file: file)
                }
            }
            EchoelSection(footer: footer(shown: shown.count, total: all.count)) {
                if shown.isEmpty {
                    if model.copies != nil { NoteText("No other identical files on this page.") }
                    else { NoteText(similarTo == nil ? emptyText(total: all.count) : "No measured matches yet. Clear filters or let indexing finish.") }
                } else {
                    ForEach(shown) { row($0) }
                }
            }
        }
        .echoelList()
        .refreshable {
            if !transfer.isRunning && checkTask == nil { reloadWhenReady() }
        }
        .numberPadHost()
    }

    private func browserFilters(_ all: [MediaBrowser.Item]) -> some View {
        EchoelSection {
            if let similarTo {
                NoteText("Similar to " + (all.first { $0.id == similarTo }?.name ?? "unavailable sound"))
                NoteText("Up to 64 indexed sounds ranked by measured opening spectrum and peak/RMS shape, not by key or tempo. Listen to decide.")
                Button("Clear Similar Sounds") { self.similarTo = nil }
            }
            kindPicker(counts: MediaBrowser.counts(all), total: all.count)
            if kind == nil || kind == .audio {
                Picker("Sound category", selection: $category) {
                    Text("All sounds").tag(MediaBrowser.Category?.none)
                    ForEach(MediaBrowser.Category.allCases, id: \.self) { tag in
                        Text(tag.rawValue).tag(Optional(tag))
                    }
                }
            }
            if !model.isLoading, !all.contains(where: { if case .samples = $0.origin { true } else { false } }) {
                NoteText("Put your samples into the Files app, in Echoelmusic › Samples, in folders if you like. They show here to hear and to place.")
            }
            if model.isIndexing {
                Text("Analysing pitch, tempo and sound shape on this device…").font(Theme.Font.label)
            }
            sampleControls.disabled(!canReview || transfer.isRunning || checkTask != nil)
            if !canReview {
                NoteText("File tools are paused during recording, input use, streaming or song changes.")
            }
            if let message = model.message { NoteText(message, tone: .problem) }
            if streaming.isOn {
                NoteText("Listening is off while the stream is live: the stream would carry it.")
            }
        }
    }

    /// No decoding or file access here: the existing indexing worker produced each fingerprint.
    private func matching(_ items: [MediaBrowser.Item], reference: String) -> [MediaBrowser.Item] {
        guard let source = model.readings[reference]?.fingerprint else { return [] }
        let candidates = items.enumerated().compactMap { index, item -> (index: Int, item: MediaBrowser.Item, distance: Double)? in
            guard item.kind == .audio, item.id != reference, let target = model.readings[item.id]?.fingerprint else { return nil }
            return (index, item, source.distance(to: target))
        }
        return candidates.sorted { a, b in
            a.distance == b.distance ? a.index < b.index : a.distance < b.distance
        }.prefix(64).map(\.item)
    }

    /// The listening level and, on an interface with four outputs or more, the cue pair. Listening
    /// is added after the master and its effects, and no export or take ever holds it.
    private var listeningSection: some View {
        EchoelSection("Listening", footer: "Heard on the output in use — headphones, when they are plugged in. Never in an export or a recording.") {
            SettingField(title: "Listening Level", value: listeningLevel,
                         range: Int(PreviewPlayer.levelRange.lowerBound)...Int(PreviewPlayer.levelRange.upperBound),
                         unit: "dB", standard: -6, spokenUnit: "decibels") { listeningLevel = $0 }
            if engine.outputChannels > 2 {
                Toggle("Listen on Outputs 3/4", isOn: $listensOnCue)
                    .accessibilityHint("Sends the browser's listening to the interface's cue pair instead of the main pair")
            }
        }
    }

    /// One silent viewing unless the system permits automatic repeats.
    private func watchingSection(_ item: MediaBrowser.Item, file: URL) -> some View {
        let repeats = MediaBrowser.repeatsPreview(reduceMotion: reduceMotion, autoplay: autoplay)
        let footer = repeats ? "The muted preview repeats until Stop." : "The muted preview plays once."
        return EchoelSection("Watching", footer: footer) {
            VideoPeek(url: file, repeats: repeats, lowFlicker: display.lowFlicker)
                .id(replay)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
                .accessibilityLabel("Picture of \(item.name)")
            if !repeats {
                Button("Replay", systemImage: "arrow.counterclockwise") { replay &+= 1 }
            }
            Button("Stop Watching", systemImage: "stop.fill") { watching = nil }
        }
    }

    private func kindPicker(counts: [MediaBrowser.Kind: Int], total: Int) -> some View {
        var shown: [SegmentOption<MediaBrowser.Kind?>] = [SegmentOption(MediaBrowser.Kind?.none, "All \(total)")]
        for each in MediaBrowser.Kind.allCases {
            shown.append(SegmentOption(MediaBrowser.Kind?.some(each), "\(each.title) \(counts[each] ?? 0)"))
        }
        return EchoelSegments("Show", selection: $kind, options: shown)
    }

    private func footer(shown: Int, total: Int) -> String? {
        model.isLoading ? "Reading the songs and the Samples folder…" : (shown == total ? nil : "\(shown) of \(total) files")
    }

    private func emptyText(total: Int) -> String {
        if model.isLoading { return "Reading the songs and the Samples folder…" }
        if total == 0 { return "No files yet. Import a sound, a video or a picture, or bring one into a song." }
        if kind == .image, query.trimmingCharacters(in: .whitespaces).isEmpty {
            return "No pictures. Import one to keep it here; a song holds sounds and videos, not pictures."
        }
        return "Nothing matches."
    }

    // MARK: - Rows

    private var canRemove: Bool {
        canReview && !transfer.isRunning && model.checkingName == nil && !model.isLoading && checkTask == nil
    }

    private func row(_ item: MediaBrowser.Item) -> some View {
        MediaBrowserRow(item: item, details: details(of: item), tap: listenAction(item)) {
            listenButton(item)
        } place: {
            placeMenu(item)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if item.kind == .audio, model.readings[item.id]?.fingerprint != nil {
                Button("Similar", systemImage: "waveform") {
                    kind = .audio
                    category = nil
                    query = ""
                    similarTo = item.id
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.origin == .imported, canRemove {
                Button("Remove…", role: .destructive) {
                    watching = nil
                    model.stopListening(engine.preview)
                    action = .remove(item)
                }
            }
        }
    }

    /// What is measured about a file, and where it is. Nothing else.
    private func details(of item: MediaBrowser.Item) -> [String] {
        var parts = [item.kind.title, item.origin.title]
        let tags = item.categories.filter { $0 != .untagged }.map(\.rawValue)
        if !tags.isEmpty { parts.append("Name/folder: " + tags.joined(separator: ", ")) }
        if let result = model.readings[item.id] {
            if item.tempo == nil, let bpm = result.bpm { parts.append("Estimated " + NumberText.string(bpm, decimalsUpTo: 1) + " BPM") }
            if let pitch = result.pitch { parts.append(MediaBrowser.pitchText(note: pitch.note, cents: pitch.cents)) }
        }
        if let seconds = item.duration { parts.append(Self.length(seconds)) }
        if let rate = item.sampleRate { parts.append(NumberText.string(rate / 1_000, decimalsUpTo: 1) + " kHz") }
        if let bpm = item.tempo { parts.append(NumberText.string(bpm, decimalsUpTo: 1) + " BPM") }
        return parts
    }

    static func length(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        if whole >= 60 { return String(format: "%d:%02d", whole / 60, whole % 60) }
        return NumberText.string(seconds, decimalsUpTo: 1) + " s"
    }

    /// What a tap on a sound's name does: the same as its Listen button. Nil where nothing can be
    /// heard now — a video or a picture, the audio not running, or a live stream.
    private func listenAction(_ item: MediaBrowser.Item) -> (() -> Void)? {
        // A sound that plays can always be stopped, as with the Listen button.
        let playing = model.listening?.id == item.id
        guard item.canListen, playing || !streaming.isOn else { return nil }
        return { listen(item) }
    }

    private func listen(_ item: MediaBrowser.Item) {
        if let current = model.listening, current.id == item.id, engine.preview.isPlaying(current.take) {
            model.stopListening(engine.preview)
            return
        }
        guard scenePhase == .active, action == nil, !streaming.isOn else { return }
        guard engine.isUp || engine.canPlay() else {
            model.message = "Audio output is unavailable."
            return
        }
        let generation = store.documentGeneration
        model.listen(item, url: url(of: item), loaded: item.media.flatMap { documents.samples[$0] },
                     player: engine.preview) { [engine, streaming, store] in
            engine.isUp && !streaming.isOn && store.documentGeneration == generation
        }
    }

    @ViewBuilder private func listenButton(_ item: MediaBrowser.Item) -> some View {
        if item.kind == .video || item.kind == .image {
            let held = display.holdsPicture()
            let symbol = item.kind == .video ? "play.rectangle" : "photo"
            let shows = watching?.id == item.id
            Button {
                watching = shows ? nil : item
            } label: {
                Image(systemName: shows ? "stop.fill" : symbol)
                    .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
            }
            .buttonStyle(.borderless)
            .disabled(held || url(of: item) == nil || !canReview)
            .accessibilityLabel(shows ? "Stop watching \(item.name)" : "Watch \(item.name)")
            .accessibilityHint(held ? "Picture previews are off." : "Shows the picture at the top of the list, without its sound.")
        } else if item.canListen {
            ListenButton(name: item.name, take: model.listening?.id == item.id ? model.listening?.take : nil,
                         player: engine.preview, enabled: !streaming.isOn) {
                listen(item)
            }
        }
    }

    /// Where a file is read from: a song file inside the open song's package, else the item's own.
    private func url(of item: MediaBrowser.Item) -> URL? {
        if let media = item.media, let file = store.project.mediaFile(media) { return documents.mediaURL(file) }
        return item.location
    }

    @ViewBuilder private func placeMenu(_ item: MediaBrowser.Item) -> some View {
        let destinations = MediaBrowser.destinations(for: item.kind, in: store.project, at: 0)
        Menu {
            if destinations.isEmpty {
                Text(item.kind == .image ? "A song holds no pictures." : "Add an audio or instrument track first.")
            }
            if let source = item.location {
                Section("Original File") {
                    Button("Find Identical Files", systemImage: "doc.on.doc") {
                        model.stopListening(engine.preview)
                        model.compare(item, source: source, in: allItems)
                    }
                    .disabled(!canReview || model.isLoading || transfer.isRunning || checkTask != nil || model.checkingName != nil)
                    Button("Share Original…", systemImage: "square.and.arrow.up") {
                        model.stopListening(engine.preview)
                        action = .share(source)
                    }.disabled(!canReview || transfer.isRunning || checkTask != nil)
                    Button("Copy or Resume in Folder…", systemImage: "folder") {
                        model.stopListening(engine.preview)
                        model.clearComparison()
                        action = .destination(source)
                    }.disabled(!canReview || transfer.isRunning || checkTask != nil)
                }
            }
            ForEach(destinations, id: \.self) { destination in
                Button(title(of: destination)) { place(item, on: destination) }
                // The measured note as the sampler's root, only when the musician picks this one.
                if case .sampler = destination, let root = measuredNote(of: item) {
                    Button(title(of: destination) + ", Root " + NoteEditing.name(of: root)) {
                        place(item, on: destination, rootKey: root)
                    }
                }
            }
        } label: {
            Label("Place", systemImage: "plus.square.on.square")
                .labelStyle(.iconOnly)
                .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
        }
        .disabled((destinations.isEmpty && item.location == nil) || documents.packageIsBusy)
        .accessibilityLabel("Actions for \(item.name)")
        .accessibilityHint("Place in a song, compare copies, share or copy the original file")
    }

    private func title(of destination: MediaBrowser.Destination) -> String {
        func name(_ id: TrackID) -> String { store.project.track(id)?.name ?? "Track" }
        switch destination {
        case .track(let id, _): return "On \(name(id)) at the Playhead"
        case .sampler(let id): return "Sampler of \(name(id))"
        case .wavetable(let id): return "Wavetable of \(name(id))"
        case .video(let id?, _): return "On \(name(id)) at the Playhead"
        case .video(nil, _): return "On a New Video Track"
        }
    }

    private func measuredNote(of item: MediaBrowser.Item) -> Int? {
        model.readings[item.id]?.pitch?.note
    }

    /// Puts `item` at `destination`: the playhead's tick read now, at the tap, never in the body.
    /// `rootKey` makes the measured note the sampler's root in the same undo step.
    private func place(_ item: MediaBrowser.Item, on destination: MediaBrowser.Destination, rootKey: Int? = nil) {
        model.stopListening(engine.preview)
        let tick = Swift.min(Swift.max(0, engine.playheadTick(in: store.project)), MusicalTime.maximumTick)
        let target: MediaBrowser.Destination
        switch destination {
        case .track(let id, _): target = .track(id, at: tick)
        case .video(let id, _): target = .video(id, at: tick)
        default: target = destination
        }
        if let media = item.media {
            do {
                let commands = try MediaBrowser.commands(placing: media, on: target, in: store.project, rootKey: rootKey)
                try store.perform(commands, title: "Place \(item.name)")
                model.message = nil
            } catch {
                model.message = "Could not place \(item.name) there."
            }
            return
        }
        guard let url = item.location else { return }
        model.message = nil
        Task {
            switch target {
            case let .track(id, start): await documents.importAudio(url, placingOn: id, at: start)
            case .sampler(let id): await documents.importAudio(url, onto: id, rootKey: rootKey)
            case .wavetable(let id): await documents.importWavetable(url, onto: id)
            case let .video(id, start): await documents.importVideo(url, onto: id, at: start)
            }
        }
    }
}

/// One file: its name and what is measured, a listen button and the place menu. The text reads as
/// one element to VoiceOver; at the largest text sizes the buttons go under it.
private struct MediaBrowserRow<Listen: View, Place: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: MediaBrowser.Item
    let details: [String]
    /// A tap on the name and what is measured: listening, as the Listen button does. Nil: nothing.
    let tap: (() -> Void)?
    let listen: Listen
    let place: Place

    init(item: MediaBrowser.Item, details: [String], tap: (() -> Void)?,
         @ViewBuilder listen: () -> Listen, @ViewBuilder place: () -> Place) {
        self.item = item
        self.details = details
        self.tap = tap
        self.listen = listen()
        self.place = place()
    }

    var body: some View {
        if typeSize >= Theme.Accessibility.denseStripLimit {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                text
                HStack(spacing: Theme.Space.s) {
                    listen
                    place
                }
            }
        } else {
            HStack(spacing: Theme.Space.s) {
                text
                Spacer(minLength: Theme.Space.s)
                listen
                place
            }
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xxs) {
            Text(item.name)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
                .lineLimit(2)
            Text(details.joined(separator: " · "))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityValue(details.joined(separator: ", "))
        .accessibilityAddTraits(tap == nil ? [] : .isButton)
        .accessibilityHint(tap == nil ? "" : "Plays or stops the sound.")
        .contentShape(Rectangle())
        .onTapGesture { tap?() }
    }
}

/// Listen and Stop for one file. Whether the take still sounds is asked of the player here, in this
/// leaf, a few times a second while it plays — never in the browser's body (Law 6).
struct ListenButton: View {
    let name: String
    let take: UInt64?
    let player: PreviewPlayer
    let enabled: Bool
    let toggle: () -> Void

    var body: some View {
        if let take {
            ForegroundTimeline(.periodic(from: .now, by: 0.25)) { _ in
                button(playing: player.isPlaying(take))
            }
        } else {
            button(playing: false)
        }
    }

    private func button(playing: Bool) -> some View {
        Button(action: toggle) {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .frame(minWidth: Theme.Size.touch, minHeight: Theme.Size.touch)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled && !playing)
        .accessibilityLabel(playing ? "Stop \(name)" : "Listen to \(name)")
    }
}

/// Keep a single thumbnail alive only while its preview is visible.
private struct BrowserStill: View {
    let url: URL
    let name: String
    @State private var frame: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let frame {
                Image(decorative: frame, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 320)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name)
            } else if failed {
                NoteText("Choose a readable picture up to 32 MiB.")
            } else {
                ProgressView("Opening picture…")
            }
        }
        .task {
            let source = url
            let worker = Task.detached(priority: .utility) { try FilmShotRenderer.previewStill(source) }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let image): frame = image
            case .failure: failed = true
            }
        }
    }
}
