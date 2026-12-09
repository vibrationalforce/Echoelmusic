import CoreHaptics
import EchoelCore
import SwiftUI

/// Only the device's built-in actuator. Do not open an audio route or an external connection.
@MainActor
private final class LocalFieldHapticOutput: FieldHapticOutput {
    var available: Bool { CHHapticEngine.capabilitiesForHardware().supportsHaptics }
    private var engine: CHHapticEngine?
    private var player: (any CHHapticPatternPlayer)?

    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        let engine = try CHHapticEngine()
        self.engine = engine
        engine.playsHapticsOnly = true
        engine.stoppedHandler = { _ in Task { @MainActor in interrupted() } }
        engine.resetHandler = { Task { @MainActor in interrupted() } }
        try engine.start()
    }

    func play(_ pulse: FieldHapticPulse) throws {
        guard let engine else { throw OutputError.stopped }
        let sharpness: Float = pulse.texture == .crisp ? 0.75 : 0.2
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(pulse.intensity)),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
        ], relativeTime: 0)
        let pattern = try CHHapticPattern(events: [event], parameters: [])
        let player = try engine.makePlayer(with: pattern)
        self.player = player
        try player.start(atTime: CHHapticTimeImmediate)
    }

    func stop() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        // The session invalidates callbacks before stopping this engine.
        engine?.stop(completionHandler: nil)
        engine = nil
    }

    private enum OutputError: Error { case stopped }
}

/// Combine the live Field with opt-in beat accents on the built-in actuator.
struct FieldHapticExperience: View {
    let close: () -> Void
    @Environment(AudioEngine.self) private var audio
    @Environment(ProjectStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var haptics = FieldHaptics(output: LocalFieldHapticOutput())

    private enum Accent: String, CaseIterable {
        case beat = "Beat"
        case level = "Audio level"
        case breath = "Breath"
    }

    @State private var accent = Accent.beat
    @State private var pictureChoice: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Button("Back to Field") { haptics.mute(); close() }
                Text("Beat Haptics").font(.headline).accessibilityAddTraits(.isHeader)
                Toggle("Show Field", isOn: Binding(get: { showsPicture }, set: { pictureChoice = $0 }))
                if showsPicture {
                    FieldView().aspectRatio(16.0 / 9.0, contentMode: .fit)
                }
                JamCueControls()
                if haptics.available {
                    Toggle("Device haptics", isOn: Binding(
                        get: { haptics.state == .armed },
                        set: { if $0 { haptics.arm() } else { haptics.mute() } }
                    ))
                    .disabled(haptics.limit == 0 || phase != .active)
                    Picker("Shape each beat with", selection: $accent) {
                        ForEach(Accent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if accent == .breath {
                        NoteText("Uses the breath signal from an active Body source. Beats stay muted when the signal is missing.")
                    }
                    let percent = Int((100 * haptics.limit).rounded())
                    Text("Intensity limit · \(percent)%")
                    Slider(value: Binding(get: { haptics.limit }, set: { haptics.setLimit($0) }),
                           in: 0...FieldHapticPulse.maximumIntensity, step: 0.05)
                        .accessibilityLabel("Intensity limit").accessibilityValue("\(percent) percent")
                }
                Text(status)
                if let pulse = haptics.last {
                    let texture = pulse.texture == .crisp ? "Crisp" : "Rounded"
                    Text("\(pulse.position.spoken) · This device · \(texture) · \(Int((pulse.intensity * 100).rounded()))%")
                        .monospacedDigit()
                        .accessibilityLabel("Last pulse. \(pulse.position.spoken). This device. \(texture). Intensity \(Int((pulse.intensity * 100).rounded())) percent.")
                }
            }
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.Color.background)
        .task(id: phase == .active && haptics.state == .armed && audio.isPlaying) {
            guard phase == .active, haptics.state == .armed, audio.isPlaying else { return }
            while !Task.isCancelled && audio.isPlaying && phase == .active && haptics.state == .armed {
                let project = store.project
                let heard = audio.heardTick(in: project)
                if heard.isFinite, heard >= 0, heard <= Double(MusicalTime.maximumTick) {
                    haptics.observe(tick: TimelineGeometry.tick(clamping: heard),
                                    meter: audio.playedMeterMap(of: project),
                                    uptime: ProcessInfo.processInfo.systemUptime, strength: strength)
                }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
        }
        .onChange(of: audio.isPlaying) { _, playing in if !playing { haptics.transportStopped() } }
        .onChange(of: phase) { _, value in if value != .active { haptics.mute() } }
        .onDisappear { haptics.mute() }
    }

    private var showsPicture: Bool { pictureChoice ?? !reduceMotion }

    private var strength: Double? {
        switch accent {
        case .beat: return 1
        case .level:
            let peak = audio.meterLevel(nil)
            return Double(max(0, max(peak.left, peak.right))).squareRoot()
        case .breath: return audio.modulation.value(.breath)
        }
    }

    private var status: String {
        guard haptics.available else { return "Haptics unavailable on this device." }
        switch haptics.state {
        case .off: return "Muted"
        case .armed: return audio.isPlaying ? "Following the song" : "Armed · Start playback"
        case .unavailable: return "Haptics unavailable on this device."
        case .interrupted: return "Haptic output stopped. Turn it on again to retry."
        }
    }
}
