import EchoelCore
import EchoelEngine
import Observation
import SwiftUI

/// The headphone offset (the founder's answer for week 50), from the Song menu: the musician taps
/// along with a click once on the device's speaker and once on the headphones, and the difference
/// is kept for that pair of headphones (`OutputOffset`, `OutputOffsetClick`). The click plays
/// through the listening player, so the song is never touched; never while the stream is live,
/// which would carry it.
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

/// One tap-along: what plays, on which output, when it started and the taps so far. Main actor only.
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
    /// The output the running tap-along plays on, read when it starts.
    @ObservationIgnored private var output: (key: String, name: String, isSpeaker: Bool, allowsCalibration: Bool)?
    /// `AudioEngine.outputBreaks` when the running tap-along started.
    @ObservationIgnored private var breaks: UInt64 = 0
    @ObservationIgnored private var speakerLag: Double?

    var isListening: Bool { take != nil }

    func start(_ engine: AudioEngine, streaming: Bool) {
        guard take == nil else { return }
        guard !streaming else {
            message = "The stream is live and would carry the click. Stop the stream first."
            return
        }
        guard let output = engine.currentOutput else {
            message = "No sound output right now."
            return
        }
        guard output.allowsCalibration else {
            message = "Calibration needs one device speaker, wired headphone or stereo Bluetooth route. AirPlay and other routes are not supported."
            return
        }
        switch step {
        case .speaker where !output.isSpeaker:
            message = "This is \(output.name). Disconnect the headphones so the sound comes from the device's speaker."
            return
        case .headphones where output.isSpeaker:
            message = "This is the device's speaker. Connect the headphones first."
            return
        default: break
        }
        guard let rate = engine.sampleRate, let click = OutputOffsetClick(sampleRate: rate, clicks: OutputOffsetClick.calibrationClicks, distinguishCycles: true),
              let take = engine.playOutputCalibration(click) else {
            message = "No sound output is running right now."
            return
        }
        self.click = click
        self.take = take
        self.output = output
        breaks = engine.outputBreaks
        startSeconds = nil
        latency = engine.reportedOutputLatency
        taps = []
        message = nil
    }

    func tap(_ engine: AudioEngine) {
        guard take != nil, taps.count < 128 else { return }
        taps.append(engine.nowHostSeconds)
    }

    /// Stops a running tap-along without measuring.
    func cancel(_ engine: AudioEngine, saying text: String? = nil) {
        guard take != nil else { return }
        engine.endOutputCalibration(stop: true)
        take = nil
        message = text
    }

    /// Starts over with the speaker.
    func measureSpeakerAgain(_ engine: AudioEngine) {
        cancel(engine)
        step = .speaker
        speakerLag = nil
        message = nil
    }

    /// Follows the take until it ends, then measures. Runs in the page's task.
    func follow(_ engine: AudioEngine) async {
        while let take, engine.preview.isPlaying(take) {
            guard engine.outputBreaks == breaks else {
                cancel(engine, saying: Self.brokenText)
                return
            }
            if startSeconds == nil { startSeconds = engine.previewStartSeconds(take) }
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard take != nil else { return }
        finish(engine)
    }

    private static let brokenText = "The sound stopped or changed output during the tap-along. Try again."

    private func finish(_ engine: AudioEngine) {
        guard let ended = take else { return }
        take = nil
        engine.endOutputCalibration(stop: false)
        guard let output, engine.outputBreaks == breaks, engine.currentOutput?.key == output.key else {
            message = Self.brokenText
            return
        }
        guard let click, let startSeconds = startSeconds ?? engine.previewStartSeconds(ended),
              let lag = click.lag(taps: taps, startSeconds: startSeconds, outputLatency: latency) else {
            message = "Both tempos need steady taps. No offset was saved. Tap each click, pause with it, then follow the slower clicks."
            return
        }
        switch step {
        case .speaker:
            speakerLag = lag
            step = .headphones
            message = "Speaker measured. Now connect the headphones and tap along again."
        case .headphones:
            guard let speakerLag else { return }
            let offset = lag - speakerLag
            guard OutputOffset.range.contains(offset) else {
                message = "This result is outside the calibration range. No offset was saved."
                return
            }
            if engine.setOutputOffset(offset, for: output.key) {
                message = "Kept for \(output.name): \(OutputOffsetText.milliseconds(offset))."
                step = .speaker
                self.speakerLag = nil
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
    @Environment(StreamingController.self) private var streaming
    @Environment(\.scenePhase) private var scenePhase
    @State private var run = OutputOffsetRun()

    var body: some View {
        Form {
            Section {
                Text("Wireless headphones often play later than the device reports. Tap along with the click once on the device's speaker and once on the headphones; the difference is kept for those headphones on this device, and takes recorded while they play are moved earlier by it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            OutputOffsetCurrentSection()
            Section(run.step == .speaker ? "1 · Speaker" : "2 · Headphones") {
                Text(run.step == .speaker
                     ? "Disconnect headphones, start, then follow both click tempos."
                     : "Connect supported headphones, start, then follow both click tempos.")
                    .font(.callout)
                if run.isListening {
                    OutputOffsetTapPad(run: run)
                    Button("Cancel", role: .cancel) { run.cancel(engine) }
                } else {
                    Button("Start") { run.start(engine, streaming: streaming.isOn) }
                        .disabled(engine.isPlaying || streaming.isOn)
                    if engine.isPlaying {
                        Text("Stop the song first.").font(.footnote).foregroundStyle(.secondary)
                    } else if streaming.isOn {
                        Text("Stop the stream first: it would carry the click.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if run.step == .headphones {
                        Button("Measure the Speaker Again") { run.measureSpeakerAgain(engine) }
                    }
                }
                if let message = run.message {
                    Text(message).font(.footnote)
                }
            }
        }
        // While the click plays, a tap must never become a scroll.
        .scrollDisabled(run.isListening)
        .task(id: run.take) { await run.follow(engine) }
        .onChange(of: streaming.isOn) { _, on in
            if on { run.cancel(engine, saying: "The stream went live, so the click stopped.") }
        }
        // In the background the graph may stop and the click resume later, so the run's start
        // would no longer hold.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { run.cancel(engine, saying: "The app left the foreground, so the click stopped. Start again.") }
        }
        .onDisappear { run.cancel(engine) }
    }
}

/// The output the sound goes to and its kept offset. iOS says nothing observable when the route
/// changes, so this leaf reads it once a second.
private struct OutputOffsetCurrentSection: View {
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        Section("Output") {
            ForegroundTimeline(.periodic(from: .now, by: 1)) { _ in row }
        }
    }

    @ViewBuilder private var row: some View {
        if let output = engine.currentOutput {
            HStack {
                Text(output.name)
                Spacer()
                Text(engine.outputOffsets.offsets[output.key].map(OutputOffsetText.milliseconds) ?? "Not measured")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if engine.outputOffsets.offsets[output.key] != nil {
                    // Borderless: only the button itself forgets, never a tap elsewhere on the row.
                    Button("Forget", role: .destructive) { engine.forgetOutputOffset(for: output.key) }
                        .buttonStyle(.borderless)
                }
            }
        } else {
            Text("No output").foregroundStyle(.secondary)
        }
    }
}

/// The surface to tap on: a touch counts when it comes down, not when it lifts. Its own leaf, so
/// a tap redraws only the count. VoiceOver passes a touch straight through without speaking, so
/// speech never lands between the click and the tap.
private struct OutputOffsetTapPad: View {
    @Environment(AudioEngine.self) private var engine
    let run: OutputOffsetRun
    @State private var isDown = false
    /// Resets by itself when the system cancels the touch, which `onEnded` never reports.
    @GestureState private var pressing = false

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(isDown ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4), lineWidth: 1))
            .overlay(Text("Tap · \(run.taps.count)").font(.headline).monospacedDigit())
            .frame(height: 160)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, state, _ in state = true }
                    .onChanged { _ in
                        guard !isDown else { return }
                        isDown = true
                        run.tap(engine)
                    }
                    .onEnded { _ in isDown = false }
            )
            .onChange(of: pressing) { _, now in if !now { isDown = false } }
            .accessibilityElement()
            .accessibilityLabel("Tap pad")
            .accessibilityValue("\(run.taps.count) taps")
            .accessibilityDirectTouch(options: .silentOnTouch)
    }
}
