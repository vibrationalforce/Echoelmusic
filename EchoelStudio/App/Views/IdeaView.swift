import EchoelCore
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
        let sketch = IdeaEngine.propose(IdeaEngine.Request(context: project.context, meter: project.timeSignature,
                                                           bars: bars, seed: seed, bass: bass, interferencePulse: interferencePulse, kickClip: kickClip))
        List {
            EchoelSection("Idea \(seed &+ 1)", footer: "A proposal in the song's key, one chord a bar. A seed picks among the chords the key holds; no model runs here. The key, the tempo and the sound stay yours.") {
                chords(of: sketch)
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
            EchoelSection("Track", footer: "Add to Track writes the idea as a new clip after the track's last one. Listen, and one Undo takes it back.") {
                destination(playable, target: target, sketch: sketch, in: project)
            }
        }
        .echoelList()
        .onChange(of: seed) { added = false }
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
            Button("Another", systemImage: "arrow.triangle.2.circlepath") { seed &+= 1 }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityHint("Shows the next idea.")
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
