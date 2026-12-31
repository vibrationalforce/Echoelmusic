import EchoelCore
import EchoelEngine
import SwiftUI

/// Convert to MIDI (A2M): the melody of one audio region as a MIDI clip at the same place, on a
/// new instrument track or a chosen one. Opened from the region's hold menu through the one sheet
/// slot. Two steps: the region is heard off the main thread, which can be cancelled, and changes
/// nothing; then the notes stand in a list to listen to, move or leave out, and "Add to Song" writes
/// them as one undo step through the one door (`AudioToMIDI.commands`). The audio region stays as it
/// is. One voice only — said on the page.
struct ConvertToMIDIView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    let trackID: TrackID
    let regionID: RegionID

    /// The notes as they were heard, with what the musician decided about each, and what they
    /// were heard in.
    private struct Hearing {
        var notes: [HeardNote]
        let basis: AudioToMIDI.Basis
        let generation: Int
        /// What the page says about the hearing as a whole.
        let remarks: [String]
    }

    /// nil is a new instrument track.
    @State private var destination: TrackID?
    @State private var snap: SnapGrid = .off
    @State private var snapsToKey = false
    @State private var keepsPitchCurve = false
    @State private var job: Task<Void, Never>?
    @State private var hearing: Hearing?
    @State private var message: String?
    @State private var isAdded = false
    @State private var rendering: Task<Void, Never>?
    @State private var playing: UInt64?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Convert to MIDI")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isAdded ? "Done" : "Cancel") { close() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if hearing == nil {
                            Button("Find Notes") { listenToRegion() }
                                .disabled(job != nil || isAdded || source == nil)
                        } else {
                            Button("Add to Song") { add() }
                                .disabled(isAdded || written.isEmpty)
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        // The preview ends by itself; the player does not tell anyone.
        .task(id: playing) {
            guard let playing else { return }
            while engine.preview.isPlaying(playing) {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            if self.playing == playing { self.playing = nil }
        }
        .onChange(of: canListen) { _, allowed in if !allowed { stopListening() } }
        .onDisappear {
            job?.cancel()
            stopListening()
        }
    }

    /// The region and its file as the song has them now; nil once either is gone.
    private var source: (region: AudioRegion, file: MediaFile)? {
        guard let track = store.project.track(trackID), let index = track.regionIndex(regionID) else { return nil }
        let region = track.regions[index]
        guard let file = store.project.mediaFile(region.media), file.kind == .audio else { return nil }
        return (region, file)
    }

    private var instrumentTracks: [Track] { store.project.tracks.filter { $0.kind == .instrument } }

    private var canListen: Bool {
        !recording.isRecording && !streaming.isOn && !engine.isPlaying && scenePhase == .active
    }

    private var chosen: AudioToMIDI.Options {
        AudioToMIDI.Options(snap: snap, snapsToKey: snapsToKey && store.project.context.scale != .chromatic,
                            keepsPitchCurve: keepsPitchCurve)
    }

    /// The notes as they would be written with the options as they stand.
    private var written: [AudioToMIDI.Made] {
        guard let hearing, let region = source?.region else { return [] }
        return AudioToMIDI.made(from: hearing.notes, region: region, in: store.project, options: chosen)?.notes ?? []
    }

    @ViewBuilder private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let source {
                    Text(source.file.name)
                        .font(Theme.Font.label)
                        .foregroundStyle(Theme.Color.textSecondary)
                    Text("Hears one voice: a melody sung, whistled or played one note at a time, from about D2 up. Two tones at once can read as a note nobody played; drums are not converted. The recording stays as it is.")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                    options
                    status
                    if hearing != nil, !isAdded { notes(source.region) }
                } else {
                    Text("This region is no longer in the song.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.Color.background)
    }

    @ViewBuilder private var options: some View {
        let isLocked = job != nil || isAdded
        Picker("Track", selection: $destination) {
            Text("New Instrument Track").tag(TrackID?.none)
            ForEach(instrumentTracks) { track in
                Text(track.name).tag(TrackID?.some(track.id))
            }
        }
        .pickerStyle(.menu)
        .disabled(isLocked)
        if let destination, let region = source?.region, !isAdded, AudioToMIDI.overlaps(destination, region: region, in: store.project) {
            Text("This track already has a clip here. Both will sound.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.text)
        }
        SnapPicker(snap: $snap)
            .disabled(isLocked)
        Toggle("Snap to Key (\(store.project.context.title))", isOn: $snapsToKey)
            .toggleStyle(EchoelToggleStyle())
            .disabled(store.project.context.scale == .chromatic || isLocked)
            .accessibilityHint("Moves every note into the song's key and scale.")
        Toggle("Keep Pitch Curve", isOn: $keepsPitchCurve)
            .toggleStyle(EchoelToggleStyle())
            .disabled(isLocked)
            .accessibilityHint("Writes vibrato and slides into each note, up to two semitones to either side.")
        if keepsPitchCurve {
            Text("Vibrato and slides are heard on the built-in synth, up to two semitones to either side. Other instruments play the plain notes.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
        }
    }

    @ViewBuilder private var status: some View {
        if job != nil {
            HStack(spacing: Theme.Space.s) {
                ProgressView().accessibilityLabel("Finding notes")
                Text("Finding notes…")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
        if let message {
            Text(message)
                .font(Theme.Font.body)
                .foregroundStyle(Theme.Color.text)
        }
    }

    // MARK: the preview

    @ViewBuilder private func notes(_ region: AudioRegion) -> some View {
        let made = written
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Text("\(made.count) \(made.count == 1 ? "note" : "notes") to add")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.text)
                Spacer()
                if isListening {
                    Button("Stop", systemImage: "stop.fill") { stopListening() }
                        .buttonStyle(ToolButtonStyle())
                } else {
                    Button("Listen", systemImage: "play.fill") { listen(from: nil) }
                        .buttonStyle(ToolButtonStyle())
                        .disabled(!canListen || made.isEmpty)
                        .accessibilityHint("Plays the notes alone on a plain synth, at most 12 seconds.")
                }
            }
            if !canListen {
                Text("Stop playback, recording or streaming to listen to the notes alone.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            ForEach(hearing?.remarks ?? [], id: \.self) { remark in
                Text(remark)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            LazyVStack(alignment: .leading, spacing: Theme.Space.xs) {
                ForEach(Array((hearing?.notes ?? []).enumerated()), id: \.offset) { index, note in
                    row(index, note, made.first { $0.heard == index }?.note)
                }
            }
        }
        .padding(.top, Theme.Space.m)
    }

    /// One heard note: taken or left out, when it starts, what it becomes, how far it is moved.
    private func row(_ index: Int, _ note: HeardNote, _ result: Note?) -> some View {
        let time = NumberText.string(Swift.max(0, note.start), decimals: 2, unit: "s")
        let name = result.map { NoteEditing.name(of: $0.pitch) } ?? "–"
        return HStack(spacing: Theme.Space.s) {
            Button { hearing?.notes[index].isTaken.toggle() } label: {
                Image(systemName: note.isTaken ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(note.isTaken ? Theme.Color.accent : Theme.Color.textSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Take \(name) at \(time)")
            .accessibilityValue(note.isTaken ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
            Text(time)
                .font(Theme.Font.caption.monospacedDigit())
                .foregroundStyle(Theme.Color.textSecondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.text)
                if note.isUncertain {
                    Text("Uncertain")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.text)
                } else if note.isTaken, result == nil {
                    Text("Joined by the grid")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            SettingField(title: "Move \(name) at \(time)", value: note.semitones, range: -24...24, unit: "st", standard: 0,
                         spokenUnit: "semitones") { moved in hearing?.notes[index].semitones = moved }
                .disabled(!note.isTaken)
            Button("Listen from \(name) at \(time)", systemImage: "play.fill") { listen(from: index) }
                .labelStyle(.iconOnly)
                .buttonStyle(ToolButtonStyle())
                .disabled(!canListen || result == nil)
        }
        .accessibilityElement(children: .contain)
    }

    private var isListening: Bool { rendering != nil || playing != nil }

    private func listen(from index: Int?) {
        guard canListen, engine.canPlay(), let region = source?.region,
              let audition = AudioToMIDI.audition(written, from: index, region: region, in: store.project) else { return }
        stopListening()
        message = nil
        rendering = Task { @MainActor in
            let buffer = await SketchAudition.worker.render(audition.song, arrangementSwingOrigin: audition.swingOrigin)
            guard !Task.isCancelled else { return }
            rendering = nil
            guard canListen else { return }
            guard let buffer else {
                message = "The notes could not be played."
                return
            }
            engine.stopAudition()
            let id = engine.preview.play(buffer)
            playing = id == 0 ? nil : id
        }
    }

    private func stopListening() {
        rendering?.cancel()
        rendering = nil
        if let playing, engine.preview.isPlaying(playing) { engine.preview.stop() }
        playing = nil
    }

    private func close() {
        job?.cancel()
        stopListening()
        dismiss()
    }

    /// Hears the region off the main thread. The song does not change.
    private func listenToRegion() {
        guard job == nil, let source, let basis = AudioToMIDI.Basis(track: trackID, region: regionID, in: store.project) else { return }
        guard let url = documents.mediaURL(source.file) else {
            message = "The file is not where the song keeps it; converting needs it."
            return
        }
        let offset = source.region.offset, length = source.region.length, generation = store.documentGeneration
        message = nil
        job = Task {
            let reading = Task.detached(priority: .userInitiated) {
                RegionNotes.notes(of: url, offset: offset, length: length, isCancelled: { Task.isCancelled })
            }
            let heard = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            job = nil
            guard !Task.isCancelled else { return }
            guard let heard else {
                message = "The file could not be read."
                return
            }
            guard generation == store.documentGeneration, basis.holds(in: store.project) else {
                message = "The region changed while it was heard. Find the notes again."
                return
            }
            guard !heard.notes.isEmpty else {
                message = "No notes were heard in this region. Tones below about D2 and chords are not found."
                return
            }
            var remarks: [String] = []
            let uncertain = heard.notes.filter(\.isUncertain).count
            if uncertain > 0 {
                remarks.append("\(uncertain) \(uncertain == 1 ? "note is" : "notes are") marked Uncertain: more than one tone may have sounded there. Listen before you add \(uncertain == 1 ? "it" : "them").")
            }
            if heard.voicedShare < 0.5 { remarks.append("Much of this region has no single clear pitch.") }
            if heard.tooShort > 0 {
                remarks.append("\(heard.tooShort) \(heard.tooShort == 1 ? "tone" : "tones") shorter than 60 ms left out.")
            }
            hearing = Hearing(notes: heard.notes, basis: basis, generation: generation, remarks: remarks)
        }
    }

    /// Writes the notes as they stand in the list, as one undo step.
    private func add() {
        guard let hearing, !isAdded else { return }
        stopListening()
        guard hearing.generation == store.documentGeneration, hearing.basis.holds(in: store.project) else {
            self.hearing = nil
            message = "The region changed since it was heard. Nothing was added. Find the notes again."
            return
        }
        let count = written.count
        let target: AudioToMIDI.Destination = destination.map { .track($0) } ?? .newTrack(TrackID())
        guard let commands = AudioToMIDI.commands(heard: hearing.notes, region: regionID, on: trackID, in: store.project,
                                                  destination: target, options: chosen) else {
            message = "The notes could not be added to the song."
            return
        }
        do {
            try store.perform(commands, title: AudioToMIDI.title)
            isAdded = true
            message = "\(count) \(count == 1 ? "note" : "notes") added. The recording still plays; mute it to hear the notes alone."
        } catch {
            message = "The notes could not be added to the song."
        }
    }
}
