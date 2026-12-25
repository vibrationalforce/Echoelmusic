import EchoelCore
import SwiftUI

struct MPEPointEditor: View {
    let track: TrackID
    let clip: ClipID
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(\.dismiss) private var dismiss
    @State private var review: MPEPointEdit?
    @State private var sourceClip: Clip?
    @State private var sourceSong: Int?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let review {
                    if review.voices.isEmpty { Text("This take has no individually editable expression points.") }
                    ForEach(review.voices) { voice in
                        NavigationLink {
                            List(voice.points) { point in
                                NavigationLink {
                                    MPEPointValue(point: point) { value in
                                        guard let sourceClip, let sourceSong else { throw MPEPointEdit.SaveError.changed }
                                        try await documents.saveMPEVariation(review, voice: voice.id, point: point.id, value: value,
                                                                             track: track, source: sourceClip, sourceSong: sourceSong)
                                        dismiss()
                                    }
                                } label: {
                                    Text("\(point.dimension.rawValue) · \(point.value) · \(point.seconds, format: .number.precision(.fractionLength(3))) s")
                                }
                            }
                            .navigationTitle("Member \(voice.channel) · Note \(voice.pitch)")
                        } label: {
                            Text("Member \(voice.channel) · Note \(voice.pitch) · \(voice.seconds, format: .number.precision(.fractionLength(3))) s")
                        }
                    }
                    if review.protectedPointCount > 0 {
                        Text("\(review.protectedPointCount) shared, setup, held-pedal or inherited expression points are read-only.")
                    }
                } else if let error { Text(error) }
                else { ProgressView() }
            }
            .navigationTitle("Recorded expression")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task {
                let song = documents.songsOpened
                guard let source = store.project.track(track)?.clips.first(where: { $0.id == clip }),
                      let location = documents.originalMPEFile(clip) else { error = "The original MPE take is unavailable."; return }
                do {
                    review = try await Task.detached { try MPEPointEdit(MPEPointEdit.boundedRead(location)) }.value
                    sourceClip = source
                    sourceSong = song
                } catch { self.error = "The recorded MPE take could not be read." }
            }
        }
    }
}

private struct MPEPointValue: View {
    let point: MPEPointEdit.Point
    let save: @MainActor (Int) async throws -> Void
    @State private var value: Double
    @State private var failure: String?
    @State private var saving = false

    init(point: MPEPointEdit.Point, save: @escaping @MainActor (Int) async throws -> Void) {
        self.point = point
        self.save = save
        _value = State(initialValue: Double(point.value))
    }

    var body: some View {
        Form {
            Text("\(point.dimension.rawValue) · \(Int(value))")
            Slider(value: $value, in: 0...Double(point.dimension.maximum), step: 1)
                .accessibilityLabel(point.dimension.rawValue)
            Stepper("Value \(Int(value))", value: $value, in: 0...Double(point.dimension.maximum), step: 1)
            Text("Save creates a separate, unplaced clip and MIDI file. Hear it on an MPE destination or share the MIDI from MPE Recording.")
            Button(saving ? "Saving variation…" : "Save as MPE Variation") {
                guard !saving else { return }
                let requested = Int(value)
                saving = true
                failure = nil
                Task { @MainActor in
                    defer { saving = false }
                    do { try await save(requested) } catch { failure = error.localizedDescription }
                }
            }
            .disabled(Int(value) == point.value)
            if let failure { Text(failure) }
        }
        .disabled(saving)
        .navigationTitle(point.dimension.rawValue)
    }
}
