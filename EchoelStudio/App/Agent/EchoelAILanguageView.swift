#if canImport(FoundationModels)
import EchoelCore
import EchoelKernels
import Foundation
import FoundationModels
import SwiftUI

/// Fresh, on-device, tool-free inference. Nothing changes until Apply is pressed.
@available(iOS 26.0, *)
@MainActor
struct EchoelAILanguageView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(StreamingController.self) private var streaming: StreamingController?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var request = ""
    @State private var prepared: EchoelAIRequest.Prepared?
    @State private var feedback: String?
    @State private var work: Task<Void, Never>?
    @State private var token = UUID()

    /// From the app's one adapter, so this screen and Film Director give the same reason.
    private var status: OnDeviceModelStatus { OnDeviceModel.status }

    private var available: Bool { status.isAvailable }

    var body: some View {
        Form {
            Section {
                if available {
                    TextField("Describe a song change or a Reel", text: $request, axis: .vertical)
                        .disabled(work != nil)
                    if let reel = ReelRequest.parse(request) {
                        NavigationLink("Review Beat Reels") { ReelStudioView(initial: reel) }
                            .accessibilityIdentifier("studio.echoelAI.reviewReels")
                            .accessibilityHint("Edit the suggested settings before rendering. Nothing is posted.")
                    } else {
                        Button("Create Preview") { begin() }
                            .disabled(work != nil || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                      || request.utf8.count > EchoelAIWire.maximumRequestBytes)
                    }
                    if work != nil {
                        ProgressView("Creating preview")
                        Button("Cancel") { cancel(); tell("Request cancelled.") }
                    }
                } else {
                    Text(status.sentence + " Use Song Tools or Composition Plan instead.")
                }
            } header: {
                Text("On-device assistant")
            } footer: {
                Text("Review up to \(EchoelAIWire.maximumSteps) steps in order. Applying the plan creates one undo step. Song metadata stays on this device.")
                if available {
                    Text("Try “Two Reels with video on every beat” or “Drei Reels ohne Lyrics”. Put the opening line in quotes after Hook.")
                }
            }
            if let prepared {
                Section("Preview") {
                    Text(prepared.preview.detail)
                    if prepared.preview.changesSong {
                        ApplySongPreview(confirm: prepared.requiresDestructiveConfirmation) {
                            do {
                                try prepared.preview.apply(to: store)
                                tell("Change applied.")
                            } catch { tell("The preview could not be applied. Create a new preview.") }
                            self.prepared = nil
                        }
                    }
                    Button("Discard") { self.prepared = nil; tell("Preview discarded.") }
                }
            }
            if let feedback { Text(feedback) }
            if work == nil, prepared == nil, feedback != nil || !available {
                NavigationLink("Song Tools") { SongToolsView() }
                    .accessibilityHint("Preview a change without using the language model.")
            }
            Button("Undo" + (store.undoTitle.map { " · " + $0 } ?? "")) {
                cancel()
                prepared = nil
                store.undo()
                tell("Change undone.")
            }.disabled(!store.canUndo)
        }
        .navigationTitle("Ask EchoelAI")
        .onChange(of: request) { prepared = nil; feedback = nil }
        .onChange(of: phase) { if phase != .active { cancel() } }
        .onChange(of: store.documentGeneration) { cancel(); prepared = nil; feedback = nil }
        .onDisappear { cancel(); prepared = nil }
    }

    private func begin() {
        guard available, work == nil, phase == .active else { return }
        prepared = nil
        feedback = nil
        let proposal: EchoelAIRequest
        do { proposal = try EchoelAIRequest(request: request, store: store) }
        catch { tell("Use a shorter, nonempty request."); return }
        let current = UUID()
        token = current
        work = Task { @MainActor in
            defer { if token == current { work = nil } }
            do {
                let check = OnDeviceModel.check(engine: engine, recording: recording, streaming: streaming, documents: documents)
                let result = try await proposal.localResponse(in: store, check: check) { query in
                    let session = LanguageModelSession(tools: [], instructions: EchoelAIRequest.fieldInstructions)
                    return try await session.respond(to: query).content
                }
                guard !Task.isCancelled, token == current else { return }
                prepared = try proposal.prepareWithField(response: result, in: store) { intent, target in
                    try CreativeFieldSketch.preview(in: target, bars: intent.bars, seed: intent.seed,
                        feel: intent.feel, fallback: intent.fallbackMinor ? .minor : .major,
                        interferencePulse: intent.interferencePulse, distance: intent.distance,
                        targetSeconds: intent.targetSeconds, targetInterval: intent.targetInterval)
                }
                if let prepared, voiceOver { Theme.Accessibility.announce(Announcement(prepared.preview.detail, priority: .normal)) }
            } catch {
                guard !Task.isCancelled, token == current else { return }
                prepared = nil
                // No retry, raw model output, or error feedback to the model.
                if let reason = error as? OnDeviceModelStatus {
                    tell(reason.sentence + " You can still use Song Tools.")
                } else if case EchoelAIWire.Failure.staleProject = error {
                    tell("The song changed. Create a new preview.")
                } else {
                    tell("Could not create a preview. Try Song Tools or check the on-device model in Settings.")
                }
            }
        }
    }

    private func cancel() {
        token = UUID()
        work?.cancel()
        work = nil
    }

    private func tell(_ message: String) {
        feedback = message
        if voiceOver { Theme.Accessibility.announce(Announcement(message, priority: .normal)) }
    }
}
#endif
