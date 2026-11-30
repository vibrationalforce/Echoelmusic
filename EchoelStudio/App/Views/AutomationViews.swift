import EchoelCore
import SwiftUI

/// "Automate" for one owner: every parameter of it that has no lane yet. A new lane starts
/// with one point holding the parameter's current value.
struct AutomateMenu: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let owner: ParameterAddress.Owner

    /// One loaded unit of the track and its parameters that have no lane yet.
    private struct UnitParameters: Identifiable {
        let unit: PluginParameter.Unit
        let title: String
        let parameters: [PluginParameterInfo]
        var id: PluginParameter.Unit { unit }
    }

    var body: some View {
        let project = store.project
        let open = project.parameters.filter {
            $0.address.owner == owner && $0.address.owner != .project && project.automation(for: $0.address) == nil
        }
        let units = pluginUnits(project)
        Menu("Automate", systemImage: "point.topleft.down.curvedto.point.bottomright.up") {
            ForEach(open, id: \.address) { descriptor in
                Button(descriptor.title) {
                    let value = project.value(of: descriptor.address) ?? descriptor.defaultValue
                    try? store.perform(.setAutomation(descriptor.address, points: [AutomationPoint(tick: 0, value: value)]))
                }
            }
            ForEach(units) { unit in
                Menu(unit.title) {
                    ForEach(unit.parameters) { parameter in
                        Button(parameter.name) { automate(unit.unit, parameter) }
                    }
                }
            }
        }
        .disabled(open.isEmpty && units.isEmpty)
    }

    /// A new lane starts where the unit's control is now.
    private func automate(_ unit: PluginParameter.Unit, _ parameter: PluginParameterInfo) {
        guard case .track(let track) = owner else { return }
        let address = ParameterAddress.plugin(track, PluginParameter(unit, address: parameter.address))
        try? store.perform(.setAutomation(address, points: [AutomationPoint(tick: 0, value: parameter.position)]))
    }

    private func pluginUnits(_ project: Project) -> [UnitParameters] {
        guard case .track(let id) = owner, let track = project.track(id) else { return [] }
        _ = engine.plugins.revision
        var units: [(PluginParameter.Unit, PluginHost.Slot, String)] = []
        if track.kind == .instrument, track.instrument.device == .plugin, let plugin = track.instrument.plugin {
            units.append((.instrument, .instrument(id), plugin.displayName))
        }
        for insert in track.inserts { units.append((.insert(insert.id), .insert(insert.id), insert.plugin.displayName)) }
        return units.compactMap { unit, slot, title in
            let open = engine.plugins.automatableParameters(slot).filter {
                project.automation(for: .plugin(id, PluginParameter(unit, address: $0.address))) == nil
            }
            return open.isEmpty ? nil : UnitParameters(unit: unit, title: title, parameters: open)
        }
    }
}

/// The name cell of an automation lane, with its delete action.
struct AutomationName: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let lane: AutomationLane

    var body: some View {
        let title = AutomationName.title(of: lane.target, project: store.project, plugins: engine.plugins)
        Text(title)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.Color.textSecondary)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .padding(.leading, Theme.Space.l)
            .padding(.trailing, Theme.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Theme.Size.trackRowHeight)
            .background(Theme.Color.background)
            .contextMenu {
                Button("Remove Automation", systemImage: "trash", role: .destructive) {
                    try? store.perform(.setAutomation(lane.target, points: []))
                }
            }
            .accessibilityHidden(true)
    }

    /// The lane's name: a plugin parameter by the name its unit gives it once the unit is loaded,
    /// else the parameter's title. Shared with the lane itself, so VoiceOver hears the same name
    /// the eye reads (audit A3 #7: a plugin lane was spoken as "Track Plugin #1234").
    static func title(of target: ParameterAddress, project: Project, plugins: PluginHost) -> String {
        pluginTitle(of: target, project: project, plugins: plugins)
            ?? project.descriptor(for: target)?.title ?? target.description
    }

    private static func pluginTitle(of target: ParameterAddress, project: Project, plugins: PluginHost) -> String? {
        guard case .track(let id) = target.owner, let parameter = target.key.pluginParameter,
              let track = project.track(id), let plugin = track.plugin(for: parameter.unit) else { return nil }
        _ = plugins.revision
        let slot: PluginHost.Slot
        switch parameter.unit {
        case .instrument: slot = .instrument(id)
        case .insert(let insert): slot = .insert(insert)
        }
        guard let name = plugins.automatableParameters(slot).first(where: { $0.address == parameter.address })?.name
        else { return nil }
        return "\(plugin.displayName) \(name)"
    }
}

/// One lane drawn on the bar timeline: the line between its points, and the points. Tap empty
/// space to add a point there (on the song's magnet grid), double-tap a point to remove it, drag
/// a point to move it between its neighbours. Each segment has a handle at its middle: drag it up
/// or down to bend the segment, double-tap it to straighten it. A lane of choices (the waveform) holds each
/// point until the next, is drawn as steps and has no handles. One drag is one undo step.
struct AutomationRow: View {
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    let lane: AutomationLane
    let signature: TimeSignature
    let pointsPerBar: CGFloat

    /// What the current drag holds: a point, or the bend of the segment after a point.
    @State private var dragging: Grab?
    @State private var bendStart: Double = 0

    enum Grab: Equatable { case point(Int), bend(Int), nothing }

    /// How near a touch must land to take a point: 22 pt, 44 across (audit 2026-11-19, UX #10).
    private static let hit: CGFloat = 22
    /// The magnet the arrangement and the note editor use: a point lands where the musician's grid
    /// says, a triplet or none (audit A3 #4; before, every lane snapped to a sixteenth).
    @AppStorage(SnapGrid.storageKey) private var snap: SnapGrid = .standard

    private var ticksPerPoint: Double { Double(MusicalTime.ticksPerBar(signature)) / Double(pointsPerBar) }

    var body: some View {
        let descriptor = store.project.descriptor(for: lane.target)
        GeometryReader { geometry in
            let height = geometry.size.height
            Canvas { context, size in draw(context, size, descriptor) }
                .background(Theme.Color.background)
                .contentShape(Rectangle())
                .gesture(drag(height: height, descriptor))
                // Two taps remove a point or straighten a bend, one tap adds a point — a slip of
                // one finger never deletes, as in the note editor (audit A3 #3).
                .onTapGesture(count: 2) { location in doubleTap(at: location, height: height, descriptor) }
                .onTapGesture { location in tap(at: location, height: height, descriptor) }
        }
        .accessibilityElement()
        .accessibilityLabel("\(AutomationName.title(of: lane.target, project: store.project, plugins: engine.plugins)) automation")
        .accessibilityValue("\(lane.points.count) points")
        .accessibilityHint("Swipe up or down to adjust the nearest point within one quarter note of the playhead. If none is in range, nothing changes.")
        .accessibilityAction(named: "Remove Automation") {
            try? store.perform(.setAutomation(lane.target, points: []))
        }
        // VoiceOver edits the lane at the playhead (audit 2026-11-19, UX #10: only "Remove
        // Automation" existed). Swipe up or down moves the point there; the playhead is read when
        // the action runs, never in the body (Law 6).
        .accessibilityAction(named: "Add Point at Playhead") { addPointAtPlayhead(descriptor) }
        .accessibilityAction(named: "Delete Point at Playhead") { deletePointAtPlayhead() }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudgePointAtPlayhead(up: true, descriptor)
            case .decrement: nudgePointAtPlayhead(up: false, descriptor)
            @unknown default: break
            }
        }
    }

    /// The point within a beat of the playhead, if any.
    private func pointNearPlayhead() -> Int? {
        let tick = engine.playheadTick(in: store.project)
        let reach = MusicalTime.ticksPerQuarter
        let near = lane.points.indices.filter { Swift.abs(lane.points[$0].tick - tick) <= reach }
        return near.min { Swift.abs(lane.points[$0].tick - tick) < Swift.abs(lane.points[$1].tick - tick) }
    }

    private func addPointAtPlayhead(_ descriptor: ParameterDescriptor?) {
        guard let descriptor else { return }
        let playhead = engine.playheadTick(in: store.project)
        let tick = snap.nearest(playhead, meter: store.project.meterMap)
        let value = lane.value(at: tick) ?? descriptor.defaultValue
        var points = lane.points
        points.removeAll { $0.tick == tick }
        let index = points.firstIndex { $0.tick > tick } ?? points.count
        points.insert(AutomationPoint(tick: tick, value: value), at: index)
        try? store.perform(.setAutomation(lane.target, points: points))
    }

    private func deletePointAtPlayhead() {
        guard let index = pointNearPlayhead() else { return }
        var points = lane.points
        points.remove(at: index)
        try? store.perform(.setAutomation(lane.target, points: points))
    }

    /// One step of a choice, or a twentieth of the range, up or down, held inside the range.
    private func nudgePointAtPlayhead(up: Bool, _ descriptor: ParameterDescriptor?) {
        guard let descriptor, let index = pointNearPlayhead() else { return }
        let span = descriptor.range.upperBound - descriptor.range.lowerBound
        let step = descriptor.taper == .stepped ? 1 : span / 20
        guard step.isFinite, step > 0 else { return }
        var points = lane.points
        let moved = points[index].value + (up ? step : -step)
        points[index].value = Swift.min(Swift.max(moved, descriptor.range.lowerBound), descriptor.range.upperBound)
        guard points[index].value != lane.points[index].value else { return }
        try? store.perform(.setAutomation(lane.target, points: points))
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, _ descriptor: ParameterDescriptor?) {
        guard let descriptor, !lane.points.isEmpty else { return }
        let points = lane.points.map { CGPoint(x: x(of: $0.tick), y: y(of: $0.value, descriptor, size.height)) }
        let holds = descriptor.taper == .stepped
        var line = Path()
        line.move(to: CGPoint(x: 0, y: points[0].y))
        line.addLine(to: points[0])
        for index in lane.points.indices.dropLast() {
            if holds {
                // A choice holds until the next point and jumps there, as the engine plays it.
                line.addLine(to: CGPoint(x: points[index + 1].x, y: points[index].y))
                line.addLine(to: points[index + 1])
                continue
            }
            let a = lane.points[index], b = lane.points[index + 1]
            // Enough steps that a bend reads as a curve at any zoom.
            let steps = Swift.max(2, Swift.min(48, Int((points[index + 1].x - points[index].x) / 3)))
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let value = a.value + (b.value - a.value) * AutomationPoint.shape(t, curve: a.curve)
                line.addLine(to: CGPoint(x: points[index].x + (points[index + 1].x - points[index].x) * CGFloat(t),
                                         y: y(of: value, descriptor, size.height)))
            }
        }
        line.addLine(to: CGPoint(x: size.width, y: points[points.count - 1].y))
        context.stroke(line, with: .color(Theme.Color.accent), lineWidth: 1.5)
        for index in lane.points.indices.dropLast() where !holds {
            let handle = bendHandle(index, descriptor, size.height)
            let mark = CGRect(x: handle.x - 3, y: handle.y - 3, width: 6, height: 6)
            context.stroke(Path(roundedRect: mark, cornerRadius: 1), with: .color(Theme.Color.accent), lineWidth: 1)
        }
        for point in points {
            let dot = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot), with: .color(Theme.Color.text))
        }
        // The value of the point under the finger, beside it while it moves (audit A3 #5: a drag
        // showed nothing, so a point could not be put on −3.0 dB).
        if case .point(let index) = dragging, lane.points.indices.contains(index) {
            let label = context.resolve(Text(ParameterFormat.text(lane.points[index].value, descriptor: descriptor))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.accent))
            let at = points[index]
            let x = at.x + 8 + label.measure(in: size).width < size.width ? at.x + 8 : at.x - 8
            context.draw(label, at: CGPoint(x: x, y: Swift.max(8, at.y - 10)),
                         anchor: x > at.x ? .leading : .trailing)
        }
    }

    private func x(of tick: Tick) -> CGFloat { CGFloat(Double(tick) / ticksPerPoint) }

    /// The middle of the segment after point `index`, on its curve.
    private func bendHandle(_ index: Int, _ descriptor: ParameterDescriptor, _ height: CGFloat) -> CGPoint {
        let a = lane.points[index], b = lane.points[index + 1]
        let value = a.value + (b.value - a.value) * AutomationPoint.shape(0.5, curve: a.curve)
        return CGPoint(x: (x(of: a.tick) + x(of: b.tick)) / 2, y: y(of: value, descriptor, height))
    }

    /// A choice has no bend: nothing lies between two choices.
    private func nearestBend(to location: CGPoint, height: CGFloat, _ descriptor: ParameterDescriptor) -> Int? {
        guard descriptor.taper != .stepped else { return nil }
        for index in lane.points.indices.dropLast() {
            let handle = bendHandle(index, descriptor, height)
            let dx = handle.x - location.x, dy = handle.y - location.y
            if (dx * dx + dy * dy).squareRoot() <= Self.hit { return index }
        }
        return nil
    }

    private func y(of value: Double, _ descriptor: ParameterDescriptor, _ height: CGFloat) -> CGFloat {
        let inset: CGFloat = 6
        return inset + (1 - CGFloat(descriptor.normalized(value))) * (height - 2 * inset)
    }

    private func value(atY y: CGFloat, _ descriptor: ParameterDescriptor, _ height: CGFloat) -> Double {
        let inset: CGFloat = 6
        let n = 1 - (y - inset) / Swift.max(1, height - 2 * inset)
        return descriptor.value(forNormalized: Double(n))
    }

    private func tick(atX x: CGFloat) -> Tick {
        let raw = Tick((Double(Swift.max(0, x)) * ticksPerPoint).rounded())
        return snap.nearest(raw, meter: store.project.meterMap)
    }

    private func nearest(to location: CGPoint, height: CGFloat, _ descriptor: ParameterDescriptor) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, point) in lane.points.enumerated() {
            let dx = x(of: point.tick) - location.x, dy = y(of: point.value, descriptor, height) - location.y
            let distance = (dx * dx + dy * dy).squareRoot()
            if distance <= Self.hit, distance < (best?.distance ?? .infinity) { best = (index, distance) }
        }
        return best?.index
    }

    /// Two taps on a point remove it; on a bend handle they straighten the segment.
    private func doubleTap(at location: CGPoint, height: CGFloat, _ descriptor: ParameterDescriptor?) {
        guard let descriptor else { return }
        var points = lane.points
        if let index = nearest(to: location, height: height, descriptor) {
            points.remove(at: index)
            try? store.perform(.setAutomation(lane.target, points: points))
        } else if let index = nearestBend(to: location, height: height, descriptor) {
            points[index].curve = 0
            try? store.perform(.setAutomation(lane.target, points: points))
        }
    }

    /// One tap away from every point and handle adds a point there; on one, it does nothing.
    private func tap(at location: CGPoint, height: CGFloat, _ descriptor: ParameterDescriptor?) {
        guard let descriptor else { return }
        guard nearest(to: location, height: height, descriptor) == nil,
              nearestBend(to: location, height: height, descriptor) == nil else { return }
        var points = lane.points
        let tick = tick(atX: location.x)
        points.removeAll { $0.tick == tick }
        let index = points.firstIndex { $0.tick > tick } ?? points.count
        points.insert(AutomationPoint(tick: tick, value: value(atY: location.y, descriptor, height)), at: index)
        try? store.perform(.setAutomation(lane.target, points: points))
    }

    private func drag(height: CGFloat, _ descriptor: ParameterDescriptor?) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { drag in
                guard let descriptor else { return }
                if dragging == nil {
                    if let index = nearest(to: drag.startLocation, height: height, descriptor) {
                        dragging = .point(index)
                    } else if let index = nearestBend(to: drag.startLocation, height: height, descriptor) {
                        dragging = .bend(index)
                        bendStart = lane.points[index].curve
                    } else {
                        dragging = .nothing
                    }
                }
                if case .bend(let index) = dragging {
                    bend(index, by: drag.translation.height, height: height)
                    return
                }
                guard case .point(let index) = dragging, index < lane.points.count else { return }
                var points = lane.points
                let low = index > 0 ? points[index - 1].tick + 1 : 0
                let high = index + 1 < points.count ? points[index + 1].tick - 1 : MusicalTime.maximumTick
                guard low <= high else { return }
                let snapped = tick(atX: drag.location.x)
                points[index] = AutomationPoint(tick: Swift.min(Swift.max(snapped, low), high),
                                                value: value(atY: drag.location.y, descriptor, height),
                                                curve: points[index].curve)
                try? store.perform(.setAutomation(lane.target, points: points), coalescingKey: "automation.edit.\(lane.target)")
            }
            .onEnded { _ in
                dragging = nil
                store.endGesture()
            }
    }

    /// The handle follows the finger: pulling the middle of a segment down bends it below the
    /// straight line, pulling it up bends it above, whichever way the segment runs.
    private func bend(_ index: Int, by dy: CGFloat, height: CGFloat) {
        guard index + 1 < lane.points.count else { return }
        var points = lane.points
        let rising = points[index + 1].value >= points[index].value
        let amount = Double(dy / Swift.max(height, 1)) * 2 * (rising ? 1 : -1)
        let curve = Swift.min(Swift.max(bendStart + amount, AutomationPoint.curveRange.lowerBound),
                              AutomationPoint.curveRange.upperBound)
        guard curve != points[index].curve else { return }
        points[index].curve = curve
        try? store.perform(.setAutomation(lane.target, points: points), coalescingKey: "automation.bend.\(lane.target)")
    }
}
