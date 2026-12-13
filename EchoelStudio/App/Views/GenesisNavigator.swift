import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI

/// The only view that polls live inputs. The result list and the song stay still until Pin.
struct GenesisNavigator: View {
    private typealias Focus = GenesisLandscape.Focus
    private enum Control: String, CaseIterable {
        case touch = "Manual", pulse = "Breath and pulse", tilt = "Phone tilt", member = "MIDI slide and pressure"
    }
    private enum Display: String, CaseIterable { case flat = "Map", depth = "3D", text = "List" }
    private struct Poll: Equatable {
        let control: Control
        let enabled: Bool
    }
    @Environment(AudioEngine.self) private var engine
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(PhoneMotionSource.self) private var phone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @State private var control = Control.touch
    @State private var display = Display.flat
    @State private var manual = Focus(0.5, 0.5)
    @State private var live: Focus?
    @State private var session = UUID()
    @State private var angle = 25.0
    @State private var status = ""
    let points: [GenesisLandscape.Point]
    let tempo: Double
    let allowed: Bool
    let pin: (GenesisLandscape.Point, GenesisLandscape.Focus) -> Void

    private var cursor: Focus { live ?? manual }
    private var polling: Poll { Poll(control: control, enabled: allowed && phase == .active) }

    var body: some View {
        let closest = points.min { $0.cost(at: cursor, tempo: tempo) < $1.cost(at: cursor, tempo: tempo) }
        return EchoelSection("Explore", footer: "Pin changes the proposal only. The list below stays in place while you explore. Every point can also be chosen by name.") {
            Picker("View", selection: $display) {
                ForEach(Display.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(minHeight: Theme.Size.touch)
            Picker("Control", selection: $control) {
                ForEach(Control.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(minHeight: Theme.Size.touch)
            if control == .pulse || control == .tilt {
                BodySourceMenu().frame(minHeight: Theme.Size.touch)
                NoteText(BodySourceMenu.safetyLine)
                NoteText(control == .pulse
                    ? "Breath moves colour. Camera or strap pulse shapes rhythm intensity. Breath needs several clean intervals. Apple Health is excluded."
                    : "Tilt sideways for colour and forward for drive. Turn on Phone Motion in Body Source.")
            }
            if control == .member {
                NoteText("Hold a member note on MIDI channels 2–16. Slide (CC74) and pressure move the cursor. Pin a sound to set its blend.")
            }
            if control != .touch {
                NoteText(status)
                Button("Use Manual Controls") { useManual() }.buttonStyle(EchoelRowButtonStyle())
            }
            if display != .text {
                if !reduceMotion || control == .touch {
                    LandscapePlot(points: points, cursor: cursor, nearest: closest?.id,
                                  angle: display == .depth ? angle : 0, depth: display == .depth) { position in
                        useManual()
                        manual = position
                    }
                    .frame(height: 226)
                    .accessibilityHidden(true)
                } else {
                    NoteText("Reduce Motion is on. The nearest match updates without moving the map.")
                }
                if display == .depth {
                    Stepper("Orbit \(Int(angle))°", value: $angle, in: -60...60, step: 5)
                        .frame(minHeight: Theme.Size.touch)
                    NoteText("Depth follows tempo for rhythms and audio, and brightness for sounds. Tap the projected point to focus it.")
                }
            }
            if let closest {
                Button {
                    pin(closest, cursor)
                } label: {
                    Label("Pin \(closest.title)", systemImage: "pin")
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.touch, alignment: .leading)
                }
                .buttonStyle(EchoelRowButtonStyle())
                .accessibilityValue("Colour \(Int((cursor.colour * 100).rounded())) percent, drive \(Int((cursor.drive * 100).rounded())) percent")
                .accessibilityHint("Selects this match and holds the current musical settings.")
                .accessibilityIdentifier("studio.genesis.pin")
                .disabled(!allowed)
            }
            if control == .touch {
                LandscapeAxis(title: "Colour", value: Binding(get: { manual.colour },
                    set: { manual = Focus($0, manual.drive) }))
                LandscapeAxis(title: "Drive", value: Binding(get: { manual.drive },
                    set: { manual = Focus(manual.colour, $0) }))
                Button("Centre Cursor") { manual = Focus(0.5, 0.5) }
                    .buttonStyle(EchoelRowButtonStyle())
            }
        }
        .onAppear { if voiceOver || reduceMotion { display = .text } }
        .onChange(of: voiceOver) { _, on in if on { display = .text } }
        .onChange(of: reduceMotion) { _, on in if on { display = .text } }
        .onChange(of: polling) { _, _ in live = nil }
        .task(id: polling) { await observe(polling) }
    }

    private func useManual() {
        control = .touch
        live = nil
    }

    private func observe(_ mode: Poll) async {
        guard mode.enabled, mode.control != .touch else {
            status = "Live input paused. Manual controls remain available."
            return
        }
        let token = UUID()
        session = token
        if mode.control == .member { engine.live.followLandscape(token) }
        defer {
            if mode.control == .member { engine.live.leaveLandscape(token) }
        }
        while !Task.isCancelled, polling == mode, token == session {
            let update: Focus?
            var line: String
            switch mode.control {
            case .touch: return
            case .pulse:
                let valid = strap.isOn ? strap.flowPulse != nil : camera.flowPulse != nil
                let measuring = strap.isOn ? strap.measuring : camera.measuring
                let breath = valid && measuring.contains(.breath) ? engine.modulation.shareableValue(.breath) : nil
                let pulse = valid && measuring.contains(.heartRate) ? engine.modulation.shareableValue(.heartRate) : nil
                update = .resolving(manual: manual, x: breath, y: pulse)
                line = breath == nil ? "Pulse active. Waiting for breath." : "Following breath and pulse."
            case .tilt:
                let x = phone.measuring.contains(.motionTiltX) ? engine.modulation.value(.motionTiltX) : nil
                let y = phone.measuring.contains(.motionTiltY) ? engine.modulation.value(.motionTiltY) : nil
                update = .resolving(manual: manual, x: x, y: y)
                line = "Following phone tilt."
            case .member:
                update = engine.live.landscapePosition(token, manual: manual)
                line = "Following your controller."
            }
            if let update {
                let next = (live ?? manual).approaching(update, fraction: 0.4)
                if live == nil || cursor.distance(to: next) > 0.004 { live = next }
            } else {
                live = nil
                line = "Waiting for a fresh signal. The cursor uses your manual settings."
            }
            if status != line { status = line }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }
}

/// A continuous slider and an independent one-percent alternative.
struct LandscapeAxis: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("\(title) · \(Int((value * 100).rounded()))%").font(.body.monospacedDigit())
            HStack(spacing: Theme.Space.m) {
                nudge(-1, symbol: "minus")
                Slider(value: $value, in: 0...1)
                    .frame(minHeight: Theme.Size.touch)
                    .accessibilityLabel(title)
                    .accessibilityValue(value.formatted(.percent))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: adjust(1)
                        case .decrement: adjust(-1)
                        @unknown default: break
                        }
                    }
                nudge(1, symbol: "plus")
            }
        }
    }

    private func nudge(_ sign: Int, symbol: String) -> some View {
        Button { adjust(sign) } label: {
            Image(systemName: symbol).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((sign > 0 ? "Increase " : "Decrease ") + title)
        .accessibilityValue(value.formatted(.percent))
        .disabled(sign > 0 ? value >= 1 : value <= 0)
    }

    private func adjust(_ sign: Int) { value = min(1, max(0, value + Double(sign) / 100)) }
}

private struct LandscapePlot: View {
    typealias Point = GenesisLandscape.Point
    let points: [Point]
    let cursor: GenesisLandscape.Focus
    let nearest: String?
    let angle: Double
    let depth: Bool
    let select: (GenesisLandscape.Focus) -> Void

    private func position(_ point: GenesisLandscape.Focus, bpm: Double?, size: CGSize) -> CGPoint {
        let x = point.colour - 0.5, y = 0.5 - point.drive
        let z = (bpm.map { min(1, max(0, ($0 - 50) / 160)) } ?? point.colour) - 0.5
        let radians = angle * .pi / 180
        let scale = depth ? 0.63 / (1 - 0.24 * (z * cos(radians) - x * sin(radians))) : 1
        let horizontal = depth ? x * cos(radians) + z * sin(radians) : x
        return CGPoint(x: 18 + (0.5 + horizontal * scale) * (size.width - 36),
                       y: 18 + (0.5 + y * scale) * (size.height - 36))
    }

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                let mark = position(cursor, bpm: nil, size: size)
                for step in 0...4 {
                    let f = Double(step) / 4
                    let guide = position(.init(f, f), bpm: nil, size: size)
                    var lines = Path()
                    lines.move(to: CGPoint(x: guide.x, y: 14))
                    lines.addLine(to: CGPoint(x: guide.x, y: size.height - 14))
                    lines.move(to: CGPoint(x: 14, y: guide.y))
                    lines.addLine(to: CGPoint(x: size.width - 14, y: guide.y))
                    context.stroke(lines, with: .color(Theme.Color.borderStrong), lineWidth: 0.7)
                }
                for point in points {
                    let p = position(point.position, bpm: point.bpm, size: size)
                    let selected = point.id == nearest
                    let radius: CGFloat = selected ? 8 : 4
                    let dot = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                    if selected {
                        var line = Path()
                        line.move(to: mark)
                        line.addLine(to: p)
                        context.stroke(line, with: .color(Theme.Color.accent), lineWidth: 2)
                        context.stroke(Path(ellipseIn: dot.insetBy(dx: -4, dy: -4)), with: .color(Theme.Color.text), lineWidth: 2)
                    }
                    context.fill(Path(ellipseIn: dot), with: .color(selected ? Theme.Color.accent : Theme.Color.textSecondary))
                }
                let rect = CGRect(x: mark.x - 12, y: mark.y - 12, width: 24, height: 24)
                context.stroke(Path(rect), with: .color(Theme.Color.accent), lineWidth: 2)
            }
            .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.medium))
            .contentShape(Rectangle())
            .onTapGesture { location in
                let size = proxy.size
                if depth {
                    func distance(_ point: Point) -> CGFloat {
                        let p = position(point.position, bpm: point.bpm, size: size)
                        return hypot(p.x - location.x, p.y - location.y)
                    }
                    if let point = points.min(by: { distance($0) < distance($1) }) { select(point.position) }
                } else {
                    select(.init(Double((location.x - 18) / max(1, size.width - 36)),
                                 1 - Double((location.y - 18) / max(1, size.height - 36))))
                }
            }
        }
    }
}
