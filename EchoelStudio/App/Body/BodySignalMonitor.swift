import SwiftUI
import EchoelCore

/// Read by the transport leaf. A lost pulse can coexist with live motion.
@MainActor
struct BodyMonitorState {
    let source: String
    let words: String
    let shortLabel: String
    let symbol: String
    let live: Bool
    var label: String { source + " · " + words }

    init(strap: HeartRateStrap, camera: CameraPulseSource, health: HealthHeartRate, motion: PhoneMotionSource) {
        let rate: Int?
        let age: Int64?
        let cue: String
        if strap.isOn {
            source = "Strap"
            rate = strap.beatsPerMinute
            age = rate == nil ? strap.readingAge : nil
            cue = PulseReading.words(for: strap.status)
        } else if camera.isOn {
            source = "Camera"
            rate = camera.beatsPerMinute
            age = rate == nil ? camera.readingAge : nil
            cue = PulseReading.words(for: camera.status, cue: camera.cue)
        } else if health.isOn {
            source = "Health"
            rate = health.beatsPerMinute
            age = rate == nil ? health.readingAge : nil
            cue = PulseReading.words(for: health.status)
        } else {
            source = motion.filterTrack != nil ? "Handfilter" : (motion.isOn ? "Motion" : "Biofeedback")
            live = motion.status == .measuring
            switch motion.status {
            case .off: words = motion.pauseReason == nil ? "Off" : "Pausiert"
            case .unavailable: words = "Unavailable"
            case .waiting: words = "Waiting"
            case .measuring: words = "Live"
            }
            shortLabel = words
            symbol = live ? "move.3d" : "waveform"
            return
        }
        live = rate != nil
        if let rate {
            words = "\(rate) BPM"
            shortLabel = String(rate)
            symbol = "heart.fill"
        } else {
            words = age == nil ? cue : "Signal lost · " + cue
            shortLabel = age == nil ? cue : "Lost"
            symbol = age == nil ? "heart" : "waveform.slash"
        }
    }
}

/// Opens inline under the transport. Only the detail leaf samples the trace, once per second
/// while it is visible. No recordings, raw readings, dialogs or changes to the song.
struct BodySignalMonitor: View {
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var motion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            BodySourceMenu()
                .frame(minHeight: Theme.Size.touch)
                .accessibilityHint("Choose which source feeds the monitor and the song.")
            ViewThatFits(in: .vertical) {
                readout.fixedSize(horizontal: false, vertical: true)
                ScrollView { readout }
            }
            .frame(maxHeight: verticalSizeClass == .compact ? 82 : (typeSize.isAccessibilitySize ? 164 : 110))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Biofeedback monitor details")
    }

    private var readout: some View {
        let active = strap.isOn || camera.isOn || health.isOn || motion.isOn
        return Group {
            if active {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let state = BodyMonitorState(strap: strap, camera: camera, health: health, motion: motion)
                    let age = strap.isOn ? strap.readingAge : (camera.isOn ? camera.readingAge : health.readingAge)
                    let channels = strap.measuring.union(camera.measuring).union(health.measuring).union(motion.measuring)
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(state.label)
                            .font(Theme.Font.label)
                        if let age { Text("Last accepted reading: \(age) s ago").monospacedDigit() }
                        if let quality = camera.monitorQuality, quality.isFinite {
                            Text("Camera signal quality: \(Int((quality * 100).rounded()))%")
                            if !reduceMotion {
                                let trace = camera.monitorWaveform
                                if trace.count > 1 {
                                    CameraSignalTrace(samples: trace).frame(height: 22).accessibilityHidden(true)
                                }
                            }
                        }
                        let names = ModulateMenu.sources.filter { channels.contains($0.0) }.map { $0.1 }
                        if motion.filterTrack != nil {
                            Text(motion.status == .measuring ? "Handfilter: aktiv" : "Handfilter: wartet auf Bewegungssensor")
                        }
                        if !names.isEmpty { Text("Live: " + names.joined(separator: ", ")) }
                        else if motion.filterTrack == nil { Text("No live modulation signals") }
                    }
                }
            } else {
                Text(motion.pauseReason ?? "Body sources are off.")
            }
        }
        .font(Theme.Font.body)
        .foregroundStyle(Theme.Color.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CameraSignalTrace: View {
    let samples: [Float]

    var body: some View {
        Canvas { context, size in
            guard samples.count > 1 else { return }
            var trace = Path()
            var begins = true
            for (index, sample) in samples.enumerated() {
                guard sample.isFinite else { begins = true; continue }
                let point = CGPoint(x: size.width * CGFloat(index) / CGFloat(samples.count - 1),
                                    y: size.height * (1 - CGFloat(min(1, max(-1, sample)))) / 2)
                if begins { trace.move(to: point); begins = false }
                else { trace.addLine(to: point) }
            }
            context.stroke(trace, with: .color(Theme.Color.accent), lineWidth: 2)
        }
    }
}
