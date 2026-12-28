import EchoelCore
import Foundation
import SwiftUI

/// The first tap reads the local MIDI 1.0 sidecar. A separate choice fits just one
/// voice's gesture into the draft. The containing editor owns Apply and Undo.
struct StepMotionExpressionMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    let clip: ClipID
    let count: Int
    let onLoad: @MainActor ([Double]) -> Bool

    private struct Source {
        let song: Int
        let generation: Int
        let clip: Clip
        let file: URL
    }

    private struct Review {
        let source: Source
        let expression: StepMotionExpression
    }

    @State private var review: Review?
    @State private var operation: Task<Void, Never>?
    @State private var message: String?
    @State private var page = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if documents.mpeClips.contains(clip) {
                if operation != nil {
                    Button("Cancel MPE read", action: reset)
                } else if let review {
                    choices(review)
                } else {
                    Button("Read MPE take", action: read)
                        .accessibilityHint("Choose pressure or slide from one voice to fit a motion cycle.")
                }
                if let message {
                    Text(message).font(Theme.Font.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: clip) { _, _ in reset() }
        .onChange(of: count) { _, _ in reset() }
        .onChange(of: store.documentGeneration) { _, _ in reset() }
        .onDisappear(perform: reset)
    }

    private func choices(_ review: Review) -> some View {
        let items = review.expression.choices
        let pageSize = 12
        let last = (items.count - 1) / pageSize
        let start = min(page, last) * pageSize
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Menu("Fit MPE to \(count) steps") {
                ForEach(items[start..<min(start + pageSize, items.count)]) { item in
                    Button(label(item)) { fit(item.id, from: review) }
                }
                Button("Close MPE take", action: reset)
            }
            .accessibilityHint("Replaces the draft only. The original recording stays unchanged.")
            if last > 0 {
                Stepper("Gestures · page \(page + 1) of \(last + 1)", value: $page, in: 0...last)
            }
        }
    }

    private func label(_ choice: StepMotionExpression.Choice) -> String {
        let seconds = choice.seconds.formatted(.number.precision(.fractionLength(3)))
        return "\(choice.dimension.rawValue) · channel \(choice.channel) · \(NoteEditing.name(of: choice.pitch)) · \(seconds) s"
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        review = nil
        page = 0
        message = nil
    }

    private func current(_ source: Source) -> Bool {
        documents.songsOpened == source.song && store.documentGeneration == source.generation
            && source.clip.id == clip && store.project.clip(clip) == source.clip
            && documents.mpeClips.contains(clip) && documents.originalMPEFile(clip) == source.file
    }

    private func read() {
        guard operation == nil, let sourceClip = store.project.clip(clip),
              let file = documents.originalMPEFile(clip) else {
            message = "The original MPE take is unavailable."
            return
        }
        let source = Source(song: documents.songsOpened, generation: store.documentGeneration,
                            clip: sourceClip, file: file)
        message = nil
        operation = Task { @MainActor in
            do {
                let expression = try await Task.detached(priority: .utility) {
                    try StepMotionExpression(recording: MPEPointEdit.boundedRead(file))
                }.value
                guard !Task.isCancelled else { return }
                guard current(source) else { throw MPEPointEdit.SaveError.changed }
                operation = nil
                if expression.choices.isEmpty {
                    message = "This take has no individual pressure or slide gestures."
                } else {
                    review = Review(source: source, expression: expression)
                }
            } catch {
                guard !Task.isCancelled else { return }
                reset()
                message = "Could not read the MPE take. Check the source clip and try again."
            }
        }
    }

    private func fit(_ id: Int, from selection: Review) {
        guard operation == nil, current(selection.source) else {
            reset()
            message = "The clip changed. Read the MPE take again."
            return
        }
        let file = selection.source.file, expression = selection.expression, steps = count
        operation = Task { @MainActor in
            do {
                let contour = try await Task.detached(priority: .utility) {
                    try expression.contour(id: id, count: steps, verifying: MPEPointEdit.boundedRead(file))
                }.value
                guard !Task.isCancelled else { return }
                guard current(selection.source) else { throw MPEPointEdit.SaveError.changed }
                operation = nil
                message = onLoad(contour) ? "MPE gesture fitted to the draft. The original take is unchanged." : nil
            } catch {
                guard !Task.isCancelled else { return }
                reset()
                message = "The source changed or could not be verified. Read the take again."
            }
        }
    }
}
