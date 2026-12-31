import EchoelCore
import SwiftUI

/// Monitoring and sensor permissions stay local. Opening the page or applying a song
/// proposal never starts a camera, Bluetooth scan, projection, or headphone renderer.
struct VoiceSceneMonitor: View {
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        Toggle(isOn: Binding(get: { engine.headphoneSpatial }, set: { engine.setHeadphoneSpatial($0) })) {
            Label("Headphone Spatial Monitor", systemImage: "headphones")
        }
        .accessibilityHint("Lets you hear 3D positions in the master mix. The stereo export stays unchanged.")
    }
}

/// Keep pulse readouts out of the editor's body. The existing chooser arbitrates the
/// producers and offers Off. No synthetic breathing oscillator fills a missing estimate.
struct VoiceSceneBody: View {
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            BodySourceMenu()
                .frame(minHeight: Theme.Size.touch)
            if strap.isOn || camera.isOn || health.isOn {
                LabeledContent(strap.isOn ? "Chest strap" : camera.isOn ? "Camera" : "Apple Health") {
                    PulseReading()
                }
                Text(breathStatus)
                    .font(Theme.Font.caption)
                Text(BodySourceMenu.safetyLine)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            } else {
                Text("Heart input is off. Choose a strap or the fingertip camera for heart rate and estimated breath.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
            }
        }
    }

    private var breathStatus: String {
        if health.isOn { return "Apple Health provides heart rate only." }
        if strap.measuring.contains(.breath) || camera.measuring.contains(.breath) {
            return "Breath estimate active from beat intervals."
        }
        return "No breath estimate. It needs a clear pattern of beat intervals."
    }
}

/// A small scope of the Field inputs while editing. The full Metal Field stays on the
/// studio surface or connected display. Pattern choices belong to that renderer.
struct VoiceSceneField: View {
    @AppStorage(FieldWindow.shownKey) private var showWindow = true
    @AppStorage(FieldPattern.storageKey) private var pattern = FieldPattern.rings.rawValue
    @AppStorage(FieldMeter.storageKey) private var meter = FieldMeter.off.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            VoiceFieldScope()
                .frame(height: 148)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
            Text("Inner ring follows the master. Breath moves the outer ring when an estimate is available.")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
            HStack {
                FieldPatternMenu()
                Text(display)
                    .font(Theme.Font.label)
            }
            if !ExternalFieldStage.shared.isShowing {
                Toggle("Show Field window in Studio", isOn: $showWindow)
            }
        }
    }

    private var display: String {
        let surface = ExternalFieldStage.shared.isShowing ? "External display" : "Studio Field"
        let mode = FieldMeter(stored: meter)
        let look = mode == .off ? FieldPattern(stored: pattern).title : mode.title
        return "\(surface) · \(look)"
    }
}

struct VoiceFieldScope: View {
    let microphone: VoiceSession?
    init(microphone: VoiceSession? = nil) { self.microphone = microphone }
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = ScopeMotion()

    var body: some View {
        ForegroundTimeline(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 20)) { date in
            let original = FieldFrame.current(store: store, engine: engine)
            let frame = microphone?.localField(original) ?? original
            let input = microphone == nil ? "" : "voice \(Int((frame.level * 100).rounded())) percent, "
            let shown = motion.next(frame, date: date, still: reduceMotion)
            let moving = !reduceMotion
            let breath = frame.breath != nil
            let colour = Theme.Color.tone(ToneLight.colour(forToneHz: shown.toneHz), saturation: 0.5, brightness: 0.7)
            Canvas { context, size in
                let radius = Swift.min(size.width, size.height) * 0.46
                let centre = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                func ring(_ fraction: CGFloat) -> Path {
                    let r = radius * fraction
                    return Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
                }
                let level = moving ? shown.levelLight : 0
                let spread = moving ? shown.breath : 0.5
                context.stroke(ring(0.39 + 0.22 * level), with: .color(colour.opacity(0.62)), lineWidth: 3)
                context.stroke(ring(0.33), with: .color(colour.opacity(0.26 + 0.3 * shown.beatLight)), lineWidth: 2)
                if breath {
                    context.stroke(ring(0.69 + 0.27 * spread), with: .color(Theme.Color.accent.opacity(0.54)), lineWidth: 2)
                }
                if shown.hasPulse {
                    let light = moving ? shown.centreLight : 0.5
                    context.fill(ring(0.14), with: .color(Theme.Color.accent.opacity(0.3 + 0.36 * light)))
                }
            }
            .background(Theme.Color.background)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(microphone == nil ? "Field signals" : "Voice and body signals")
            .accessibilityValue(input + FieldCanvasView.spoken(frame)
                                + (frame.pulse == nil ? ", no pulse" : "")
                                + (breath ? ", breath available" : ", no breath estimate"))
            .privacySensitive()
        }
    }

    /// The same time and brightness guards as the stage, advanced in this leaf alone.
    private final class ScopeMotion {
        private var motion = FieldMotion()
        private var last: Date?

        func next(_ frame: FieldFrame, date: Date, still: Bool) -> FieldMotion.Shown {
            let elapsed = last.map { date.timeIntervalSince($0) } ?? 0
            last = date
            return motion.step(frame, after: Swift.min(elapsed, 0.5), still: still, patternScale: 1)
        }
    }
}
