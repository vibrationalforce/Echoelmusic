import EchoelCore
import EchoelDSP
import EchoelEngine
import SwiftUI

/// The live synth's membranes as they swing (`FieldMeter.membrane`): a dot per point of the square,
/// as large as the point moves, so the lines that rest stay empty. Drawn from the state the sound
/// itself was made of (`MembraneStage`), read where the speaker plays it — no analysis, no clock of
/// its own. A leaf by construction (Law 6).
///
/// Small dots on the ground, never filled areas, and their light passes the `FlashLimit`. Under
/// Reduce Motion the picture is redrawn twice a second and settles slowly.
struct FieldMembraneView: View {
    let reduceMotion: Bool
    @Environment(AudioEngine.self) private var engine
    @State private var follower = MembraneFollower()

    var body: some View {
        ForegroundTimeline(.animation(minimumInterval: reduceMotion ? 0.5 : 1.0 / 30)) { date in
            let shown = follower.shown(engine.heardMembrane(), at: date, calm: reduceMotion)
            VStack(spacing: Theme.Space.xs) {
                Text(Self.reading(shown.figure))
                    .font(Theme.Font.value)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Color.text)
                    .lineLimit(1)
                    .dynamicTypeSize(...Theme.Accessibility.denseStripLimit)
                Canvas { canvas, size in
                    FieldMembraneView.draw(shown, in: &canvas, size: size)
                }
            }
            .padding(.top, Theme.Space.s)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Membrane of the live synth")
            .accessibilityValue(Self.spoken(shown.figure))
        }
        .background(Theme.Color.background)
        .onChange(of: engine.membrane.isOn) { follower = MembraneFollower() }
        .onChange(of: engine.membrane.breathTurnsPicture) { follower = MembraneFollower() }
    }

    private static func draw(_ shown: MembraneFollower.Shown, in canvas: inout GraphicsContext, size: CGSize) {
        let inset: CGFloat = 12
        let side = Swift.min(size.width, size.height) - 2 * inset
        guard side > 0 else { return }
        // At the top, so the controls under it cover as little of it as they can.
        let origin = CGPoint(x: (size.width - side) / 2, y: inset)
        canvas.stroke(Path(CGRect(origin: origin, size: CGSize(width: side, height: side))),
                      with: .color(Theme.Color.border), lineWidth: 1)
        let level = shown.figure.level
        guard level > 0, shown.light > 0 else { return }
        let cells = 20
        let pitch = side / CGFloat(cells)
        var dots = Path()
        for row in 0..<cells {
            for column in 0..<cells {
                let x = (Double(column) + 0.5) / Double(cells), y = (Double(row) + 0.5) / Double(cells)
                let share = CGFloat(Swift.min(1, shown.figure.displacement(x: x, y: y) / level))
                let width = pitch * 0.45 * share
                // (0, 0) of the membrane is its lower left corner.
                let centre = CGPoint(x: origin.x + side * CGFloat(x), y: origin.y + side * CGFloat(1 - y))
                dots.addEllipse(in: CGRect(x: centre.x - width / 2, y: centre.y - width / 2, width: width, height: width))
            }
        }
        canvas.fill(dots, with: .color(Theme.Color.accent.opacity(shown.light)))
    }

    private static func degrees(_ figure: MembraneFigure) -> Int { Int((figure.angle * 180 / Double.pi).rounded()) }

    private static func reading(_ figure: MembraneFigure) -> String {
        guard figure.hertz > 0 else { return "—" }
        return String(format: "%.1f Hz · %d°", figure.hertz, degrees(figure))
    }

    private static func spoken(_ figure: MembraneFigure) -> String {
        guard figure.hertz > 0 else { return "Still" }
        return "\(Int(figure.hertz.rounded())) hertz, turned \(degrees(figure)) degrees"
    }
}

/// The picture's easing and its flash guard. A plain class the view owns: it changes every frame,
/// and nothing observes it.
@MainActor
final class MembraneFollower {
    struct Shown {
        var figure: MembraneFigure
        /// 0 … 1 after the flash guard.
        var light: Double
    }

    private var figure = MembraneFigure.still
    private var light = FlashLimit()
    private var last: Date?

    func shown(_ heard: MembraneFigure, at now: Date, calm: Bool) -> Shown {
        let seconds = last.map { Swift.min(Swift.max(now.timeIntervalSince($0), 0), 1) } ?? 0
        last = now
        figure = figure.eased(towards: heard, after: seconds, tau: calm ? 1 : 0.12)
        let decibels = figure.level > 0 ? 20 * Foundation.log10(figure.level) : -Double.infinity
        // The plate's own range from just visible to fully lit.
        let span = ChladniPlate.fullDecibels - ChladniPlate.quietDecibels
        let target = decibels.isFinite ? (decibels - ChladniPlate.quietDecibels) / span : 0
        return Shown(figure: figure, light: light.next(towards: target, after: seconds))
    }
}

/// In the existing Looks menu so it cannot cover the exit or the playable grid.
/// While the synth is on it stays accessible even if a different picture is chosen.
struct FieldMembraneControls: View {
    @Environment(AudioEngine.self) private var engine
    @AppStorage(FieldMeter.storageKey) private var meterName = FieldMeter.off.rawValue

    var body: some View {
        if FieldMeter(stored: meterName) == .membrane || engine.membrane.isOn {
            Menu(engine.membrane.isOn ? "Membrane · On" : "Membrane · Off") {
                Toggle("Membrane on Live Synth", isOn: choice.isOn)
                    .accessibilityIdentifier("field.membrane.enabled")
                if engine.membrane.isOn {
                    Menu("Angle · \(engine.membrane.angleDegrees)°") {
                        Button("Increase by 1 degree") { choice.angleDegrees.wrappedValue += 1 }
                            .disabled(engine.membrane.angleDegrees >= 90)
                        Button("Decrease by 1 degree") { choice.angleDegrees.wrappedValue -= 1 }
                            .disabled(engine.membrane.angleDegrees <= 0)
                        ForEach(Array(stride(from: 0, through: 90, by: 15)), id: \.self) { degrees in
                            Button("\(degrees)°") { choice.angleDegrees.wrappedValue = degrees }
                        }
                    }
                    Toggle("Breath Turns the Sound", isOn: choice.breathTurnsSound)
                    Toggle("Breath Turns the Picture", isOn: choice.breathTurnsPicture)
                }
                Text("Live synth only. Not kept in the song or an export.")
            }
        }
    }

    private var choice: Binding<MembraneChoice> {
        Binding(get: { engine.membrane }, set: { engine.setMembrane($0) })
    }
}
