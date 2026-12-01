import EchoelCore
import SwiftUI

/// A musician picks an operation, inspects the planned change, then optionally applies it.
struct SongToolsView: View {
    typealias Field = CreativeSongTool.Field
    @Environment(ProjectStore.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var tool = CreativeSongTool.tempo
    @State private var entries: [Field: String] = [:]
    @State private var preview: CreativeSongTool.Preview?
    @State private var feedback: String?

    var body: some View {
        Form {
            Section {
                Picker("Werkzeug", selection: $tool) {
                    ForEach(CreativeSongTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                ForEach(visibleFields, id: \.self) { field in input(field) }
                Button("Vorschau anzeigen") {
                    do {
                        let values = Dictionary(uniqueKeysWithValues: visibleFields.map { ($0, value($0)) })
                        preview = try tool.preview(values, in: store)
                        feedback = nil
                        if voiceOver, let preview { AccessibilityNotification.Announcement(preview.detail).post() }
                    } catch { preview = nil; tell(String(describing: error)) }
                }
            }
            if let preview {
                Section("Vorschau") {
                    Text(preview.detail)
                    if preview.changesSong {
                        Button("Übernehmen", role: tool == .removeTrack ? .destructive : nil) {
                            do {
                                try preview.apply(to: store)
                                tell("Änderung übernommen.")
                            } catch { tell(String(describing: error)) }
                            self.preview = nil
                        }
                    }
                    Button("Verwerfen") { self.preview = nil; tell("Vorschau geschlossen.") }
                }
            }
            if let feedback { Text(feedback) }
            Button("Rückgängig" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                preview = nil
                store.undo()
                tell("Änderung rückgängig gemacht.")
            }.disabled(!store.canUndo)
        }
        .navigationTitle("Songwerkzeuge")
        .onChange(of: tool) { clear() }
        .onChange(of: store.documentGeneration) { clear() }
    }

    private func clear() { entries = [:]; preview = nil; feedback = nil }

    private func tell(_ message: String) {
        feedback = message
        if voiceOver { AccessibilityNotification.Announcement(message).post() }
    }

    private func binding(_ field: Field) -> Binding<String> {
        Binding(get: { value(field) }, set: { entries[field] = $0; preview = nil; feedback = nil })
    }

    @ViewBuilder private func input(_ field: Field) -> some View {
        switch field {
        case .track:
            Picker(field.rawValue, selection: binding(field)) {
                if store.project.tracks.isEmpty && !allowsMaster { Text("Keine Spur vorhanden").tag("") }
                ForEach(Array(store.project.tracks.enumerated()), id: \.element.id) { index, track in
                    Text("\(index + 1) · \(track.name)").tag(String(index + 1))
                }
                if allowsMaster { Text("Master").tag("master") }
            }
        case .kind:
            Picker(field.rawValue, selection: binding(field)) {
                Text("Synthesizer").tag("instrument")
                Text("Drums").tag("drums")
                Text("Audio").tag("audio")
            }
        case .replace:
            Toggle(field.rawValue, isOn: Binding(get: { value(field) == "on" }, set: { binding(field).wrappedValue = $0 ? "on" : "off" }))
        case .mute, .solo:
            Picker(field.rawValue, selection: binding(field)) {
                Text("Beibehalten").tag("")
                Text("Ein").tag("on")
                Text("Aus").tag("off")
            }
        case .sound, .effect, .drum, .root, .scale:
            Picker(field.rawValue, selection: binding(field)) {
                if field == .sound && tool == .addTrack { Text("Standardklang").tag("") }
                ForEach(options(field), id: \.self) { Text($0).tag($0) }
            }
        default:
            VStack(alignment: .leading) {
                Text(field.rawValue)
                TextField(field.rawValue, text: binding(field)).accessibilityLabel(field.rawValue)
            }
        }
    }

    private var visibleFields: [Field] {
        if tool == .addTrack && value(.kind) != "instrument" {
            return tool.fields.filter { $0 != .sound }
        }
        return tool.fields
    }

    private var allowsMaster: Bool { [.mix, .parameter, .automate].contains(tool) }

    private func options(_ field: Field) -> [String] {
        switch field {
        case .sound: InstrumentPreset.all.map(\.name)
        case .effect: StandardEffect.allCases.map(\.title)
        case .drum: DrumLane.standardKit.map(\.name)
        case .root: ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        case .scale: Scale.allCases.map(\.title)
        default: []
        }
    }

    private func value(_ field: Field) -> String {
        if let entry = entries[field] { return entry }
        switch field {
        case .track: return store.project.tracks.isEmpty ? (allowsMaster ? "master" : "") : "1"
        case .kind: return "instrument"
        case .sound where tool == .addTrack: return ""
        case .sound, .effect, .drum, .scale, .root: return options(field).first ?? ""
        case .name: return tool == .addTrack ? "Neue Spur" : ""
        case .bpm: return String(store.project.tempo)
        case .notes: return "C4 1 1, E4 2 1"
        case .pattern: return "X...x...X...x..."
        case .hits: return "5"
        case .steps: return "16"
        case .bar, .bars, .times: return "1"
        case .endBar: return "2"
        case .from: return "-12"
        case .to, .value: return "-6"
        case .parameter: return "volume"
        case .rotation, .curve: return "0"
        default: return ""
        }
    }
}
