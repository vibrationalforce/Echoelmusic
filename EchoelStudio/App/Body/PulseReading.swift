import SwiftUI
import EchoelCore

/// The transport's signal monitor. The button occupies the same width when a source
/// starts or loses a reading, so the deck and editing controls stay under the finger.
struct PulseReading: View {
    var showsWords = true
    @ScaledMetric(relativeTo: .headline) private var numberWidth: CGFloat = Theme.Size.pulseReading
    @ScaledMetric(relativeTo: .subheadline) private var wordsWidth: CGFloat = Theme.Size.pulseWords

    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health

    var expanded: Bool
    var open: () -> Void
    @Environment(PhoneMotionSource.self) private var motion

    var body: some View {
        let signal = BodyMonitorState(strap: strap, camera: camera, health: health, motion: motion)
        Button(action: open) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: signal.symbol)
                    .foregroundStyle(signal.live ? Theme.Color.accent : Theme.Color.textSecondary)
                Text(showsWords ? signal.label : signal.shortLabel)
                    .font(Theme.Font.label).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(Theme.Color.text)
            .frame(width: showsWords ? wordsWidth : numberWidth, alignment: .center)
            .frame(minHeight: Theme.Size.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Biofeedback signal monitor")
        .accessibilityValue(signal.label + (expanded ? ", expanded" : ", collapsed"))
        .accessibilityHint(expanded ? "Hide signal details." : "Show source, last reading and available modulation signals.")
    }

    static func words(for status: HeartRateStrap.Status) -> String {
        switch status {
        case .off: "Off"
        case .unavailable: "Bluetooth off"
        case .denied: "Bluetooth not allowed"
        case .searching: "Searching"
        case .notFound: "No strap found"
        case .connecting: "Connecting"
        case .connected: "No pulse"
        case .lost: "Strap lost"
        }
    }

    /// Apple Health: a stale reading reads as not measured, never as a number.
    static func words(for status: HealthHeartRate.Status) -> String {
        switch status {
        case .off: "Off"
        case .unavailable: "Health unavailable"
        case .asking: "Asking for Health"
        case .waiting, .measuring: "No recent reading"
        }
    }

    /// While the camera measures, the cue says what the finger should do; otherwise the status.
    static func words(for status: CameraPulseSource.Status, cue: PulseCue) -> String {
        switch status {
        case .off: "Off"
        case .unavailable: "Camera unavailable"
        case .denied: "Camera not allowed"
        case .starting: "Starting camera"
        case .measuring: cue.shortLabel
        case .interrupted: "Camera paused"
        }
    }
}
