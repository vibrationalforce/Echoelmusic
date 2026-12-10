import EchoelCore
import SwiftUI

struct CompositionPlanView: View {
    private struct FormRow: Identifiable {
        let id = UUID()
        var name: String
        var bars: Int
    }
    private struct TrackRow: Identifiable {
        let id = UUID()
        var name: String
        var kind: CompositionPlan.Part.Kind
    }

    @Environment(ProjectStore.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var tempo: String
    @State private var root: Int
    @State private var scale: Scale
    @State private var startBar = 1
    @State private var sections = [FormRow(name: "Intro", bars: 4), FormRow(name: "Theme", bars: 4)]
    @State private var tracks = [TrackRow(name: "Bass", kind: .synth), TrackRow(name: "Drums", kind: .drums)]
    @State private var preview: CreativeSongTool.Preview?
    @State private var feedback: String?

    init(project: Project) {
        _tempo = State(initialValue: String(project.tempo))
        _root = State(initialValue: project.context.root)
        _scale = State(initialValue: project.context.scale)
    }

    private var draft: CompositionPlan? {
        guard let bpm = Double(tempo.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")) else { return nil }
        return CompositionPlan(bpm: bpm, root: root, scale: scale, startBar: startBar,
                               sections: sections.map { .init($0.name, bars: $0.bars) },
                               parts: tracks.map { .init($0.name, kind: $0.kind) })
    }

    var body: some View {
        Form {
            Section("Tempo and Key") {
                LabeledContent("Starting tempo in BPM") {
                    TextField("BPM", text: $tempo).keyboardType(.decimalPad).accessibilityLabel("Starting tempo in BPM")
                }
                Picker("Root", selection: $root) {
                    ForEach(CompositionPlan.rootNames.indices, id: \.self) { index in
                        Text(CompositionPlan.rootNames[index]).tag(index)
                    }
                }
                Picker("Scale", selection: $scale) {
                    ForEach(Scale.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("Arrangement Sections") {
                LabeledContent("Start bar") {
                    TextField("Bar", value: $startBar, format: .number.grouping(.never))
                        .keyboardType(.numberPad).accessibilityLabel("Start bar")
                }
                ForEach($sections) { $row in
                    VStack(alignment: .leading) {
                        TextField("Section name", text: $row.name).accessibilityLabel("Section name")
                        Stepper("Bars · \(row.bars)", value: $row.bars, in: 1...256)
                            .accessibilityLabel("Length of \(row.name)").accessibilityValue(Text(verbatim: String(row.bars)))
                        Button("Remove Section") { [id = row.id] in sections.removeAll { $0.id == id } }
                            .accessibilityLabel("Remove \(row.name) from the plan")
                    }.buttonStyle(.borderless)
                }
                Button("Add Section") { sections.append(FormRow(name: "", bars: 4)) }
                    .disabled(sections.count >= 32)
            }
            Section("Planned Tracks") {
                ForEach($tracks) { $row in
                    VStack(alignment: .leading) {
                        TextField("Track name", text: $row.name).accessibilityLabel("Planned track name")
                        Picker("Track type", selection: $row.kind) {
                            Text("Synthesizer").tag(CompositionPlan.Part.Kind.synth)
                            Text("Drums").tag(CompositionPlan.Part.Kind.drums)
                            Text("Audio").tag(CompositionPlan.Part.Kind.audio)
                        }
                        Button("Remove from Plan") { [id = row.id] in tracks.removeAll { $0.id == id } }
                            .accessibilityLabel("Remove track \(row.name) from the plan")
                    }.buttonStyle(.borderless)
                }
                Button("Add Track to Plan") { tracks.append(TrackRow(name: "", kind: .synth)) }
                    .disabled(tracks.count >= 32)
            }
            Section {
                Button("Preview Plan") {
                    do {
                        guard let draft else { throw AgentError.invalid("Enter a valid tempo.") }
                        preview = try draft.preview(in: store)
                        tell("Preview ready.")
                    } catch { preview = nil; tell(String(describing: error)) }
                }
            } footer: {
                Text("Applying the plan adds section markers, reuses matching tracks and creates any new tracks empty.")
            }
            if let preview {
                Section("Preview") {
                    Text(preview.detail)
                    Button("Apply Plan") {
                        do {
                            try preview.apply(to: store)
                            tell("Plan applied.")
                        } catch { tell(String(describing: error)) }
                        self.preview = nil
                    }.disabled(!preview.changesSong)
                    Button("Discard Plan") { self.preview = nil; tell("Preview discarded.") }
                }
            }
            if let feedback { Text(feedback) }
            Button("Undo" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                preview = nil
                store.undo()
            }.disabled(!store.canUndo)
        }
        .navigationTitle("Composition Plan")
        .onChange(of: draft) { preview = nil; feedback = nil }
        .onChange(of: store.documentGeneration) { preview = nil; feedback = nil }
    }

    private func tell(_ text: String) {
        feedback = text
        if voiceOver { Theme.Accessibility.announce(Announcement(text, priority: .normal)) }
    }
}
