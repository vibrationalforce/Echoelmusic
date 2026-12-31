import Foundation

extension AutomationLane {
    /// Record one movement. A forward pass replaces the points it crossed. A second event
    /// on the same tick, a loop wrap or a seek edits only the destination, keeping its curve.
    /// The first movement of a pass (`last` nil) leaves the line before it as it was: a point one
    /// tick earlier holds what the lane played there, as long as the lane has room for it.
    /// `turning` as in `Project.turnsShortWay(_:with:)`.
    public func pointsRecording(_ value: Double, at tick: Tick, after last: Tick?,
                                initialValue: Double, stepped: Bool = false, turning: Bool = false) -> [AutomationPoint] {
        var edited = points
        if edited.isEmpty {
            if tick > 0 { edited.append(AutomationPoint(tick: 0, value: initialValue)) }
            if tick > 1 { edited.append(AutomationPoint(tick: tick - 1, value: initialValue)) }
        } else if let last, last < tick {
            edited.removeAll { $0.tick > last && $0.tick < tick }
        } else if last != tick, tick > 0, !edited.contains(where: { $0.tick == tick - 1 }) {
            let onPoint = edited.contains { $0.tick == tick }
            let before = Double(tick - 1)
            if last == nil || !onPoint, edited.count + (onPoint ? 1 : 2) <= Self.maximumPoints,
               let played = stepped ? heldValue(atPosition: before) : turning ? turn(atPosition: before) : self.value(atPosition: before) {
                edited = pointsPlacing(at: tick - 1, value: played, stepped: stepped)
            }
        }
        let index = edited.firstIndex { $0.tick >= tick } ?? edited.endIndex
        if index < edited.endIndex, edited[index].tick == tick {
            edited[index].value = value
        } else {
            edited.insert(AutomationPoint(tick: tick, value: value), at: index)
        }
        return edited
    }
}

/// The three edits a musician makes to one lane at the playhead without touching the screen —
/// VoiceOver's Add Point, Delete Point and swipe up or down (audit 2026-11-19, UX #10). Each returns
/// the lane's new points for one `setAutomation`, so it is one undo step, or nil when nothing changes.
extension AutomationLane {
    /// The point nearest `tick` within `reach` ticks of it; nil when none is that close.
    public func pointIndex(near tick: Tick, reach: Tick = MusicalTime.ticksPerQuarter) -> Int? {
        let near = points.indices.filter { Swift.abs(points[$0].tick - tick) <= reach }
        return near.min { Swift.abs(points[$0].tick - tick) < Swift.abs(points[$1].tick - tick) }
    }

    /// Add at the playhead without changing the sound. Choices hold until the next point.
    public func pointsAdding(at tick: Tick, fallback: Double, stepped: Bool = false, turning: Bool = false) -> [AutomationPoint] {
        let current = stepped ? heldValue(atPosition: Double(tick)) : turning ? turn(atPosition: Double(tick)) : value(at: tick)
        return pointsPlacing(at: tick, value: current ?? fallback, stepped: stepped)
    }

    /// A tap snapped onto an existing tick changes only its value, just like dragging the point.
    public func pointsPlacing(at tick: Tick, value: Double, stepped: Bool) -> [AutomationPoint] {
        var edited = points
        let index = edited.firstIndex { $0.tick >= tick } ?? edited.endIndex
        if index < edited.endIndex, edited[index].tick == tick {
            edited[index].value = value
            return edited
        }
        var point = AutomationPoint(tick: tick, value: value)
        if !stepped, index > 0, index < edited.endIndex {
            // shape(t) uses expm1(6 * curve * t). Each half needs the fraction of
            // that exponent covered by its own duration, even for a descending ramp.
            let left = edited[index - 1], right = edited[index]
            let span = Double(right.tick) - Double(left.tick)
            let fraction = (Double(tick) - Double(left.tick)) / span
            edited[index - 1].curve = left.curve * fraction
            point.curve = left.curve * (1 - fraction)
        }
        edited.insert(point, at: index)
        return edited
    }

    /// The points without the one nearest `tick`; nil when none lies within `reach`.
    public func pointsRemoving(near tick: Tick, reach: Tick = MusicalTime.ticksPerQuarter) -> [AutomationPoint]? {
        guard let index = pointIndex(near: tick, reach: reach) else { return nil }
        var edited = points
        // Rejoin two parts of the same exponential. An independently edited point
        // or handle must not change the preceding handle when the point is deleted.
        if index > 0, index + 1 < points.count {
            let a = points[index - 1], b = points[index], c = points[index + 1]
            let curve = a.curve + b.curve
            let t = (Double(b.tick) - Double(a.tick)) / (Double(c.tick) - Double(a.tick))
            let expected = a.value + (c.value - a.value) * AutomationPoint.shape(t, curve: curve)
            if AutomationPoint.curveRange.contains(curve),
               abs(a.curve - t * curve) <= 1e-12,
               abs(b.value - expected) <= 1e-12 * max(1, abs(a.value), abs(c.value)) {
                edited[index - 1].curve = curve
            }
        }
        edited.remove(at: index)
        return edited
    }

    /// The point nearest `tick` one step up or down — one choice, or a twentieth of the range —
    /// held inside the range; nil when no point is near or it already sits at that end.
    public func pointsNudging(near tick: Tick, up: Bool, in descriptor: ParameterDescriptor,
                              reach: Tick = MusicalTime.ticksPerQuarter) -> [AutomationPoint]? {
        guard let index = pointIndex(near: tick, reach: reach) else { return nil }
        let range = descriptor.range
        let step = descriptor.taper == .stepped ? 1 : (range.upperBound - range.lowerBound) / 20
        guard step.isFinite, step > 0 else { return nil }
        let moved = points[index].value + (up ? step : -step)
        guard moved.isFinite else { return nil }
        let held = Swift.min(Swift.max(moved, range.lowerBound), range.upperBound)
        guard held != points[index].value else { return nil }
        var edited = points
        edited[index].value = held
        return edited
    }
}
