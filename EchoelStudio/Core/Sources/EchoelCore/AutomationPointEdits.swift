import Foundation

extension AutomationLane {
    /// Record one movement. A forward pass replaces the points it crossed. A second event
    /// on the same tick, a loop wrap or a seek edits only the destination, keeping its curve.
    public func pointsRecording(_ value: Double, at tick: Tick, after last: Tick?,
                                initialValue: Double) -> [AutomationPoint] {
        var edited = points
        if edited.isEmpty {
            if tick > 0 { edited.append(AutomationPoint(tick: 0, value: initialValue)) }
            if tick > 1 { edited.append(AutomationPoint(tick: tick - 1, value: initialValue)) }
        } else if let last, last < tick {
            edited.removeAll { $0.tick > last && $0.tick < tick }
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

    /// The points with one at `tick` that keeps the value the lane plays there, `fallback` on a
    /// lane without points. A point already at `tick` gives way to it; the order stays by tick.
    public func pointsAdding(at tick: Tick, fallback: Double) -> [AutomationPoint] {
        let value = self.value(at: tick) ?? fallback
        var edited = points
        edited.removeAll { $0.tick == tick }
        let index = edited.firstIndex { $0.tick > tick } ?? edited.count
        edited.insert(AutomationPoint(tick: tick, value: value), at: index)
        return edited
    }

    /// The points without the one nearest `tick`; nil when none lies within `reach`.
    public func pointsRemoving(near tick: Tick, reach: Tick = MusicalTime.ticksPerQuarter) -> [AutomationPoint]? {
        guard let index = pointIndex(near: tick, reach: reach) else { return nil }
        var edited = points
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
