import EchoelCore
import SwiftUI

/// Shared by Notes and Steps. The editor owns the destination; it opens on the same clip
/// for its first preview, subsequent variations, linked uses, undo, and MIDI handoff.
struct ClipCompositionView: View {
    let target: ClipComposition.Target
    let audition: ((Int, Int) -> Void)?
    @Environment(ProjectStore.self) private var store
    @State private var styleID: String?
    @State private var laneIndex: Int?
    @State private var variation: UInt64 = 0
    @State private var phraseTranspose = 0
    @State private var phraseVelocity = 100
    @State private var phraseReversed = false
    @State private var phraseSpeed: ClipComposition.PhraseSpeed = .normal
    @State private var proposal: ClipComposition.Preview?
    @State private var message: String?

    private let library = StyleLibrary.standard

    var body: some View {
        Group {
            if let (track, clip) = target.resolve(in: store) {
                tools(for: track, clip: clip)
            } else {
                Text("This note clip is no longer open.")
            }
        }
        .navigationTitle("Composition Tools")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .bottomBar)
    }

    private func tools(for track: Track, clip: Clip) -> some View {
        let kit = track.instrument.device == .drums
        let start = target.cell?.range(in: clip, step: target.step)?.lowerBound ?? 0
        let meter = store.project.clipMeter(clip.id).signature(at: start)
        let defaultStyle = kit ? library.guides.first { guide in
            guide.meter.signature == meter && guide.drums?.lanes.contains { $0.note != nil } == true
        }?.id : nil
        let chosen = styleID ?? defaultStyle ?? ""
        let style = library.guide(chosen)
        return List {
            EchoelSection(clip.name, footer: kit ? nil : "The style supplies its first supported scale for this clip edit. The song keeps its key and meter.") {
                LabeledContent("Track", value: track.name)
                if let cell = target.cell {
                    LabeledContent("Selected step", value: "MIDI \(cell.pitch) · tick \(start)")
                } else if !target.selection.isEmpty {
                    LabeledContent("Selected notes", value: "\(target.selection.count)")
                }
                Picker("Style", selection: Binding(get: { chosen }, set: { selectStyle($0) })) {
                    Text(kit ? "Choose a style" : "Song key").tag("")
                    ForEach(library.guides) { Text($0.name).tag($0.id) }
                }
                NavigationLink("Browse Styles and Song Settings") {
                    StyleListPage().navigationTitle("Song Styles")
                }
            }
            if !kit {
                EchoelSection("Harmony and melody") {
                    Button("Preview Next Chord") { preview(.nextChord(variation: variation), style: style, vary: true) }
                    Button("Preview Pitch Variation") { preview(.pitches(seed: variation), style: style, vary: true) }
                        .disabled(clip.notes.isEmpty)
                    Button("Preview Bass from Clip Chords") { preview(.chordBass, style: style) }
                        .disabled(clip.notes.isEmpty)
                }
            }
            EchoelSection("Interference accents", footer: "Four simulated two-qubit accents per bar. Applies to selected notes or an inspected step, otherwise to the entire clip.") {
                Button("Preview Interference Accents") { preview(.interferenceAccents(seed: variation), style: nil, vary: true) }
                    .disabled(clip.notes.isEmpty)
            }
            phraseSection(for: track, clip: clip)
            EchoelSection("Phrase continuation", footer: "Learns from the whole clip’s 3–512 monophonic notes. Apply adds a new clip at the end of this track.") {
                Button("Preview Phrase Continuation") { preview(.continuation(seed: variation), style: nil, vary: true) }
                    .disabled(!PhraseContinuation.noteCounts.contains(clip.notes.count))
            }
            if let style { drumSection(style) }
            if let proposal { previewSection(proposal) }
            if let message { EchoelSection { Text(message) } }
            EchoelSection {
                Button(store.undoTitle.map { "Undo \($0)" } ?? "Undo") {
                    reset()
                    store.undo()
                }
                .disabled(!store.canUndo)
                ClipMIDIShareButton(clip: clip, project: store.project)
            }
        }
        .echoelList()
    }

    /// Phrase controls live in the regular Compose surface; preview becomes a canonical clip
    /// only after Apply. Every changed setting invalidates the previously checked proposal.
    private func phraseSection(for track: Track, clip: Clip) -> some View {
        let fixedPads = track.instrument.device == .drums ||
            (track.instrument.device == .sampler && track.instrument.slices != nil)
        return EchoelSection("Phrase variation", footer:
            "Create an editable MIDI clip after the track's last placement. Tempo follows the song; speed changes note timing, not the global BPM. Preview, Apply and Undo use the normal song commands.") {
            if !fixedPads {
                Stepper("Transpose: \(phraseTranspose) semitones",
                        value: Binding(get: { phraseTranspose }, set: { phraseTranspose = $0; reset() }),
                        in: -24...24)
            } else {
                Text("Drum and sliced-sample pad notes stay fixed.").font(.caption)
            }
            Picker("Phrase speed", selection: Binding(get: { phraseSpeed }, set: { phraseSpeed = $0; reset() })) {
                ForEach(ClipComposition.PhraseSpeed.allCases, id: \.self) { speed in
                    Text(speed.rawValue).tag(speed)
                }
            }
            Stepper("Velocity: \(phraseVelocity)%",
                    value: Binding(get: { phraseVelocity }, set: { phraseVelocity = $0; reset() }),
                    in: 25...200, step: 5)
            Toggle("Reverse note order", isOn: Binding(get: { phraseReversed },
                                                        set: { phraseReversed = $0; reset() }))
                .disabled(!clip.controls.isEmpty)
            if !clip.controls.isEmpty {
                Text("Reverse is disabled while this clip contains MIDI controllers or sustain.")
                    .font(.caption)
            }
            Button("Preview Phrase Variation") {
                preview(.phraseVariation(semitones: fixedPads ? 0 : phraseTranspose,
                                         velocityPercent: phraseVelocity, reverse: phraseReversed,
                                         speed: phraseSpeed), style: nil)
            }
            .disabled(clip.notes.isEmpty)
            .accessibilityIdentifier("clip.compose.phraseVariation")
        }
    }

    private func previewSection(_ proposal: ClipComposition.Preview) -> some View {
        EchoelSection("Preview") {
            Text(proposal.edit.detail)
            NavigationLink("Inspect note events (\(proposal.notes.count))") {
                List(proposal.notes) { note in
                    let title = "\(NoteEditing.name(of: note.pitch)) · MIDI \(note.pitch)"
                    let timing = "Tick \(note.start) · length \(note.length) · velocity \(note.velocity)"
                    if let audition {
                        Button { audition(note.pitch, note.velocity) } label: { LabeledContent(title, value: timing) }
                            .accessibilityHint("Hear this pitch and velocity.")
                    } else {
                        LabeledContent(title, value: timing)
                    }
                }
                .echoelList()
                .navigationTitle("Note events")
            }
            Button(proposal.addsClip ? "Add Previewed Clip" : "Apply to Clip") { apply(proposal) }
                .accessibilityIdentifier("clip.compose.apply")
            Button("Discard Preview") { reset() }
        }
    }

    @ViewBuilder private func drumSection(_ style: StyleGuide) -> some View {
        let lanes = style.drums?.lanes ?? []
        let indices = lanes.indices.filter { lanes[$0].note != nil }
        if let first = indices.first {
            let preferred = indices.first { lanes[$0].note == target.cell?.pitch } ?? first
            let index = laneIndex.flatMap { indices.contains($0) ? $0 : nil } ?? preferred
            EchoelSection("Style drum lane", footer: target.cell == nil
                ? "Fills empty hits in one pass from the clip start, on the template lane’s MIDI pitch."
                : "Writes this rhythm on the selected step’s pitch, starting at that step. Occupied hits stay as played.") {
                Picker("Template lane", selection: Binding(get: { index }, set: { laneIndex = $0; reset() })) {
                    ForEach(indices, id: \.self) { Text(lanes[$0].name).tag($0) }
                }
                Text(lanes[index].steps).font(.body.monospaced())
                    .accessibilityLabel("Pattern, \(lanes[index].steps)")
                Button("Preview Drum Lane") { preview(.drumLane(index: index), style: style) }
            }
        } else {
            EchoelSection("Style drum lane") { Text("This style has no MIDI drum pattern.") }
        }
    }

    private func selectStyle(_ id: String) {
        styleID = id
        laneIndex = nil
        variation = 0
        reset()
    }

    private func reset() {
        proposal = nil
        message = nil
    }

    private func preview(_ action: ClipComposition.Action, style: StyleGuide?, vary: Bool = false) {
        reset()
        if vary { variation &+= 1 }
        do {
            proposal = try ClipComposition.preview(action, style: style, target: target, in: store)
        } catch { message = String(describing: error) }
    }

    private func apply(_ draft: ClipComposition.Preview) {
        reset()
        do {
            try draft.edit.apply(to: store)
            message = draft.addsClip ? "Previewed clip added to this track." : "Applied to clip."
        } catch { message = String(describing: error) }
    }
}
