import Foundation

/// A natural cycle heard as a tone. Its frequency, one over its period, is doubled by whole octaves
/// until it lies between C3 and C4, each less 50 cents at A = 440 Hz, so its key is always in
/// octave 3; the same tone seven octaves lower, times 60, is its tempo; and the concert pitch that
/// puts the tone exactly on its key is the one a song can take from it. This is octave
/// transposition after Hans Cousto (*Die Kosmische Oktave*, 1984): a calculation from the period,
/// shown with its numbers. It claims no effect.
public struct CycleTone: Equatable, Sendable {
    /// C3 less 50 cents at A = 440 Hz: the lowest tone a cycle is moved to.
    public static let lowestHertz = 440 * Foundation.pow(2, -21.5 / 12)
    /// One octave above `lowestHertz`, not included.
    public static let highestHertz = 2 * lowestHertz
    /// The tempo is the tone this many octaves lower.
    public static let tempoOctaves = 7

    public let periodSeconds: Double
    /// The cycle's own frequency, one over its period.
    public let cycleHertz: Double
    /// How many times the cycle's frequency was doubled to reach the tone (negative: halved).
    public let octaves: Int
    /// The tone, in `lowestHertz ..< highestHertz`.
    public let hertz: Double

    /// Nil for a period that is not a time (zero, negative, not finite).
    public init?(periodSeconds: Double) {
        guard periodSeconds.isFinite, periodSeconds > 0 else { return nil }
        let cycle = 1 / periodSeconds
        guard cycle.isFinite, cycle > 0 else { return nil }
        // Whole octaves, counted from the logarithm and then settled exactly at the window's edges.
        let estimate = (Foundation.log2(Self.lowestHertz / cycle)).rounded(.up)
        guard estimate.isFinite, abs(estimate) < 1_000 else { return nil }
        var octaves = Int(estimate)
        var tone = cycle * Foundation.pow(2, Double(octaves))
        // At most a step or two either way once the estimate is in; a tone that is not finite
        // (a period at the very edge of what a Double holds) has no tone.
        guard tone.isFinite, tone > 0 else { return nil }
        for _ in 0..<4 where tone < Self.lowestHertz { tone *= 2; octaves += 1 }
        for _ in 0..<4 where tone >= Self.highestHertz { tone /= 2; octaves -= 1 }
        guard tone.isFinite, tone >= Self.lowestHertz, tone < Self.highestHertz else { return nil }
        self.periodSeconds = periodSeconds
        self.cycleHertz = cycle
        self.octaves = octaves
        self.hertz = tone
    }

    /// Beats per minute: the tone `tempoOctaves` octaves lower, per minute.
    public var tempo: Double { hertz * 60 / Double(1 << Self.tempoOctaves) }

    /// Semitones from A4 = 440 Hz, not rounded.
    private var semitonesFromA: Double { 12 * Foundation.log2(hertz / 440) }

    /// The tone's key in equal temperament at A = 440 Hz (MIDI number, 48 … 59). A tone halfway
    /// between two keys belongs to the upper one, so the window's lowest tone is C3.
    public var pitch: Int { 69 + Int((semitonesFromA + 0.5).rounded(.down)) }

    /// How far the tone lies from its key at A = 440 Hz, cents (−50 … +50).
    public var centsFromKey: Double { 100 * (semitonesFromA - Double(pitch - 69)) }

    /// The concert pitch A at which the tone is exactly its key; always inside 400 … 480 Hz.
    public var concertPitch: Double { 440 * Foundation.pow(2, centsFromKey / 1200) }
}
