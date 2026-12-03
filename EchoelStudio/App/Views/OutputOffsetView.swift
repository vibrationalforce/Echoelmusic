import EchoelCore
import EchoelEngine
import Observation
import SwiftUI

/// The headphone offset (the founder's answer for week 50), from the Song menu: the musician taps
/// along with a click once on the device's speaker and once on the headphones, and the difference
/// is kept for that pair of headphones (`OutputOffset`, `OutputOffsetClick`). The click plays
/// through the listening player, so the song is never touched.
struct OutputOffsetView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OutputOffsetPage()
                .navigationTitle("Headphone Offset")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

/// One tap-along: what plays, when it started and the taps so far. Main actor only.
@MainActor
@Observable
final class OutputOffsetRun {
    enum Step { case speaker, headphones }

    /// The step the next tap-along measures.
    private(set) var step: Step = .speaker
    /// The take that plays, nil between tap-alongs.
    private(set) var take: UInt64?
    private(set) var taps: [Double] = []
    /// What the page says after a tap-along.
    private(set) var message: String?
    @ObservationIgnored private var click: OutputOffsetClick?
    @ObservationIgnored private var startSeconds: Double?
    @ObservationIgnored private var latency: Double = 0
    @ObservationIgnored private var speakerLag: Double?
    @ObservationIgnored private var speakerOutput: String?

    var isListening: Bool { take != nil }

    func start(_ engine: AudioEngine) {
        guard take == nil else { return }
        guard let rate = engine.sampleRate, let click = OutputOffsetClick(sampleRate: rate),
              let take = engine.playOutputCalibration(click) else {
            message = "No sound output is running right now."
            return
        }
        self.click = click
        self.take = take
        startSeconds = nil
        latency = engine.reportedOutputLatency
        taps = []
        message = nil
    }

    func tap(_ engine: AudioEngine) {
        guard take != nil else { return }
        taps.append(engine.nowHostSeconds)
    }

    func cancel(_ engine: AudioEngine) {
        guard take != nil else { return }
        engine.preview.stop()
        take = nil
        message = nil
    }

    /// Follows the take until it ends, then measures. Runs in the page's task.
    func follow(_ engine: AudioEngine) async {
        while let take, engine.preview.isPlaying(take) {
            if startSeconds == nil { startSeconds = engine.previewStartSeconds(take) }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard take != nil else { return }
        finish(engine)
    }

    private func finish(_ engine: AudioEngine) {
        guard let ended = take else { return }
        take = nil
        guard let click, let startSeconds = startSeconds ?? engine.previewStartSeconds(ended),
              let lag = click.lag(taps: taps, startSeconds: startSeconds, outputLatency: latency) else {
            message = "The taps were too few or too uneven to measure. Tap on every click, and try again."
            return
        }
        let output = engine.currentOutput
        switch step {
        case .speaker:
            speakerLag = lag
            speakerOutput = output?.key
            step = .headphones
            message = "Speaker measured. Now connect the headphones and tap along again."
        case .headphones:
            guard let output, output.key != speakerOutput, let speakerLag else {
                message = "This is still the output you measured first. Connect the headphones, then tap along."
                return
            }
            let offset = OutputOffset.offset(speakerLag: speakerLag, headphonesLag: lag)
            if engine.setOutputOffset(offset, for: output.key) {
                message = "Kept for \(output.name): \(OutputOffsetText.milliseconds(offset))."
                step = .speaker
            } else {
                message = "This device keeps offsets for \(OutputOffsetBook.capacity) outputs; forget one first."
            }
        }
    }
}

enum OutputOffsetText {
    /// Seconds as signed whole milliseconds, "+120 ms".
    static func milliseconds(_ seconds: Double) -> String {
        let ms = Int((seconds * 1_000).rounded())
        return ms > 0 ? "+\(ms) ms" : "\(ms) ms"
    }
}

private struct OutputOffsetPage: View {
    @Environment(AudioEngine.self) private var engine
    @State private var run = OutputOffsetRun()

    var body: some View {
        Form {
            Section {
                Text("Wireless headphones often play later than the device reports. Tap along with the click once on the device's speaker and once on the headphones; the difference is kept for those headphones on this device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            OutputOffsetCurrentSection()
            Section(run.step == .speaker ? "1 · Speaker" : "2 · Headphones") {
                Text(run.step == .speaker
                     ? "Disconnect headphones, start, and tap on every click."
                     : "Connect the headphones, start, and tap on every click.")
                    .font(.callout)
                if run.isListening {
                    OutputOffsetTapPad(run: run)
                    Button("Cancel", role: .cancel) { run.cancel(engine) }
                } else {
                    Button("Start") { run.start(engine) }
                        .disabled(engine.isPlaying)
                    if engine.isPlaying {
                        Text("Stop the song first.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let message = run.message {
                    Text(message).font(.footnote)
                }
            }
        }
        .task(id: run.take) { await run.follow(engine) }
        .onDisappear { run.cancel(engine) }
    }
}

/// The output the sound goes to and its kept offset. iOS says nothing observable when the route
/// changes, so this leaf reads it once a second.
private struct OutputOffsetCurrentSection: View {
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        Section("Output") {
            TimelineView(.periodic(from: .now, by: 1)) { _ in row }
        }
    }

    @ViewBuilder private var row: some View {
        Group {
            if let output = engine.currentOutput {
                LabeledContent(output.name) {
                    Text(engine.outputOffsets.offsets[output.key].map(OutputOffsetText.milliseconds) ?? "Not measured")
                        .monospacedDigit()
                }
                if engine.outputOffsets.offsets[output.key] != nil {
                    Button("Forget This Offset", role: .destructive) { engine.forgetOutputOffset(for: output.key) }
                }
            } else {
                Text("No output").foregroundStyle(.secondary)
            }
        }
    }
}

/// The surface to tap on: a touch counts when it comes down, not when it lifts. Its own leaf, so
/// a tap redraws only the count.
private struct OutputOffsetTapPad: View {
    @Environment(AudioEngine.self) private var engine
    let run: OutputOffsetRun
    @State private var isDown = false

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(isDown ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
            .overlay(Text("Tap · \(run.taps.count)").font(.headline).monospacedDigit())
            .frame(height: 160)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isDown else { return }
                        isDown = true
                        run.tap(engine)
                    }
                    .onEnded { _ in isDown = false }
            )
            .accessibilityElement()
            .accessibilityLabel("Tap pad")
            .accessibilityValue("\(run.taps.count) taps")
            .accessibilityAddTraits(.allowsDirectInteraction)
    }
}
