import EchoelCore
import SwiftUI

/// The same pad on the live instrument and on the track. Only the two parameters enter the
/// song. Tapping works immediately. Capture drags only on request, leaving scrolling available.
struct AcousticMorphPad: View {
    let track: Track
    let generation: Int
    @Environment(ParameterWriter.self) private var writer
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @State private var cycles = 1
    @State private var arc = AcousticArc.harp
    @State private var depth = AcousticArc.Depth.gentle
    @State private var outcome: String?
    @State private var sliding = false
    @State private var gestureGeneration: Int?
    @State private var passPoint: CGPoint?
    @State private var failed = false
    @GestureState private var touching = false

    private var writing: Bool { writer.isWriting && engine.isPlaying }
    private var point: CGPoint {
        if writing, let passPoint { return passPoint }
        return CGPoint(x: track.instrument.value(.morphX), y: track.instrument.value(.morphY))
    }

    private var readout: String {
        "X \(Int((point.x * 100).rounded()))% · Y \(Int((point.y * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text("Acoustic Morph XY").font(Theme.Font.label).accessibilityAddTraits(.isHeader)
            Text("Left to right: strings to bars. Move up for a brighter, longer ring.")
                .font(Theme.Font.caption).foregroundStyle(Theme.Color.textSecondary)
            ends("Steel", "Glockenspiel", at: 1)
            surface
            ends("Nylon", "Marimba", at: 0)
            Button { select(0.5, 0.5) } label: {
                Text("Center · \(readout)").frame(maxWidth: .infinity, minHeight: Theme.Size.touch)
            }
            .accessibilityLabel("Center both axes")
            .accessibilityValue(readout)
            Toggle("Drag to morph", isOn: $sliding)
                .toggleStyle(EchoelToggleStyle())
                .accessibilityHint("When off, tap to set a position or swipe to scroll.")
            motionPanel
            if failed {
                Text("Could not save both axes. Check the track and automation lanes.")
                    .foregroundStyle(Theme.Color.warning).font(Theme.Font.caption)
            }
        }
        .onChange(of: touching) { _, down in if !down { finish() } }
        .onChange(of: generation) { _, _ in finish(); passPoint = nil }
        .onChange(of: writing) { _, _ in finish(); passPoint = nil }
        .onDisappear { finish() }
    }

    private var motionPanel: some View {
        DisclosureGroup("Resonance · 16 beats") {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("Draw a rise and return on both XY lanes starting with the 16-beat phrase containing the playhead. Uses music time only. Existing lanes are protected.")
                    .font(Theme.Font.caption)
                Picker("Path", selection: $arc) {
                    ForEach(AcousticArc.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.pickerStyle(.menu).frame(minHeight: 52)
                Picker("Movement", selection: $depth) {
                    Text("Gentle").tag(AcousticArc.Depth.gentle)
                    Text("Full").tag(AcousticArc.Depth.full)
                }.pickerStyle(.menu).frame(minHeight: 52)
                Stepper("Phrases · \(cycles)", value: $cycles, in: 1...8)
                    .frame(minHeight: 52)
                let pctX = Int((arc.crest.x * 100).rounded())
                let pctY = Int((arc.crest.y * 100).rounded())
                Text("Full movement reaches X \(pctX)% and Y \(pctY)%. Gentle moves 40% of the way.")
                    .font(Theme.Font.caption)
                Button { writeArc() } label: {
                    Text("Add Resonance to both lanes")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.bordered)
                .disabled(writer.isWriting || touching || engine.isPlaying)
                if writer.isWriting || engine.isPlaying {
                    Text("Stop playback and turn off automation write to add the phrase.")
                }
                if let outcome { Text(outcome).font(Theme.Font.caption) }
            }
        }
        .frame(minHeight: 52)
        .onChange(of: track.instrument.preset, initial: true) { _, preset in
            arc = AcousticArc(rawValue: preset) ?? .harp
            outcome = nil
        }
    }

    private func writeArc() {
        guard generation == store.documentGeneration, !writer.isWriting, !engine.isPlaying, !touching else { return }
        let tick = engine.restingTick
        guard let commands = arc.proposal(for: track.id, in: store.project, at: tick, depth: depth, cycles: cycles) else {
            outcome = "No change. Check for existing XY or Engine automation, a matching destination or the end of the timeline."
            return
        }
        writer.endGesture()
        do {
            try store.perform(commands, title: "Add Resonance to both lanes")
            let start = Int(tick / AcousticArc.phrase) * 16 + 1
            outcome = "Added beats \(start)–\(start + cycles * 16 - 1). Undo removes both lanes."
        } catch {
            outcome = "Could not add both lanes. The song is unchanged."
        }
    }

    private func ends(_ left: String, _ right: String, at y: CGFloat) -> some View {
        HStack(spacing: Theme.Space.s) {
            corner(left, 0, y)
            corner(right, 1, y)
        }
    }

    private func corner(_ title: String, _ x: CGFloat, _ y: CGFloat) -> some View {
        let selected = point == CGPoint(x: x, y: y)
        return Button { select(x, y) } label: {
            Text(title).font(Theme.Font.label).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: max(48, Theme.Size.touch))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .strokeBorder(selected ? Theme.Color.accent : Theme.Color.borderStrong, lineWidth: selected ? 2 : 1))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var surface: some View {
        GeometryReader { area in
            let size = area.size
            let px = 12 + point.x * max(0, size.width - 24)
            let py = 12 + (1 - point.y) * max(0, size.height - 24)
            let pad = ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.Color.surfaceRaised)
                Rectangle().fill(Theme.Color.borderStrong).frame(width: 1).position(x: px, y: size.height / 2)
                Rectangle().fill(Theme.Color.borderStrong).frame(height: 1).position(x: size.width / 2, y: py)
                Circle().fill(Theme.Color.accent).frame(width: 20, height: 20).position(x: px, y: py)
            }
            .contentShape(Rectangle())
            if sliding {
                pad.gesture(DragGesture(minimumDistance: 0)
                    .updating($touching) { _, state, _ in state = true }
                    .onChanged { value in move(value.location, in: size) }
                    .onEnded { _ in finish() })
            } else {
                pad.onTapGesture { location in move(location, in: size); finish() }
            }
        }
        .frame(height: 180)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Acoustic Morph XY")
        .accessibilityValue(readout)
        .accessibilityAction(named: "More string") { select(point.x - 0.05, point.y) }
        .accessibilityAction(named: "More bar") { select(point.x + 0.05, point.y) }
        .accessibilityAction(named: "Brighter") { select(point.x, point.y + 0.05) }
        .accessibilityAction(named: "Warmer") { select(point.x, point.y - 0.05) }
    }

    private func move(_ location: CGPoint, in size: CGSize) {
        guard size.width > 24, size.height > 24 else { return }
        apply((location.x - 12) / (size.width - 24), 1 - (location.y - 12) / (size.height - 24))
    }

    private func select(_ x: CGFloat, _ y: CGFloat) {
        apply(x, y)
        finish()
    }

    private func apply(_ x: CGFloat, _ y: CGFloat) {
        guard x.isFinite, y.isFinite else { return }
        if gestureGeneration == nil {
            writer.endGesture()
            gestureGeneration = generation
        }
        guard gestureGeneration == generation else { return }
        let h = min(1, max(0, Double(x))), v = min(1, max(0, Double(y)))
        failed = !writer.setAcousticMorph(track.id, generation: generation, x: h, y: v)
        if !failed && writing { passPoint = CGPoint(x: h, y: v) }
    }

    private func finish() {
        guard gestureGeneration != nil else { return }
        gestureGeneration = nil
        writer.endGesture()
    }
}
