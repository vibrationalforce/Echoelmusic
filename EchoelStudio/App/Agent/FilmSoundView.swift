import AVFoundation
import EchoelCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Both entries share the same review surface. The optional lookup has its own,
/// initially empty query. Neither a prompt nor the song is sent to a search service.
@MainActor
struct FilmSoundView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase

    @State private var draft = FilmSoundSession(song: Project(), generation: -1, revision: -1, package: nil)
    @State private var prompt: String
    @State private var chosen: MediaID?
    @State private var fromPlayhead = false
    @State private var online = false
    @State private var opening = false
    @State private var openingJSON = false
    @State private var work: Task<Void, Never>?
    @State private var player: AVAudioPlayer?
    @State private var message = ""
    @State private var exports: [URL] = []
    @State private var fps = 30.0
    @State private var take: UInt64 = 1

    init(prompt: String = "") {
        _prompt = State(initialValue: String(prompt.prefix(240)))
    }

    private typealias Failure = FilmSoundPlan.Failure
    private var active: Bool {
        recording.isRecording || recording.isCommitting || engine.liveSet.busy || engine.liveSet.opening
            || engine.isPlaying || engine.streamReserved || streaming?.isOn == true
    }
    private var current: Bool {
        draft.generation == store.documentGeneration && draft.revision == documents.mediaRevision
            && draft.package == documents.currentURL && draft.song == store.project
    }
    private var busy: Bool { work != nil || documents.packageIsBusy || active }
    private var kind: FilmSoundKind {
        if let first = prompt.split(separator: " ").first, let role = FilmSoundKind(rawValue: String(first)) { return role }
        return FilmSoundKind.infer(prompt)
    }
    private var selected: FilmSoundAsset? { draft.sounds.first { $0.id == chosen } }
    private var enabled: [FilmSoundSession.Cue] { draft.cues.filter(\.enabled) }
    private var ready: Bool { !enabled.isEmpty && enabled.allSatisfy { $0.selection != nil } }
    private var playhead: Double {
        draft.song.tempoMap.seconds(at: max(0, engine.playheadTick(in: draft.song)))
    }

    var body: some View {
        Form {
            status
            if current {
                sources.disabled(busy)
                if !draft.sounds.isEmpty { library.disabled(busy) }
                onlineSection.disabled(busy)
                timing.disabled(busy)
                if !draft.cues.isEmpty {
                    cueList.disabled(busy)
                    mix.disabled(busy)
                    reviewSection.disabled(busy)
                }
            } else if draft.generation >= 0 {
                Section {
                    Text("The song or its media changed. Refresh discards the unapplied draft.")
                    Button("Refresh from Song") { refresh() }.disabled(busy)
                }
            }
        }
        .navigationTitle("Film Sound")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if draft.generation < 0 { refresh() } }
        .onChange(of: active) { _, value in if value { stop() } }
        .onChange(of: store.documentGeneration) { _, _ in stop(); online = false; refresh() }
        .onChange(of: current) { _, value in if !value { stop(); discardExports() } }
        .onChange(of: phase) { _, value in if value != .active { stop() } }
        .onChange(of: draft.cues) { _, _ in discardExports() }
        .onChange(of: draft.mix) { _, _ in discardExports() }
        .onChange(of: fps) { _, _ in discardExports() }
        .onDisappear { stop(); discardExports(); online = false }
        .fileImporter(isPresented: $opening, allowedContentTypes: openingJSON ? [.json] : [.audio]) { result in
            guard case .success(let url) = result else { return }
            if openingJSON {
                run("Reading cue sheet…") {
                    let marks = try await FilmSoundSession.sheet(url)
                    try check()
                    try draft.propose(marks)
                    message = "Added \(marks.count) cues at absolute song times. Check each assignment."
                }
            } else {
                run("Measuring sound…") { try accept(try await FilmSoundSession.localSound(url)) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if active {
            Text("Stop playback, recording or streaming to prepare sound effects.")
        } else if documents.packageIsBusy {
            Text("Wait for the song to finish loading or saving media.")
        }
        if work != nil {
            ProgressView(message)
            Button("Cancel") { stop() }
        } else if !message.isEmpty {
            Text(message).accessibilityIdentifier("studio.filmSound.status")
        }
        if player != nil {
            Button("Stop Preview", systemImage: "stop.fill") { silence() }
        }
    }

    private var sources: some View {
        Section {
            TextField("Short airy swipe, tiefer Schlag…", text: $prompt, axis: .vertical)
                .onChange(of: prompt) { _, value in
                    if value.count > 240 { prompt = String(value.prefix(240)) }
                }
                .lineLimit(1...3)
                .accessibilityLabel("Describe a sound in English or German")
            Button("Analyze Song Sounds", systemImage: "waveform") {
                run("Measuring short sounds…") {
                    let result = try await draft.analyzing(documents.samples)
                    try check()
                    draft = result
                    chosen = draft.best(prompt)?.id
                    message = draft.sounds.isEmpty ? "No usable short sounds. Import one or create a take."
                        : "Ranked \(draft.sounds.count) sounds by duration, brightness and attack."
                }
            }.accessibilityIdentifier("studio.filmSound.rank")
            Button("Choose Audio from Files", systemImage: "folder") { openFile(json: false) }
            Menu("Create a Sound", systemImage: "waveform.badge.plus") {
                Button("From description · " + kind.rawValue.capitalized) { generate(kind) }
                ForEach(FilmSoundKind.allCases, id: \.self) { role in
                    Button(role.rawValue.capitalized) { generate(role) }
                }
            }
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *), OnDeviceModel.status.isAvailable {
                Button("Suggest a Sound with EchoelAI") { suggest() }
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            #endif
        } header: {
            Text("Sounds on this iPhone")
        } footer: {
            Text("Rank up to 48 short sounds from this song. Files up to 8 seconds. Five local synth designs. Your description stays here.")
        }
    }

    private var library: some View {
        Section {
            Picker("Sound", selection: $chosen) {
                Text("Choose a sound").tag(MediaID?.none)
                ForEach(ranked) { sound in
                    let percent = Int((100 * FilmSoundAnalysis.score(sound.features, prompt: prompt)).rounded())
                    Text(prompt.isEmpty ? sound.name : "\(percent)% · \(sound.name)").tag(Optional(sound.id))
                }
            }
            if let sound = selected {
                Text("\(sound.features.duration, specifier: "%.3f") s · Attack \(sound.features.onsetSeconds, specifier: "%.3f") s · Peak \(sound.features.peakSeconds, specifier: "%.3f") s")
                    .font(.footnote).monospacedDigit()
                Button("Listen to Sound", systemImage: "play.fill") { audition(sound) }
                if let credit = sound.credit {
                    Text(credit).font(.footnote).textSelection(.enabled)
                }
                Button("Remove from Tray", role: .destructive) {
                    silence()
                    for i in draft.cues.indices where draft.cues[i].selection == sound.id {
                        draft.cues[i].selection = nil
                    }
                    draft.sounds.removeAll { $0.id == sound.id }
                    chosen = draft.sounds.first?.id
                }
            }
        } header: {
            Text("Sound tray")
        } footer: {
            Text("Scores estimate acoustic similarity. Removing a sound here leaves the song untouched.")
        }
    }

    private var ranked: [FilmSoundAsset] {
        guard !prompt.isEmpty else { return draft.sounds }
        return draft.sounds.map { ($0, FilmSoundAnalysis.score($0.features, prompt: prompt)) }
            .sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    private var onlineSection: some View {
        Section {
            Toggle("Openverse search", isOn: $online)
                .accessibilityIdentifier("studio.filmSound.openverse")
            if online {
                OpenversePicker { asset in
                    try accept(asset)
                }
            }
        } header: {
            Text("Optional online sounds")
        } footer: {
            Text("Off when you open this screen. Search sends the separate query and filters to Openverse. Download requests one Freesound MP3 preview. Both services receive your IP address.")
        }
    }

    private var timing: some View {
        Section {
            Toggle("Start scan at playhead", isOn: $fromPlayhead)
            Button("Scan Arranged Video", systemImage: "film") {
                let start = fromPlayhead ? playhead : 0
                run("Finding cuts and motion…") {
                    let result = try await draft.scanning(from: start)
                    try check()
                    let added = result.cues.count - draft.cues.count
                    draft = result
                    message = added > 0 ? "\(added) new cues. Check the sounds and timing before adding."
                        : "No new picture cues. Add one at the playhead or scan another section."
                }
            }.disabled(draft.cues.count >= 24).accessibilityIdentifier("studio.filmSound.scan")
            Button("Add Cue at Playhead", systemImage: "plus") {
                let role = prompt.isEmpty ? (selected.map { FilmSoundKind.infer($0.name) } ?? kind) : kind
                let mark = FilmPictureCue(seconds: playhead, kind: role, strength: 1)
                draft.cues.append(.init(mark, selection: chosen))
                draft.cues.sort { $0.time < $1.time }
            }.disabled(draft.cues.count >= 24)
            Button("Import Earshot or Real SFX JSON", systemImage: "doc") { openFile(json: true) }
                .disabled(draft.cues.count >= 24)
        } header: {
            Text("Picture and timing")
        } footer: {
            Text("Scan the next 30 seconds and up to 24 visible video segments. Import reads absolute times and sound roles only. Review up to 24 cues.")
        }
    }

    private var cueList: some View {
        Section {
            ForEach($draft.cues) { $cue in
                FilmSoundCueEditor(cue: $cue, sounds: draft.sounds, play: audition)
            }
            if enabled.contains(where: { $0.selection == nil }) {
                Button("Generate Missing Sounds") {
                    run("Preparing original takes…") {
                        let result = try await draft.generatingMissing()
                        try check()
                        draft = result
                        if chosen == nil { chosen = draft.sounds.first?.id }
                        message = "Generated one local take per missing role. Review each cue."
                    }
                }
            }
            Button("Clear Draft Cues", role: .destructive) { draft.cues = []; silence() }
        } header: {
            Text("Review · \(enabled.count) enabled")
        } footer: {
            Text("Sweeps align at their strongest moment. Hits, clicks and chimes align at their attack. Expand a cue to change its role, sound or offset.")
        }
    }

    private var mix: some View {
        Section {
            Stepper("Peak target \(Int(draft.mix.level)) dBFS", value: $draft.mix.level, in: -36 ... -9, step: 1)
            Toggle("Lower effects under captions", isOn: $draft.mix.protect)
            Toggle("Snap to sixteenths", isOn: $draft.mix.grid)
            Toggle("Place roles in 3D", isOn: $draft.mix.spatial)
        } header: {
            Text("Effects mix")
        } footer: {
            Text("Caption overlap lowers the whole effect by 6 dB. Grid snapping moves the cue away from picture time. The 3D layout adds editable positions and stereo pan. Check the combined master separately.")
        }
    }

    private var reviewSection: some View {
        Section {
            if ready {
                if let regions = try? draft.regions() {
                    let count = Set(regions.map(\.cue.kind)).count
                    Text("\(regions.count) regions · \(count) new tracks · \(regions.filter(\.underCaption).count) under captions")
                    DisclosureGroup("Final timing and region gain") {
                        ForEach(regions.indices, id: \.self) { i in
                            let region = regions[i]
                            Text("\(region.cue.seconds, specifier: "%.4f") s · \(region.file.name) · \(region.gainDB, specifier: "%+.1f") dB")
                                .font(.footnote).monospacedDigit()
                        }
                    }
                }
                Button("Render and Listen to SFX", systemImage: "play.circle") { render() }
                    .accessibilityIdentifier("studio.filmSound.preview")
                Button("Add Effects to Arrange", systemImage: "plus.rectangle.on.rectangle") { apply() }
                    .accessibilityIdentifier("studio.filmSound.apply")
            } else {
                Text("Choose or generate a sound for each enabled cue to hear and add the effects.")
            }
            Picker("Earshot frame rate", selection: $fps) {
                Text("23.976").tag(24_000.0 / 1_001.0)
                Text("24").tag(24.0)
                Text("25").tag(25.0)
                Text("29.97").tag(30_000.0 / 1_001.0)
                Text("30").tag(30.0)
                Text("50").tag(50.0)
                Text("60").tag(60.0)
            }
            Button("Prepare Cue Sheets") { prepareSheets() }.disabled(enabled.isEmpty)
            ForEach(exports, id: \.self) { url in
                ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "square.and.arrow.up") }
            }
        } header: {
            Text("Review and keep")
        } footer: {
            Text("The stereo effects WAV starts at song zero and covers up to one minute. JSON carries timing and roles only. One Undo removes the edit. For a full mix use Film Director’s movie export.")
        }
    }

    private func refresh() {
        silence()
        discardExports()
        draft = FilmSoundSession(song: store.project, generation: store.documentGeneration,
                                 revision: documents.mediaRevision, package: documents.currentURL)
        chosen = nil
        message = ""
    }

    private func check() throws {
        try Task.checkCancellation()
        guard current, !active, !documents.packageIsBusy, phase == .active else { throw Failure.changed }
    }

    private func run(_ label: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy, current else { return }
        silence()
        message = label
        work = Task { @MainActor in
            defer { work = nil }
            do { try check(); try await action() }
            catch is CancellationError { message = "Cancelled." }
            catch { message = error.localizedDescription }
        }
    }

    private func stop() { work?.cancel(); silence() }
    private func silence() { player?.stop(); player = nil }

    private func openFile(json: Bool) {
        silence()
        openingJSON = json
        opening = true
    }

    private func accept(_ sound: FilmSoundAsset) throws {
        try check()
        try draft.add(sound)
        chosen = sound.id
        message = "Ready to audition · \(sound.name)"
    }

    private func generate(_ role: FilmSoundKind) {
        let seed = take
        take &+= 1
        run("Creating \(role.rawValue)…") {
            try accept(try await FilmSoundSession.generated(role, seed: seed))
            prompt = role.rawValue
        }
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func suggest() {
        let brief = String(prompt.prefix(220))
        run("Interpreting the sound description on this iPhone…") {
            let session = LanguageModelSession(model: SystemLanguageModel.default, tools: [],
                instructions: "Choose the best sound role for this description. Return only one lowercase word from hit, click, whoosh, rise, chime.")
            let result = try await session.respond(to: brief).content.trimmingCharacters(in: .whitespacesAndNewlines)
            try check()
            guard let role = FilmSoundKind(rawValue: result.lowercased()) else {
                message = "No matching role. Choose a sound in Create a Sound."
                return
            }
            prompt = role.rawValue + " " + brief
            chosen = draft.best(role.rawValue)?.id
            message = "EchoelAI suggests \(role.rawValue). Choose a take or create one."
        }
    }
    #endif

    private func audition(_ sound: FilmSoundAsset) {
        run("Preparing preview…") {
            let data = try await FilmSoundSession.preview(sound, level: draft.mix.level)
            try check()
            let preview = try AVAudioPlayer(data: data)
            guard preview.play() else { throw Failure.preview }
            player = preview
            message = "Preview · \(sound.name)"
        }
    }

    private func render() {
        run("Rendering effects only…") {
            let regions = try draft.regions()
            let folder = try makeFolder()
            let url = folder.appendingPathComponent("Echoelmusic-SFX.wav")
            do {
                try await draft.render(regions, to: url)
                try check()
                let preview = try AVAudioPlayer(contentsOf: url)
                preview.volume = 0.7
                guard preview.play() else { throw Failure.preview }
                player = preview
                replaceExport(url)
                message = "Stereo effects · 48 kHz, 24-bit. Music and voice are unchanged."
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
    }

    private func apply() {
        run("Adding reviewed effects…") {
            let regions = try draft.regions()
            let folder = try makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let audio = try await draft.stage(regions, in: folder)
            try check()
            try documents.addFilmSounds(regions, audio: audio, spatial: draft.mix.spatial,
                from: folder, in: draft.song, generation: draft.generation, revision: draft.revision, package: draft.package)
            refresh()
            message = "Added \(regions.count) editable regions. Use Undo once to remove this edit."
        }
    }

    private func makeFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func prepareSheets() {
        do {
            try check()
            let marks = ready ? try draft.regions().map(\.cue) : enabled.map(\.mark)
            let data = try FilmSoundExchange.earshot(marks, fps: fps)
            let real = try FilmSoundExchange.realSFX(marks)
            let credits = draft.sounds.filter { sound in enabled.contains { $0.selection == sound.id } }.compactMap(\.credit)
            var sheets = [("Earshot.json", data), ("Real-SFX.json", real)]
            if !credits.isEmpty { sheets.append(("Sources.txt", Data(credits.joined(separator: "\n\n").utf8))) }
            for (name, bytes) in sheets {
                let folder = try makeFolder()
                let file = folder.appendingPathComponent(name)
                do { try bytes.write(to: file, options: .atomic); replaceExport(file) }
                catch { try? FileManager.default.removeItem(at: folder); throw error }
            }
            message = ready ? "Cue sheets ready with reviewed timing." : "Cue sheets ready with source timing and manual offsets."
        } catch { message = error.localizedDescription }
    }

    private func replaceExport(_ file: URL) {
        if let index = exports.firstIndex(where: { $0.lastPathComponent == file.lastPathComponent }) {
            try? FileManager.default.removeItem(at: exports.remove(at: index).deletingLastPathComponent())
        }
        exports.append(file)
    }

    private func discardExports() {
        silence()
        for file in exports { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        exports = []
    }
}

private struct FilmSoundCueEditor: View {
    @Binding var cue: FilmSoundSession.Cue
    let sounds: [FilmSoundAsset]
    let play: @MainActor (FilmSoundAsset) -> Void

    private var asset: FilmSoundAsset? { sounds.first { $0.id == cue.selection } }

    var body: some View {
        DisclosureGroup {
            Toggle("Include this cue", isOn: $cue.enabled)
            Picker("Role", selection: $cue.kind) {
                ForEach(FilmSoundKind.allCases, id: \.self) { role in
                    Text(role.rawValue.capitalized).tag(role)
                }
            }
            Picker("Take", selection: $cue.selection) {
                Text("Unassigned").tag(MediaID?.none)
                ForEach(sounds) { sound in Text(sound.name).tag(Optional(sound.id)) }
            }
            Stepper("Offset \(cue.shiftMS) ms", value: $cue.shiftMS, in: -500...500, step: 1)
            if let asset { Button("Listen to Take", systemImage: "play") { play(asset) } }
        } label: {
            VStack(alignment: .leading) {
                Text("\(cue.mark.seconds, specifier: "%.3f") s · \(cue.kind.rawValue.capitalized)").monospacedDigit()
                Text(cue.enabled ? (asset?.name ?? "Choose a sound") : "Skipped")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
