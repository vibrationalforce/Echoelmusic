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
    @State private var sections = [FormRow(name: "Intro", bars: 4), FormRow(name: "Thema", bars: 8)]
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
            Section("Tempo und Tonart") {
                LabeledContent("Starttempo in BPM") {
                    TextField("BPM", text: $tempo).keyboardType(.decimalPad).accessibilityLabel("Starttempo in BPM")
                }
                Picker("Grundton", selection: $root) {
                    ForEach(CompositionPlan.rootNames.indices, id: \.self) { index in
                        Text(CompositionPlan.rootNames[index]).tag(index)
                    }
                }
                Picker("Skala", selection: $scale) {
                    ForEach(Scale.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("Form im Arrangement") {
                LabeledContent("Starttakt") {
                    TextField("Takt", value: $startBar, format: .number.grouping(.never))
                        .keyboardType(.numberPad).accessibilityLabel("Starttakt")
                }
                ForEach($sections) { $row in
                    VStack(alignment: .leading) {
                        TextField("Abschnittsname", text: $row.name).accessibilityLabel("Abschnittsname")
                        Stepper("\(row.bars) Takte", value: $row.bars, in: 1...256)
                            .accessibilityLabel("Dauer von \(row.name)").accessibilityValue("\(row.bars) Takte")
                        Button("Abschnitt entfernen") { [id = row.id] in sections.removeAll { $0.id == id } }
                            .accessibilityLabel("Abschnitt \(row.name) aus dem Entwurf entfernen")
                    }.buttonStyle(.borderless)
                }
                Button("Abschnitt hinzufügen") { sections.append(FormRow(name: "", bars: 4)) }
                    .disabled(sections.count >= 32)
            }
            Section("Spuren im Plan") {
                ForEach($tracks) { $row in
                    VStack(alignment: .leading) {
                        TextField("Spurname", text: $row.name).accessibilityLabel("Spurname im Plan")
                        Picker("Instrument oder Audio", selection: $row.kind) {
                            Text("Synthesizer").tag(CompositionPlan.Part.Kind.synth)
                            Text("Drums").tag(CompositionPlan.Part.Kind.drums)
                            Text("Audio").tag(CompositionPlan.Part.Kind.audio)
                        }
                        Button("Spur aus Entwurf entfernen") { [id = row.id] in tracks.removeAll { $0.id == id } }
                            .accessibilityLabel("Spur \(row.name) aus dem Entwurf entfernen")
                    }.buttonStyle(.borderless)
                }
                Button("Spur zum Entwurf hinzufügen") { tracks.append(TrackRow(name: "", kind: .synth)) }
                    .disabled(tracks.count >= 32)
            }
            Section {
                Button("Plan als Vorschau anzeigen") {
                    do {
                        guard let draft else { throw AgentError.invalid("Gib ein gültiges Tempo ein.") }
                        preview = try draft.preview(in: store)
                        tell("Vorschau bereit.")
                    } catch { preview = nil; tell(String(describing: error)) }
                }
            } footer: {
                Text("Der lokale Planer setzt Formmarken. Passende Spuren werden wiederverwendet, neue Spuren sind leer. Erst Übernehmen ändert den Song.")
            }
            if let preview {
                Section("Vorschau") {
                    Text(preview.detail)
                    Button("Gesamten Plan übernehmen") {
                        do {
                            try preview.apply(to: store)
                            tell("Plan übernommen.")
                        } catch { tell(String(describing: error)) }
                        self.preview = nil
                    }.disabled(!preview.changesSong)
                    Button("Plan verwerfen") { self.preview = nil; tell("Vorschau verworfen.") }
                }
            }
            if let feedback { Text(feedback) }
            Button("Rückgängig" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                preview = nil
                store.undo()
            }.disabled(!store.canUndo)
        }
        .navigationTitle("Kompositionsplan")
        .onChange(of: draft) { preview = nil; feedback = nil }
        .onChange(of: store.documentGeneration) { preview = nil; feedback = nil }
    }

    private func tell(_ text: String) {
        feedback = text
        if voiceOver { AccessibilityNotification.Announcement(text).post() }
    }
}
