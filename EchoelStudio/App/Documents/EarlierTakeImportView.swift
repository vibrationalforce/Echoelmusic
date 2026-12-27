import EchoelCore
import SwiftUI
import UniformTypeIdentifiers

struct EarlierTakeImportView: View {
    @Environment(DocumentController.self) private var documents
    @Environment(RecordController.self) private var recording
    @Environment(AudioEngine.self) private var engine
    private var canSwitch: Bool {
        !recording.isRecording && !recording.isCommitting && !engine.liveSet.busy
    }
    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var busy = false
    @State private var preview: LegacySharedTake?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                EchoelSection("Shared take") {
                    Text("Choose a .echoel.json file shared from Echoelmusic 10.79 to review its notes and settings.")
                    Button("Choose File…") { choosing = true }
                }
                if let preview {
                    EchoelSection(preview.project.name) {
                        Text(preview.report).textSelection(.enabled)
                        if !canSwitch || documents.packageIsBusy {
                            Text("Finish recording or saving before opening another song.")
                        }
                        Button("Save as New Studio Song") {
                            busy = true
                            Task {
                                do {
                                    try await documents.importEarlierTake(preview) { canSwitch }
                                    dismiss()
                                } catch {
                                    problem = error.localizedDescription
                                }
                                busy = false
                            }
                        }
                        .disabled(!canSwitch || documents.packageIsBusy)
                    }
                }
                if busy { ProgressView() }
                if let problem { Text(problem) }
            }
            .echoelList()
            .disabled(busy)
            .navigationTitle("Import Earlier Take")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.json]) { result in
                guard case let .success(url) = result else {
                    if case let .failure(error) = result, (error as NSError).code != NSUserCancelledError { problem = error.localizedDescription }
                    return
                }
                busy = true
                problem = nil
                preview = nil
                Task {
                    do {
                        preview = try await Task.detached(priority: .userInitiated) {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            return try LegacySharedTake(contentsOf: url)
                        }.value
                    } catch {
                        problem = error.localizedDescription
                    }
                    busy = false
                }
            }
        }
    }
}
