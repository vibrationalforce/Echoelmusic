import EchoelCore
import SwiftUI

/// A deliberate, one-track edit. No audio audition starts, and the fader lane can be edited
/// or undone after the sheet closes. The cue belongs to the document that opened the sheet.
struct ArrangementBridgeView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    @Environment(\.dismiss) private var dismiss
    let cue: Tick
    let documentGeneration: Int

    @State private var track: TrackID?
    @State private var bars = 1
    @State private var style = ArrangementBridge.Style.pullback
    @State private var errorText: String?

    private var canEdit: Bool {
        store.documentGeneration == documentGeneration && !recording.isRecording && !documents.isExporting
    }

    var body: some View {
        let project = store.project
        let tracks = project.tracks.filter { $0.kind == .instrument || $0.kind == .audio }
        let meter = project.meterMap
        let span = try? ArrangementBridge.span(in: meter, cue: cue, bars: bars)
        NavigationStack {
            Form {
                Section {
                    Picker("Track", selection: $track) {
                        Text("Choose a track").tag(nil as TrackID?)
                        ForEach(tracks) { item in
                            Text(item.name).tag(Optional(item.id))
                        }
                    }
                    Picker("Length", selection: $bars) {
                        Text("1 bar").tag(1)
                        Text("2 bars").tag(2)
                    }
                    Picker("Shape", selection: $style) {
                        Text("Pull Back").tag(ArrangementBridge.Style.pullback)
                        Text("Fade and Return").tag(ArrangementBridge.Style.fadeAndReturn)
                    }
                    if let span {
                        let start = meter.bar(at: span.lowerBound) + 1
                        let end = meter.bar(at: span.upperBound) + 1
                        Text("Starts at bar \(start). Returns at bar \(end).")
                    }
                } footer: {
                    Text("Pull Back lowers the track quickly by up to 24 dB. Fade and Return lowers it gradually by up to 12 dB. Both restore its previous level at the next section. Clips and other tracks stay as they are.")
                }
                Section {
                    Button(action: apply) {
                        Text("Add Volume Automation")
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .disabled(!canEdit || track == nil || span == nil)
                    if let errorText {
                        Text(errorText).foregroundStyle(Theme.Color.record)
                    }
                } footer: {
                    Text("The volume lane is editable in Arrange. Existing movement in this span is never overwritten.")
                }
            }
            .navigationTitle("Arrangement Transition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onChange(of: store.documentGeneration) { dismiss() }
        .onChange(of: track) { errorText = nil }
        .onChange(of: bars) { errorText = nil }
        .onChange(of: style) { errorText = nil }
    }

    private func apply() {
        guard canEdit, let track else { return }
        do {
            let change = try ArrangementBridge.command(in: store.project, track: track, cue: cue,
                                                       bars: bars, style: style)
            try store.perform([change], title: "Arrangement Transition")
            dismiss()
            Theme.Accessibility.announce(Announcement("Volume automation added.", priority: .queued))
        } catch {
            let reason: String
            switch error as? ArrangementBridge.Rejection {
            case .invalidTrack: reason = "Choose an audio or instrument track."
            case .invalidSpan: reason = "Choose a shorter transition or an earlier bar."
            case .existingMovement: reason = "This span already has volume automation. Choose a flat span or a different track."
            case .noHeadroom: reason = "The track is already at its minimum volume here."
            case .laneFull: reason = "The volume lane has reached its point limit."
            case nil: reason = "The transition could not be added."
            }
            errorText = reason
            Theme.Accessibility.announce(Announcement(reason, priority: .normal))
        }
    }
}
