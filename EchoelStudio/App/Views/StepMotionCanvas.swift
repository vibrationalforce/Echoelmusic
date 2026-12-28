import EchoelCore
import SwiftUI

/// The strip plots normalized knob travel. The actual lane interpolates in native units.
struct StepMotionCanvas: View {
    let lane: StepMotion.Lane
    let row: ParameterDescriptor
    let color: Color
    let live: Bool
    let currentLane: () -> StepMotion.Lane
    let change: (StepMotion.Lane) -> Void
    let playhead: () -> Int?
    @State private var cursor = 0
    @State private var previous: Int?
    @State private var heldPosition: Double?
    @State private var outside = false
    @GestureState private var dragging = false

    private var selected: Int { min(max(0, cursor), lane.values.count - 1) }

    var body: some View {
        VStack(spacing: Theme.Space.xxs) {
            GeometryReader { proxy in
                Canvas { context, size in
                    paint(in: &context, size: size)
                }
                .background(Theme.Color.background, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                .contentShape(Rectangle())
                .gesture(stroke(size: proxy.size))
                .accessibilityElement()
                .accessibilityLabel("Motion step \(selected + 1) of \(lane.values.count)")
                .accessibilityValue(ParameterFormat.spoken(value, descriptor: row))
                .accessibilityHint("Swipe up or down for depth. Use actions for the next or previous step.")
                .accessibilityAction(named: "Previous step") { cursor = max(0, selected - 1) }
                .accessibilityAction(named: "Next step") { cursor = min(lane.values.count - 1, selected + 1) }
                .accessibilityAdjustableAction { direction in
                    let delta: Double
                    switch direction {
                    case .increment: delta = 0.02
                    case .decrement: delta = -0.02
                    @unknown default: return
                    }
                    var edited = currentLane()
                    guard edited.values.indices.contains(selected) else { return }
                    edited.draw(at: selected, position: edited.values[selected] + delta)
                    change(edited)
                }
            }
            .frame(height: 76)
            .onChange(of: dragging) { _, down in if !down { finishStroke() } }
            .onChange(of: live) { _, _ in finishStroke(); outside = false }
            .onChange(of: lane.values.count) { _, _ in finishStroke(); cursor = 0 }
            // A stationary finger produces no drag events. Sample the transport only
            // while held, and read the current draft instead of the task's first frame.
            .task(id: live && dragging) { @MainActor in
                guard live, dragging else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard dragging, let position = heldPosition else { return }
                    record(position, moved: false)
                }
            }
            HStack {
                Text(outside ? "Play inside the selected range" : "Step \(selected + 1) · \(ParameterFormat.text(value, descriptor: row))")
                Spacer()
                Text(live ? "Touch REC · draft" : "Draft")
            }.font(Theme.Font.caption).monospacedDigit().accessibilityHidden(true)
        }
    }

    private var value: Double { row.movedValue(forNormalized: lane.values[selected]) }

    private func stroke(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { event in
                let p = event.location
                guard p.x.isFinite, p.y.isFinite, size.width > 0, size.height > 0 else { return }
                let position = 1 - Double(p.y / size.height)
                if live {
                    heldPosition = position
                    record(position, moved: true)
                } else {
                    let x = min(1, max(0, p.x / size.width))
                    let index = min(lane.values.count - 1, Int(x * CGFloat(lane.values.count)))
                    draw(index, position)
                }
            }
            .onEnded { _ in finishStroke() }
    }

    private func finishStroke() {
        previous = nil
        heldPosition = nil
    }

    private func record(_ position: Double, moved: Bool) {
        guard let index = playhead() else { outside = true; previous = nil; return }
        if moved || index != previous { draw(index, position) }
    }

    private func draw(_ index: Int, _ position: Double) {
        outside = false
        var edited = currentLane()
        guard !edited.values.isEmpty, edited.values.count == lane.values.count else { return }
        edited.draw(at: index, position: position, from: previous, live: live)
        previous = index
        cursor = index % edited.values.count
        change(edited)
    }

    private func paint(in context: inout GraphicsContext, size: CGSize) {
        let width = size.width / CGFloat(lane.values.count)
        var line = Path()
        for (index, position) in lane.values.enumerated() {
            let x = CGFloat(index) * width
            let y = 2 + CGFloat(1 - position) * (size.height - 4)
            let cell = CGRect(x: x, y: 0, width: width, height: size.height)
            if index == selected {
                context.fill(Path(cell), with: .color(color.opacity(0.24)))
            }
            let strength = index.isMultiple(of: 4) ? 0.35 : 0.12
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                         with: .color(Theme.Color.text.opacity(strength)))
            let here = CGPoint(x: x, y: y)
            if index == 0 { line.move(to: here) } else { line.addLine(to: here) }
            if lane.hold { line.addLine(to: CGPoint(x: x + width, y: y)) }
            let dot = CGRect(x: x - 2, y: y - 2, width: 4, height: 4)
            context.fill(Path(ellipseIn: dot), with: .color(Theme.Color.text))
        }
        if !lane.hold, let first = lane.values.first {
            line.addLine(to: CGPoint(x: size.width, y: 2 + CGFloat(1 - first) * (size.height - 4)))
        }
        context.stroke(line, with: .color(color), lineWidth: 2)
    }
}
