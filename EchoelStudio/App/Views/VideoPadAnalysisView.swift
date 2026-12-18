import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI

/// The PCM is already decoded and immutable. No file read, new microphone access,
/// background polling or recording of a musician's body controls is needed.
struct VideoPadAnalysisView: View {
    let track: TrackID
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @State private var work: Task<VideoPadAnalysisReader.Reading?, Never>?
    @State private var result: VideoPadAnalysisReader.Reading?
    @State private var analyzed: Source?
    @State private var message = ""

    /// A media revision changes even when different audio replaces the same number
    /// of frames under the same ID. MIDI and slice edits do not change the source.
    private struct Source: Equatable {
        let song, revision: Int
        let track: TrackID
        let audio: MediaFile
        let tuning, beats: Double
    }

    private var source: Source? {
        guard let item = store.project.track(track), VideoPadPlan.source(for: item, in: store.project) != nil,
              let id = item.instrument.sample, let audio = store.project.mediaFile(id) else { return nil }
        return Source(song: store.documentGeneration, revision: documents.mediaRevision, track: track, audio: audio,
                      tuning: store.project.context.concertPitch, beats: TempoAnalysis.beatsPerBar(at: 0, in: store.project))
    }

    private var available: Bool {
        enabled && phase == .active && !documents.packageIsBusy && !engine.isPlaying && !engine.streamReserved
            && !recording.isRecording && !recording.isCommitting && streaming?.isOn != true
    }

    var body: some View {
        DisclosureGroup("Source tempo and key") {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Listen to the original sample before pad edits. Key estimates use major and minor scales in equal temperament at the song’s concert pitch.")
                    .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
                if work != nil {
                    ProgressView("Analyzing sample…")
                    Button("Cancel Analysis") { cancel() }
                } else {
                    Button("Analyze Sample", systemImage: "waveform") { analyze() }
                        .disabled(!available)
                        .accessibilityIdentifier("studio.videoSampler.analyze")
                }
                if let result, analyzed == source {
                    proposals(result)
                        .disabled(!available)
                }
                if !message.isEmpty { Text(message).font(Theme.Font.body) }
            }
            .buttonStyle(ToolButtonStyle())
            .padding(.vertical, Theme.Space.s)
        }
        .onChange(of: source) { _, _ in
            cancel()
            analyzed = nil
            result = nil
            message = ""
        }
        .onChange(of: available) { _, active in if !active { cancel() } }
        .onDisappear { cancel() }
    }

    @ViewBuilder private func proposals(_ reading: VideoPadAnalysisReader.Reading) -> some View {
        if let tempo = reading.tempo {
            Text("Pulse strength " + NumberText.string(tempo.confidence, decimals: 2) + " of 1. Check both tempos by ear.")
                .font(Theme.Font.caption)
            useTempo(tempo.bpm)
            useTempo(tempo.octaveAlternativeBPM)
        } else {
            Text("No steady beat found.")
        }
        if let finding = reading.key {
            let key = finding.best.key
            if finding.isUnsure {
                Text("Uncertain key. Compare " + key.title + " and " + finding.runnerUp.key.title + " by ear.")
            } else {
                Text("Estimated " + key.title + " · fit " + NumberText.string(finding.best.correlation, decimals: 2))
                Button("Set song key to " + key.title) {
                    apply(finding.commands, title: "Set Song Key from Sample")
                }
                .disabled(store.project.context.root == key.root && store.project.context.scale == key.scale)
            }
        } else {
            Text("Not enough distinct pitches to suggest a key.")
        }
        Text("Each choice changes the song in one undo step. Pad tuning, slice points and later tempo markers stay as they are.")
            .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
    }

    private func useTempo(_ bpm: Double) -> some View {
        Button("Set opening tempo to " + NumberText.string(bpm, decimalsUpTo: 2, unit: "BPM")) {
            apply([.setTempo(bpm: bpm)], title: "Set Opening Tempo from Sample")
        }
        .disabled(!Tempo.range.contains(bpm) || store.project.tempo == bpm)
    }

    private func cancel() {
        work?.cancel()
        work = nil
    }

    private func analyze() {
        guard available, work == nil, let input = source,
              let buffer = documents.samples[input.audio.id], buffer.frameCount == input.audio.frameCount,
              buffer.sampleRate == input.audio.sampleRate else {
            report("The sample is unavailable. Check that the song has loaded.")
            return
        }
        message = ""
        result = nil
        let job = Task.detached(priority: .utility) {
            VideoPadAnalysisReader.read(buffer, concertPitch: input.tuning, beatsPerBar: input.beats) { Task.isCancelled }
        }
        work = job
        Task { @MainActor in
            let reading = await job.value
            guard !job.isCancelled else { return }
            work = nil
            guard available, input == source, documents.samples[input.audio.id] === buffer else { return }
            guard let reading else {
                report("Could not analyze the current sample.")
                return
            }
            analyzed = input
            result = reading
            Theme.Accessibility.announce(Announcement("Sample analysis finished. Review tempo and key.", priority: .normal))
        }
    }

    private func apply(_ commands: [Command], title: String) {
        guard available, work == nil, let analyzed, analyzed == source else {
            report("The source changed. Analyze again.")
            return
        }
        do {
            try store.perform(commands, title: title)
            report("Updated the song. Undo restores the previous setting.")
        } catch { report(error.localizedDescription) }
    }

    private func report(_ text: String) {
        message = text
        Theme.Accessibility.announce(Announcement(text, priority: .normal))
    }
}
