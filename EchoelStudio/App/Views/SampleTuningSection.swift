import EchoelCore
import EchoelDSP
import EchoelEngine
import EchoelKernels
import SwiftUI

/// The sampler's existing pitch measurement, with an explicit listening step before the edit.
struct SampleTuningSection: View {
    let track: Track
    let media: MediaID
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(StreamingController.self) private var streaming
    @Environment(RecordController.self) private var recording
    @Environment(\.scenePhase) private var phase

    @State private var measuring = false
    @State private var proposal: SampleTuning?
    @State private var listening: (tuned: Bool, take: UInt64)?
    @State private var message: String?

    private var available: Bool {
        phase == .active && !recording.isRecording && !streaming.isOn && !engine.isPlaying && !documents.packageIsBusy
    }

    private var automated: Bool { SampleTuning.hasTuningLane(track.id, in: store.project) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if automated {
                Text("Root or Fine is automated. Edit its lane to change the tuning.").font(Theme.Font.caption)
            } else if let proposal {
                comparison(proposal)
            } else {
                Button {
                    message = nil
                    measuring.toggle()
                } label: {
                    Label(measuring ? "Cancel Measurement" : "Measure Sample Pitch", systemImage: "tuningfork")
                        .frame(minHeight: Theme.Size.touch)
                }
                .accessibilityIdentifier("studio.sampler.measure")
                .disabled(!available)
                if !available {
                    Text("Stop playback, recording or streaming and wait for media to load.").font(Theme.Font.caption)
                }
            }
            if let message { Text(message).font(Theme.Font.caption) }
        }
        .task(id: measuring) { if measuring { await measure() } }
        .onChange(of: available) { _, enabled in if !enabled { discard() } }
        .onChange(of: automated) { _, enabled in if enabled { discard() } }
        .onChange(of: track.id) { discard() }
        .onChange(of: track.instrument) { discard() }
        .onChange(of: documents.mediaRevision) { discard() }
        .onChange(of: store.documentGeneration) { discard() }
        .onChange(of: store.project.context) { discard() }
        .onDisappear { discard() }
    }

    private func comparison(_ result: SampleTuning) -> some View {
        let pitch = MediaBrowser.pitchText(note: result.reading.note, cents: result.reading.cents)
        let frequency = NumberText.string(result.reading.hertz, decimalsUpTo: 2, unit: "Hz")
        let fine = NumberText.signed(result.correction, decimals: 2, unit: "ct")
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Measured \(pitch) (\(frequency)). Suggested root \(NoteEditing.name(of: result.reading.note)), Fine \(fine).")
                .font(Theme.Font.body)
            Text("Both previews play the same key with the song’s tuning, before effects. Undo restores both controls.")
                .font(Theme.Font.caption)
            if engine.performanceTuning != nil {
                Text("The temporary session tuning is bypassed for both previews.").font(Theme.Font.caption)
            }
            preview(result, tuned: false, name: "A · Current")
            preview(result, tuned: true, name: "B · Tuned")
            Button { apply(result) } label: {
                Text("Apply Tuning").frame(minHeight: Theme.Size.touch).contentShape(Rectangle())
            }
            .accessibilityIdentifier("studio.sampler.apply")
            .disabled(!available)
            Button { discard() } label: {
                Text("Discard").frame(minHeight: Theme.Size.touch).contentShape(Rectangle())
            }
        }
    }

    private func preview(_ result: SampleTuning, tuned: Bool, name: String) -> some View {
        HStack {
            ListenButton(name: name, take: listening?.tuned == tuned ? listening?.take : nil,
                         player: engine.preview, enabled: available) {
                if let listening, listening.tuned == tuned, engine.preview.isPlaying(listening.take) {
                    stop()
                    return
                }
                guard available, current(result), engine.isUp || engine.canPlay() else {
                    message = "Preview unavailable. Check the output or measure again."
                    return
                }
                let take = engine.preview.play(tuned ? result.after : result.before)
                listening = (tuned, take)
                message = take == 0 ? "Preview unavailable." : nil
            }
            Text(name)
        }
    }

    private func current(_ result: SampleTuning) -> Bool {
        result.matches(store.project, generation: store.documentGeneration, buffer: documents.samples[media])
    }

    private func measure() async {
        guard available, !automated, let sample = documents.samples[media] else {
            measuring = false
            message = "Sample unavailable. Check the file and try again."
            return
        }
        let context = store.project.context
        let generation = store.documentGeneration
        let work = Task.detached(priority: .utility) { [track] in
            SampleTuning.measure(sample, track: track, context: context, generation: generation)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, available, measuring else { return }
        measuring = false
        guard let result else {
            message = "No steady pitch detected. The sample is unchanged."
            return
        }
        guard current(result) else { return }
        guard !result.commands(in: store.project, generation: generation, buffer: sample).isEmpty else {
            message = "This sample already uses the measured tuning."
            return
        }
        proposal = result
    }

    private func apply(_ result: SampleTuning) {
        guard available else { return }
        let commands = result.commands(in: store.project, generation: store.documentGeneration,
                                       buffer: documents.samples[media])
        discard()
        guard !commands.isEmpty else {
            message = "The sample or tuning changed. Measure again."
            return
        }
        do { try store.perform(commands, title: "Tune Sample") }
        catch { message = "Tuning was not applied. The sample is unchanged." }
    }

    private func stop() {
        if let listening, engine.preview.isPlaying(listening.take) { engine.preview.stop() }
        listening = nil
    }

    private func discard() {
        stop()
        measuring = false
        proposal = nil
        message = nil
    }
}
