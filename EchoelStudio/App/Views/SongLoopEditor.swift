import EchoelCore
import SwiftUI

/// A temporary selection belongs to one open song. Cancel and swipe dismissal never write.
struct SongLoopEdit: Identifiable {
    let id = UUID()
    let generation: Int
    let meter: MeterMap
    let selection: ArrangementLoopBars
}

struct SongLoopEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(DocumentController.self) private var documents
    let edit: SongLoopEdit
    @State private var selection: ArrangementLoopBars

    init(edit: SongLoopEdit) {
        self.edit = edit
        _selection = State(initialValue: edit.selection)
    }

    private var editable: Bool {
        store.documentGeneration == edit.generation && store.project.meterMap == edit.meter &&
        TimelineGeometry.mayLocate(recording: recording.isRecording, exporting: documents.isExporting)
    }

    /// Keep a full-width readout when the bar number and the stepper cannot share a row.
    /// The native stepper stays the only accessible control in either layout.
    private func barStepper(_ title: String, value: Binding<Int64>, in bounds: ClosedRange<Int64>) -> some View {
        let reading = "\(title): \(value.wrappedValue)"
        let control = Stepper(reading, value: value, in: bounds)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text("\(value.wrappedValue)"))
        return ViewThatFits(in: .horizontal) {
            control
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(reading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                control.labelsHidden()
            }
        }
        .frame(minHeight: 48)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    barStepper("First bar", value: Binding(
                        get: { selection.start }, set: { selection.setStart($0) }), in: 1...selection.limit)
                    barStepper("Last bar", value: Binding(
                        get: { selection.end }, set: { selection.setEnd($0) }), in: selection.start...selection.limit)
                    Menu {
                        ForEach([1, 2, 4, 8, 16, 32], id: \.self) { bars in
                            Button(ArrangeView.barsLabel(bars)) { selection.setLength(Int64(bars)) }
                                .disabled(Int64(bars) > selection.limit - selection.start + 1)
                        }
                    } label: {
                        Label("Length: " + ArrangeView.barsLabel(Int(selection.length)), systemImage: "repeat")
                            .frame(minHeight: 48)
                    }
                } footer: {
                    Text("The last bar plays in full. This range lasts until you open a song.")
                }
                .disabled(!editable)
                Section {
                    Button(selection.length == 1 ? "Loop Bar \(selection.start)" : "Loop Bars \(selection.start) to \(selection.end)") {
                        guard editable, let range = selection.ticks(in: edit.meter) else { return }
                        engine.selectArrangementLoop(range, meter: edit.meter, source: "editor")
                        dismiss()
                    }
                    .frame(minHeight: 48)
                    if engine.loopsSong {
                        Button("Turn Loop Off") {
                            guard editable else { return }
                            engine.setLoopsSong(false)
                            dismiss()
                        }
                        .frame(minHeight: 48)
                        .accessibilityHint("Keep the previous selection and stop repeating.")
                    }
                    Button("Loop Whole Song") {
                        guard editable else { return }
                        engine.selectArrangementLoop(nil, meter: edit.meter, source: "editor")
                        dismiss()
                    }
                    .frame(minHeight: 48)
                }
                .disabled(!editable)
                if !editable {
                    Text("Loop changes are locked. Reopen after recording, export, or a change of song or time signature.")
                } else if engine.timecodeRuns {
                    Text("Looping resumes when external timecode stops.")
                }
            }
            .navigationTitle("Loop")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
