/// Inclusive bar numbers in the editor. The engine consumes a half-open tick range.
/// A change of meter affects both endpoints independently. No song data is mutated.
public struct ArrangementLoopBars: Equatable, Sendable {
    public private(set) var start: Int64
    public private(set) var end: Int64
    public let limit: Int64
    public var length: Int64 { end - start + 1 }

    public init(region: Range<Tick>?, songBars: Int, visibleBars: Int, meter: MeterMap) {
        let last = meter.bar(at: MusicalTime.maximumTick - 1) + 1
        var first: Int64 = 1
        var final = min(last, max(1, Int64(clamping: songBars)))
        if let region, !region.isEmpty, region.lowerBound >= 0, region.upperBound <= MusicalTime.maximumTick {
            first = meter.bar(at: region.lowerBound) + 1
            final = meter.bar(at: region.upperBound - 1) + 1
        }
        start = first
        end = final
        limit = min(last, max(final, Int64(clamping: visibleBars)))
    }

    public mutating func setStart(_ number: Int64) {
        start = min(limit, max(1, number))
        end = max(end, start)
    }

    public mutating func setEnd(_ number: Int64) {
        end = max(start, min(limit, number))
    }

    public mutating func setLength(_ bars: Int64) {
        end = start + (min(limit - start + 1, max(1, bars)) - 1)
    }

    public func ticks(in meter: MeterMap) -> Range<Tick>? {
        let a = meter.tick(ofBar: start - 1)
        let b = min(MusicalTime.maximumTick, meter.tick(ofBar: end))
        guard a >= 0, a < b else { return nil }
        return a..<b
    }

    /// Keep a drawn loop on the numbered bars when editing the time signature.
    /// Return nil rather than moving an out-of-range start to a different bar.
    public static func rebase(_ region: Range<Tick>, from old: MeterMap, to new: MeterMap) -> Range<Tick>? {
        guard !region.isEmpty, region.lowerBound >= 0, region.upperBound <= MusicalTime.maximumTick else { return nil }
        guard old != new else { return region }
        let bars = Self(region: region, songBars: 1, visibleBars: 1, meter: old)
        guard bars.start <= new.bar(at: MusicalTime.maximumTick - 1) + 1 else { return nil }
        return bars.ticks(in: new)
    }

    public enum Tap: Equatable, Sendable {
        case toggle, select(Range<Tick>), ignore
    }

    /// A touch may finish beyond the strip. Its right edge belongs to the last displayed bar.
    public static func stripTick(at x: Double, ticksPerPoint: Double, endTick: Tick) -> Tick? {
        guard x.isFinite, ticksPerPoint.isFinite, ticksPerPoint > 0, endTick > 0 else { return nil }
        let last = min(endTick, MusicalTime.maximumTick) - 1
        guard x > 0 else { return 0 }
        let estimate = Tick(min(x * ticksPerPoint, Double(last)))
        // Multiplication can round across a line in either direction. Compare in the
        // coordinates used to draw it, so even the point immediately before it stays left.
        if estimate > 0, x < TimelineGeometry.x(ofTick: estimate, ticksPerPoint: ticksPerPoint) {
            return estimate - 1
        }
        if estimate < last, x >= TimelineGeometry.x(ofTick: estimate + 1, ticksPerPoint: ticksPerPoint) {
            return estimate + 1
        }
        return estimate
    }

    public static func tap(at tick: Tick, region: Range<Tick>?, meter: MeterMap) -> Tap {
        guard tick >= 0, tick < MusicalTime.maximumTick else { return .ignore }
        if region?.contains(tick) == true { return .toggle }
        guard let bar = Arranging.loopRegion(from: tick, to: tick, meter: meter) else { return .ignore }
        return .select(bar)
    }
}
