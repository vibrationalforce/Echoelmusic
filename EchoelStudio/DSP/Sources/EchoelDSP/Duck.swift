import Foundation

/// A volume shape in time with the song: once each cycle (a whole note down to a sixteenth) the
/// level falls by `depth`, then rises back over `release` of the cycle — the pumping a sidechain
/// compressor keyed by a kick gives, without routing a kick. `offset` moves the fall within the
/// cycle; `curve` holds the level low longer before it rises.
///
/// The cycle follows the host's beat while the song plays (`follow`); stopped, it runs on at the
/// last tempo, so the shape stays audible while sounds are set. A jump of the beat (a loop, a
/// locate) moves the shape at once, and the gain glides over half a millisecond, so neither a jump
/// nor an attack of 0 clicks. The fall starts from full level and takes half the cycle at most,
/// and the rise ends at full level before the next cycle starts, so the shape is continuous at
/// every cycle start, at any tempo. A bad sample comes out as
/// silence; the cycle keeps its place. Owned by the render thread: set `settings`, call `follow`
/// and `process` from that thread. Nothing allocates.
public final class Duck: @unchecked Sendable {
    /// The names of `Settings.rate`, index 0 first.
    public static let rateNames = ["1/1", "1/2", "1/4", "1/8", "1/16"]
    /// The cycle's length in quarter notes for `rate` (an index of `rateNames`): 4 for a whole
    /// note, halving down to 0.25 for a sixteenth. Arithmetic only, so the render reads no array.
    public static func cycleBeats(rate: Int) -> Double {
        4 / Double(1 << Swift.min(Swift.max(rate, 0), 4))
    }
    /// The gain's glide toward the shape.
    static let gainGlideSeconds = 0.0005
    /// The tempo until a host tells one.
    public static let defaultTempo = 120.0
    /// The range a host's tempo is held to. Computed, not stored: the render reads it, and a
    /// stored static is made on first use, behind a lock.
    public static var tempoRange: ClosedRange<Double> { 20...999 }

    public struct Settings: Equatable, Codable, Sendable {
        /// The cycle: an index of `Duck.rateNames`, 0 … 4 (default 2: a quarter note).
        public var rate: Int
        /// How far the level falls, 0 … 1 (1: down to silence).
        public var depth: Double
        /// The fall's time in seconds, 0 … 0.05.
        public var attack: Double
        /// The rise's share of the cycle, 0.05 … 1.
        public var release: Double
        /// The rise's shape, 0 … 1: 0 a straight line, 1 low for longer, then up.
        public var curve: Double
        /// Where in the cycle the fall starts, 0 … 1 of the cycle.
        public var offset: Double

        public init(rate: Int = 2, depth: Double = 0.8, attack: Double = 0.002, release: Double = 0.5,
                    curve: Double = 0.5, offset: Double = 0) {
            self.rate = rate
            self.depth = depth
            self.attack = attack
            self.release = release
            self.curve = curve
            self.offset = offset
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(rate: Swift.min(Swift.max(rate, 0), 4),
                            depth: clamp(depth, 0...1, base.depth), attack: clamp(attack, 0...0.05, base.attack),
                            release: clamp(release, 0.05...1, base.release), curve: clamp(curve, 0...1, base.curve),
                            offset: clamp(offset, 0...1, base.offset))
        }
    }

    public var settings: Settings {
        didSet { settings = settings.clamped }
    }

    public let sampleRate: Double
    /// Where the song is, in quarter notes; advanced per sample at `tempo`.
    public private(set) var beat: Double = 0
    public private(set) var tempo: Double = Duck.defaultTempo
    /// The gain the last sample played at.
    public private(set) var gain: Float = 1
    /// The beat the host told last while it played (`follow`); not a number until it tells one.
    private var heardBeat = Double.nan
    private let glide: Float

    public init(sampleRate: Double, settings: Settings = Settings()) {
        self.sampleRate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        glide = Float(1 - Foundation.exp(-1 / (Self.gainGlideSeconds * self.sampleRate)))
        self.settings = settings.clamped
    }

    /// Starts the cycle over at beat 0, at full level.
    public func reset() {
        beat = 0
        gain = 1
        heardBeat = .nan
    }

    /// The host's place in the song before a block: while it plays, the cycle takes its beat; a
    /// tempo that is a number is taken either way. A beat that is not a number is ignored, and so
    /// is a beat that stands while the host says "playing": a host without a transport state says
    /// so while it is stopped, and the same beat taken before every block would hold the shape in
    /// place. A beat told while the host is stopped is not remembered, so Play from where it
    /// stopped takes the beat with its first block.
    public func follow(beat hostBeat: Double, tempo hostTempo: Double, isPlaying: Bool) {
        if hostTempo.isFinite, hostTempo > 0 {
            let range = Self.tempoRange
            tempo = Swift.min(Swift.max(hostTempo, range.lowerBound), range.upperBound)
        }
        let stands = isPlaying && hostBeat == heardBeat
        heardBeat = isPlaying ? hostBeat : .nan
        if isPlaying, !stands, hostBeat.isFinite, abs(hostBeat) < 1e12 { beat = hostBeat }
    }

    /// The level the shape asks for at `beat`, 0 … 1, before the glide.
    public func shape(atBeat beat: Double) -> Float {
        let s = settings
        let cycle = Self.cycleBeats(rate: s.rate)
        var phase = (beat / cycle - s.offset).truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        let cycleSeconds = cycle * 60 / tempo
        let t = phase * cycleSeconds
        // The fall takes half the cycle at most, so the rise always has room.
        let attack = Swift.min(s.attack, cycleSeconds / 2)
        // The rise ends by the cycle's end, so the next fall starts from full level.
        let rise = Swift.min(s.release * cycleSeconds, cycleSeconds - attack)
        let depth = s.depth
        let level: Double
        if t < attack {
            level = 1 - depth * (t / attack)
        } else if rise > 0, t < attack + rise {
            let x = (t - attack) / rise
            level = 1 - depth * (1 - Foundation.pow(x, 1 + 3 * s.curve))
        } else {
            level = 1
        }
        return Float(level)
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let step = tempo / 60 / sampleRate
        var g = gain
        for i in 0..<frames {
            g += (shape(atBeat: beat) - g) * glide
            beat += step
            let inLeft = left[i], inRight = right[i]
            guard inLeft.isFinite, inRight.isFinite else {
                left[i] = 0
                right[i] = 0
                continue
            }
            left[i] = inLeft * g
            right[i] = inRight * g
        }
        gain = g
    }
}
