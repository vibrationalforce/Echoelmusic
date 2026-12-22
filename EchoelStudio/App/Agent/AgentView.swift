import EchoelCore
import SwiftUI

struct AgentView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        VoiceStudioView()
                    } label: {
                        Label("Voice & Melody", systemImage: "waveform.and.mic")
                            .frame(minHeight: 44)
                    }
                } footer: {
                    Text("Speak a direction or hum one line. Review the MIDI, body mapping and 3D position together.")
                }
                #if canImport(FoundationModels)
                if #available(iOS 26.0, *) {
                    Section {
                        NavigationLink("Ask EchoelAI") { EchoelAILanguageView() }
                    } footer: {
                        Text("Propose a song change with the on-device language model and review it before applying.")
                    }
                }
                #endif
                Section {
                    NavigationLink("Continue a MIDI Phrase") { PhraseContinuationView() }
                } footer: {
                    Text("The phrase model learns from the notes in your selected MIDI clip. It runs on this device.")
                }
                Section("Film") {
                    NavigationLink("Film Director") { FilmDirectorView() }
                }
                Section("Rule-Based Tools") {
                    NavigationLink("Composition Plan") { CompositionPlanView(project: store.project) }
                    NavigationLink("Song Tools") { SongToolsView() }
                }
            }
            .navigationTitle("EchoelAI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .id(store.documentGeneration)
    }
}
