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

    public enum Tap: Equatable, Sendable {
        case toggle, select(Range<Tick>), ignore
    }

    /// A touch may finish beyond the strip. Its right edge belongs to the last displayed bar.
    public static func stripTick(at x: Double, ticksPerPoint: Double, endTick: Tick) -> Tick? {
        guard x.isFinite, ticksPerPoint.isFinite, ticksPerPoint > 0, endTick > 0 else { return nil }
        let last = min(endTick, MusicalTime.maximumTick) - 1
        let position = min(max(0, x * ticksPerPoint), Double(last))
        // Drawing divides by the zoom scale. Its inverse can land one ULP below the same bar line.
        return TimelineGeometry.tick(clamping: position.nextUp)
    }

    public static func tap(at tick: Tick, region: Range<Tick>?, meter: MeterMap) -> Tap {
        guard tick >= 0, tick < MusicalTime.maximumTick else { return .ignore }
        if region?.contains(tick) == true { return .toggle }
        guard let bar = Arranging.loopRegion(from: tick, to: tick, meter: meter) else { return .ignore }
        return .select(bar)
    }
}
