import EchoelCore
import SwiftUI

struct AgentView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @Environment(StudioRouter.self) private var router
    @State private var destination: AssistantRoute?

    var body: some View {
        NavigationStack {
            Group {
                if let file = Bundle.main.url(forResource: "EchoelAssistant", withExtension: "html") {
                    AssistantHome(file: file, route: open)
                } else {
                    List {
                        Button("Make music") { open(.music) }
                        Button("Watch streams") { open(.watch) }
                        Button("Set up a broadcast") { open(.stage) }
                        Button("Nearby Jam") { open(.collab) }
                        Button("Purchases and access") { open(.purchase) }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    #if canImport(FoundationModels)
                    if #available(iOS 26.0, *), OnDeviceModel.status.isAvailable {
                        NavigationLink {
                            EchoelAILanguageView()
                        } label: {
                            Text("Ask EchoelAI").frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .accessibilityHint("Describe a song change and review it before applying.")
                        .accessibilityIdentifier("studio.echoelAI.direct")
                    }
                    #endif
                    NavigationLink {
                        SongToolsView()
                    } label: {
                        Text("Song Tools").frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .accessibilityHint("Choose and preview a change without a language model.")
                    .accessibilityIdentifier("studio.echoelAI.tools")
                }
                .buttonStyle(.bordered)
                .padding(.horizontal)
                .padding(.vertical, 4)
                .background(.bar)
            }
            .navigationTitle("EchoelAI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        StudioBrowserView()
                    } label: {
                        Label("Browser & Streams", systemImage: "globe")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Browser & Streams")
                    .accessibilityIdentifier("studio.echoelAI.browser")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .navigationDestination(item: $destination) { task in
                switch task {
                case .music: musicTools.navigationTitle("Make music")
                case .watch: AssistantMonitorView()
                case .rehearsal: CreatorRehearsalView()
                case .film: FilmDirectorView()
                case .stage, .collab, .purchase: EmptyView()
                }
            }
        }
        .id(store.documentGeneration)
    }

    private func open(_ task: AssistantRoute) {
        switch task {
        case .stage: router.sheet = .streaming
        case .collab: router.sheet = .jam
        case .purchase: router.sheet = .store
        case .music, .watch, .rehearsal, .film: destination = task
        }
    }

    private var musicTools: some View {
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
                NavigationLink("Voice & Melody") { VoiceStudioView() }
                    .accessibilityIdentifier("studio.echoelAI.voice")
                    .accessibilityHint("Speak a direction or hum a melody. Review the notes before applying.")
                NavigationLink("Continue a MIDI Phrase") { PhraseContinuationView() }
            } footer: {
                Text("The phrase model learns from the notes in your selected MIDI clip. It runs on this device.")
            }
            Section("Film") {
                NavigationLink("Film Director") { FilmDirectorView() }
                NavigationLink("Beat Reels") { ReelStudioView(initial: ReelRequest()) }
                    .accessibilityIdentifier("studio.echoelAI.reels")
                    .accessibilityHint("Review beat cuts, lyrics and opening lines before rendering on this device.")
            }
            Section("Rule-Based Tools") {
                NavigationLink("Composition Plan") { CompositionPlanView(project: store.project) }
                NavigationLink("Genesis") { GenesisPage().navigationTitle("Genesis") }
                NavigationLink("Song Tools") { SongToolsView() }
            }
        }
    }
}
