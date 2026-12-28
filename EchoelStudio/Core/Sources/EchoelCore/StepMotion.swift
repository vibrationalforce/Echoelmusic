import Foundation

/// Edit a finite stretch of song automation. Cycles are independent while composing.
/// Applying prints ordinary, editable points, so an export needs neither the editor nor sensors.
public enum StepMotion {
    public struct Lane: Equatable, Sendable {
        public let target: ParameterAddress
        /// Normalized control positions in step order, one cycle only.
        public var values: [Double]
        public var hold: Bool

        public init(target: ParameterAddress, values: [Double], hold: Bool = false) {
            self.target = target
            self.values = values
            self.hold = hold
        }

        /// A missed UI event should not leave a hole in a fast stroke. Never interpolate
        /// across a new touch, a backwards transport seek or more than one live cycle.
        public mutating func draw(at index: Int, position: Double, from previous: Int? = nil,
                                  live: Bool = false) {
            guard (1...64).contains(values.count), position.isFinite, index >= 0,
                  live || index < values.count else { return }
            let value = min(1, max(0, position))
            if let previous, previous >= 0, (live || previous < values.count),
               (!live || previous < index), abs(index - previous) <= values.count {
                let start = values[previous % values.count]
                let distance = abs(index - previous)
                if distance > 1 {
                    for i in 1..<distance {
                        let j = previous < index ? previous + i : previous - i
                        values[j % values.count] = start + (value - start) * Double(i) / Double(distance)
                    }
                }
            }
            values[index % values.count] = value
        }

        /// Keep the leading steps when shortening. Extend by repeating the current gesture.
        public mutating func resize(to count: Int) {
            guard (1...64).contains(count), !values.isEmpty else { return }
            values = (0..<count).map { values[$0 % values.count] }
        }
    }

    public enum Failure: String, LocalizedError {
        case range = "Select a longer song range and a valid grid."
        case target = "The track, effect or control changed. Choose it again."
        case values = "Use 1–64 steps per control and a unique target for each cycle."
        case capacity = "That lane would exceed 10,000 points. Shorten the range or widen the grid."
        case empty = "Draw or record at least one cycle first."
        public var errorDescription: String? { rawValue }
    }

    public static func controls(in project: Project, track id: TrackID) -> [ParameterDescriptor] {
        guard let track = project.track(id), track.kind == .instrument || track.kind == .audio else { return [] }
        return Modulation.targets(for: .track(id), in: project).compactMap { address in
            guard address != .pan(id) || track.spatialObject == nil,
                  let row = project.descriptor(for: address), row.taper != .stepped,
                  row.unit != .choice else { return nil }
            return row
        }
    }

    /// Sample the actual step values, skipping the one-tick return to the existing
    /// curve at the left edge of an edit made after the beginning of the song.
    public static func read(_ row: ParameterDescriptor, from old: AutomationLane?, base: Double,
                            start: Tick, step: Tick, count: Int) -> Lane {
        let length = min(64, max(1, count))
        let origin = min(MusicalTime.maximumTick, max(0, start))
        let stride = min(MusicalTime.maximumTick, max(3, step))
        let values = (0..<length).map { index -> Double in
            let offset = index == 0 && origin > 0 ? 1 : Tick(index) * stride
            return row.normalized(old?.value(at: origin + offset) ?? base)
        }
        return Lane(target: row.address, values: values)
    }

    /// The caller resolves the normalized rest position of a loaded insert. Mixer and
    /// instrument values always come from the song. A preview never writes anything.
    @MainActor public static func preview(in store: ProjectStore, track id: TrackID,
                                           range: Range<Tick>, step: Tick, lanes: [Lane],
                                           insertPositions: [ParameterAddress: Double] = [:]) throws
        -> CreativeSongTool.Preview {
        guard range.lowerBound >= 0, range.upperBound <= MusicalTime.maximumTick,
              (3...MusicalTime.maximumTick).contains(step),
              range.upperBound - range.lowerBound >= 3 else { throw Failure.range }
        guard !lanes.isEmpty else { throw Failure.empty }
        let project = store.project
        guard let track = project.track(id), track.kind == .instrument || track.kind == .audio else {
            throw Failure.target
        }
        let descriptors = controls(in: project, track: id)
        var used = Set<ParameterAddress>()
        var commands: [Command] = []
        var edits: [String] = []
        for lane in lanes {
            let target = lane.target
            guard used.insert(target).inserted, (1...64).contains(lane.values.count),
                  lane.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw Failure.values }
            let descriptor: ParameterDescriptor
            let base: Double
            if let row = descriptors.first(where: { $0.address == target }), let value = project.value(of: target) {
                descriptor = row
                base = value
            } else {
                guard target.owner == .track(id), case .insert(let insert) = target.key.pluginParameter?.unit,
                      let slot = track.inserts.first(where: { $0.id == insert }), !slot.isBypassed,
                      StandardEffect(component: slot.plugin) != nil,
                      let row = project.descriptor(for: target), let position = insertPositions[target],
                      position.isFinite, (0...1).contains(position) else { throw Failure.target }
                descriptor = row
                base = position
            }
            let old = project.automation(for: target) ?? AutomationLane(target: target, points: [])
            let points = try splice(lane, over: old, in: range, step: step, descriptor: descriptor, base: base)
            if points == old.points { continue }
            commands.append(.setAutomation(target, points: points))
            let action = old.points.isEmpty ? "Create" : "Replace in range"
            edits.append("\(action) · \(descriptor.title) · \(lane.values.count) steps")
        }
        return try CreativeSongTool.Preview(commands, title: "Step Motion",
                                            detail: edits.joined(separator: "\n"), store: store)
    }

    /// Preserve the original function at and outside both edges, including at fractional
    /// ticks. Split exponential segments before removing any points. Ramps at the edges live
    /// inside the selection. At tick zero no earlier audio exists, so start at full value.
    static func splice(_ lane: Lane, over old: AutomationLane, in range: Range<Tick>,
                       step: Tick, descriptor: ParameterDescriptor, base: Double) throws -> [AutomationPoint] {
        let start = range.lowerBound, end = range.upperBound
        let count = (end - start - 1) / step + 1
        guard count <= Tick(AutomationLane.maximumPoints) else { throw Failure.capacity }
        var split = old
        if start > 0 {
            split.points = split.pointsAdding(at: start, fallback: base)
        }
        split.points = split.pointsAdding(at: end, fallback: base)
        var result = Array(split.points.prefix { $0.tick <= start && start > 0 })
        if !result.isEmpty { result[result.count - 1].curve = 0 }
        let suffix = split.points.drop { $0.tick < end }
        let limit = AutomationLane.maximumPoints - suffix.count
        let values = lane.values.map { position in
            let native = descriptor.movedValue(forNormalized: position)
            return min(descriptor.range.upperBound, max(descriptor.range.lowerBound, native))
        }
        func add(_ tick: Tick, _ value: Double) throws {
            if result.last?.tick == tick { result[result.count - 1].value = value; return }
            guard result.count < limit else { throw Failure.capacity }
            result.append(AutomationPoint(tick: tick, value: value))
        }
        for index in 0..<Int(count) {
            let t = start + Tick(index) * step
            let value = values[index % values.count]
            let next = values[(index + 1) % values.count]
            let first = t == start && start > 0 ? t + 1 : t
            try add(first, value)
            let last = min(t + step, end) - 1
            if last > first, lane.hold || last == end - 1 {
                let ratio = lane.hold ? 0 : Double(last - first) / Double(t + step - first)
                let interpolated = value + (next - value) * ratio
                try add(last, min(descriptor.range.upperBound, max(descriptor.range.lowerBound, interpolated)))
            }
        }
        result.append(contentsOf: suffix)
        return result
    }
}
