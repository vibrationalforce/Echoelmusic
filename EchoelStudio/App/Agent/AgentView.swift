import EchoelCore
import SwiftUI

struct AgentView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(OnDeviceModel.status.sentence)
                        .accessibilityIdentifier("studio.echoelAI.status")
                    #if canImport(FoundationModels)
                    if #available(iOS 26.0, *) {
                        NavigationLink("Ask EchoelAI") { EchoelAILanguageView() }
                            .accessibilityIdentifier("studio.echoelAI.ask")
                    }
                    #endif
                } header: {
                    Text("On-device assistant")
                } footer: {
                    Text("Review song changes before applying. Composition Plan and Song Tools below work without the language model.")
                }
                Section {
                    NavigationLink("Continue a MIDI Phrase") { PhraseContinuationView() }
                } footer: {
                    Text("The phrase model learns from the notes in your selected MIDI clip. It runs on this device.")
                }
                Section("Live performance") {
                    NavigationLink("Rehearse a stream") { CreatorRehearsalView() }
                        .accessibilityIdentifier("studio.echoelAI.rehearsal")
                    StreamMonitorShare()
                }
                Section("Film") {
                    NavigationLink("Film Director") { FilmDirectorView() }
                }
                Section("Rule-Based Tools") {
                    NavigationLink("Composition Plan") { CompositionPlanView(project: store.project) }
                    NavigationLink("Genesis") { GenesisPage().navigationTitle("Genesis") }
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
