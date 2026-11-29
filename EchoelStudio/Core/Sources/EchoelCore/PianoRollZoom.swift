import Foundation

/// The piano roll's zoom, kept on this device and shared by every input method.
public enum PianoRollZoom {
    public static let storageKey = "pianoRoll.zoom"
    public static let standard: Double = 2.5
    public static let range: ClosedRange<Double> = 1...3.5
    public static let levels: [Double] = [1, 1.5, 2, 2.5, 3, 3.5]

    /// Holds a stored or gestured zoom to the drawable range; invalid values read as standard.
    public static func level(_ value: Double) -> Double {
        guard value.isFinite else { return standard }
        return value.clamped(to: range)
    }

    /// The continuous level during a pinch; unusable magnifications leave it unchanged.
    public static func zoomed(_ value: Double, by factor: Double) -> Double {
        let current = level(value)
        guard factor.isFinite, factor > 0 else { return current }
        let proposed = current * factor
        return proposed.isFinite ? level(proposed) : range.upperBound
    }

    /// The nearest button/strip level after a pinch ends.
    public static func snapped(_ value: Double) -> Double {
        levels[index(for: value)]
    }

    /// Index of the nearest accessible zoom stop.
    public static func index(for value: Double) -> Int {
        let current = level(value)
        return levels.indices.min {
            abs(levels[$0] - current) < abs(levels[$1] - current)
        } ?? 0
    }
}
