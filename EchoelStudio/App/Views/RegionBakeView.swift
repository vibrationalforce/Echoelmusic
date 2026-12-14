import EchoelCore
import EchoelEngine
import SwiftUI

/// Pitch & Texture (W3): one audio region baked with pitch correction toward the song's key, notes
/// moved by hand (the pitch editor's first stage: Find Notes lists the notes one voice sings in the
/// region, and each can move by cents, its timing kept), a granular texture, or both — offline,
/// never live. The page holds the settings until Bake; Preview
/// plays the first seconds through the engine's preview player; Bake renders the region's stretch of
/// its original into a new file and points the region at it in one undo step; Revert plays the
/// original again. A baked region opens with the settings it was baked with. Opened from the
/// region's hold menu through the one sheet slot.
struct RegionBakeView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    let trackID: TrackID
    let regionID: RegionID
    var selectedTake: VocalNoteSource.Take? = nil
    var selectedDocument: Int? = nil
    var embedded = false

    @State private var corrects = true
    @State private var strength = 100
    @State private var retuneMS = 40
    @State private var textured = false
    @State private var sizeMS = 80
    @State private var density = 50
    @State private var scatterMS = 50
    @State private var pitch = 0
    @State private var seed = 1
    @State private var loaded = false
    /// The bake or preview under way, so Stop can end it.
    @State private var running: BakeCancellation?
    @State private var isBaking = false
    @State private var isPreviewing = false
    @State private var previewTake: UInt64?
    /// The pitch editor's list: the notes found in the region, or kept by its bake, and each one's
    /// move in cents (0 for none).
    @State private var editorNotes: [EditorNote] = []
    @State private var editorSource: MediaID?
    @State private var editorSong: Int?
    @State private var finding: Task<Void, Never>?
    /// Which search `finding` is: a search stopped while its read still runs must not clear a
    /// newer one's handle when it returns.
    @State private var searchID: UUID?
    @State private var noteMessage: String?

    var body: some View {
        Group {
            if embedded {
                page
            } else {
                NavigationStack {
                    page.toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { close() }.keyboardShortcut(.cancelAction)
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: load)
        .onDisappear(perform: stop)
    }

    private var page: some View {
        content.navigationTitle("Pitch & Texture").navigationBarTitleDisplayMode(.inline)
    }

    private var region: AudioRegion? {
        if let selectedTake {
            guard selectedDocument == store.documentGeneration else { return nil }
            return selectedTake.resolve(in: store.project)
        }
        return store.project.track(trackID)?.regions.first { $0.id == regionID }
    }

    @ViewBuilder private var content: some View {
        ScrollView {
            if let region, let file = store.project.mediaFile(region.media), file.kind == .audio {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    Text(region.bake == nil ? file.name : "\(file.name) — baked; the original stays in the song")
                        .font(Theme.Font.label)
                        .foregroundStyle(Theme.Color.textSecondary)
                    correctionSection
                    if corrects { notesSection(region) }
                    textureSection
                    actions(region)
                }
                .padding(Theme.Space.l)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                Text("This region is no longer in the song.")
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .padding(Theme.Space.l)
            }
        }
        .background(Theme.Color.background)
        .numberPadHost()
    }

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Toggle("Pitch Correction", isOn: $corrects)
                .toggleStyle(EchoelToggleStyle())
                .accessibilityHint("Pulls each sung or played note toward the nearest note of the song's key and scale.")
            if corrects {
                HStack(spacing: Theme.Space.s) {
                    SettingField(title: "Strength", value: strength, range: 0...100, unit: "%", standard: 100,
                                 spokenUnit: "percent") { strength = $0 }
                    SettingField(title: "Retune", value: retuneMS, range: 0...500, unit: "ms", standard: 40,
                                 spokenUnit: "milliseconds") { retuneMS = $0 }
                }
                Text("Targets the song's key and scale in its tone system. A vibrato keeps its swing. Formants move with the pitch, by at most two semitones.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
    }

    /// The pitch editor's first stage: the notes one voice sings in the region, each with its move.
    private func notesSection(_ region: AudioRegion) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                Text("Notes")
                    .font(Theme.Font.label)
                    .foregroundStyle(Theme.Color.text)
                Spacer()
                Button(finding == nil ? "Find Notes" : "Finding…", systemImage: "waveform") { findNotes(region) }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(finding != nil || isBaking)
                    .accessibilityHint("Lists the notes one voice sings or plays in this region, so each can be moved.")
            }
            Text("Moves single notes by cents, their timing kept, after the correction toward the key. At Strength 0 only the moved notes change.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
            if let noteMessage {
                Text(noteMessage)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.text)
            }
            LazyVStack(alignment: .leading, spacing: Theme.Space.xs) {
                ForEach(editorSong == documents.songsOpened && editorSource == region.original.media ? editorNotes : []) { note in
                    HStack(spacing: Theme.Space.s) {
                        Text(NumberText.string(note.seconds, decimals: 2, unit: "s"))
                            .font(Theme.Font.caption.monospacedDigit())
                            .foregroundStyle(Theme.Color.textSecondary)
                        Text(note.name)
                            .font(Theme.Font.body)
                            .foregroundStyle(Theme.Color.text)
                        Spacer()
                        SettingField(title: "Move \(note.name) at \(NumberText.string(note.seconds, decimals: 2, unit: "s"))",
                                     value: note.cents, range: -1_200...1_200, unit: "ct", standard: 0,
                                     spokenUnit: "cents") { moved in move(note.id, to: moved) }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .padding(.top, Theme.Space.m)
    }

    private var textureSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Toggle("Granular Texture", isOn: $textured)
                .toggleStyle(EchoelToggleStyle())
                .accessibilityHint("Rebuilds the region from short grains of itself.")
            if textured {
                HStack(spacing: Theme.Space.s) {
                    SettingField(title: "Grain Size", value: sizeMS, range: 10...500, unit: "ms", standard: 80,
                                 spokenUnit: "milliseconds") { sizeMS = $0 }
                    SettingField(title: "Density", value: density, range: 0...100, unit: "%", standard: 50,
                                 spokenUnit: "percent") { density = $0 }
                }
                HStack(spacing: Theme.Space.s) {
                    SettingField(title: "Scatter", value: scatterMS, range: 0...500, unit: "ms", standard: 50,
                                 spokenUnit: "milliseconds") { scatterMS = $0 }
                    SettingField(title: "Pitch", value: pitch, range: -24...24, unit: "st", standard: 0,
                                 spokenUnit: "semitones") { pitch = $0 }
                }
                SettingField(title: "Seed", value: seed, range: RegionBaking.GrainTexture.seedRange, standard: 1,
                             drags: false) { seed = $0 }
                Text("The same seed gives the same texture.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
        .padding(.top, Theme.Space.m)
    }

    @ViewBuilder private func actions(_ region: AudioRegion) -> some View {
        let nothing = !corrects && !textured
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                if !embedded {
                    Button(isPreviewing ? "Stop Preview" : "Preview", systemImage: isPreviewing ? "stop.fill" : "play.fill") {
                        if isPreviewing { stop() } else { preview() }
                    }
                    .disabled(nothing || isBaking || !engine.isUp)
                }
                if isBaking {
                    Button("Stop Bake", systemImage: "xmark") { stop() }
                } else {
                    Button(region.bake == nil ? "Bake" : "Bake Again", systemImage: "square.and.arrow.down.on.square") { bake() }
                        .disabled(nothing || documents.isExporting)
                }
            }
            .buttonStyle(ToolButtonStyle())
            if embedded {
                NoteText("This entry edits the take offline. Preview playback is not available here.")
            } else if let source = store.project.mediaFile(region.original.media), source.sampleRate > 0,
                      Double(region.length) / source.sampleRate > PitchTextureBake.previewSeconds {
                Text("Preview plays the first \(Int(PitchTextureBake.previewSeconds)) seconds.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            if isBaking {
                ProgressView("Baking…")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
            if region.bake != nil {
                Button("Revert to Original", systemImage: "arrow.uturn.backward") { revert() }
                    .buttonStyle(ToolButtonStyle())
                    .disabled(isBaking)
                    .accessibilityHint("Plays the original file again; the baked file stays in the song.")
            }
        }
        .padding(.top, Theme.Space.m)
    }

    /// The page's values as a bake's edits.
    private var edits: (pitch: RegionBaking.PitchCorrection?, texture: RegionBaking.GrainTexture?) {
        let correction = corrects
            ? RegionBaking.PitchCorrection(strength: Double(strength) / 100, retune: Double(retuneMS) / 1_000,
                                           notes: movedNotes)
            : nil
        let grains = textured
            ? RegionBaking.GrainTexture(size: Double(sizeMS) / 1_000, density: Double(density) / 100,
                                        scatter: Double(scatterMS) / 1_000, pitch: Double(pitch), seed: seed)
            : nil
        return (correction, grains)
    }

    /// The list's moved notes as a bake keeps them, inside the region's original; nil for none.
    private var movedNotes: [RegionBaking.NoteMove]? {
        guard let region, editorSong == documents.songsOpened, editorSource == region.original.media,
              let original = store.project.mediaFile(region.original.media) else { return nil }
        let list = editorNotes.map { RegionBaking.NoteMove(start: $0.start, length: $0.length, cents: Double($0.cents)) }
        return RegionBaking.NoteMove.fitted(list, within: original.frameCount)
    }

    private func move(_ id: EditorNote.ID, to cents: Int) {
        guard let index = editorNotes.firstIndex(where: { $0.id == id }) else { return }
        editorNotes[index].cents = cents
    }

    /// Finds the notes in the region's stretch of its original off the main thread
    /// (`RegionNotes`, as Convert to MIDI hears them). A note the list moved keeps its move when a
    /// note found again overlaps it, the one that overlaps it most; the list as it stands when the
    /// search ends counts, so a move typed meanwhile stays.
    private func findNotes(_ region: AudioRegion) {
        guard let file = store.project.mediaFile(region.original.media), let url = documents.mediaURL(file),
              file.sampleRate > 0 else {
            noteMessage = "The original file is not where the song keeps it; finding notes needs it."
            return
        }
        let offset = region.original.offset, length = region.length, rate = file.sampleRate
        let song = documents.songsOpened
        let concertPitch = store.project.context.concertPitch
        noteMessage = nil
        let id = UUID()
        searchID = id
        finding = Task {
            let reading = Task.detached(priority: .userInitiated) {
                RegionNotes.notes(of: url, offset: offset, length: length, isCancelled: { Task.isCancelled })
            }
            let heard = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            guard searchID == id else { return }
            finding = nil
            searchID = nil
            guard !Task.isCancelled else { return }
            // A trim, source replacement, tuning change or song change during analysis makes
            // these note positions and labels stale. Don't replace the current edit list with them.
            guard song == documents.songsOpened, let current = self.region,
                  current.original.media == file.id, current.original.offset == offset,
                  current.length == length, store.project.mediaFile(file.id) == file,
                  store.project.context.concertPitch == concertPitch else {
                noteMessage = "The audio region or tuning changed. Find Notes again."
                return
            }
            guard let heard else {
                noteMessage = "The file could not be read."
                return
            }
            let previous = editorSong == song && editorSource == file.id ? editorNotes : []
            var kept = previous.filter { $0.cents != 0 }[...]
            editorSong = song
            editorSource = file.id
            editorNotes = heard.notes.map { found in
                let start = offset + Int((found.start * rate).rounded())
                let length = Swift.max(1, Int((found.length * rate).rounded()))
                var cents = 0
                while let first = kept.first, first.start + first.length <= start { kept = kept.dropFirst() }
                if let index = Self.mostOverlapping(kept, start: start, length: length) {
                    cents = kept[index].cents
                    // Transcribed monophonic notes are ordered and disjoint. Earlier candidates
                    // have ended by the next detected note.
                    kept = kept[(index + 1)...]
                }
                return EditorNote(start: start, length: length, seconds: found.start,
                                  name: EditorNote.name(ofHertz: found.hertz, concertPitch: concertPitch), cents: cents)
            }
            noteMessage = heard.notes.isEmpty ? "No notes were heard in this region." : nil
        }
    }

    /// The index of the note in `notes` that overlaps `start ..< start + length` the most; nil
    /// when none overlaps it.
    private static func mostOverlapping(_ notes: ArraySlice<EditorNote>, start: Int, length: Int) -> Int? {
        var best: (index: Int, overlap: Int)?
        for index in notes.indices {
            let note = notes[index]
            if note.start >= start + length { break }
            let overlap = Swift.min(note.start + note.length, start + length) - Swift.max(note.start, start)
            if overlap > 0, overlap > (best?.overlap ?? 0) { best = (index, overlap) }
        }
        return best?.index
    }

    /// A baked region opens with the settings it was baked with.
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let region, let bake = region.bake else { return }
        corrects = bake.pitchCorrection != nil
        if let correction = bake.pitchCorrection {
            editorSong = documents.songsOpened
            editorSource = region.original.media
            strength = Int((correction.strength * 100).rounded())
            retuneMS = Int((correction.retune * 1_000).rounded())
            // The moved notes as the bake keeps them; Find Notes names them again.
            // Times from the region's own start in its original, as Find Notes gives them.
            let rate = store.project.mediaFile(region.original.media)?.sampleRate ?? 0
            let origin = region.original.offset
            let visible = origin..<(origin + region.length)
            editorNotes = (correction.notes ?? []).compactMap { $0.intersection(with: visible) }.map { note in
                EditorNote(start: note.start, length: note.length,
                           seconds: rate > 0 ? Double(note.start - origin) / rate : 0,
                           name: "Moved note", cents: Int(note.cents.rounded()))
            }
        }
        textured = bake.texture != nil
        if let texture = bake.texture {
            sizeMS = Int((texture.size * 1_000).rounded())
            density = Int((texture.density * 100).rounded())
            scatterMS = Int((texture.scatter * 1_000).rounded())
            pitch = Int(texture.pitch.rounded())
            seed = texture.seed
        }
    }

    private func preview() {
        guard !embedded, region != nil else { return }
        stop()
        let flag = BakeCancellation()
        running = flag
        isPreviewing = true
        let (correction, grains) = edits
        let documents = documents, player = engine.preview
        Task {
            let buffer = await documents.pitchTexturePreview(region: regionID, on: trackID, pitch: correction,
                                                             texture: grains, cancellation: flag)
            guard !flag.isCancelled, let buffer else {
                if running === flag { isPreviewing = false }
                return
            }
            previewTake = player.play(buffer)
        }
    }

    private func bake() {
        guard region != nil else { return }
        stop()
        let flag = BakeCancellation()
        running = flag
        isBaking = true
        let (correction, grains) = edits
        let documents = documents
        Task {
            _ = await documents.bakePitchTexture(region: regionID, on: trackID, pitch: correction, texture: grains,
                                                 cancellation: flag)
            if running === flag {
                isBaking = false
                running = nil
            }
        }
    }

    private func revert() {
        guard region != nil else { return }
        stop()
        let documents = documents
        Task { await documents.revertBake(region: regionID, on: trackID) }
    }

    /// Ends a preview, a bake or a search for notes under way; a stopped bake changes nothing.
    private func stop() {
        finding?.cancel()
        finding = nil
        searchID = nil
        running?.cancel()
        running = nil
        isBaking = false
        if isPreviewing, previewTake.map({ engine.preview.isPlaying($0) }) ?? true { engine.preview.stop() }
        isPreviewing = false
        previewTake = nil
    }

    private func close() {
        stop()
        dismiss()
    }
}

/// One row of the pitch editor's list: a note of the region's original, where it sounds in the
/// region, its name as heard, and its move in cents.
private struct EditorNote: Identifiable, Equatable {
    /// Its first frame in the original file.
    var start: Int
    var length: Int
    /// Where it starts, in seconds from the region's start.
    var seconds: Double
    var name: String
    var cents: Int

    var id: Int { start }

    /// The nearest note name to `hertz` at the song's concert pitch, "–" for none.
    static func name(ofHertz hertz: Double, concertPitch: Double) -> String {
        guard hertz.isFinite, hertz > 0, concertPitch.isFinite, concertPitch > 0 else { return "–" }
        let pitch = (69 + 12 * log2(hertz / concertPitch)).rounded()
        guard pitch >= 0, pitch <= 127 else { return "–" }
        return NoteEditing.name(of: Int(pitch))
    }
}


/// Songwriting and vocal tools both lead into the same local, monophonic note editor.
struct VocalNotesPicker: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var track: TrackID? = nil
    var embedded = false
    @State private var openedDocument: Int?

    var body: some View {
        Group {
            if embedded {
                list
            } else {
                NavigationStack {
                    list.toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                        }
                    }
                }
            }
        }
        .onAppear { if openedDocument == nil { openedDocument = store.documentGeneration } }
    }

    private var list: some View {
        let belongsToSong = openedDocument == store.documentGeneration
        let takes = belongsToSong ? VocalNoteSource.takes(in: store.project, only: track) : []
        let generation = openedDocument
        return List {
            EchoelSection("Choose an Audio Take", footer: "Use one sung or played voice at a time. This edits the take locally. It does not create, train, or upload a voice profile.") {
                if openedDocument != nil && !belongsToSong {
                    NoteText("The song changed. Reopen Vocal Notes to choose a take in this song.")
                } else if takes.isEmpty && belongsToSong {
                    NoteText("Record or import audio into the arrangement, then come back here.")
                }
                ForEach(takes) { take in
                    NavigationLink {
                        RegionBakeView(trackID: take.id.track, regionID: take.id.region,
                                       selectedTake: take, selectedDocument: generation, embedded: true)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(take.fileName)
                            Text("\(take.trackName) · Take \(take.ordinal)").font(Theme.Font.caption)
                        }
                        .frame(minHeight: Theme.Size.touch)
                    }
                    .accessibilityHint("Opens Pitch & Texture. Choose Find Notes to analyse this take.")
                }
            }
        }
        .echoelList()
        .navigationTitle("Vocal Notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}
