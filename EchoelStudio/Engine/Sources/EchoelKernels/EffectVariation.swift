import EchoelCore
import Foundation

/// A new sound made from the one an effect plays: the effect page's Vary, the preset generator.
/// Every value the sound is made of moves a seeded random step inside its own range. What sets the
/// effect's level stays as it is, and so do a listening or holding switch and the song's musical
/// frame. So Vary never makes an effect louder by its trims, never solos a band, never freezes a
/// sound and never retunes a correction.
public enum EffectVariation {
    /// What Vary does with a parameter.
    public enum Role: Sendable, Equatable {
        /// Part of the sound: it moves.
        case sound
        /// A level the effect hands on: an output, a makeup, an input gain, a ceiling, an auto gain.
        /// It stays.
        case level
        /// A switch for listening (a band's solo, the de-esser's listen) or for holding (freeze).
        /// It stays.
        case monitor
        /// The song's musical frame a correction follows: key, scale, tone system and concert A.
        /// It stays.
        case frame
    }

    /// How far the page's Vary moves the sound: a quarter of each value's travel at most.
    public static let pageAmount: Float = 0.25

    static let levels: Set<String> = ["output", "makeup", "muMakeup", "gain", "ceiling", "input", "inputGain",
                                      "midGain", "sideGain", "tapeAutoGain", "bandAutoGain"]
    static let monitors: Set<String> = ["listen", "freeze"]
    static let frame: Set<String> = ["key", "scale", "tuning", "reference"]

    /// The parameter's role, by its identifier. A band's solo is any identifier ending in "Solo".
    public static func role(of parameter: EffectParameter) -> Role {
        let id = parameter.identifier
        if levels.contains(id) { return .level }
        if monitors.contains(id) || id.hasSuffix("Solo") { return .monitor }
        if frame.contains(id) { return .frame }
        return .sound
    }

    /// `values` (one per parameter, by address) with each sound parameter moved, from `seed`: the
    /// same seed gives the same sound.
    ///
    /// - A number moves by up to `amount` (0 … 1) of its travel. A frequency, a time or a ratio
    ///   whose range starts above 0 moves along its logarithmic travel, so a step is the same
    ///   musical size at both ends. Every other number moves along its linear travel.
    /// - A switch flips with a chance of half the amount.
    /// - A named choice changes, with the same chance, to one of the others.
    ///
    /// Every result lies in its range. A missing value, or one that is not a number, is read as
    /// the default; an `amount` that is not a number is 0. Builds an array: not for the render
    /// thread.
    public static func vary(_ parameters: [EffectParameter], values: [Float], amount: Float, seed: UInt64) -> [Float] {
        let amount = amount.isFinite ? Swift.min(Swift.max(amount, 0), 1) : 0
        var random = SplitMix64(seed: seed)
        return parameters.enumerated().map { index, parameter in
            let current = read(values, at: index, parameter)
            let draw = Float(random.unit())
            let pick = random.next()
            guard amount > 0, role(of: parameter) == .sound else { return current }
            switch parameter.unit {
            case .boolean:
                return draw < amount / 2 ? (current >= 0.5 ? 0 : 1) : current
            case .choice:
                let count = parameter.choices.count
                guard count > 1, draw < amount / 2 else { return current }
                let at = Int(current.rounded())
                let other = Int(pick % UInt64(count - 1))
                return Float(other >= at ? other + 1 : other)
            case .seconds, .hertz, .decibels, .ratio, .amount:
                let moved = curve(of: current, parameter) + amount * (2 * draw - 1)
                return value(atCurve: Swift.min(Swift.max(moved, 0), 1), parameter)
            }
        }
    }

    /// `values` as the effect would play them: one per parameter, inside its range, a missing
    /// value or one that is not a number read as the default. Builds an array.
    public static func sanitized(_ parameters: [EffectParameter], values: [Float]) -> [Float] {
        parameters.indices.map { read(values, at: $0, parameters[$0]) }
    }

    private static func read(_ values: [Float], at index: Int, _ parameter: EffectParameter) -> Float {
        let given = index < values.count && values[index].isFinite ? values[index] : parameter.defaultValue
        return clamped(given, parameter.range)
    }

    /// Whether `parameter` moves along its logarithmic travel.
    static func isLogarithmic(_ parameter: EffectParameter) -> Bool {
        let range = parameter.range
        switch parameter.unit {
        case .hertz, .seconds, .ratio: return range.lowerBound > 0 && range.upperBound > range.lowerBound
        case .decibels, .amount, .boolean, .choice: return false
        }
    }

    /// Where `value` sits along the parameter's travel, 0 … 1.
    static func curve(of value: Float, _ parameter: EffectParameter) -> Float {
        let low = parameter.range.lowerBound, high = parameter.range.upperBound
        guard high > low else { return 0 }
        let v = clamped(value, parameter.range)
        let position = isLogarithmic(parameter) ? logf(v / low) / logf(high / low) : (v - low) / (high - low)
        return Swift.min(Swift.max(position, 0), 1)
    }

    /// The value at `position` (0 … 1) along the parameter's travel, inside its range.
    static func value(atCurve position: Float, _ parameter: EffectParameter) -> Float {
        let low = parameter.range.lowerBound, high = parameter.range.upperBound
        let value = isLogarithmic(parameter) ? low * powf(high / low, position) : low + position * (high - low)
        return clamped(value, parameter.range)
    }

    private static func clamped(_ value: Float, _ range: ClosedRange<Float>) -> Float {
        Swift.min(Swift.max(value, range.lowerBound), range.upperBound)
    }
}
