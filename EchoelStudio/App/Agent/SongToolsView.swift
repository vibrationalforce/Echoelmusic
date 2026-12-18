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
                Picker("Tool", selection: $tool) {
                    ForEach(CreativeSongTool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                ForEach(visibleFields, id: \.self) { field in input(field) }
                Button("Preview") {
                    do {
                        var values = Dictionary(uniqueKeysWithValues: visibleFields.map { ($0, value($0)) })
                        if let selected = values[.track], selected != "master" {
                            guard let index = store.project.tracks.firstIndex(where: { $0.id.description == selected }) else {
                                throw AgentError.invalid("Choose a track in this song.")
                            }
                            values[.track] = String(index + 1)
                        }
                        preview = try tool.preview(values, in: store)
                        feedback = nil
                        if voiceOver, let preview { Theme.Accessibility.announce(Announcement(preview.detail, priority: .normal)) }
                    } catch { preview = nil; tell(String(describing: error)) }
                }
            }
            if let preview {
                Section("Preview") {
                    Text(preview.detail)
                    if preview.changesSong {
                        ApplySongPreview(confirm: tool.requiresConfirmation(for: preview, entries: entries)) {
                            do {
                                try preview.apply(to: store)
                                tell("Change applied.")
                            } catch { tell(String(describing: error)) }
                            self.preview = nil
                        }
                    }
                    Button("Discard") { self.preview = nil; tell("Preview closed.") }
                }
            }
            if let feedback { Text(feedback) }
            Button("Undo" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                preview = nil
                store.undo()
                tell("Change undone.")
            }.disabled(!store.canUndo)
        }
        .navigationTitle("Song Tools")
        .onChange(of: tool) { clear() }
        .onChange(of: store.documentGeneration) { clear() }
    }

    private func clear() { entries = [:]; preview = nil; feedback = nil }

    private func tell(_ message: String) {
        feedback = message
        if voiceOver { Theme.Accessibility.announce(Announcement(message, priority: .normal)) }
    }

    private func binding(_ field: Field) -> Binding<String> {
        Binding(get: { value(field) }, set: { entries[field] = $0; preview = nil; feedback = nil })
    }

    @ViewBuilder private func input(_ field: Field) -> some View {
        switch field {
        case .tuningRequest:
            TextField(field.rawValue, text: binding(field))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Text(EchoelAIRequest.tuningExamples).font(.footnote)
        case .track:
            Picker(field.rawValue, selection: binding(field)) {
                Text("Choose a track").tag("")
                ForEach(Array(store.project.tracks.enumerated()), id: \.element.id) { index, track in
                    Text("\(index + 1) · \(track.name)").tag(track.id.description)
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
                Text("Keep current setting").tag("")
                Text("On").tag("on")
                Text("Off").tag("off")
            }
        case .sound, .effect, .drum, .root, .scale:
            Picker(field.rawValue, selection: binding(field)) {
                if field == .sound && tool == .addTrack { Text("Default sound").tag("") }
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
        case .kind: return "instrument"
        case .sound where tool == .addTrack: return ""
        case .sound, .effect, .drum, .scale, .root: return options(field).first ?? ""
        case .name: return tool == .addTrack ? "New Track" : ""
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

/// Keep the current preview on cancellation. The preview checks the document and
/// original song again on the final tap, including changes while this dialog was open.
struct ApplySongPreview: View {
    let confirm: Bool
    let apply: () -> Void
    @State private var asking = false

    var body: some View {
        if confirm {
            Button("Review and Apply…") { asking = true }
                .accessibilityHint("Asks before removing or replacing song content.")
                .confirmationDialog("Apply the changes in this preview?", isPresented: $asking, titleVisibility: .visible) {
                    Button("Apply Changes", role: .destructive, action: apply)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This can remove or replace song content. You can undo the changes together.")
                }
        } else {
            Button("Apply", action: apply)
        }
    }
}
