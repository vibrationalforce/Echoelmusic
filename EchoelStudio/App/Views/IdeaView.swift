import EchoelCore
import EchoelEngine
import EchoelKernels
import SwiftUI

/// "Idea…" from the Song menu (TH-7, first part): a chord sketch for the song's key, proposed and
/// never written by itself. The page shows the idea's chord names; Another gives the next one; Add
/// to Track puts it on the chosen track as a new clip after its last one, one undo step. No model
/// runs here (`IdeaEngine`), which is why the page says Idea and never AI.
struct IdeaView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            IdeaPage()
                .navigationTitle("Idea")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

/// The page. Reads the song where an edit changes it — its key, meter and tracks — never the clock
/// (Law 6).
private struct IdeaPage: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(\.scenePhase) private var scenePhase
    /// Which idea is shown; Another counts it up.
    @State private var seed: UInt64 = 0
    @State private var choices: [IdeaEngine.Variation] = []
    @State private var comparedShape: IdeaEngine.Request?
    @State private var bars = 4
    @State private var bass = true
    @State private var kickClipID: ClipID?
    @State private var interferencePulse = false
    @ScaledMetric(relativeTo: .body) private var pulseWidth: CGFloat = 88
    /// The track the idea goes to; nil follows the track the keys play.
    @State private var picked: TrackID?
    /// Whether the idea shown was added, for the line under the button.
    @State private var added = false

    private static let barChoices = [2, 4, 8]

    var body: some View {
        let project = store.project
        let playable = project.tracks.filter { (track: Track) -> Bool in
            track.kind == .instrument && PlaySurface.surface(for: track.instrument) == .keys
        }
        let target = playable.first { $0.id == picked } ?? FieldGridView.keysTrack(in: project, engine: engine) ?? playable.first
        let drums = project.tracks.filter { $0.kind == .instrument && $0.instrument.device == .drums }
        let kickClip = kickClipID.flatMap { id in drums.lazy.compactMap { track in
            track.clips.first { $0.id == id }
        }.first }
        let shape = IdeaEngine.Request(context: project.context, meter: project.timeSignature,
                                       bars: bars, seed: 0, bass: bass, interferencePulse: interferencePulse, kickClip: kickClip)
        let sketch = IdeaEngine.propose(shape.withSeed(seed))
        List {
            EchoelSection("Idea \(seed &+ 1)", footer: "A proposal in the song's key, one chord a bar. A seed picks among the chords the key holds; no model runs here. The key, the tempo and the sound stay yours.") {
                chords(of: sketch)
                variationControls(shape: shape, sketch: sketch, target: target)
            }
            EchoelSection("Shape") {
                Picker("Bars", selection: $bars) {
                    ForEach(Self.barChoices, id: \.self) { (count: Int) in Text("\(count)").tag(count) }
                }
                .pickerStyle(.menu)
                Toggle("Bass Line", isOn: $bass)
                    .frame(minHeight: Theme.Size.touch)
                if bass, !drums.allSatisfy({ $0.clips.isEmpty }) {
                    Picker("Bass rhythm", selection: $kickClipID) {
                        Text("Seeded rhythm").tag(nil as ClipID?)
                        ForEach(drums) { track in
                            ForEach(track.clips) { clip in
                                Text(track.name + " · " + clip.name).tag(Optional(clip.id))
                            }
                        }
                    }
                    if let kickClip {
                        if !sketch.isEmpty {
                            kickPreview(sketch.firstBarKicks, meter: project.timeSignature, target: target)
                        }
                        NoteText("Follows the timing and accents of MIDI kick 36 in “\(kickClip.name)”. The clip repeats from the start of the idea.")
                    }
                }
                Toggle("Interference Pulse", isOn: $interferencePulse)
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityHint("Repeats each chord four times per bar with accents from two simulated qubits.")
                if !sketch.firstBarPulses.isEmpty { pulsePreview(sketch.firstBarPulses, on: target) }
            }
            CreativeSketchSection(bars: bars, seed: seed, interferencePulse: interferencePulse)
            EchoelSection("Track", footer: "Add to Track writes the idea as a new clip after the track's last one. Listen, and one Undo takes it back.") {
                destination(playable, target: target, sketch: sketch, in: project)
            }
        }
        .echoelList()
        .onChange(of: seed) { added = false }
        .onChange(of: shape) {
            choices = []
            comparedShape = nil
            added = false
            engine.stopAudition()
        }
        .onChange(of: bars) { added = false }
        .onChange(of: bass) { added = false }
        .onChange(of: kickClipID) { added = false }
        .onChange(of: kickClip?.id) { _, id in if id == nil { kickClipID = nil } }
        .onChange(of: interferencePulse) { added = false }
        .onChange(of: recording.isRecording) { _, active in if active { engine.stopAudition() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { engine.stopAudition() } }
        .onDisappear { engine.stopAudition() }
    }

    private func kickPreview(_ hits: [IdeaEngine.Sketch], meter: TimeSignature, target: Track?) -> some View {
        let page = Array(hits.prefix(16))
        let beatTicks = Double(MusicalTime.ticksPerBeat(meter))
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            NoteText("Bass hits in bar one: \(hits.count). Tap a beat to audition its accent.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: pulseWidth))], alignment: .leading) {
                ForEach(page.indices, id: \.self) { index in
                    let hit = page[index]
                    let beat = NumberText.string(1 + Double(hit.start) / beatTicks, decimalsUpTo: 3)
                    Button("Beat " + beat) {
                        if let target, !recording.isRecording {
                            engine.audition(track: target.id, pitch: hit.pitch, velocity: hit.velocity)
                        }
                    }
                    .accessibilityLabel("Beat \(beat), MIDI note \(hit.pitch), velocity \(hit.velocity)")
                    .disabled(target == nil || recording.isRecording)
                }
            }
            if hits.count > page.count { NoteText("Showing the first \(page.count) hits.") }
        }
    }

    private func pulsePreview(_ notes: [IdeaEngine.Sketch], on target: Track?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            NoteText("Two simulated qubits shape four chord strikes per bar. Tap a first-bar MIDI velocity to hear its accent on one chord tone.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: pulseWidth))], alignment: .leading) {
                ForEach(notes.indices, id: \.self) { index in
                    let note = notes[index]
                    Button {
                        if let target, !recording.isRecording {
                            engine.audition(track: target.id, pitch: note.pitch, velocity: note.velocity)
                        }
                    } label: {
                        Text(String(note.velocity))
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Pulse \(index + 1), velocity \(note.velocity)")
                    .disabled(target == nil || recording.isRecording)
                }
            }
        }
    }

    @ViewBuilder private func chords(of sketch: IdeaEngine.Proposal) -> some View {
        if sketch.isEmpty {
            ForEach(sketch.remarks, id: \.self) { (remark: IdeaEngine.Remark) in
                ParagraphText(remark.sentence)
            }
        } else {
            Text(sketch.chords.map(\.name).joined(separator: "  ·  "))
                .font(Theme.Font.valueLarge)
                .foregroundStyle(Theme.Color.text)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
                .accessibilityLabel(sketch.chords.map(\.spokenName).joined(separator: ", "))
            Button("Another", systemImage: "arrow.triangle.2.circlepath") {
                seed &+= 1
                choices = []
                comparedShape = nil
                engine.stopAudition()
            }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Shows the next idea.")
        }
    }

    @ViewBuilder private func variationControls(shape: IdeaEngine.Request, sketch: IdeaEngine.Proposal,
                                                 target: Track?) -> some View {
        if !sketch.isEmpty {
            Button("Explore Variations", systemImage: "square.grid.2x2") {
                engine.stopAudition()
                choices = IdeaEngine.variations(shape.withSeed(seed))
                comparedShape = shape
            }
            .buttonStyle(EchoelRowButtonStyle())
            .accessibilityHint("Compares up to eight different ideas without changing the song.")
            if comparedShape == shape, !choices.isEmpty {
                NoteText("Choose a variation. Nothing is added until you tap Add to Track.")
                ForEach(choices.indices, id: \.self) { index in
                    let choice = choices[index]
                    Button {
                        engine.stopAudition()
                        seed = choice.seed
                    } label: {
                        Label("Variation \(index + 1): " + choice.proposal.chords.map(\.name).joined(separator: " · "),
                              systemImage: seed == choice.seed ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(EchoelRowButtonStyle())
                    .accessibilityLabel("Variation \(index + 1), " + choice.proposal.chords.map(\.spokenName).joined(separator: ", "))
                    .accessibilityAddTraits(seed == choice.seed ? .isSelected : [])
                }
                if choices.count == 1 {
                    NoteText("No different variation was found within this search. Try another shape.")
                }
                if let note = sketch.notes.first {
                    Button("Hear First Note", systemImage: "speaker.wave.2") {
                        if let target, !recording.isRecording {
                            engine.audition(track: target.id, pitch: note.pitch, velocity: note.velocity)
                        }
                    }
                    .buttonStyle(EchoelRowButtonStyle())
                    .disabled(target == nil || recording.isRecording)
                    .accessibilityHint("Auditions one note, not the complete idea.")
                }
            }
        }
    }

    @ViewBuilder private func destination(_ playable: [Track], target: Track?, sketch: IdeaEngine.Proposal,
                                          in project: Project) -> some View {
        if let target {
            Picker("Add To", selection: Binding(get: { TrackID?.some(target.id) }, set: { picked = $0 })) {
                ForEach(playable, id: \.id) { (track: Track) in
                    Text(track.name).tag(TrackID?.some(track.id))
                }
            }
            .pickerStyle(.menu)
            Button("Add to Track", systemImage: "plus") { add(sketch, to: target, in: project) }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(sketch.isEmpty)
                .accessibilityHint("Writes the idea to the track as a new clip.")
            if added {
                NoteText("Added to “\(target.name)”.")
            } else if !sketch.isEmpty {
                NoteText("Goes to bar \(Self.bar(for: target, in: project)) of “\(target.name)”.")
            }
        } else {
            ParagraphText("Add an instrument track that is played on keys first: an idea needs a track to go to.")
        }
    }

    private func add(_ sketch: IdeaEngine.Proposal, to target: Track, in project: Project) {
        let commands = sketch.commands(on: target.id, in: project)
        guard !commands.isEmpty else { return }
        if documents.attempt(commands, title: "Idea") {
            added = true
            Theme.Accessibility.announce(Announcement("Idea added to \(target.name)", priority: .normal))
        }
    }

    /// The bar, counted from 1, the idea would start on.
    private static func bar(for target: Track, in project: Project) -> Int {
        let barTicks = MusicalTime.ticksPerBar(project.timeSignature)
        guard barTicks > 0 else { return 1 }
        return Int(IdeaEngine.firstFreeBar(on: target, barTicks: barTicks) / barTicks) + 1
    }
}

/// An explicit, checked proposal for a beginner-friendly four-part sketch. The same offline
/// renderer as export makes a bounded isolated audition; the existing PreviewPlayer plays it.
private struct CreativeSketchSection: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    @State private var feel = CreativePhrase.Feel.balanced
    @State private var fieldEnabled = false
    @State private var fieldDistance = 30
    @State private var fieldSpread = 60
    @State private var fieldInterval = 4
    @State private var fallback = CreativeSketch.KeyChoice.major
    @State private var preview: CreativeSketch.Proposal?
    @State private var feedback: String?
    @State private var variation: UInt64 = 0
    @State private var auditionGeneration: UInt64 = 0
    @State private var isRendering = false
    @State private var auditionTask: Task<Void, Never>?
    @State private var take: UInt64?
    let bars: Int
    let seed: UInt64
    let interferencePulse: Bool

    private var canListen: Bool {
        !recording.isRecording && !streaming.isOn && !engine.isPlaying && scenePhase == .active
    }

    var body: some View {
        EchoelSection("Creative Sketch", footer: "Create editable tracks after the existing arrangement. Field mode splits the lead into two independently delayed paths. Listen to the first 12 seconds, then add the tracks with one Undo.") {
            Picker("Rhythm Feel", selection: $feel) {
                ForEach(CreativePhrase.Feel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            if store.project.context.scale == .chromatic {
                Picker("Sketch Scale", selection: $fallback) {
                    ForEach(CreativeSketch.KeyChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                NoteText("Uses the song's root with this scale for the sketch only. The song stays chromatic.")
            }
            Toggle("Field Study", isOn: $fieldEnabled)
                .accessibilityHint("Refines the lead melody and calculates two virtual receiver delays.")
            if fieldEnabled { fieldControls }
            Button("Preview Sketch") { propose(next: false) }
                .buttonStyle(EchoelRowButtonStyle())
                .disabled(recording.isRecording)
            if let preview { previewControls(preview) }
            if let feedback { NoteText(feedback) }
        }
        .onChange(of: bars) { invalidate() }
        .onChange(of: seed) { invalidate() }
        .onChange(of: feel) { invalidate() }
        .onChange(of: fieldEnabled) { invalidate() }
        .onChange(of: fieldDistance) { invalidate() }
        .onChange(of: fieldSpread) { invalidate() }
        .onChange(of: fieldInterval) { invalidate() }
        .onChange(of: fallback) { invalidate() }
        .onChange(of: interferencePulse) { invalidate() }
        .onChange(of: store.documentGeneration) { invalidate() }
        .onChange(of: store.project.context) { invalidate() }
        .onChange(of: canListen) { _, allowed in if !allowed { stopListening() } }
        .onDisappear { invalidate() }
    }

    private var fieldControls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Picker("Virtual Distance", selection: $fieldDistance) {
                ForEach([10, 30, 60], id: \.self) { Text("\($0) m").tag($0) }
            }
            Picker("Left minus Right Arrival", selection: $fieldSpread) {
                ForEach([-120, -60, 0, 60, 120], id: \.self) { Text("\($0) ms").tag($0) }
            }
            Picker("Melody Movement", selection: $fieldInterval) {
                Text("Close").tag(2)
                Text("Balanced").tag(4)
                Text("Wide").tag(7)
            }
            NoteText("A local, bounded simulation proposes a melody and two delay paths. Not measured room acoustics. The preview reports the attainable difference.")
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder private func previewControls(_ proposal: CreativeSketch.Proposal) -> some View {
        NoteText(proposal.detail)
        Button("Another Sketch") { propose(next: true) }
            .disabled(recording.isRecording)
        Button(isRendering ? "Preparing Audio…" : "Listen to Sketch") { listen(proposal) }
            .disabled(!canListen || isRendering)
        if take != nil || isRendering {
            Button("Stop Listening") { stopListening() }
        }
        if !canListen { NoteText("Stop playback, recording or streaming to listen to the isolated sketch.") }
        Button(fieldEnabled ? "Add Five Tracks" : "Add Four Tracks") {
            stopListening()
            do {
                try proposal.apply(to: store)
                feedback = "Sketch added. Play the arrangement to hear it; Undo removes the entire sketch."
            } catch { feedback = error.localizedDescription }
            preview = nil
        }
        .buttonStyle(EchoelRowButtonStyle())
        .disabled(recording.isRecording)
        Button("Discard Preview") { invalidate() }
    }

    private func propose(next: Bool) {
        stopListening()
        if next { variation &+= 1 } else { variation = 0 }
        feedback = nil
        do {
            if fieldEnabled {
                preview = try CreativeFieldSketch.preview(in: store, bars: bars, seed: seed &+ variation,
                    feel: feel, fallback: fallback, interferencePulse: interferencePulse,
                    distance: Double(fieldDistance), targetSeconds: Double(fieldSpread) / 1000,
                    targetInterval: Double(fieldInterval))
            } else {
                preview = try CreativeSketch.preview(in: store, bars: bars, seed: seed &+ variation, feel: feel,
                                                     fallback: fallback, interferencePulse: interferencePulse)
            }
        } catch { preview = nil; feedback = error.localizedDescription }
    }

    private func listen(_ proposal: CreativeSketch.Proposal) {
        guard canListen, !isRendering, engine.canPlay() else { return }
        stopListening()
        feedback = nil
        let generation = auditionGeneration
        let song = proposal.isolatedSong
        isRendering = true
        // One shared worker serializes auditions, including across sheet dismiss/reopen cycles.
        // Cancelled or stale generations never publish audio.
        auditionTask = Task { @MainActor in
            let buffer = await SketchAudition.worker.render(song)
            guard !Task.isCancelled, auditionGeneration == generation else { return }
            auditionTask = nil
            isRendering = false
            guard canListen else { return }
            guard let buffer else { feedback = "The sketch could not be rendered."; return }
            engine.stopAudition()
            take = engine.preview.play(buffer)
        }
    }

    private func stopListening() {
        auditionGeneration &+= 1
        auditionTask?.cancel()
        auditionTask = nil
        isRendering = false
        if let take, engine.preview.isPlaying(take) { engine.preview.stop() }
        take = nil
    }

    private func invalidate() {
        stopListening()
        preview = nil
        feedback = nil
        variation = 0
    }
}
