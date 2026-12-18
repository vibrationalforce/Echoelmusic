import EchoelCore
import SwiftUI

/// Prepare Slice to Pads without editing the song; listen to raw slices, then write the pads and
/// optional MIDI pattern through the existing one-Undo command batch. Pad tune, reverse and
/// boundary edits are still available after applying the proposal.
struct SliceSection: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    let track: Track
    let file: MediaFile

    @State private var writesPattern = true
    @State private var isSlicing = false
    @State private var problem: String?
    @State private var draft: BreakSlicing.Draft?
    @State private var documentGeneration = 0
    @State private var request: Task<Void, Never>?
    @State private var take: UInt64?

    private var canListen: Bool {
        !recording.isRecording && !streaming.isOn && !engine.isPlaying && scenePhase == .active
    }
    /// The tempo the last slicing placed the pattern by; nil before one, or when none was found.
    @State private var placedBPM: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Button {
                    slice()
                } label: {
                    Label(isSlicing ? "Reading…" : "Prepare Slices", systemImage: "square.grid.4x3.fill")
                        .font(Theme.Font.label)
                        .frame(minHeight: Theme.Size.touch)
                }
                .disabled(isSlicing || documents.packageIsBusy || recording.isRecording)
                .accessibilityHint("Prepares an editable pad proposal without changing the song.")
                if track.instrument.slices != nil {
                    Button("Remove Slices") {
                        discard()
                        try? store.perform(.setSamplerSlices(track.id, []))
                    }
                    .font(Theme.Font.label)
                    .frame(minHeight: Theme.Size.touch)
                }
            }
            Toggle("Write the pattern as a clip", isOn: $writesPattern)
                .font(Theme.Font.body)
            if let draft {
                proposedPads(draft)
            }
            if let problem {
                Text(problem)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            if track.instrument.slices != nil, writesPattern {
                Text(placedBPM.map { "Placed at the loop's tempo, \(NumberText.string($0, decimalsUpTo: 2, unit: "BPM")): each hit on the song's grid." }
                     ?? "No steady tempo found: the pattern spreads the loop over its length.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            if let slices = track.instrument.slices {
                Text("\(slices.count) pads from \(NoteEditing.name(of: SampleSlice.firstNote)) (MIDI \(SampleSlice.firstNote)), each to the next pad's start, at the file's own speed.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                ForEach(slices.indices, id: \.self) { index in
                    padRow(index, slices)
                }
            }
        }
        .onChange(of: file) { _, _ in discard() }
        .onChange(of: track.id) { _, _ in discard() }
        .onChange(of: track.instrument.slices) { _, _ in if draft != nil { discard() } }
        .onChange(of: store.documentGeneration) { _, _ in discard() }
        .onChange(of: canListen) { _, allowed in if !allowed { stopListening() } }
        .onDisappear { discard() }
    }

    private func proposedPads(_ draft: BreakSlicing.Draft) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Preview: \(draft.starts.count) pads. The song is unchanged.")
                .font(Theme.Font.caption)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))]) {
                ForEach(draft.starts.indices, id: \.self) { index in
                    Button { audition(draft, pad: index) } label: {
                        Text("Pad \(index + 1)").frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                    }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Listen to the start of this slice for up to two seconds.")
                        .disabled(!canListen)
                }
            }
            Button(writesPattern ? "Add Pads and Clip" : "Apply Pads") { apply(draft) }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: Theme.Size.touch)
                .disabled(documents.packageIsBusy || recording.isRecording)
            Button("Discard Preview") { discard() }
                .frame(minHeight: Theme.Size.touch)
        }
    }

    /// One pad: its start in milliseconds of the file (between its neighbours), its tune, its direction.
    private func padRow(_ index: Int, _ slices: [SampleSlice]) -> some View {
        let rate = file.sampleRate > 0 ? file.sampleRate : 48_000
        let ms = { (frame: Int) -> Int in Int((Double(frame) / rate * 1_000).rounded()) }
        let lower = index == 0 ? 0 : ms(slices[index - 1].start) + 1
        let upper = Swift.max(lower, (index + 1 < slices.count ? ms(slices[index + 1].start) : ms(file.frameCount)) - 1)
        let slice = slices[index]
        return HStack(alignment: .bottom, spacing: Theme.Space.s) {
            Text("\(index + 1)")
                .font(Theme.Font.value)
                .foregroundStyle(Theme.Color.textSecondary)
                .frame(minWidth: 24)
                .accessibilityLabel("Pad \(index + 1), note \(SampleSlice.firstNote + index)")
            SettingField(title: "Start", value: Swift.min(Swift.max(ms(slice.start), lower), upper), range: lower...upper,
                         unit: "ms", spokenUnit: "milliseconds",
                         commit: { value in
                             var next = slices
                             next[index].start = Swift.min(Int((Double(value) / 1_000 * rate).rounded()), file.frameCount - 1)
                             try? store.perform(.setSamplerSlices(track.id, next), coalescingKey: "slices.\(track.id).\(index).start")
                         },
                         ended: { store.endGesture() })
            SettingField(title: "Tune", value: Int(slice.tune.rounded()),
                         range: Int(SampleSlice.tuneRange.lowerBound)...Int(SampleSlice.tuneRange.upperBound),
                         unit: "st", standard: 0, spokenUnit: "semitones",
                         commit: { value in
                             var next = slices
                             next[index].tune = Double(value)
                             try? store.perform(.setSamplerSlices(track.id, next), coalescingKey: "slices.\(track.id).\(index).tune")
                         },
                         ended: { store.endGesture() })
            Toggle("Reverse", isOn: Binding(
                get: { slice.reverse },
                set: { on in
                    var next = slices
                    next[index].reverse = on
                    try? store.perform(.setSamplerSlices(track.id, next))
                }
            ))
            .font(Theme.Font.caption)
            .fixedSize()
        }
    }

    private func slice() {
        discard()
        guard let url = documents.mediaURL(file) else {
            problem = "The sampler file is not available."
            return
        }
        let source = file
        let target = track
        let beats = TempoAnalysis.beatsPerBar(at: 0, in: store.project)
        documentGeneration = store.documentGeneration
        isSlicing = true
        request = Task {
            let reading = await BreakOnsets.worker.analyze(url, name: source.name, beatsPerBar: beats)
            guard !Task.isCancelled else { return }
            isSlicing = false
            request = nil
            guard let reading else {
                problem = "The sampler file could not be read."
                return
            }
            let starts = BreakSlicing.starts(onsets: reading.onsets, frameCount: source.frameCount,
                                             sampleRate: source.sampleRate, bpm: reading.bpm)
            guard let prepared = BreakSlicing.Draft(track: target, file: source, starts: starts, bpm: reading.bpm),
                  documentGeneration == store.documentGeneration, prepared.matches(store.project) else {
                problem = "The track or sample changed. Prepare it again."
                return
            }
            draft = prepared
        }
    }

    private func audition(_ proposal: BreakSlicing.Draft, pad: Int) {
        stopListening()
        guard canListen, engine.canPlay(), documentGeneration == store.documentGeneration, proposal.matches(store.project),
              let url = documents.mediaURL(proposal.file), let frames = proposal.frames(forPad: pad) else { return }
        request = Task {
            let buffer = await BreakOnsets.worker.pad(url, frames: frames, sourceRate: proposal.file.sampleRate)
            guard !Task.isCancelled else { return }
            request = nil
            guard canListen, documentGeneration == store.documentGeneration,
                  draft == proposal, proposal.matches(store.project) else { return }
            guard let buffer else {
                problem = "This pad could not be previewed."
                return
            }
            problem = nil
            engine.stopAudition()
            take = engine.preview.play(buffer)
        }
    }

    private func apply(_ proposal: BreakSlicing.Draft) {
        guard !recording.isRecording, !documents.packageIsBusy,
              documentGeneration == store.documentGeneration,
              let current = store.project.track(proposal.track),
              let commands = proposal.commands(in: store.project, writePattern: writesPattern,
                  at: Self.afterLastClip(current, signature: store.project.timeSignature)) else {
            discard()
            problem = "The preview is no longer current. Prepare the slices again."
            return
        }
        do {
            try store.perform(commands, title: "Slice to Pads")
            discard()
            placedBPM = proposal.bpm
        } catch {
            problem = "The pads could not be applied."
        }
    }

    private func stopListening() {
        if !isSlicing {
            request?.cancel()
            request = nil
        }
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
    }

    private func discard() {
        isSlicing = false
        stopListening()
        draft = nil
        problem = nil
    }

    /// Where a new clip goes: the bar after the track's last placed clip ends, or the song's start.
    static func afterLastClip(_ track: Track, signature: TimeSignature) -> Tick {
        let end = track.placements.compactMap { placement -> Tick? in
            track.clips.first { $0.id == placement.clip }.map { placement.start + $0.length }
        }.max() ?? 0
        let bar = MusicalTime.ticksPerBar(signature)
        guard bar > 0, end % bar != 0 else { return end }
        return end + (bar - end % bar)
    }
}
