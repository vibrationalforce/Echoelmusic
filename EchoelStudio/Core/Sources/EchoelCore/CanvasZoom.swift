import Foundation

/// Editor magnification is a local display preference. Neither axis changes musical values.
public enum CanvasZoom: Sendable {
    case arrange, notes, steps, session

    public struct Scale: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    public var xRange: ClosedRange<Double> {
        switch self {
        case .arrange: ArrangeZoom.range
        case .notes: 0.5...6
        case .steps: 0.75...3
        case .session: 0.8...3
        }
    }

    public var yRange: ClosedRange<Double> {
        switch self {
        case .arrange, .steps: 0.75...3
        case .notes: 1...3.5
        case .session: 0.8...3
        }
    }

    /// Build 10093 kept just the piano row level; columns were (1 + row level) / 2.
    public func stored(x: Double?, y: Double?) -> Scale {
        func valid(_ value: Double?) -> Double? {
            guard let value, value.isFinite, value > 0 else { return nil }
            return value
        }
        let rows = (valid(y) ?? (self == .notes ? 2.5 : 1)).clamped(to: yRange)
        let columns = valid(x) ?? (self == .notes ? (1 + rows) / 2 : 1)
        return Scale(x: columns.clamped(to: xRange), y: rows)
    }

    public func scaled(_ start: Scale, by factor: Scale) -> Scale {
        func apply(_ value: Double, _ factor: Double, _ range: ClosedRange<Double>) -> Double {
            guard factor.isFinite, factor > 0 else { return value }
            return (value * factor).clamped(to: range)
        }
        return Scale(x: apply(start.x, factor.x, xRange), y: apply(start.y, factor.y, yRange))
    }

    /// Use the original distance on each axis. A nearly horizontal pair cannot give a reliable
    /// vertical ratio. Ignore small finger jitter on an otherwise stationary axis.
    public static func factors(from start: Scale, to current: Scale) -> Scale {
        func ratio(_ initial: Double, _ current: Double) -> Double {
            guard initial.isFinite, current.isFinite, initial >= 20, abs(current - initial) >= 3 else { return 1 }
            return max(1, current) / initial
        }
        return Scale(x: ratio(start.x, current.x), y: ratio(start.y, current.y))
    }

    /// Content before a ruler/header stays fixed; the point under the pinch stays at the same
    /// viewport coordinate. The scroll view itself enforces its trailing content boundary.
    public static func offset(start: Double, finger: Double, fixed: Double, ratio: Double) -> Double {
        max(0, start + max(0, start + finger - fixed) * (ratio - 1))
    }
}
