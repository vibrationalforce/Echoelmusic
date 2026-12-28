import EchoelCore
import EchoelDSP
import EchoelKernels
import SwiftUI

/// Mix Analysis, pushed from the master's effects: measures the song offline (loudness, true
/// peak, tilt against the target's reference, stereo image, stems that share an octave), then
/// proposes a master chain with every number and the measurement it comes from. Nothing changes
/// until Apply, which replaces the master's effects as one undo step. Measurement and arithmetic
/// only — no model runs here, and the page says "Analysis", never "AI".
struct MixAnalysisView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var enabled
    @AppStorage("master.assistant.target") private var target = MasterTarget.streaming
    @AppStorage("master.assistant.tone") private var tone = MasterTone.balanced

    @State private var report: DocumentController.MixReport?
    @State private var work: Task<Void, Never>?
    @State private var compareCuts = false
    @State private var check = DocumentController.PhaseCheck()
    @State private var measuredCheck: DocumentController.PhaseCheck?
    // A render can load fresh Audio Units. Never start it or replace the
    // master chain while a live route has the session, even in another window.
    private var idle: Bool {
        enabled && scenePhase == .active && !recording.isRecording && !recording.isCommitting &&
            !engine.isPlaying && !engine.streamReserved && streaming?.isOn != true &&
            !engine.liveInputReserved && !engine.voiceInputReserved
    }
    private var canStart: Bool { idle && !documents.packageIsBusy && !isMeasuring }
    private var sources: [Track] {
        store.project.tracks.filter { $0.kind == .instrument || $0.kind == .audio }
    }
    private var isMeasuring: Bool { work != nil }
    private var request: DocumentController.PhaseCheck? { compareCuts ? check : nil }
    private var badPair: Bool {
        compareCuts && (check.kick != nil || check.sub != nil) && !check.paired
    }
    @State private var failed = false
    @State private var applied = false

    /// ST-168 · Mix analysis
    /// The entry control is shared by the first measurement and subsequent
    /// comparisons. Freeze the requested settings for the lifetime of the task.
    /// Keep the final guard in the action in case a route changed since layout.
    private var startButton: some View {
        Button(report == nil ? "Analyse Mix" : "Analyse Again") {
            guard canStart, !badPair else { return }
            let settings = request
            applied = false
            failed = false
            report = nil
            work = Task { @MainActor in
                defer { work = nil }
                guard idle, !Task.isCancelled else { return }
                let result = await documents.analyzeMix(plugins: engine.plugins, check: settings)
                guard !Task.isCancelled else { return }
                failed = result == nil
                measuredCheck = settings
                report = result
            }
        }
        .buttonStyle(EchoelRowButtonStyle())
        .accessibilityIdentifier("studio.mastering.start")
        .disabled(!canStart || badPair)
    }

    var body: some View {
        List {
            measureSection
            if applied { NoteText("Applied. Measure the export to check the final loudness and true peak.") }
            if let report, report.project == store.project, report.mediaRevision == documents.mediaRevision,
               report.song == documents.songsOpened, engine.plugins.saveProblems.isEmpty {
                if let measuredCheck, measuredCheck == request {
                    if let phase = report.phase {
                        CutListeningSection(phase: phase, paired: measuredCheck.paired, bass: report.bass)
                            .disabled(!canStart)
                    } else {
                        NoteText("No reliable comparison. Check plug-ins, sample rate, signal length and loudness.", tone: .warning)
                    }
                } else if compareCuts {
                    NoteText("Run Analyse Again for the new settings.")
                }
                measuredSection(report.mix)
                if !report.hints.isEmpty || report.stemNames.count > 1 { maskingSection(report) }
                choiceSection
                if report.missing.isEmpty, let suggestion = suggestion(for: report) {
                    ForEach(Array(suggestion.stages.enumerated()), id: \.offset) { _, stage in
                        stageSection(stage)
                    }
                    applySection(suggestion, report: report)
                }
            } else if report != nil {
                NoteText("The mix changed. Check the media and plug-ins, then measure again.", tone: .warning)
            }
        }
        .echoelList()
        .navigationTitle("Mix Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { work?.cancel() }
        .onChange(of: idle) { _, available in
            if !available { work?.cancel() }
        }
        .onChange(of: sources.map(\.id)) { _, ids in
            if let kick = check.kick, !ids.contains(kick) { check.kick = nil }
            if let sub = check.sub, !ids.contains(sub) { check.sub = nil }
        }
        .onChange(of: store.documentGeneration) { _, _ in
            work?.cancel()
            report = nil
            check = DocumentController.PhaseCheck()
            applied = false
        }
    }

    private func suggestion(for report: DocumentController.MixReport) -> MasterSuggestion? {
        MasterAssistant.suggest(from: report.mix, target: target, tone: tone,
                                masterVolume: store.project.master.volumeDB)
    }

    private var measureSection: some View {
        EchoelSection(footer: "Renders the song offline, without the master's effects, and measures it: "
                      + "the same song always measures the same. Nothing is changed until you apply.") {
            Toggle("Compare low cuts", isOn: $compareCuts)
                .accessibilityIdentifier("studio.mastering.compare")
                .disabled(isMeasuring)
            if compareCuts {
                Group {
                    Stepper("Cut at \(check.hz) Hz", value: $check.hz, in: 10...80)
                        .accessibilityIdentifier("studio.mastering.cutoff")
                    Picker("Slope", selection: $check.slope) {
                        ForEach(1...2, id: \.self) { i in Text(Deepmaster.Settings.slopeNames[i]).tag(i) }
                    }
                    .pickerStyle(.menu)
                    sourcePicker("Kick", selected: $check.kick)
                    sourcePicker("Sub", selected: $check.sub)
                    if badPair {
                        NoteText("Choose two different tracks or leave both unassigned.", tone: .warning)
                    } else {
                        NoteText("Optional track pair. The comparison uses up to three seconds of the most energetic passage before master effects.")
                    }
                }
                .disabled(isMeasuring)
            }
            if isMeasuring {
                Button("Cancel Analysis") { work?.cancel() }
                    .accessibilityIdentifier("studio.mastering.cancel")
                    .buttonStyle(EchoelRowButtonStyle())
                if let progress = documents.exportProgress { NoteText(progress) }
            } else {
                startButton
                if !idle { NoteText("Stop playback, recording and streaming before measuring or applying a master.") }
            }
            if failed { NoteText("Check the audio files, plug-ins and changes to the song, then analyse again.", tone: .warning) }
            if let missing = report?.missing, !missing.isEmpty, report?.song == documents.songsOpened {
                NoteText("Measured without \(missing.joined(separator: ", ")). Restore missing plug-ins before applying.", tone: .warning)
            }
        }
    }

    private func sourcePicker(_ title: String, selected: Binding<TrackID?>) -> some View {
        Picker(title, selection: selected) {
            Text("Unassigned").tag(TrackID?.none)
            ForEach(Array(store.project.tracks.enumerated()), id: \.element.id) { index, track in
                if track.kind == .instrument || track.kind == .audio {
                    Text("\(index + 1) · \(track.name)").tag(Optional(track.id))
                }
            }
        }
        .pickerStyle(.menu)
    }

    private func measuredSection(_ mix: MixAnalysis) -> some View {
        EchoelSection("Measured") {
            ValueRow("Integrated Loudness", value: Self.number(mix.integratedLoudness, "LUFS"))
            ValueRow("True Peak", value: Self.number(mix.truePeak, "dBTP"))
            ValueRow("Tilt, 125 Hz–8 kHz", value: mix.tilt.map { Self.number($0, "dB/oct") } ?? "—")
            ValueRow("Reference Tilt", value: Self.number(target.referenceTilt, "dB/oct"))
            ValueRow("Correlation", value: mix.correlation.map { String(format: "%.2f", $0) } ?? "—")
            ValueRow("Correlation below 150 Hz", value: mix.lowCorrelation.map { String(format: "%.2f", $0) } ?? "—")
            ValueRow("Side to Mid", value: mix.sideToMid.map { Self.number($0, "dB") } ?? "—")
            ValueRow("Mono Sum", value: mix.monoLoss.map { Self.number($0, "dB") } ?? "—")
            ForEach(Array(MixAnalysis.bandCenters.enumerated()), id: \.offset) { index, hz in
                ValueRow("Band \(Self.hertz(hz))", value: Self.number(mix.bandLevels[index], "dBFS"))
            }
        }
    }

    private func maskingSection(_ report: DocumentController.MixReport) -> some View {
        EchoelSection("Masking", footer: "Tracks whose strongest octave is the same, within "
                      + "\(Int(MaskingHint.closeWithin)) dB of each other there. Which one gives way is yours to decide.") {
            if report.hints.isEmpty {
                NoteText("No two tracks share their strongest octave.")
            }
            ForEach(Array(report.hints.enumerated()), id: \.offset) { _, hint in
                let names = hint.stems.compactMap { report.stemNames.indices.contains($0) ? report.stemNames[$0] : nil }
                ValueRow("\(Self.hertz(hint.bandCenter)) octave",
                         value: names.joined(separator: " · ") + "  (" + Self.number(hint.spread, "dB") + ")")
            }
        }
    }

    private var choiceSection: some View {
        EchoelSection("Suggest Master", footer: "Tone characters are the earlier Echoelmusic master's curves, "
                      + "added on top of the measured tilt correction.") {
            Picker("Target", selection: $target) {
                ForEach(MasterTarget.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("Tone", selection: $tone) {
                ForEach(MasterTone.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }

    private func stageSection(_ stage: MasterSuggestion.Stage) -> some View {
        EchoelSection(stage.effect.title) {
            ForEach(Array(stage.values.enumerated()), id: \.offset) { _, value in
                VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                    ValueRow(value.title, value: Self.format(value))
                    NoteText(value.reason)
                }
            }
        }
    }

    private func applySection(_ suggestion: MasterSuggestion, report: DocumentController.MixReport) -> some View {
        let replaced = store.project.masterInserts.count
        let available = documents.masterIsAvailable(plugins: engine.plugins)
        return EchoelSection(footer: replaced == 0
                             ? "Adds these effects to the master. Undo takes them away in one step."
                             : "Replaces the master's \(replaced) effect\(replaced == 1 ? "" : "s") with these. Undo brings them back in one step.") {
            if let volume = suggestion.masterVolume, let reason = suggestion.masterVolumeReason {
                VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                    ValueRow("Master Fader", value: Self.number(volume, "dB"))
                    NoteText(reason)
                }
            }
            ForEach(Array(suggestion.notes.enumerated()), id: \.offset) { _, note in NoteText(note) }
            if !available { NoteText("Restore the missing master plug-ins before replacing this chain.", tone: .warning) }
            Button("Apply to Master") {
                guard canStart else { return }
                applied = documents.apply(suggestion, from: report, plugins: engine.plugins)
                if applied { self.report = nil }
            }
            .buttonStyle(EchoelRowButtonStyle())
            .disabled(!canStart || !available)
        }
    }

    private static func number(_ value: Double, _ unit: String) -> String {
        value.isFinite ? String(format: "%.1f %@", value, unit) : "−∞ \(unit)"
    }

    private static func hertz(_ hz: Double) -> String {
        hz >= 1_000 ? String(format: "%g kHz", hz / 1_000) : String(format: "%g Hz", hz)
    }

    private static func format(_ value: MasterSuggestion.Value) -> String {
        let number = Double(value.value)
        switch value.unit {
        case .hertz: return hertz(number)
        case .decibels: return Self.number(number, "dB")
        case .seconds: return String(format: "%.0f ms", number * 1_000)
        case .ratio: return String(format: "%.2f", number)
        case .amount, .boolean, .choice: return String(format: "%.2f", number)
        }
    }
}

/// Uses the shared cue path. Only stop a take started by this view.
private struct CutListeningSection: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(\.isEnabled) private var enabled
    @State private var token: UInt64?
    @State private var unavailable = false
    let phase: PhaseComparison
    let paired: Bool
    let bass: BassInteraction?

    var body: some View {
        EchoelSection("Low-cut comparison", footer: "The three previews use the isolated Deepmaster Live filter or its offline reference. Apply to Master uses a separate EQ with the cut off.") {
            NoteText(String(format: "%.2f s from %.2f s · %.0f Hz · %@",
                            Double(phase.frameCount) / phase.sampleRate, Double(phase.startFrame) / phase.sampleRate,
                            phase.hz, Deepmaster.Settings.slopeNames[phase.slope]))
            ValueRow("Live choice", value: name(phase.preferred(offline: false)))
            ValueRow("Offline choice", value: name(phase.preferred(offline: true)))
            NoteText("Headroom only. A cut must save at least 0.5 dB at matched loudness. Check the bass by ear.")
            if let cue = phase.preEcho {
                NoteText(String(format: "Pre-attack excess %.1f dB relative to the attack at %.3f s · %d checked",
                                cue.worstDB, cue.atSeconds, cue.checked), tone: cue.review ? .warning : .note)
                if cue.review { NoteText("Possible pre-ringing. Listen just before the attack.", tone: .warning) }
            } else {
                NoteText("No isolated attack to assess pre-ringing.")
            }
            if paired { interaction }
            if !enabled { NoteText("Stop playback, recording and streaming. Wait for any export to finish.") }
            preview(phase.dry)
            preview(phase.live)
            preview(phase.aligned)
            if token != nil {
                Button("Stop Preview") { stop() }
                    .buttonStyle(EchoelRowButtonStyle())
            }
            if unavailable { NoteText("Preview unavailable on this route.", tone: .warning) }
        }
        .onChange(of: enabled) { _, canListen in if !canListen { stop() } }
        .onDisappear { stop() }
        .task(id: token) {
            guard let playing = token else { return }
            while engine.preview.isPlaying(playing) {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            if !Task.isCancelled, playing == token { token = nil }
        }
    }

    @ViewBuilder private var interaction: some View {
        if let bass {
            ValueRow("Kick + sub · 20–120 Hz", value: String(format: "%.2f s overlap", bass.overlapSeconds))
            ValueRow("Correlation", value: String(format: "%.3f", bass.correlation))
            ValueRow("Sum vs independent power", value: String(format: "%+.2f dB", bass.sumDeltaDB))
            ValueRow("Sub polarity reversed · estimate", value: String(format: "%+.2f dB", bass.invertedDeltaDB))
            NoteText("Measured on the mono sum of each isolated track. Shared effects and sidechains can change the mix.")
            if bass.polarityConflict {
                NoteText("Bass cancellation. Check timing and polarity together. No polarity changed.", tone: .warning)
            }
        } else {
            NoteText("No reliable bass overlap in this window. Check both tracks and their routing.")
        }
    }

    private func name(_ path: PhaseComparison.Path) -> String {
        switch path {
        case .bypass: "Bypass"
        case .live: "Live"
        case .aligned: "Zero phase · offline"
        }
    }

    private func preview(_ take: PhaseComparison.Take) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Button("Listen · " + name(take.path)) {
                guard enabled, engine.canPlay() else { unavailable = true; return }
                stop()
                engine.stopAudition()
                let result = engine.preview.play(take.buffer)
                unavailable = result == 0
                token = result == 0 ? nil : result
            }
            .buttonStyle(EchoelRowButtonStyle())
            .disabled(!enabled)
            NoteText(String(format: "Raw %.2f dBFS · %.2f dBTP · %.2f LUFS", take.samplePeak, take.truePeak, take.loudness))
            NoteText(String(format: "Matched %.2f LUFS · %.2f dBTP · Δ %+.2f dB",
                            take.matchedLoudness, take.matchedTruePeak, take.matchedTruePeak - phase.dry.matchedTruePeak))
        }
    }

    private func stop() {
        if let token, engine.preview.isPlaying(token) { engine.preview.stop() }
        token = nil
    }
}
