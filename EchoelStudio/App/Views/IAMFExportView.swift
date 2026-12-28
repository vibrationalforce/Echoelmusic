import EchoelCore
import EchoelDSP
import SwiftUI

/// Rotation belongs to this one delivered soundfield. Opening the export starts at the authored orientation.
struct IAMFExportView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(StudioRouter.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var yaw = 0.0
    @State private var pitch = 0.0
    @State private var roll = 0.0
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                EchoelSection("Soundfield rotation") {
                    angle("Roll", value: $roll, limit: 180)
                    angle("Pitch", value: $pitch, limit: 90)
                    angle("Yaw", value: $yaw, limit: 180)
                    NoteText("Positive roll lifts the left side, then pitch lifts the front, then yaw turns the field left. These angles apply to this export.")
                    Button("Reset Rotation") {
                        roll = 0
                        pitch = 0
                        yaw = 0
                    }
                        .disabled(roll == 0 && pitch == 0 && yaw == 0)
                }
                .disabled(documents.isExporting)
                if documents.isExporting {
                    EchoelSection { NoteText(documents.exportProgress ?? "Exporting the song…") }
                } else if let failure {
                    EchoelSection { NoteText(failure, tone: .problem) }
                }
            }
            .echoelList()
            .navigationTitle("Export IAMF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(documents.isExporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Export") { export() }
                        .disabled(documents.isExporting || !store.project.arrangementHasSound)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(documents.isExporting)
    }

    private func angle(_ title: String, value: Binding<Double>, limit: Double) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title) { Text("\(Int(value.wrappedValue))°").monospacedDigit() }
            Slider(value: value, in: -limit...limit, step: 1)
                .accessibilityLabel(title)
                .accessibilityValue("\(Int(value.wrappedValue)) degrees")
        }
    }

    private func export() {
        let rotation = FirstOrderRotation(yawDegrees: Float(yaw), pitchDegrees: Float(pitch), rollDegrees: Float(roll))
        let standing = TransportBar.notices(engine.notice, engine.plugins.notice)
        failure = nil
        Task {
            if let url = await documents.exportImmersive(.iamf, plugins: engine.plugins, rotation: rotation) {
                if TransportBar.notices(engine.notice, engine.plugins.notice) == standing { engine.clearNotices() }
                let zip = UserDefaults.standard.bool(forKey: SongMenu.zipExportsKey)
                if let shareURL = await documents.shareExport(url, asZIP: zip) {
                    router.share(shareURL)
                    dismiss()
                } else {
                    failure = documents.lastError
                }
            } else {
                failure = documents.lastError
            }
        }
    }
}
