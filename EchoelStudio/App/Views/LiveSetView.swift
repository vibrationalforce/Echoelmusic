import EchoelEngine
import Foundation
import SwiftUI

/// The recorder belongs to AudioEngine. Closing this page while recording leaves a
/// visible control beside the main transport, even if a different song is opened.
struct LiveSetView: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(RecordController.self) private var recording
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()
    @State private var stereo = true
    @State private var requireTwoHours = false
    @State private var inspection: Task<Void, Never>?

    private var set: LiveSetRecorder { engine.liveSet }
    private var width: Int { stereo ? 2 : 1 }
    private var choices: [Int] {
        Array(stride(from: 1, through: set.available - width + 1, by: width))
    }
    private var inputs: [Int] {
        selected.sorted().flatMap { stereo ? [$0, $0 + 1] : [$0] }
    }

    var body: some View {
        NavigationStack {
            Form {
                EchoelSection("USB audio") {
                    if set.available > 0 {
                        LabeledContent(set.routeName, value: "\(set.available) in · \(set.rate) Hz")
                    }
                    if !set.busy {
                        Button(set.opening ? "Opening…" : "Check USB inputs") {
                            selected.removeAll()
                            inspection?.cancel()
                            inspection = Task { @MainActor in
                                guard !Task.isCancelled else { return }
                                await set.inspect(engine)
                                guard !Task.isCancelled else { return }
                                if set.available == 1 { stereo = false }
                            }
                        }
                        .disabled(set.opening || recording.isRecording || recording.isCommitting || engine.voiceInputReserved)
                        if engine.voiceInputReserved {
                            NoteText("Finish or cancel Voice & Melody before checking USB inputs.")
                        } else if !set.opening && set.available == 0 {
                            NoteText("Connect the interface and allow audio input. Stop any song take first.")
                        }
                    }
                    if !set.status.isEmpty {
                        if set.problem { NoteText(set.status, tone: .problem) }
                        else { NoteText(set.status) }
                    }
                    if set.busy {
                        LiveSetTimer(recorder: set)
                        Button("Stop Live Set", role: .destructive) { set.stop() }
                            .disabled(set.stopping)
                    }
                }
                if set.available > 0 && !set.busy { routing }
                EchoelSection("Files · On My iPhone · Echoelmusic · Live Sets") {
                    if !set.folderName.isEmpty {
                        Text(set.folderName).textSelection(.enabled)
                        if !set.busy && set.savedFrames > 0 {
                            if set.lastCaptureFailed {
                                LabeledContent("Frames written per channel", value: String(set.savedFrames))
                            } else {
                                LabeledContent("Saved frames per channel", value: String(set.savedFrames))
                            }
                        }
                    }
                    if !set.busy, let receipt = set.lastReceipt {
                        Text(receipt.report).textSelection(.enabled)
                        ShareLink("Share USB check results", item: receipt.report)
                        NoteText("Only the measurements above are shared. Save a copy before recording again.")
                    }
                    NoteText("Each minute closes a folder of aligned 32-bit float WAVs. The last part closes on Stop. Keep the interface connected until all tracks close.")
                    NoteText("These are the selected hardware inputs before app effects. Monitor at the mixer. Keep the mix return out of its own send.")
                    NoteText("MIDI Start and Stop control the song only. Stop Live Set here to finish the recording.")
                }
            }
            .echoelList()
            .navigationTitle("Live Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onDisappear {
                inspection?.cancel()
                inspection = nil
                set.leave(engine)
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var routing: some View {
        EchoelSection("Recording") {
            Picker("Files", selection: $stereo) {
                Text("Mono").tag(false)
                Text("Stereo pairs").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: stereo) { _, _ in selected.removeAll() }
            .disabled(set.available < 2)
            if set.available >= 16 {
                Button("BiG SiX · Main 15/16 only") {
                    selected = stereo ? [15] : [15, 16]
                }
                Button("BiG SiX · Inputs 1–12 + Main 15/16") {
                    selected = stereo ? [1, 3, 5, 7, 9, 11, 15] : Set(Array(1...12) + [15, 16])
                }
            }
            Button("Select first \(min(32, choices.count * width)) inputs") {
                selected = Set(choices.prefix(32 / width))
            }
            Button("Clear selection") { selected.removeAll() }.disabled(selected.isEmpty)
            Toggle("Require space for 2 hours", isOn: $requireTwoHours)
            if let layout = try? LiveSetArchive.Layout(rate: set.rate, inputs: inputs, stereo: stereo) {
                let estimate = ByteCountFormatter.string(fromByteCount: layout.twoHourBytes, countStyle: .decimal)
                LabeledContent("\(inputs.count) inputs · 2 h", value: "≈ \(estimate)")
                if requireTwoHours {
                    LabeledContent("Minimum free at start", value: "\(layout.twoHourMinimum / 1_000_000_000) GB")
                    NoteText("Includes a reserve. Space is checked again during recording. Stop Live Set ends the take.")
                    NoteText("For a 2 h check, record until the counter reaches 02:00:00, then tap Stop Live Set. Wait for the file check before sharing the results.")
                }
            }
            Button("Record Live Set", systemImage: "record.circle") {
                set.start(on: engine, inputs: inputs, stereo: stereo, requireTwoHours: requireTwoHours)
            }
            .disabled(selected.isEmpty || inputs.count > 32 || set.opening || engine.voiceInputReserved ||
                      recording.isRecording || recording.isCommitting)
        }
        EchoelSection("Hardware inputs") {
            ForEach(choices, id: \.self) { first in
                let name = stereo ? "\(first)/\(first + 1)" : "\(first)"
                Toggle("Input " + name, isOn: Binding(get: { selected.contains(first) }, set: { on in
                    if on { selected.insert(first) } else { selected.remove(first) }
                }))
                .disabled(!selected.contains(first) && selected.count * width >= 32)
            }
        }
    }
}

private struct LiveSetTimer: View {
    let recorder: LiveSetRecorder

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let elapsed = recorder.seconds
            let clock = String(format: "%02d:%02d:%02d", elapsed / 3_600, elapsed / 60 % 60, elapsed % 60)
            Text("Live Set · \(recorder.numberOfInputs) in · " + clock).monospacedDigit()
                .accessibilityLabel("Live Set, \(recorder.numberOfInputs) inputs, \(elapsed) seconds")
        }
    }
}

struct LiveSetLine: View {
    @Environment(AudioEngine.self) private var engine
    @Environment(StudioRouter.self) private var router

    var body: some View {
        let session = engine.liveSet
        if session.busy || session.problem {
            Button { router.sheet = .liveSet } label: {
                if session.busy && !session.stopping { LiveSetTimer(recorder: session) }
                else { Text(session.status) }
            }
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.record)
            .accessibilityHint("Open Live Set to check or stop the recording.")
        }
    }
}
