import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelKernels
import Foundation
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// One page in EchoelAI. Text is always usable, independently of mic, speech and model availability.
@MainActor
struct VoiceStudioView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(DocumentController.self) private var documents
    @Environment(JamSession.self) private var jam: JamSession?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var session = VoiceSession()
    @State private var requireAddress = false
    @State private var filterVoice = false
    @State private var foreground = false
    @State private var language = Locale.current.language.languageCode?.identifier == "de" ? "de-DE" : "en-US"
    @State private var track: TrackID?
    @State private var bar = 1
    @State private var monitor = false
    @State private var grid = false
    @State private var bass = false
    @State private var showField = false
    @State private var preview: VoiceReview?
    @State private var proposal: VoiceCue.Proposal?
    @State private var reel: ReelRequest?
    @State private var destructive = false
    @State private var planning: Task<Void, Never>?
    @State private var listening: Task<Void, Never>?
    @State private var playback: UInt64?
    @State private var generation = UUID()
    @FocusState private var typing: Bool

    private var blocked: Bool {
        engine.liveInputReserved || engine.streamReserved || recording.isRecording ||
            recording.isCommitting || streaming.isOn || documents.isExporting
    }
    private var busy: Bool { session.busy || planning != nil }
    /// Speech is recognized on this device, so it waits while anything sounds. A track's open input
    /// may play the spoken words themselves through its monitor: only the song and what the browser
    /// plays count then. A hummed line is only measured.
    private var playing: Bool {
        // Asked first and always, so that the page hears of the end of a sound.
        let sounding = engine.isSounding
        return engine.isPlaying || engine.preview.isPlaying || (sounding && !engine.isTrackInputOpen)
    }
    private var hasInput: Bool {
        !session.tones.isEmpty || !session.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var selection: Track? { track.flatMap { store.project.track($0) } }
    private var canHear: Bool { !blocked && !engine.isPlaying && phase == .active && !session.busy }

    var body: some View {
        Form {
            input
            voiceOptions
            if !session.tones.isEmpty { melody }
            if !session.busy { planningControls }
            if let message = session.message { Text(message).font(.callout) }
            if let preview { review(preview) }
            live
            settings
        }
        .navigationTitle("Voice & Melody")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $reel) { ReelStudioView(initial: $0) }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            foreground = phase == .active
            let first = store.project.tracks.first { $0.kind == .instrument && $0.instrument.device == .synth }
            track = engine.liveTrack.flatMap { store.project.track($0) }.flatMap { $0.kind == .instrument ? $0.id : nil } ?? first?.id
            let tick = max(0, engine.playheadTick(in: store.project))
            bar = min(9_999, Int(store.project.meterMap.bar(at: tick)) + 1)
        }
        .onChange(of: store.project.tracks.map(\.id)) {
            if let track, store.project.track(track) == nil {
                self.track = nil
                monitor = false
                invalidate()
            }
        }
        .onChange(of: blocked) { if blocked { interrupt() } }
        .onChange(of: engine.isPlaying) { if engine.isPlaying { stopListening() } }
        .task(id: playback) {
            // The player does not say that a file is over.
            guard let number = playback else { return }
            while engine.preview.isPlaying(number) {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            if !Task.isCancelled, playback == number { playback = nil }
        }
        .onChange(of: store.documentGeneration) {
            interrupt()
            session.forgetVoice()
            clearDraft()
        }
        .onChange(of: phase) {
            foreground = phase == .active
            // Permission dialogs transiently make the app inactive while opening.
            if phase == .background || (phase != .active && session.phase != .opening) { interrupt() }
            if phase == .background {
                session.forgetVoice()
                session.request = ""
            }
        }
        .onDisappear {
            foreground = false
            interrupt()
            session.forgetVoice()
            if reel == nil { clearDraft() }
        }
    }

    private var input: some View {
        Section {
            if session.busy {
                captureStatus
            } else {
                Picker("Speech", selection: $language) {
                    Text("Deutsch").tag("de-DE")
                    Text("English").tag("en-US")
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    Button { start(speaking: true) } label: {
                        Label("Speak", systemImage: "mic.fill").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(playing || (filterVoice && !session.filterReady))
                    .accessibilityHint(requireAddress ? "Say Hey Echoel, then your request. Tap Finish to review."
                                       : "Listens for a new request and prepares a preview. Tap Finish to stop.")
                    Button { start(speaking: false) } label: {
                        Label("Hum", systemImage: "waveform").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Reads input one. Hum a single melody, then tap Finish.")
                    .disabled(!session.tones.isEmpty)
                }
                .disabled(blocked || busy || phase != .active)
                TextField("Describe a change, arrangement or Reel", text: Binding(
                    get: { session.request },
                    set: { invalidate(); session.request = $0 }
                ), axis: .vertical)
                .lineLimit(2...7)
                .privacySensitive()
                .focused($typing)
                .disabled(busy)
                Menu("Try a cue", systemImage: "music.note.list") {
                    Button("Render load") { example(language == "de-DE" ? "Renderlast" : "Render load") }
                    Button("Mute track 1") { example(language == "de-DE" ? "Spur 1 stumm" : "Mute track 1") }
                    Button("Solo track 1") { example(language == "de-DE" ? "Spur 1 Solo an" : "Track 1 solo on") }
                    Button("Disco · Dm7, Fmaj7, G") {
                        example("Disco chords Dm7 Dm7 Fmaj7 G, bass, drums, 122 BPM")
                    }
                    Button("Deep Techno · Heart & Field") {
                        example("4 Takte Deep Techno Groove, 150 BPM, Puls auf Filter, 35 Grad links, Atem für Visuals")
                    }
                    Button("Hum as bass · Arpeggio") {
                        example("Gesummte Melodie als Bass, Arpeggio, Drums, 30 Grad rechts, Visuals")
                    }
                    Button("Position & Field") { example("45 degrees left, elevation 15, distance 0.6, visuals") }
                    Button("Beat Reels · Lyrics") {
                        example(language == "de-DE"
                            ? "Zwei Reels mit Video und Lyrics, Schnitt auf jedem Beat, Hook „Nachts in der Stadt“"
                            : "Two Reels with video and lyrics, cut on every beat, hook “City at night”")
                    }
                }
                .disabled(busy)
            }
        } header: {
            Text("Input 1 · On this device")
        } footer: {
            if engine.liveInputReserved {
                Text("Close the USB check or wait for Live Set to finish closing all tracks.")
            } else if blocked {
                Text("Finish your recording, export or stream first.")
            } else if playing {
                Text("Speak waits until nothing sounds. You can hum or type meanwhile.")
            } else {
                Text("Speak replaces the request. Hum reads one note at a time. Voice audio stays unsaved. Switching apps clears the request text. Opening the mic or USB input can briefly interrupt playback.")
            }
        }
    }

    private var voiceOptions: some View {
        Section {
            Toggle("Require “Hey Echoel” after Speak", isOn: option($requireAddress))
                .disabled(busy || filterVoice)
            if requireAddress {
                Toggle("Compare my voice locally", isOn: Binding(
                    get: { filterVoice }, set: { enabled in
                        invalidate()
                        filterVoice = enabled
                        if !enabled { session.forgetVoice() }
                    }
                )).disabled(busy || session.sampleCount > 0)
                if filterVoice {
                    Text("Say “Hey Echoel” once per sample. Only acoustic features are kept in memory until you leave this page, change songs or switch apps. A similar voice or recording may pass.")
                        .font(.callout)
                    if !session.filterReady {
                        Button("Learn sample \(session.sampleCount + 1) of 3") { start(speaking: true, learning: true) }
                            .frame(minHeight: 44)
                            .disabled(blocked || playing || busy || phase != .active)
                            .accessibilityIdentifier("studio.voice.learn")
                    } else {
                        Label("Voice filter ready", systemImage: "waveform")
                    }
                    if session.sampleCount > 0 {
                        Button("Forget my voice", role: .destructive) {
                            invalidate()
                            session.forgetVoice()
                            tell("Voice samples cleared. Learn again or turn off the filter to speak.")
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("studio.voice.forget")
                    }
                }
            }
        } header: {
            Text("Spoken requests")
        } footer: {
            Text("Only listens after a tap, for one phrase. Say “Stop” or “Abbrechen” while listening to cancel. You can always type.")
        }
    }

    @ViewBuilder private var captureStatus: some View {
        if session.phase == .opening {
            ProgressView("Opening input…")
        } else if session.phase == .finishing {
            ProgressView("Finishing…")
        } else {
            if session.phase == .speaking {
                if requireAddress {
                    Text(filterVoice && !session.filterReady ? "Say “Hey Echoel” once, then tap Finish."
                         : "Say “Hey Echoel”, then your request.")
                } else {
                    Text(session.partial.isEmpty ? "Listening…" : session.partial).privacySensitive()
                }
                VoiceFieldScope(microphone: session)
                    .frame(height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
                Text("Inner ring · voice. Centre · pulse. Outer ring · estimated breath. Body signals appear only when available.")
                    .font(.caption)
            } else {
                LabeledContent("Live MIDI", value: session.pitch.map(Self.noteName) ?? "—")
                    .monospacedDigit()
                if monitor && !session.monitoring {
                    Text("Monitoring needs a note, a synth and wired headphones or a suitable audio interface.")
                        .font(.caption)
                }
            }
            Button { session.finish() } label: {
                Label("Finish · \(session.seconds) s", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Finish listening")
        }
        Button("Cancel") { interrupt() }
            .frame(minHeight: 44)
            .accessibilityIdentifier("studio.voice.cancel")
    }

    private var melody: some View {
        Section {
            Text(session.tones.prefix(16).map { Self.noteName($0.pitch) }.joined(separator: "  ")
                 + (session.tones.count > 16 ? " …" : ""))
                .font(.body.monospacedDigit())
            Toggle("Use as bass", isOn: option($bass))
            Toggle("Snap melody to sixteenths", isOn: option($grid))
            Button("Discard melody", role: .destructive) {
                invalidate()
                session.clearMelody()
                bass = false
            }
        } header: { Text("Melody · \(session.tones.count) notes") }
            .disabled(busy)
    }

    private var planningControls: some View {
        let settings = ReelRequest.parse(session.request)
        return Section {
            if planning != nil {
                ProgressView("Preparing on this device…")
                Button("Cancel") { invalidate() }
            } else if let settings {
                if session.tones.isEmpty {
                    Button("Review Beat Reels") {
                        typing = false
                        reel = settings
                    }
                    .frame(minHeight: 44)
                    .disabled(blocked || phase != .active)
                    .accessibilityIdentifier("studio.voice.reviewReels")
                    .accessibilityHint("Edit the suggested settings before rendering. Nothing is posted.")
                } else {
                    Text("Clear the Reel request to preview your hummed melody first, or discard the melody to continue.")
                }
            } else {
                if OnDeviceModel.status.isAvailable {
                    Button("Ask EchoelAI") { prepare(withModel: true) }
                        .frame(minHeight: 44)
                        .disabled(!hasInput || blocked)
                }
                Button("Preview local request") { prepare(withModel: false) }
                    .frame(minHeight: 44)
                    .disabled(!hasInput || blocked)
            }
        } footer: {
            if settings != nil {
                Text("This uses the current arrangement. Review the timing and text before rendering on this device.")
            } else {
                Text(language == "de-DE"
                     ? "Lokal per Sprache oder Text, z. B. „Renderlast“, „Spur 1 stumm“, „Spur 1 stumm aus“, „Spur 2 Solo an“ oder „Spur 2 Solo aus“. Erst Apply ändert den Song."
                     : "Try “Render load”, “Mute track 1”, “Unmute track 1” or “Track 2 solo on” and “Track 2 solo off”. Only Apply edits the song.")
                if OnDeviceModel.status.isAvailable {
                    Text("Tap Ask EchoelAI to use the on-device language model for free-form musical requests.")
                }
            }
        }
    }

    private func review(_ edit: VoiceReview) -> some View {
        Section("Preview") {
            Text(edit.detail)
            if let song = proposal?.audition {
                if listening != nil {
                    ProgressView("Rendering preview…")
                    Button("Cancel preview audio") { stopListening() }
                } else {
                    Button("Hear new parts") { listen(song) }.disabled(!canHear)
                    if playback != nil { Button("Stop preview audio") { stopListening() } }
                    Text("Up to 12 seconds of new parts in isolation. Pause playback to listen. Live modulation and positioning follow Apply.")
                        .font(.caption)
                }
            }
            if edit.changesSong {
                ApplySongPreview(confirm: destructive) { apply(edit) }
                    .disabled(blocked || busy)
            } else if proposal?.scene.visuals == true {
                Button("Show Field") { apply(edit) }.disabled(blocked || busy)
            }
            Button("Discard preview") { invalidate() }.frame(minHeight: 44)
        }
    }

    private var live: some View {
        let waits = PlayStopKey.waits(engine: engine, jam: jam)
        return Section("In the studio") {
            Button(engine.isPlaying ? "Pause song" : waits ? "Stop" : "Play song",
                   systemImage: engine.isPlaying ? "pause.fill" : waits ? "stop.fill" : "play.fill") {
                stopListening()
                if engine.isPlaying || PlayStopKey.waits(engine: engine, jam: jam) {
                    JamRegistry.shared.stoppedByHand(engine)
                    if engine.isPlaying { engine.pause() }
                } else if jam?.playOnTheNextBar() != true {
                    engine.play()
                }
            }
            .accessibilityValue(waits ? "Starts on the next bar" : "")
            .disabled(blocked || busy || engine.followsExternalClock || engine.timecodeRuns)
            Button("Undo" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                invalidate()
                store.undo()
            }
            .disabled(!store.canUndo || blocked || busy)
            Toggle("Show live Field", isOn: $showField)
            if showField { VoiceSceneField() }
            VoiceSceneBody()
            VoiceSceneMonitor()
        }
        .disabled(blocked)
    }

    private var settings: some View {
        Section {
            Picker("Scene target", selection: option($track)) {
                Text("Choose track").tag(TrackID?.none)
                ForEach(store.project.tracks.filter { $0.kind == .instrument || $0.kind == .audio }) { channel in
                    Text(channel.name).tag(Optional(channel.id))
                }
            }
            Stepper("Start at bar \(bar)", value: option($bar), in: 1...9_999)
            Toggle("Hear synth while humming", isOn: $monitor)
                .disabled(selection?.kind != .instrument || selection?.instrument.device != .synth)
        } header: { Text("Placement & monitoring") }
        footer: {
            Text("New parts start at this bar. Position and filter follow the hummed line first, then the new part, then the selected track. For live monitoring choose a built-in synth and use headphones.")
        }
        .disabled(busy)
    }

    private func option<Value>(_ state: Binding<Value>) -> Binding<Value> {
        Binding(get: { state.wrappedValue }, set: { invalidate(); state.wrappedValue = $0 })
    }

    nonisolated private static func noteName(_ pitch: Int) -> String {
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        return "\(names[pitch % 12])\(pitch / 12 - 1) · \(pitch)"
    }

    private func example(_ cue: String) {
        invalidate()
        session.request = cue
        typing = false
    }

    private func start(speaking: Bool, learning: Bool = false) {
        guard foreground, !busy, !blocked, !learning || (filterVoice && !session.filterReady) else { return }
        let mode: VoiceActivation.Mode
        if learning { mode = .learn }
        else if filterVoice { mode = .filtered }
        else { mode = requireAddress ? .wake : .direct }
        typing = false
        invalidate()
        let synth = selection?.kind == .instrument && selection?.instrument.device == .synth
        session.begin(engine: engine, store: store, locale: speaking ? Locale(identifier: language) : nil,
                      monitor: !speaking && monitor && synth ? track : nil,
                      mode: mode, onRequest: reviewSpokenRequest) {
            foreground && !blocked && !(speaking && playing)
        }
    }

    private func reviewSpokenRequest() {
        guard foreground, !blocked, !busy else { return }
        // Film cues only offer the review button. Dictation never invokes a language model.
        if ReelRequest.parse(session.request) != nil {
            tell("Review the Reel settings before rendering.")
        } else {
            prepare(withModel: false)
        }
    }

    private func prepare(withModel: Bool) {
        guard !blocked, !busy, hasInput, phase == .active else { return }
        typing = false
        invalidate()
        let request = session.request.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let local = try VoiceReview.quick(session.request, in: store, hasHum: !session.tones.isEmpty) {
                switch local {
                case .renderLoad:
                    let reading = RenderLoadLine.words(for: engine.isPlaying ? engine.loadShown : nil,
                                                       playing: engine.isPlaying)
                    session.message = "Render load · Snapshot\n" + reading.text
                    announce(reading.spoken)
                case .review(let checked):
                    preview = checked
                    announce(checked.detail)
                }
                return
            }
            if withModel, !request.isEmpty {
                #if canImport(FoundationModels)
                if #available(iOS 26.0, *), OnDeviceModel.status.isAvailable {
                    try plan(request)
                    return
                }
                #endif
            }
            let cue = try VoiceCue.parse(request, hasHum: !session.tones.isEmpty)
            try propose(cue)
        } catch { tell(Self.describe(error)) }
    }

    private func propose(_ value: VoiceCue) throws {
        var cue = value
        if bass && !session.tones.isEmpty { cue.hummedBass = true }
        let result = try cue.preview(in: store, selected: track, bar: bar, tones: session.tones, snap: grid)
        proposal = result
        preview = VoiceReview(result.edit)
        announce(result.edit.detail)
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, *)
    private func plan(_ request: String) throws {
        let prompt = try EchoelAIRequest(request: request, store: store)
        let token = generation
        let original = store.project
        let document = store.documentGeneration
        let hasMelody = !session.tones.isEmpty
        let hint = hasMelody
            ? "\nA local monophonic melody is attached. Use Voice Arrangement to include it. Its audio and notes are unavailable to you."
            : "\nNo melody is attached."
        planning = Task { @MainActor in
            defer { if generation == token { planning = nil } }
            do {
                let check = OnDeviceModel.check(engine: engine, recording: recording, streaming: streaming, documents: documents)
                let response = try await prompt.localResponse(in: store, check: check) { query in
                    let model = LanguageModelSession(tools: [], instructions: VoiceCue.instructions + hint)
                    return try await model.respond(to: query).content
                }
                guard !Task.isCancelled, generation == token else { return }
                guard document == store.documentGeneration, original == store.project, !blocked else {
                    tell("The song changed. Create a fresh preview.")
                    return
                }
                if let cue = try VoiceCue.decode(response, hasHum: hasMelody) {
                    try propose(cue)
                } else {
                    guard !hasMelody else {
                        tell("The proposed edit omitted your melody. Try Preview local request.")
                        return
                    }
                    let ordinary = try prompt.prepare(response: response, in: store)
                    preview = VoiceReview(ordinary.preview)
                    destructive = ordinary.requiresDestructiveConfirmation
                    announce(ordinary.preview.detail)
                }
            } catch let reason as OnDeviceModelStatus {
                guard !Task.isCancelled, generation == token, document == store.documentGeneration,
                      original == store.project, !blocked else { return }
                // Keep the user's words and melody. Only the existing local cue parser may propose an edit.
                do {
                    try propose(VoiceCue.parse(request, hasHum: hasMelody))
                    tell(reason.sentence + " Review the musical cue preview.")
                } catch {
                    tell(reason.sentence + " Try a short musical cue.")
                }
            } catch EchoelAIWire.Failure.staleProject {
                guard !Task.isCancelled, generation == token else { return }
                tell("The song changed. Create a fresh preview.")
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                tell("No valid local proposal. Edit the text or try Preview local request.")
            }
        }
    }
    #endif

    private func apply(_ edit: VoiceReview) {
        guard preview === edit, phase == .active, !blocked, !busy else { return }
        stopListening()
        do {
            try edit.apply(to: store)
            if let result = proposal {
                if result.scene.visuals { showField = true }
                if let destination = result.target, store.project.track(destination) != nil { track = destination }
            }
            clearDraft()
            tell(edit.changesSong ? "Applied as one undo step." : "Showing the local Field.")
        } catch {
            invalidate()
            tell((error as? AgentError)?.description ?? "The song changed or this edit is unavailable. Create a fresh preview.")
        }
    }

    private func listen(_ song: Project) {
        guard canHear, engine.canPlay() else { return }
        stopListening()
        let token = generation
        listening = Task { @MainActor in
            let buffer = await SketchAudition.worker.renderVoice(song)
            guard !Task.isCancelled, generation == token else { return }
            listening = nil
            guard canHear else { return }
            guard let buffer else { tell("Unable to render this preview."); return }
            let id = engine.preview.play(buffer)
            guard id != 0 else { tell("Preview unavailable while the output is reserved."); return }
            playback = id
        }
    }

    private func stopListening() {
        listening?.cancel()
        listening = nil
        if let playback, engine.preview.isPlaying(playback) { engine.preview.stop() }
        playback = nil
    }

    private func invalidate() {
        stopListening()
        generation = UUID()
        planning?.cancel()
        planning = nil
        preview?.cancel()
        preview = nil
        proposal = nil
        destructive = false
        session.message = nil
    }

    private func clearDraft() {
        invalidate()
        session.clearMelody()
        session.request = ""
        bass = false
    }

    private func interrupt() {
        let interrupted = busy
        invalidate()
        session.cancel(interrupted ? "Listening or planning stopped. No changes were made." : nil)
    }

    private static func describe(_ error: any Error) -> String {
        if let agent = error as? AgentError { return agent.description }
        if let scene = error as? VoiceScene.Failure { return scene.localizedDescription }
        return "Check the cue, its length and the selected track."
    }

    private func announce(_ line: String) {
        if voiceOver { Theme.Accessibility.announce(Announcement(line, priority: .normal)) }
    }

    private func tell(_ line: String) {
        session.message = line
        announce(line)
    }
}
