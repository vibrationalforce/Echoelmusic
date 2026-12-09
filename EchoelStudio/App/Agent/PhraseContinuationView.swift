import EchoelCore
import SwiftUI

struct PhraseContinuationView: View {
    private struct Source: Identifiable {
        let track: TrackID
        let id: ClipID
        let title: String
    }

    @Environment(ProjectStore.self) private var store
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var selectedClip: ClipID?
    @State private var preview: CreativeSongTool.Preview?
    @State private var feedback: String?

    private var sources: [Source] {
        store.project.tracks.filter { $0.kind == .instrument }.flatMap { track in
            track.clips.compactMap { clip in
                guard clip.audio == nil, PhraseContinuation.noteCounts.contains(clip.notes.count) else { return nil }
                return Source(track: track.id, id: clip.id, title: "\(track.name) · \(clip.name)")
            }
        }
    }

    var body: some View {
        Form {
            Section("Source") {
                if sources.isEmpty {
                    Text("Record a MIDI clip with 3 to 512 notes, one at a time, or try the example phrase.")
                } else {
                    Picker("Track and clip", selection: $selectedClip) {
                        Text("Choose a clip").tag(nil as ClipID?)
                        ForEach(sources) { source in Text(source.title).tag(Optional(source.id)) }
                    }
                    Text("Use 3 to 512 notes that play one at a time. Applying the proposal adds a clip at the end of this track.")
                    Button("Suggest a Continuation") {
                        guard let source = sources.first(where: { $0.id == selectedClip }) else { return }
                        propose {
                            try PhraseContinuation.preview(track: source.track, clip: source.id,
                                                          seed: UInt64.random(in: .min ... .max), in: store)
                        }
                    }
                    .disabled(!sources.contains { $0.id == selectedClip })
                }
                Button("Preview Example Phrase") {
                    propose { try CreativeSongTool.examplePhrase(in: store) }
                }
            }
            if let preview {
                Section("Preview") {
                    Text(preview.detail)
                    Button("Apply") {
                        do {
                            try preview.apply(to: store)
                            tell("Clip added.")
                        } catch { tell(String(describing: error)) }
                        self.preview = nil
                    }
                    .disabled(!preview.changesSong)
                    Button("Discard") { self.preview = nil; tell("Preview discarded.") }
                }
            }
            if let feedback { Text(feedback) }
            Button("Undo" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                preview = nil
                store.undo()
                tell("Change undone.")
            }
            .disabled(!store.canUndo)
        }
        .navigationTitle("Continue a MIDI Phrase")
        .onChange(of: selectedClip) { preview = nil; feedback = nil }
        .onChange(of: sources.map(\.id)) {
            if let selectedClip, !sources.contains(where: { $0.id == selectedClip }) { self.selectedClip = nil }
        }
    }

    private func propose(_ makePreview: () throws -> CreativeSongTool.Preview) {
        do {
            let result = try makePreview()
            preview = result
            feedback = nil
            if voiceOver { Theme.Accessibility.announce(Announcement(result.detail, priority: .normal)) }
        } catch { preview = nil; tell(String(describing: error)) }
    }

    private func tell(_ message: String) {
        feedback = message
        if voiceOver { Theme.Accessibility.announce(Announcement(message, priority: .normal)) }
    }
}
