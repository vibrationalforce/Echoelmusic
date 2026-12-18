import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI

/// Everything above Add is a proposal. A separate sampler protects the track from which
/// the page was opened. Existing sliced samplers can receive the notes alone, explicitly.
@MainActor
struct WorldRhythmView: View {
    let source: TrackID
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase

    private struct Choices: Equatable {
        var rhythm = WorldRhythm.defaultRhythm
        var part = WorldRhythm.Part.groove
        var strength = 0.55
        var tone = 0.0
        var seed = 0
        var spatial = false
        var breath = false
        var bend = true
        var playhead = true

        var breakBeat: Bool { rhythm == .breakBeat }

        func clip() -> Clip {
            rhythm.clip(part: part, seed: UInt64(clamping: seed), strength: strength)
        }
    }

    @State private var choices = Choices()
    @State private var selection: TrackID?
    @State private var feedback = ""
    @State private var work: Task<Void, Never>?
    @State private var request = UUID()
    @State private var take: UInt64?
    @State private var search = ""

    static func stroke(at index: Int) -> String? {
        let names = ["High", "Mid", "Slap", "Tek", "Dum", "Shaker", "Bell", "Frame"]
        return names.indices.contains(index) ? names[index] : nil
    }

    private var target: Track? { store.project.track(selection ?? source) }
    private var unavailable: Bool {
        documents.packageIsBusy || engine.streamReserved || streaming?.isOn == true ||
            recording.isRecording || recording.isCommitting || phase != .active || engine.isPlaying
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                library
                shape
                newTrack
                if work != nil {
                    ProgressView("Preparing percussion…")
                    Button("Cancel") { stop() }.buttonStyle(ToolButtonStyle())
                }
                if !feedback.isEmpty {
                    Text(feedback).font(Theme.Font.body)
                        .accessibilityIdentifier("studio.rhythm.feedback")
                }
                if let track = target, WorldKit.canAppend(to: track) { existing(track) }
            }
            .padding(Theme.Space.l)
        }
        .background(Theme.Color.background)
        .navigationTitle("World Rhythms")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: take) {
            guard let number = take else { return }
            while engine.preview.isPlaying(number) {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            if !Task.isCancelled, take == number { take = nil }
        }
        .onChange(of: target?.id) { _, value in
            if value == nil { selection = nil }
        }
        .onChange(of: choices) { _, _ in stop(); feedback = "" }
        .onChange(of: unavailable) { _, value in if value { stop() } }
        .onChange(of: store.documentGeneration) { _, _ in
            stop()
            selection = nil
            feedback = ""
        }
        .onDisappear { stop() }
    }

    private var library: some View {
        let item = choices.rhythm
        let group = item.groups.map { String($0) }.joined(separator: " + ")
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = WorldRhythm.library.filter { entry in
            query.isEmpty || "\(entry.name) \(entry.region) \(entry.meter)".localizedCaseInsensitiveContains(query)
                || (entry == .breakBeat && "breakbeat".localizedCaseInsensitiveContains(query))
        }
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(item.name).font(Theme.Font.title)
            Text("\(item.region) · \(item.meter) · \(group)").font(Theme.Font.value)
                .foregroundStyle(Theme.Color.accent)
            TextField("Find by rhythm, region or meter", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: Theme.Size.touch)
                .autocorrectionDisabled()
            Menu {
                ForEach(matches) { entry in
                    Button("\(entry.name) · \(entry.region) · \(entry.meter)") {
                        choices.rhythm = entry
                        search = ""
                    }
                }
            } label: {
                Label(matches.isEmpty ? "No matches" : "Choose rhythm (\(matches.count))", systemImage: "list.bullet")
                    .frame(minHeight: Theme.Size.touch)
            }
            .disabled(matches.isEmpty)
            .accessibilityIdentifier("studio.rhythm.library")
            Button("Break Beat · 8 bars", systemImage: "waveform") {
                choices.rhythm = .breakBeat
                choices.part = .phrase
                search = ""
            }
            .buttonStyle(ToolButtonStyle())
            .frame(minHeight: Theme.Size.touch)
            .accessibilityIdentifier("studio.rhythm.breakBeat")
            .accessibilityHint("Select eight four-four cycles at the song tempo. Preview or add them below.")
            if choices.breakBeat {
                Text("Two-step with ghost notes. A new kit layers snare on Slap, kick on Dum and hi-hat on Shaker. Feel adds swing. Eight 4/4 bars last 12.8 seconds at 150 BPM.")
                    .font(Theme.Font.caption)
            }
            Text("Original studies inspired by regional rhythms. Cycles keep their length across the song’s bar lines.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
        }
    }

    private var shape: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Picker("Pattern", selection: $choices.part) {
                ForEach(WorldRhythm.Part.allCases, id: \.self) { part in
                    Text(part.rawValue).tag(part)
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: Theme.Size.touch)
            if choices.part == .phrase {
                Text("Intro · Groove · Variation · Fill · Break · Groove · Variation · Ending")
                    .font(Theme.Font.caption)
            }
            Stepper("Variation seed \(choices.seed)", value: $choices.seed, in: 0...9_999)
                .frame(minHeight: Theme.Size.touch)
            Text("Feel · \(Int((choices.strength * 100).rounded()))%")
            Slider(value: $choices.strength, in: 0...1)
                .accessibilityLabel("Timing and dynamic variation")
                .frame(minHeight: Theme.Size.touch)
            Button("Try another variation") {
                if choices.part != .phrase { choices.part = .variation }
                choices.seed = (choices.seed + 1) % 10_000
                if choices.strength == 0 { choices.strength = 0.55 }
            }
            .buttonStyle(ToolButtonStyle())
            Toggle("Pitch fall on each strike", isOn: $choices.bend)
                .accessibilityHint("Adds a small editable pitch curve to pitched strokes.")
        }
    }

    private var newTrack: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("New percussion sampler").font(Theme.Font.label)
            Text("Tone · \(Int((choices.tone * 100).rounded()))")
            Slider(value: $choices.tone, in: -1...1) {
                Text("Tone")
            } minimumValueLabel: { Text("Warm") } maximumValueLabel: { Text("Bright") }
            .frame(minHeight: Theme.Size.touch)
            Toggle("Move the kit in 3D", isOn: $choices.spatial)
            Toggle("Map breath to level", isOn: $choices.breath)
            if choices.breath {
                Text("Choose Body Source to play the mapping. Adding it starts no sensor and stores no readings.")
                    .font(Theme.Font.caption)
            }
            Toggle("Start at the playhead’s bar", isOn: $choices.playhead)
            Text("Preview hears the new kit at the starting tempo for up to \(choices.breakBeat ? "12.8" : "12") seconds. 3D uses the headphone mix. Add keeps the full clip and leaves the song tempo and meter intact.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            Button("Preview new kit", systemImage: "speaker.wave.2") { prepare(add: false) }
                .buttonStyle(ToolButtonStyle())
                .disabled(unavailable || work != nil)
                .accessibilityIdentifier("studio.rhythm.listen")
            if take != nil {
                Button("Stop preview") { stop() }.buttonStyle(ToolButtonStyle())
            }
            Button("Add sampler and clip", systemImage: "plus") { prepare(add: true) }
                .buttonStyle(ToolButtonStyle(isActive: true))
                .disabled(unavailable || work != nil || !store.project.canAddTrack(.instrument))
                .accessibilityIdentifier("studio.rhythm.add")
            if unavailable {
                Text("Stop playback, recording or streaming and wait for media to finish before adding a rhythm.")
                    .font(Theme.Font.caption)
            } else if !store.project.canAddTrack(.instrument) {
                Text("The song has no free instrument track.").font(Theme.Font.caption)
            }
        }
    }

    private func existing(_ track: Track) -> some View {
        let world = WorldKit.isExpressive(track: track, in: store.project)
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            Divider()
            Text(track.name).font(Theme.Font.title)
            if world {
                VideoPadControls(track: track, rhythm: true).id(track.id)
            }
            Button("Append pattern to " + track.name) { append(to: track) }
                .buttonStyle(ToolButtonStyle())
                .disabled(unavailable || work != nil)
                .accessibilityIdentifier("studio.rhythm.append")
            Text("Adds notes on pads 1–8 immediately after the last clip. This keeps the existing sample, tone, space and mappings.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            if let clip = track.clips.last {
                ClipMIDIShareButton(clip: clip, project: store.project)
                NavigationLink {
                    MusicClipsView()
                } label: {
                    Label("Echoel Layer · Reel", systemImage: "film")
                        .frame(minHeight: Theme.Size.touch)
                }
                .disabled(unavailable || work != nil || take != nil)
                .accessibilityIdentifier("studio.rhythm.layerReel")
                .accessibilityHint("Open Film Director to export a local reel from the arrangement.")
            }
            if selection != nil, let original = store.project.track(source), WorldKit.canAppend(to: original) {
                Button("Return to " + original.name) { selection = nil }
                    .buttonStyle(ToolButtonStyle())
            }
        }
    }

    private func append(to track: Track) {
        stop()
        let song = store.project
        guard !unavailable, song.track(track.id) == track,
              let media = track.instrument.sample, documents.samples[media] != nil else {
            feedback = "Wait for the sampler to load or check its source file."
            return
        }
        let start = track.placements.compactMap { Arranging.end(of: $0, in: track) }.max() ?? 0
        let expressive = WorldKit.isExpressive(track: track, in: song) || VideoPadPlan.source(for: track, in: song) != nil
        do {
            let batch = try WorldKit.append(clip: choices.clip(), at: start, to: track,
                                            expression: expressive && choices.bend)
            try store.perform(batch, title: "Append Rhythm")
            feedback = "Added \(choices.part.rawValue) to \(track.name). Undo removes just this clip."
        } catch { feedback = error.localizedDescription }
    }

    private func stop() {
        request = UUID()
        work?.cancel()
        work = nil
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
    }

    private func prepare(add: Bool) {
        guard !unavailable, work == nil else { return }
        stop()
        feedback = ""
        let original = store.project
        let start = choices.playhead ? original.meterMap.barStart(at: max(0, engine.playheadTick(in: original))) : 0
        let generation = store.documentGeneration
        let token = request
        let settings = choices
        let clip = settings.clip()
        work = Task { @MainActor in
            defer { if token == request { work = nil } }
            do {
                if add {
                    let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    let kit = try await WorldRhythmRender.worker.prepare(tone: settings.tone, in: staging,
                                                                        breakBeat: settings.breakBeat)
                    try Task.checkCancellation()
                    guard token == request, !unavailable, choices == settings else { return }
                    let track = TrackID()
                    let changes = try kit.commands(clip: clip, at: start, track: track, body: settings.breath,
                                                   spatial: settings.spatial, expression: settings.bend)
                    try documents.addWorldKit(kit, commands: changes, from: staging, in: original, generation: generation)
                    selection = track
                    feedback = "Added \(clip.name) at bar \(original.meterMap.bar(at: start) + 1). One Undo removes the kit and clip."
                    Theme.Accessibility.announce(Announcement(feedback, priority: .normal))
                } else {
                    let bpm = original.tempoMap.bpm(at: start)
                    let audio = try await WorldRhythmRender.worker.listen(clip: clip, bpm: bpm, tone: settings.tone,
                                                                          spatial: settings.spatial, expression: settings.bend,
                                                                          breakBeat: settings.breakBeat)
                    try Task.checkCancellation()
                    guard token == request, !unavailable, generation == store.documentGeneration,
                          choices == settings, original == store.project else { return }
                    guard engine.canPlay() else { feedback = "Check your audio output and try again."; return }
                    engine.stopAudition()
                    let number = engine.preview.play(audio)
                    guard number > 0 else { feedback = "Preview is unavailable while streaming."; return }
                    take = number
                }
            } catch is CancellationError {
                return
            } catch {
                if token == request { feedback = error.localizedDescription }
            }
        }
    }
}
